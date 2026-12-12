#!/usr/bin/env python3
"""Writes NOTICE.md for io.gizlet.runtime-java from gizlet.toml and pinned Debian locks."""

import json
from pathlib import Path
import sys
import tomllib

PACKAGE_LICENSES = {
    "ca-certificates": "MPL-2.0 / GPL-2.0-or-later",
    "fonts-dejavu-core": "Bitstream Vera / Arev (Permissive)",
    "fonts-dejavu-mono": "Bitstream Vera / Arev (Permissive)",
    "libfontconfig1": "MIT (Fontconfig)",
    "libfreetype6": "FTL / GPL-2.0-or-later",
    "libgif7": "MIT (giflib)",
    "libgraphite2-3": "LGPL-2.1-or-later / GPL-2.0-or-later / MPL-1.1",
    "libharfbuzz0b": "MIT (Old MIT / HarfBuzz)",
    "libjpeg62-turbo": "IJG / BSD-3-Clause / Zlib",
    "liblcms2-2": "MIT (Little CMS)",
    "libpcsclite1": "BSD-3-Clause",
    "libpng16-16t64": "Libpng",
    "libxext6": "MIT (X11)",
    "libxi6": "MIT (X11)",
    "libxrender1": "MIT (X11)",
    "libxtst6": "MIT (X11)",
    "musl-dev": "MIT (statically linked into Runtime 1 launchers)",
    "openjdk-21-jre": "GPL-2.0-only WITH Classpath-exception-2.0",
    "openjdk-21-jre-headless": "GPL-2.0-only WITH Classpath-exception-2.0",
}

RT1_BASELINE_NAMES = (
    "libc6",
    "libgcc-s1",
    "libstdc++6",
    "zlib1g",
    "libasound2t64",
    "libdrm2",
    "libegl1",
    "libegl-mesa0",
    "libgbm1",
    "libgles2",
    "libx11-6",
    "libglib2.0-0t64",
    "libexpat1",
    "libbz2-1.0",
    "libbrotli1",
    "libssl3t64",
)


def main() -> None:
    if len(sys.argv) != 4:
        sys.exit(f"usage: {sys.argv[0]} PROJECT_DIR VERSION OUTPUT_MD")

    project = Path(sys.argv[1]).resolve()
    version = sys.argv[2]
    output = Path(sys.argv[3])

    spec = tomllib.loads((project / "gizlet.toml").read_text(encoding="utf-8"))
    jre_lock = json.loads((project / "debian/forky-jre/packages.lock.json").read_text(encoding="utf-8"))
    src_lock = json.loads((project / "debian/forky-jre/sources.lock.json").read_text(encoding="utf-8"))
    rt1_lock = json.loads((project / "debian/runtime1/packages.lock.json").read_text(encoding="utf-8"))

    pkg = spec["packages"][0]
    mount_names = ", ".join(f"`{name}`" for name in pkg.get("mount_names", []))
    release = f"https://github.com/gizlet/runtime-java/releases/tag/v{version}"
    bin_to_source = src_lock["binary_to_source"]

    lines = [
        f"# {spec['name']} ({spec['id']}) {version}: notices",
        "",
        f"This package provides the Gizlet Schema 3 Java runtime `{spec['id']}`",
        f"(mount aliases: {mount_names}), assembled for `aarch64-unknown-linux-gnu` from",
        f"Debian `{jre_lock['suite']}` snapshot `{jre_lock['snapshot']}`",
        f"(`https://snapshot.debian.org/archive/debian/{jre_lock['snapshot']}/`).",
        "",
        "## OpenJDK license (GPLv2 with the Classpath Exception)",
        "",
        "OpenJDK 21 is licensed under the **GNU General Public License, version 2, with",
        "the Classpath Exception** (`GPL-2.0-only WITH Classpath-exception-2.0`).",
        "The OpenJDK Assembly Exception and per-module third-party notices are embedded",
        "inside `runtime.sqfs` under `/legal/` (including `/legal/java.base/ASSEMBLY_EXCEPTION`),",
        "full Debian copyright notices for every included package are embedded under",
        "`/usr/share/doc/<package>/copyright` (including",
        "`/usr/share/doc/openjdk-21-jre-headless/copyright`), and referenced full license",
        "texts (`GPL-2`, `GPL-3`, `LGPL-2.1`, `Apache-2.0`, `MPL-2.0`) are embedded under",
        "`/usr/share/common-licenses/`.",
        "",
        "Gizlet OS packaging scripts and Bazel rules are licensed under the MIT License",
        "(`https://github.com/gizlet/runtime-java`).",
        "",
        "## Runtime 1 alignment & excluded libraries",
        "",
        "`runtime.sqfs` bundles only the OpenJDK 21 JRE, Mozilla CA truststore",
        "(`/lib/security/cacerts`), DejaVu fallback fonts + Fontconfig configuration",
        "(`/conf/fonts/fonts.conf`), static musl Runtime 1 launchers (`bin/*`,",
        "`lib/jspawnhelper`, `lib/jexec`),",
        "and the non-Runtime-1 shared libraries required by OpenJDK (`libfreetype`,",
        "`libfontconfig`, `libharfbuzz`, `libgraphite2`, `liblcms2`, `libjpeg`,",
        "`libpng16`, `libgif`, `libpcsclite`, `libXext`, `libXi`, `libXrender`,",
        "`libXtst`). It strictly excludes `libc6`, `ld-linux-aarch64.so.1`,",
        "`libstdc++6`, `libgcc_s`, `zlib1g`, Mesa (`libEGL*`, `libGLES*`, `libgbm*`,",
        "`libdrm*`, `dri/*`), ALSA (`libasound*`), `libSDL2*`, core X11 (`libX11*`,",
        "`libxcb*`), `libglib2.0`, `libexpat1`, `libbz2`, `libbrotli`, and `libssl3`,",
        "reusing Gizlet OS `Runtime 1` at run time.",
        "",
        "## Included Debian binary packages",
        "",
        "| Package | Version | Source package | License |",
        "| --- | --- | --- | --- |",
    ]

    build_lock = json.loads((project / "debian/forky-build/packages.lock.json").read_text(encoding="utf-8"))
    musl_pkgs = [p for p in build_lock["packages"] if p["name"] == "musl-dev"]
    for p in sorted(jre_lock["packages"] + musl_pkgs, key=lambda item: item["name"]):
        name = p["name"]
        lic = PACKAGE_LICENSES.get(name, "See /usr/share/doc/*/copyright")
        src = bin_to_source.get(name, f"{name}={p['version']}")
        lines.append(f"| `{name}` | `{p['version']}` | `{src}` | {lic} |")

    lines += [
        "",
        "## Corresponding source",
        "",
        f"The corresponding source archive is attached to {release} as",
        f"`{spec['id']}-{version}-source.tar`, containing the verified Debian source",
        "packages (`.dsc`, `.orig.tar.*`, `.debian.tar.*`) listed below plus this",
        "repository's Bazel rules, lock files, and packaging scripts.",
        "",
        "| Debian source package | Version |",
        "| --- | --- |",
    ]
    for s in src_lock["sources"]:
        lines.append(f"| `{s['name']}` | `{s['version']}` |")

    lines += [
        "",
        "### Runtime 1 ABI baseline packages (not bundled in `runtime.sqfs`)",
        "",
        "| Package | Version |",
        "| --- | --- |",
    ]
    rt1_by_name = {p["name"]: p["version"] for p in rt1_lock["packages"]}
    for name in RT1_BASELINE_NAMES:
        if name in rt1_by_name:
            lines.append(f"| `{name}` | `{rt1_by_name[name]}` |")

    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text("\n".join(lines) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
