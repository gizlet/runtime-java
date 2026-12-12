#!/usr/bin/env python3
"""Collects pinned Debian source packages and packaging files into dist/sources/."""

from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
from tempfile import TemporaryDirectory
import time
import tomllib
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

SOURCE_DATE_EPOCH = 1796688000


def fetch_verified(url: str, sha256: str, destination: Path, cache_dir: Path | None = None) -> None:
    if cache_dir is not None:
        cache_dir.mkdir(parents=True, exist_ok=True)
        cached = cache_dir / destination.name
        if cached.is_file():
            with cached.open("rb") as stream:
                if hashlib.file_digest(stream, "sha256").hexdigest() == sha256:
                    shutil.copy2(cached, destination)
                    return

    last_err: Exception | None = None
    for attempt in range(6):
        try:
            req = Request(url, headers={"User-Agent": "gizlet-runtime-java-sources/1.0"})
            part = destination.with_suffix(destination.suffix + ".part")
            with urlopen(req, timeout=300) as response, part.open("wb") as stream:
                shutil.copyfileobj(response, stream)
            with part.open("rb") as stream:
                got = hashlib.file_digest(stream, "sha256").hexdigest()
            if got != sha256:
                part.unlink(missing_ok=True)
                raise ValueError(f"SHA-256 mismatch for {url}: expected {sha256}, got {got}")
            part.rename(destination)
            if cache_dir is not None:
                shutil.copy2(destination, cache_dir / destination.name)
            return
        except (HTTPError, URLError, TimeoutError) as err:
            last_err = err
            time.sleep(min(2**attempt, 20))
    raise RuntimeError(f"Failed fetching {url}: {last_err}")


def normalize_tarinfo(ti: tarfile.TarInfo) -> tarfile.TarInfo:
    ti.uid = 0
    ti.gid = 0
    ti.uname = ""
    ti.gname = ""
    ti.mtime = SOURCE_DATE_EPOCH
    return ti


def add_sorted_tree(archive: tarfile.TarFile, root: Path, prefix: str = "") -> None:
    for path in sorted(root.rglob("*")):
        rel = path.relative_to(root).as_posix()
        arcname = f"{prefix}/{rel}" if prefix else rel
        archive.add(path, arcname=arcname, recursive=False, filter=normalize_tarinfo)


def main() -> None:
    project = Path(__file__).resolve().parent.parent
    dist_sources = project / "dist/sources"
    dist_sources.mkdir(parents=True, exist_ok=True)
    cache_dir = project / ".cache/sources"

    spec = tomllib.loads((project / "gizlet.toml").read_text(encoding="utf-8"))
    pkg_id = spec["id"]
    version = spec["version"]
    src_lock = json.loads((project / "debian/forky-jre/sources.lock.json").read_text(encoding="utf-8"))
    base = f"https://snapshot.debian.org/archive/debian/{src_lock['snapshot']}/"

    notice_path = dist_sources / f"{pkg_id}-{version}-NOTICE.md"
    subprocess.run(
        [sys.executable, str(project / "scripts/notice.py"), str(project), version, str(notice_path)],
        check=True,
    )

    with TemporaryDirectory() as tmp:
        stage = Path(tmp)
        debian_dir = stage / "debian"
        packaging_dir = stage / "packaging"
        debian_dir.mkdir()

        downloads = []
        resolved_list = []
        for entry in src_lock["sources"]:
            resolved_list.append(f"{entry['name']}={entry['version']}")
            for f in entry["files"]:
                downloads.append((base + f["path"], f["sha256"], debian_dir / f["filename"]))

        with ThreadPoolExecutor(max_workers=4) as workers:
            tasks = [
                workers.submit(fetch_verified, url, sha256, dest, cache_dir)
                for url, sha256, dest in downloads
            ]
            for task in tasks:
                task.result()

        (stage / "sources.list").write_text("\n".join(sorted(resolved_list)) + "\n", encoding="utf-8")
        shutil.copy2(notice_path, stage / "NOTICE.md")
        shutil.copytree(
            project,
            packaging_dir,
            ignore=shutil.ignore_patterns(".git", "dist", "bazel-*", ".cache", "__pycache__", "*.pyc", "*.gzl", "*.sqfs"),
        )

        out_tar = dist_sources / f"{pkg_id}-{version}-source.tar"
        with tarfile.open(out_tar, "w") as archive:
            add_sorted_tree(archive, stage)

    print(f"Generated {notice_path} and {out_tar}")


if __name__ == "__main__":
    main()
