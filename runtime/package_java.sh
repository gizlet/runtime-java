#!/bin/sh
# Assembles a lean, reproducible OpenJDK 21 ARM64 JRE runtime.sqfs from locked
# Debian forky packages, bundling only non-Runtime-1 support libraries with
# $ORIGIN RUNPATH, dereferencing /etc/java-21-openjdk symlinks, generating a
# deterministic Mozilla CA cacerts truststore, shipping DejaVu fallback fonts
# and Fontconfig config, adding Runtime 1 integration for FONTCONFIG_FILE and
# static lib/jspawnhelper, and enforcing zero duplicate Runtime 1 libraries.
set -eu

out=$1
meta_out=$2

unpack=/tmp/unpack
root=/tmp/runtime-root
mkdir -p "$unpack" "$root"

# Unpack locked standalone Debian forky packages and record binary -> source mapping.
python3 - "$unpack" /tmp/deb-meta.json <<'PY'
import json, pathlib, subprocess, sys

unpack = pathlib.Path(sys.argv[1])
meta_out = pathlib.Path(sys.argv[2])
debs = sorted(pathlib.Path("/in/debs").glob("*.deb"))
if not debs:
    sys.exit("No .deb inputs found in /in/debs")

pkgs = []
sources = set()
for deb in debs:
    pkg = subprocess.check_output(["dpkg-deb", "-f", str(deb), "Package"], text=True).strip()
    ver = subprocess.check_output(["dpkg-deb", "-f", str(deb), "Version"], text=True).strip()
    src_raw = subprocess.check_output(["dpkg-deb", "-f", str(deb), "Source"], text=True).strip()
    if src_raw:
        src_name, _, rest = src_raw.partition(" ")
        src_ver = rest.strip("()") or ver
    else:
        src_name, src_ver = pkg, ver
    pkgs.append({"name": pkg, "version": ver, "source": f"{src_name}={src_ver}"})
    sources.add(f"{src_name}={src_ver}")
    subprocess.check_call(["dpkg-deb", "-x", str(deb), str(unpack)])

meta_out.write_text(
    json.dumps({"packages": pkgs, "sources": sorted(sources)}, indent=2, sort_keys=True) + "\n",
    encoding="utf-8",
)
PY

jvm_src="$unpack/usr/lib/jvm/java-21-openjdk-arm64"
[ -d "$jvm_src" ] || { echo "Missing $jvm_src in unpacked debs" >&2; exit 1; }

# Stage the JRE at the SquashFS root so JAVA_HOME=$mount and PATH=$mount/bin:$PATH
# work directly (matching PortMaster zulu17.squashfs / jre17.squashfs layout).
cp -a "$jvm_src/." "$root/"

# Strip manpages, docs symlinks, dangling GTK AT-SPI wrapper symlink, and
# classes_nocoops.jsa (only used for >32 GB server heaps; ARM64 handhelds use
# compressed-oops classes.jsa).
rm -rf "$root/man" "$root/docs" "$root/demo" "$root/sample" \
    "$root/lib/server/classes_nocoops.jsa" \
    "$root/lib/libatk-wrapper.so"

# Dereference Debian /etc/java-21-openjdk/* symlinks into real self-contained
# files inside runtime.sqfs, and prepare lib/security/cacerts for deterministic
# JKS generation from ca-certificates.
python3 - "$root" "$unpack" <<'PY'
import os, pathlib, shutil, sys

root = pathlib.Path(sys.argv[1]).resolve()
unpack = pathlib.Path(sys.argv[2]).resolve()

cacerts_link = root / "lib/security/cacerts"
if cacerts_link.is_symlink() or cacerts_link.exists():
    cacerts_link.unlink()

for dirpath, dirnames, filenames in os.walk(root):
    for name in filenames + dirnames:
        path = pathlib.Path(dirpath) / name
        if not path.is_symlink():
            continue
        target = os.readlink(path)
        if target.startswith("/etc/java-21-openjdk/"):
            src = unpack / target.lstrip("/")
            if not src.is_file():
                sys.exit(f"Missing symlink target {src} for {path}")
            path.unlink()
            shutil.copy2(src, path)
            os.chmod(path, 0o644)
        elif target.startswith("/"):
            sys.exit(f"Unexpected absolute symlink in JRE: {path} -> {target}")
        else:
            resolved = (path.parent / target).resolve()
            if not resolved.exists():
                sys.exit(f"Broken relative symlink in JRE: {path} -> {target}")
            if not resolved.is_relative_to(root):
                sys.exit(f"Relative symlink escapes JRE root: {path} -> {target}")
PY

# Build deterministic Mozilla root CA keystore at lib/security/cacerts.
python3 -I /in/build_cacerts.py \
    --certs-dir "$unpack/usr/share/ca-certificates/mozilla" \
    --output "$root/lib/security/cacerts" \
    --epoch "$SOURCE_DATE_EPOCH"
chmod 0644 "$root/lib/security/cacerts"

# Install Fontconfig configuration and bundled DejaVu fallback fonts so
# AWT/Swing text rendering works on minimal Runtime 1 environments without
# /etc/fonts/fonts.conf.
mkdir -p "$root/conf/fonts" "$root/share/fonts/truetype/dejavu"
install -m 0644 /in/fonts.conf "$root/conf/fonts/fonts.conf"
for ttf in "$unpack"/usr/share/fonts/truetype/dejavu/*.ttf; do
    [ -f "$ttf" ] || continue
    install -m 0644 "$ttf" "$root/share/fonts/truetype/dejavu/$(basename "$ttf")"
done
[ -f "$root/share/fonts/truetype/dejavu/DejaVuSans.ttf" ] || { echo "Missing DejaVuSans.ttf" >&2; exit 1; }
[ -f "$root/share/fonts/truetype/dejavu/DejaVuSansMono.ttf" ] || { echo "Missing DejaVuSansMono.ttf" >&2; exit 1; }

# Compile Runtime 1 environment constructor library (sets FONTCONFIG_FILE and
# GIZLET_RUNTIME_1_LIB when .real launchers are invoked directly via gizlet-run).
gcc -shared -fPIC -O2 -Wall -Wextra -Werror \
    -ffile-prefix-map=/in/= \
    -Wl,-soname,libgizlet_java_env.so \
    -Wl,-rpath,'$ORIGIN' \
    -s -o "$root/lib/libgizlet_java_env.so" /in/java_env.c
chmod 0644 "$root/lib/libgizlet_java_env.so"

# Compile the static musl Runtime 1 launcher used for all bin/* tools,
# lib/jspawnhelper, and lib/jexec so direct execution and ProcessBuilder child
# JVMs always route through Runtime 1's ld-linux-aarch64.so.1 instead of host glibc.
musl-gcc -static -Os -Wall -Wextra -Werror \
    -ffile-prefix-map=/in/= \
    -s -o /tmp/rt1_launcher /in/rt1_launcher.c
readelf -h /tmp/rt1_launcher | grep -q 'Machine:.*AArch64' || { echo "rt1_launcher is not AArch64" >&2; exit 1; }
if readelf -l /tmp/rt1_launcher | grep -q 'INTERP'; then
    echo "ERROR: rt1_launcher must be statically linked (unexpected PT_INTERP)" >&2
    exit 1
fi

for tool in "$root"/bin/*; do
    [ -f "$tool" ] || continue
    if readelf -h "$tool" >/dev/null 2>&1; then
        base=$(basename "$tool")
        patchelf --add-needed libgizlet_java_env.so "$tool"
        mv "$tool" "$root/bin/.$base.real"
        install -m 0755 /tmp/rt1_launcher "$root/bin/$base"
    fi
done

for helper in jspawnhelper jexec; do
    if [ -x "$root/lib/$helper" ]; then
        mv "$root/lib/$helper" "$root/lib/.$helper.real"
        install -m 0755 /tmp/rt1_launcher "$root/lib/$helper"
    fi
done
[ -x "$root/lib/jspawnhelper" ] && [ -x "$root/lib/.jspawnhelper.real" ] || {
    echo "Missing wrapped lib/jspawnhelper in JRE" >&2
    exit 1
}

# Bundle ONLY the locked non-Runtime-1 shared libraries into lib/ and give
# every bundled ELF library DT_RUNPATH=$ORIGIN so sibling dependencies
# (e.g. libharfbuzz -> libgraphite2 and libXtst -> libXext + libXi) resolve cleanly regardless of mount path.
bundled_list=/tmp/bundled-libs.txt
: > "$bundled_list"
for src_dir in "$unpack/usr/lib/aarch64-linux-gnu" "$unpack/lib/aarch64-linux-gnu"; do
    [ -d "$src_dir" ] || continue
    for entry in "$src_dir"/lib*.so*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        base=$(basename "$entry")
        if [ -e "$root/lib/$base" ] || [ -L "$root/lib/$base" ]; then
            echo "ERROR: bundled library collides with JRE lib/$base" >&2
            exit 1
        fi
        if [ -L "$entry" ]; then
            link_target=$(readlink "$entry")
            case "$link_target" in
                /*|*/*)
                    link_target=$(basename "$link_target")
                    ;;
            esac
            ln -s "$link_target" "$root/lib/$base"
        else
            install -m 0644 "$entry" "$root/lib/$base"
            patchelf --set-rpath '$ORIGIN' "$root/lib/$base"
            printf '%s\n' "$base" >> "$bundled_list"
        fi
    done
done

# Strip any embedded .debug_* sections while keeping dynamic/symbol tables intact.
find "$root/bin" "$root/lib" -type f | sort | while read -r f; do
    if readelf -h "$f" >/dev/null 2>&1; then
        if readelf -S "$f" 2>/dev/null | grep -q '\.debug_'; then
            strip --strip-debug "$f"
        fi
    fi
done

# Install Debian package copyright files, musl notice (statically linked into
# lib/jspawnhelper), and Gizlet packaging notice.
mkdir -p "$root/usr/share/doc"
for doc_dir in "$unpack"/usr/share/doc/*; do
    [ -e "$doc_dir" ] || continue
    pkg=$(basename "$doc_dir")
    if [ -f "$doc_dir/copyright" ]; then
        mkdir -p "$root/usr/share/doc/$pkg"
        install -m 0644 "$doc_dir/copyright" "$root/usr/share/doc/$pkg/copyright"
    fi
done
if [ -f /usr/share/doc/musl-dev/copyright ]; then
    mkdir -p "$root/usr/share/doc/musl"
    install -m 0644 /usr/share/doc/musl-dev/copyright "$root/usr/share/doc/musl/copyright"
fi
for notice in /in/notices/*; do
    [ -f "$notice" ] || continue
    pkg=$(basename "$notice")
    mkdir -p "$root/usr/share/doc/$pkg"
    install -m 0644 "$notice" "$root/usr/share/doc/$pkg/copyright"
done

# Bundle standard license texts referenced by Debian copyright files.
mkdir -p "$root/usr/share/common-licenses"
for lic in GPL-2 GPL-3 LGPL-2.1 Apache-2.0 MPL-2.0; do
    if [ -f "/usr/share/common-licenses/$lic" ]; then
        install -m 0644 "/usr/share/common-licenses/$lic" "$root/usr/share/common-licenses/$lic"
    fi
done

chmod -R u-s,g-s "$root"

# Assert zero duplicate Runtime 1 system libraries exist anywhere in runtime.sqfs.
forbidden=$(find "$root" \( \( -type f -o -type l \) \( \
    -name 'libpng16.so*' -o -name 'libfreetype.so*' -o -name 'libjpeg.so*' -o \
    -name 'libc.so*' -o -name 'libc-*.so*' -o -name 'ld-linux-aarch64.so*' -o \
    -name 'libm.so*' -o -name 'libmvec.so*' -o -name 'libpthread.so*' -o \
    -name 'libdl.so*' -o -name 'librt.so*' -o -name 'libresolv.so*' -o \
    -name 'libutil.so*' -o -name 'libanl.so*' -o -name 'libBrokenLocale.so*' -o \
    -name 'libnss_*.so*' -o -name 'libnsl*.so*' -o -name 'libthread_db*.so*' -o \
    -name 'libstdc++*' -o -name 'libgcc_s*' -o \
    -name 'libEGL*' -o -name 'libGLES*' -o -name 'libGLX*' -o \
    -name 'libOpenGL*' -o -name 'libGLdispatch*' -o -name 'libglvnd*' -o \
    -name 'libgbm*' -o -name 'libdrm*' -o -name 'libgallium*' -o \
    -name 'libglapi*' -o -name 'libLLVM*' -o \
    -name 'libasound*' -o -name 'libSDL2*' -o -name 'libSDL3*' -o -name 'libSDL*' -o \
    -name 'libX11*' -o -name 'libxcb*' -o -name 'libXau*' -o -name 'libXdmcp*' -o \
    -name 'libz.so*' -o -name 'libzstd*' -o -name 'libbz2*' -o -name 'libbrotli*' -o \
    -name 'libexpat*' -o -name 'libglib*' -o -name 'libssl*' -o -name 'libcrypto*' -o \
    -name 'libudev*' \
\) \) -o -type d -name 'dri' -o -type d -name 'gconv' -o -type d -name 'alsa-lib')
if [ -n "$forbidden" ]; then
    echo "ERROR: forbidden Runtime 1 system libraries present in runtime.sqfs:" >&2
    echo "$forbidden" >&2
    exit 1
fi

# Assert zero absolute or broken symlinks remain.
abs_links=$(find "$root" -type l -lname '/*')
[ -z "$abs_links" ] || { echo "ERROR: absolute symlinks in runtime.sqfs: $abs_links" >&2; exit 1; }
broken_links=$(find "$root" -type l ! -exec test -e {} \; -print)
[ -z "$broken_links" ] || { echo "ERROR: broken symlinks in runtime.sqfs: $broken_links" >&2; exit 1; }

# Assert every ELF RPATH/RUNPATH uses only $ORIGIN-relative entries.
bad_rpath_file=/tmp/bad-rpath.txt
: > "$bad_rpath_file"
find "$root" -type f | sort | while read -r elf; do
    if readelf -h "$elf" >/dev/null 2>&1; then
        rpaths=$(readelf -dW "$elf" 2>/dev/null | sed -n 's/.*(\(RPATH\|RUNPATH\)).*\[\(.*\)\]/\2/p')
        for entry in $(printf '%s' "$rpaths" | tr ':' ' '); do
            case "$entry" in
                '$ORIGIN'|'$ORIGIN/'*) ;;
                *) printf '%s: %s\n' "$elf" "$entry" >> "$bad_rpath_file" ;;
            esac
        done
    fi
done
if [ -s "$bad_rpath_file" ]; then
    echo "ERROR: non-\$ORIGIN RPATH/RUNPATH entries found:" >&2
    cat "$bad_rpath_file" >&2
    exit 1
fi

# Record reproducible build metadata (packages, licenses, bundled libs, release info).
python3 - "$root" /tmp/deb-meta.json "$bundled_list" "/out/$meta_out" <<'PY'
import json, pathlib, re, sys

root = pathlib.Path(sys.argv[1])
deb_meta = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
bundled_libs = sorted(
    line.strip() for line in pathlib.Path(sys.argv[3]).read_text(encoding="utf-8").splitlines() if line.strip()
)

release = {}
for line in (root / "release").read_text(encoding="utf-8").splitlines():
    if "=" in line:
        k, v = line.split("=", 1)
        release[k.strip()] = v.strip().strip('"')

doc_dir = root / "usr/share/doc"
installed = []
for pkg_dir in sorted(p for p in doc_dir.iterdir() if p.is_dir()):
    cfile = pkg_dir / "copyright"
    licenses = []
    if cfile.is_file():
        for m in re.finditer(r"^License:\s*(\S.*)$", cfile.read_text(errors="replace"), re.M):
            lic = m.group(1).strip()
            if lic not in licenses:
                licenses.append(lic)
    installed.append({"package": pkg_dir.name, "licenses": ", ".join(licenses[:6])})

out = pathlib.Path(sys.argv[4])
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text(
    json.dumps(
        {
            "java_version": release.get("JAVA_VERSION", ""),
            "java_runtime_version": release.get("JAVA_RUNTIME_VERSION", ""),
            "bundled_libs": bundled_libs,
            "packages": deb_meta["packages"],
            "sources": deb_meta["sources"],
            "installed_notices": installed,
        },
        indent=2,
        sort_keys=True,
    )
    + "\n",
    encoding="utf-8",
)
PY

epoch=$SOURCE_DATE_EPOCH
find "$root" -exec touch -h -d "@$epoch" {} +
unset SOURCE_DATE_EPOCH
mkdir -p "$(dirname "/out/$out")"
mksquashfs "$root" "/out/$out" -comp zstd -b 1M -Xcompression-level 19 -noappend -no-xattrs -all-root \
    -all-time "$epoch" -mkfs-time "$epoch" -no-progress -quiet
