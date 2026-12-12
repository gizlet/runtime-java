#!/bin/bash
# Smoke verification for runtime.sqfs inside the forky VM/namespace:
#   1. Unpacks runtime.sqfs and asserts zero duplicate libc6 / Mesa / ALSA / SDL2 / X11 core libs.
#   2. Verifies PortMaster-compatible JRE root layout (bin/java, lib/, conf/, cacerts, legal/, notices).
#   3. Unpacks Runtime 1 fixture and verifies zero unresolved dynamic symbols for bin/java and
#      ALL JVM + bundled .so files strictly against Runtime 1 (--inhibit-cache, no host fallback).
#   4. Runs `java -version` under non-root UID 20001 + NoNewPrivileges against Runtime 1 fixture.
#   5. Compiles SmokeTest.java to real .class bytecode and executes it under non-root UID 20001 +
#      NoNewPrivileges against Runtime 1 fixture (verifying computation, stdout, GIZLET_SAVE_DIR
#      write, zlib, cacerts TLS truststore, headless ImageIO/JPEG, ALSA sound bindings, CDS, and
#      zero orphan UID 20001 processes).
set -euo pipefail

sqfs=$1
rt1_tar=$2
smoke_src=$3

work=$(mktemp -d)
cleanup() {
    chmod -R u+w "$work" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

rootfs="$work/rootfs"
rt1="$work/rt1"
classes="$work/classes"
save_dir="$work/save"
home_dir="$work/home"
tmp_dir="$work/tmp"
mkdir -p "$rt1" "$classes" "$save_dir" "$home_dir/.config" "$home_dir/.local/share" "$home_dir/.cache" "$tmp_dir"

echo "=== [1/5] Unpack runtime.sqfs and verify layout & zero duplicate Runtime 1 libs ==="
unsquashfs -q -no-xattrs -d "$rootfs" "$sqfs"
tar -xzf "$rt1_tar" -C "$rt1"

forbidden=$(find "$rootfs" \( \( -type f -o -type l \) \( \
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
[ -z "$forbidden" ] || { echo "FAIL: forbidden system libraries in runtime.sqfs: $forbidden" >&2; exit 1; }

abs_links=$(find "$rootfs" -type l -lname '/*')
[ -z "$abs_links" ] || { echo "FAIL: absolute symlinks in runtime.sqfs: $abs_links" >&2; exit 1; }
broken_links=$(find "$rootfs" -type l ! -exec test -e {} \; -print)
[ -z "$broken_links" ] || { echo "FAIL: broken symlinks in runtime.sqfs: $broken_links" >&2; exit 1; }

for req in \
    bin/java \
    bin/keytool \
    release \
    conf/security/java.security \
    conf/logging.properties \
    conf/net.properties \
    conf/sound.properties \
    lib/modules \
    lib/jvm.cfg \
    lib/libjli.so \
    lib/libjava.so \
    lib/libjsound.so \
    lib/libfontmanager.so \
    lib/libawt.so \
    lib/libawt_headless.so \
    lib/libawt_xawt.so \
    lib/libjawt.so \
    lib/libsplashscreen.so \
    lib/server/libjvm.so \
    lib/server/classes.jsa \
    lib/security/cacerts \
    lib/libfreetype.so.6 \
    lib/libfontconfig.so.1 \
    lib/libharfbuzz.so.0 \
    lib/libgraphite2.so.3 \
    lib/liblcms2.so.2 \
    lib/libjpeg.so.62 \
    lib/libpng16.so.16 \
    lib/libgif.so.7 \
    lib/libpcsclite.so.1 \
    lib/libXext.so.6 \
    lib/libXi.so.6 \
    lib/libXrender.so.1 \
    lib/libXtst.so.6 \
    legal/java.base/ASSEMBLY_EXCEPTION \
    usr/share/common-licenses/GPL-2 \
    usr/share/doc/openjdk-21-jre-headless/copyright \
    usr/share/doc/ca-certificates/copyright \
    usr/share/doc/runtime-java/copyright; do
    [ -e "$rootfs/$req" ] || { echo "FAIL: missing $req in runtime.sqfs" >&2; exit 1; }
done
[ ! -e "$rootfs/lib/server/classes_nocoops.jsa" ] || { echo "FAIL: classes_nocoops.jsa should be stripped" >&2; exit 1; }
[ ! -d "$rootfs/man" ] || { echo "FAIL: man/ should be stripped" >&2; exit 1; }

echo "=== [2/5] Verify zero unresolved dynamic symbols against Runtime 1 fixture ==="
ld_so="$rt1/lib/ld-linux-aarch64.so.1"
[ -x "$ld_so" ] || { echo "FAIL: missing $ld_so" >&2; exit 1; }

# 2a. bin/java must resolve strictly with --library-path "$rt1/lib" (relying on $ORIGIN/../lib for libjli.so).
java_ld=$("$ld_so" --inhibit-cache --library-path "$rt1/lib" --list "$rootfs/bin/java" 2>&1) || {
    echo "$java_ld" >&2
    exit 1
}
echo "$java_ld"
if printf '%s\n' "$java_ld" | grep -q 'not found'; then
    echo "FAIL: unresolved dynamic symbols in bin/java" >&2
    exit 1
fi
for rt1_sym in libc.so.6 libz.so.1; do
    printf '%s\n' "$java_ld" | grep -Fq "$rt1_sym => $rt1/lib/" || {
        echo "FAIL: bin/java did not resolve $rt1_sym from Runtime 1 ($rt1/lib)" >&2
        exit 1
    }
done
printf '%s\n' "$java_ld" | grep -Fq "libjli.so => $rootfs/bin/../lib/" || {
    echo "FAIL: bin/java did not resolve libjli.so via \$ORIGIN/../lib" >&2
    exit 1
}

# 2b. Check EVERY executable in bin/ and EVERY .so in lib/ and lib/server/ strictly against Runtime 1 + runtime.sqfs.
checked=0
find "$rootfs/bin" "$rootfs/lib" -type f | sort > "$work/elfs.txt"
while IFS= read -r elf; do
    if ! readelf -h "$elf" >/dev/null 2>&1; then
        continue
    fi
    checked=$((checked + 1))
    out=$("$ld_so" --inhibit-cache --library-path "$rt1/lib:$rootfs/lib:$rootfs/lib/server" --list "$elf" 2>&1) || {
        echo "FAIL: ld.so --list failed for $elf:" >&2
        echo "$out" >&2
        exit 1
    }
    if printf '%s\n' "$out" | grep -q 'not found'; then
        echo "FAIL: unresolved dynamic library in $elf:" >&2
        echo "$out" >&2
        exit 1
    fi
    # Ensure ZERO host /usr/lib or /lib resolution occurred.
    bad_host=$(printf '%s\n' "$out" | grep -E '=> /(usr/)?lib' || true)
    if [ -n "$bad_host" ]; then
        echo "FAIL: $elf resolved against host sysroot instead of Runtime 1 / runtime.sqfs:" >&2
        echo "$bad_host" >&2
        exit 1
    fi
done < "$work/elfs.txt"
echo "Verified dynamic linking across $checked ELF binaries/libraries (0 unresolved, 0 host leaks)"

# Explicitly verify Runtime 1 bindings for key native subsystems.
for pair in \
    "lib/server/libjvm.so:libstdc++.so.6" \
    "lib/server/libjvm.so:libgcc_s.so.1" \
    "lib/server/libjvm.so:libm.so.6" \
    "lib/libjsound.so:libasound.so.2" \
    "lib/libawt_xawt.so:libX11.so.6" \
    "lib/libfreetype.so.6:libbz2.so.1.0" \
    "lib/libfreetype.so.6:libbrotlidec.so.1" \
    "lib/libharfbuzz.so.0:libglib-2.0.so.0" \
    "lib/libfontconfig.so.1:libexpat.so.1"; do
    rel=${pair%%:*}
    sym=${pair#*:}
    out=$("$ld_so" --inhibit-cache --library-path "$rt1/lib:$rootfs/lib:$rootfs/lib/server" --list "$rootfs/$rel")
    printf '%s\n' "$out" | grep -Fq "$sym => $rt1/lib/" || {
        echo "FAIL: $rel did not resolve $sym from Runtime 1 ($rt1/lib):" >&2
        echo "$out" >&2
        exit 1
    }
done

echo "=== [3/5] Compile SmokeTest.java to real .class bytecode ==="
"$ld_so" --inhibit-cache --library-path "$rt1/lib" \
    "$rootfs/bin/java" -m jdk.compiler/com.sun.tools.javac.Main -d "$classes" "$smoke_src"
[ -f "$classes/SmokeTest.class" ] || { echo "FAIL: SmokeTest.class was not produced" >&2; exit 1; }

# Prepare non-root UID 20001 sandbox: runtime.sqfs and Runtime 1 are read-only,
# only GIZLET_SAVE_DIR, HOME, and TMPDIR are writable by UID 20001.
chmod 0755 "$work" "$classes"
chmod 0644 "$classes"/*.class
chmod -R a+rX,a-w "$rootfs" "$rt1"
chown -R 20001:20001 "$save_dir" "$home_dir" "$tmp_dir"

run_nonroot_java() {
    setpriv --reuid=20001 --regid=20001 --clear-groups --no-new-privs \
        env -i \
        PATH="$rootfs/bin:/usr/bin:/bin" \
        HOME="$home_dir" \
        TMPDIR="$tmp_dir" \
        JAVA_HOME="$rootfs" \
        GIZLET_SAVE_DIR="$save_dir" \
        XDG_CONFIG_HOME="$home_dir/.config" \
        XDG_DATA_HOME="$home_dir/.local/share" \
        XDG_CACHE_HOME="$home_dir/.cache" \
        ALSA_CONFIG_DIR="$rt1/share/alsa" \
        ALSA_CONFIG_PATH="$rt1/share/alsa/alsa.conf" \
        "$ld_so" --inhibit-cache --library-path "$rt1/lib" \
        "$rootfs/bin/java" "$@"
}

echo "=== [4/5] Run java -version under non-root UID 20001 + NoNewPrivileges ==="
ver_out=$(run_nonroot_java -Xshare:on -version 2>&1) || {
    echo "$ver_out" >&2
    exit 1
}
echo "$ver_out"
printf '%s\n' "$ver_out" | grep -q 'openjdk version "21\.'

echo "=== [5/5] Execute compiled SmokeTest.class under non-root UID 20001 + NoNewPrivileges ==="
smoke_out=$(run_nonroot_java -Xshare:on -Djava.awt.headless=true -cp "$classes" SmokeTest 2>&1) || {
    echo "$smoke_out" >&2
    exit 1
}
echo "$smoke_out"

printf '%s\n' "$smoke_out" | grep -q '^SMOKE_JAVA_VERSION=21\.'
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_OS_ARCH=aarch64$'
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_PROC_UID=Uid:[[:space:]]*20001[[:space:]]*20001[[:space:]]*20001[[:space:]]*20001$'
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_PROC_NNP=NoNewPrivs:[[:space:]]*1$'
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_COMPUTE_OK=333833500:'
printf '%s\n' "$smoke_out" | grep -q "^SMOKE_SAVE_OK=$save_dir/smoke-result.txt$"
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_ZLIB_OK='
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_CACERTS_OK='
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_IMAGEIO_OK='
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_SOUND_OK='

[ -f "$save_dir/smoke-result.txt" ] || { echo "FAIL: missing $save_dir/smoke-result.txt" >&2; exit 1; }
grep -q '^gizlet-java-ok:333833500:' "$save_dir/smoke-result.txt"

# Verify zero orphan UID 20001 processes remain after Java exits.
orphans=$(python3 - <<'PY'
import pathlib
found = []
for status in pathlib.Path("/proc").glob("[0-9]*/status"):
    try:
        text = status.read_text(errors="replace")
    except OSError:
        continue
    for line in text.splitlines():
        if line.startswith("Uid:"):
            parts = line.split()
            if len(parts) >= 2 and parts[1] == "20001":
                found.append(status.parent.name)
print(" ".join(found))
PY
)
[ -z "$orphans" ] || { echo "FAIL: orphan UID 20001 processes remain: $orphans" >&2; exit 1; }

echo "smoke_java.sh: all checks passed"
