#!/usr/bin/env python3
"""Resolve Debian snapshot locks and corresponding source lock for gizlet/runtime-java.

Usage:
  python3 -I debian/update_lock.py
"""

import json
import lzma
from pathlib import Path
import re
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

SNAPSHOT_URL = "https://snapshot.debian.org/archive/debian/{snapshot}/"
DEBIAN_DIR = Path(__file__).resolve().parent


def fetch(url: str) -> bytes:
    last_err: Exception | None = None
    for attempt in range(6):
        try:
            req = Request(url, headers={"User-Agent": "gizlet-runtime-java-lock/1.0"})
            with urlopen(req, timeout=300) as response:
                return response.read()
        except (HTTPError, URLError, TimeoutError) as err:
            last_err = err
            time.sleep(min(2**attempt, 20))
    raise SystemExit(f"Failed fetching {url}: {last_err}")


def parse_paragraphs(text: str):
    for block in text.split("\n\n"):
        fields, key = {}, None
        for line in block.splitlines():
            if line[:1] in (" ", "\t") and key:
                fields[key] += "\n" + line
            elif ":" in line:
                key, value = line.split(":", 1)
                fields[key] = value.strip()
        if "Package" in fields:
            yield fields


def relations(value: str):
    groups = []
    for group in value.split(","):
        names = [re.sub(r"[\s(\[<].*", "", alt.strip()).split(":")[0] for alt in group.split("|")]
        names = [name for name in names if name]
        if names:
            groups.append(names)
    return groups


def load_binary_index(snapshot: str, suite: str, arch: str):
    base = SNAPSHOT_URL.format(snapshot=snapshot)
    url = f"{base}dists/{suite}/main/binary-{arch}/Packages.xz"
    packages = {}
    providers = {}
    for fields in parse_paragraphs(lzma.decompress(fetch(url)).decode("utf-8")):
        name = fields["Package"]
        packages.setdefault(name, fields)
        for virtual in relations(fields.get("Provides", "")):
            providers.setdefault(virtual[0], []).append(name)
    return packages, providers


def resolve_spec(spec_path: Path, packages, providers):
    spec = json.loads(spec_path.read_text(encoding="utf-8"))
    prefer = spec.get("prefer", {})
    exclude = set(spec.get("exclude", []))

    def choose(alternatives, selected):
        for name in alternatives:
            if name in selected:
                return name
        for name in alternatives:
            if name in prefer:
                return prefer[name]
            if name in packages and name not in exclude:
                return name
            candidates = [p for p in providers.get(name, []) if p not in exclude]
            if candidates:
                return next((p for p in candidates if p in selected), sorted(candidates)[0])
        raise SystemExit(f"Unresolvable dependency in {spec_path}: {' | '.join(alternatives)}")

    roots = []
    if spec.get("required", True):
        roots = [n for n, f in packages.items() if f.get("Priority") == "required" and n not in exclude]
    roots += spec.get("packages", [])
    selected, queue = set(), list(roots)
    while queue:
        name = choose([queue.pop()], selected)
        if name in selected:
            continue
        selected.add(name)
        fields = packages[name]
        for key in ("Pre-Depends", "Depends"):
            for alternatives in relations(fields.get(key, "")):
                if any(alt in exclude for alt in alternatives):
                    continue
                queue.append(choose(alternatives, selected))

    standalone = set(spec.get("standalone", []))
    for name in sorted(standalone):
        if name in selected:
            raise SystemExit(f"{name} is both standalone and a dependency in {spec_path}")
        if name not in packages:
            raise SystemExit(f"Unknown standalone package in {spec_path}: {name}")

    lock = {
        "snapshot": spec["snapshot"],
        "suite": spec["suite"],
        "architecture": spec["architecture"],
        "packages": [
            {
                "name": name,
                "version": packages[name]["Version"],
                "path": packages[name]["Filename"],
                "sha256": packages[name]["SHA256"],
                "size": int(packages[name]["Size"]),
            }
            | ({"standalone": True} if name in standalone else {})
            for name in sorted(selected | standalone)
        ],
    }
    out = spec_path.with_name("packages.lock.json")
    out.write_text(json.dumps(lock, indent=1, sort_keys=True) + "\n", encoding="utf-8")
    total = sum(p["size"] for p in lock["packages"])
    print(f"{len(lock['packages'])} packages, {total / 1e6:.2f} MB -> {out.relative_to(DEBIAN_DIR.parent)}")
    return lock


def resolve_sources(snapshot: str, suite: str, packages, build_lock: dict, jre_lock: dict, out_path: Path):
    base = SNAPSHOT_URL.format(snapshot=snapshot)
    src_url = f"{base}dists/{suite}/main/source/Sources.xz"

    source_versions = set()
    bin_to_source = {}
    extra_static_pkgs = [p for p in build_lock["packages"] if p["name"] == "musl-dev"]
    if not extra_static_pkgs:
        raise SystemExit("Missing musl-dev in forky-build lock")
    for pkg in jre_lock["packages"] + extra_static_pkgs:
        name = pkg["name"]
        ver = pkg["version"]
        fields = packages[name]
        if fields["Version"] != ver:
            raise SystemExit(f"Version mismatch for {name}: {fields['Version']} != {ver}")
        src_name, _, override = fields.get("Source", name).partition(" ")
        src_ver = override.strip("()") or ver
        source_versions.add((src_name, src_ver))
        bin_to_source[name] = f"{src_name}={src_ver}"

    sources_out = []
    remaining = set(source_versions)
    for fields in parse_paragraphs(lzma.decompress(fetch(src_url)).decode("utf-8")):
        key = (fields["Package"], fields["Version"])
        if key not in remaining:
            continue
        remaining.remove(key)
        files = []
        for line in fields["Checksums-Sha256"].splitlines():
            if not line.strip():
                continue
            checksum, size_str, filename = line.split()
            files.append({
                "filename": filename,
                "path": f"{fields['Directory']}/{filename}",
                "sha256": checksum,
                "size": int(size_str),
            })
        sources_out.append({
            "name": fields["Package"],
            "version": fields["Version"],
            "files": sorted(files, key=lambda x: x["filename"]),
        })
    if remaining:
        raise SystemExit(f"Missing sources in pinned index: {sorted(remaining)}")

    sources_out.sort(key=lambda x: x["name"])
    lock = {
        "snapshot": snapshot,
        "suite": suite,
        "binary_to_source": dict(sorted(bin_to_source.items())),
        "sources": sources_out,
    }
    out_path.write_text(json.dumps(lock, indent=1, sort_keys=True) + "\n", encoding="utf-8")
    total = sum(f["size"] for s in sources_out for f in s["files"])
    print(f"{len(sources_out)} source packages, {total / 1e6:.2f} MB -> {out_path.relative_to(DEBIAN_DIR.parent)}")


def main() -> None:
    bookworm_spec = json.loads((DEBIAN_DIR / "bookworm/packages.json").read_text(encoding="utf-8"))
    bw_pkgs, bw_prov = load_binary_index(
        bookworm_spec["snapshot"], bookworm_spec["suite"], bookworm_spec["architecture"]
    )
    resolve_spec(DEBIAN_DIR / "bookworm/packages.json", bw_pkgs, bw_prov)

    forky_spec = json.loads((DEBIAN_DIR / "forky-build/packages.json").read_text(encoding="utf-8"))
    snapshot = forky_spec["snapshot"]
    suite = forky_spec["suite"]
    arch = forky_spec["architecture"]
    packages, providers = load_binary_index(snapshot, suite, arch)

    build_lock = resolve_spec(DEBIAN_DIR / "forky-build/packages.json", packages, providers)
    jre_lock = resolve_spec(DEBIAN_DIR / "forky-jre/packages.json", packages, providers)
    resolve_spec(DEBIAN_DIR / "runtime1/packages.json", packages, providers)
    resolve_sources(snapshot, suite, packages, build_lock, jre_lock, DEBIAN_DIR / "forky-jre/sources.lock.json")


if __name__ == "__main__":
    main()
