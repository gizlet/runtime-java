#!/bin/bash
# Smoke verification for runtime.sqfs inside the forky VM/namespace:
#   1. Unpacks runtime.sqfs and asserts zero duplicate libc6 / Mesa / ALSA / SDL2 / X11 core libs.
#   2. Verifies PortMaster-compatible JRE root layout, fonts, fontconfig, static Runtime 1 launchers,
#      and copyright/common-licenses notices.
#   3. Performs relocation-aware dynamic symbol validation (LD_BIND_NOW=1 LD_WARN=1 --inhibit-cache)
#      against the Runtime 1 fixture and JVM global scope across ALL dynamic ELF binaries/libraries,
#      plus a negative test proving unresolved symbols fail validation.
#   4. Verifies static bin/java and lib/jspawnhelper delegate directly to Runtime 1's loader.
#   5. Compiles SmokeTest.java via direct bin/java invocation and runs direct `bin/java -version`,
#      `bin/keytool -list`, and `SmokeTest.class` under non-root UID 20001 + NoNewPrivileges with
#      `env -i` (without explicitly invoking ld-linux-aarch64.so.1!), verifying Runtime 1 libc
#      mapping in /proc/self/maps, computation, GIZLET_SAVE_DIR, zlib, cacerts, drawString() with
#      DejaVu/Fontconfig, ImageIO/JPEG, ALSA AudioSystem, smartcardio, ProcessBuilder shell child,
#      ProcessBuilder child JVM, CDS, and zero orphan UID 20001 processes.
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

echo "=== [1/6] Unpack runtime.sqfs and verify layout & zero duplicate Runtime 1 libs ==="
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
    bin/.java.real \
    bin/keytool \
    bin/.keytool.real \
    bin/jpackage \
    bin/.jpackage.real \
    bin/rmiregistry \
    bin/.rmiregistry.real \
    release \
    conf/fonts/fonts.conf \
    conf/security/java.security \
    conf/logging.properties \
    conf/net.properties \
    conf/sound.properties \
    share/fonts/truetype/dejavu/DejaVuSans.ttf \
    share/fonts/truetype/dejavu/DejaVuSerif.ttf \
    share/fonts/truetype/dejavu/DejaVuSansMono.ttf \
    lib/modules \
    lib/jvm.cfg \
    lib/jspawnhelper \
    lib/.jspawnhelper.real \
    lib/jexec \
    lib/.jexec.real \
    lib/libgizlet_java_env.so \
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
    usr/share/doc/fonts-dejavu-core/copyright \
    usr/share/doc/fonts-dejavu-mono/copyright \
    usr/share/doc/musl/copyright \
    usr/share/doc/runtime-java/copyright; do
    [ -e "$rootfs/$req" ] || { echo "FAIL: missing $req in runtime.sqfs" >&2; exit 1; }
done
[ ! -e "$rootfs/lib/server/classes_nocoops.jsa" ] || { echo "FAIL: classes_nocoops.jsa should be stripped" >&2; exit 1; }
[ ! -d "$rootfs/man" ] || { echo "FAIL: man/ should be stripped" >&2; exit 1; }

for static_bin in bin/java bin/keytool bin/jpackage bin/rmiregistry lib/jspawnhelper lib/jexec; do
    readelf -h "$rootfs/$static_bin" | grep -q 'Machine:.*AArch64' || {
        echo "FAIL: $static_bin is not AArch64 ELF" >&2
        exit 1
    }
    if readelf -l "$rootfs/$static_bin" | grep -q 'INTERP'; then
        echo "FAIL: $static_bin must be statically linked (unexpected PT_INTERP)" >&2
        exit 1
    fi
done

echo "=== [2/6] Relocation-aware dynamic symbol validation against Runtime 1 fixture ==="
ld_so="$rt1/lib/ld-linux-aarch64.so.1"
[ -x "$ld_so" ] || { echo "FAIL: missing $ld_so" >&2; exit 1; }

# Validates both DT_NEEDED resolution AND immediate symbol relocations (BIND_NOW + WARN)
# strictly against Runtime 1 + runtime.sqfs (--inhibit-cache, rejecting any host /lib leak).
check_elf_relocations() {
    local elf=$1
    local lib_path=$2
    local preload=${3:-}
    local out
    if [ -n "$preload" ]; then
        out=$(env -i LD_TRACE_LOADED_OBJECTS=1 LD_BIND_NOW=1 LD_WARN=1 LD_PRELOAD="$preload" \
            "$ld_so" --inhibit-cache --library-path "$lib_path" "$elf" 2>&1) || {
            echo "FAIL: relocation check exited non-zero for $elf:" >&2
            echo "$out" >&2
            return 1
        }
    else
        out=$(env -i LD_TRACE_LOADED_OBJECTS=1 LD_BIND_NOW=1 LD_WARN=1 \
            "$ld_so" --inhibit-cache --library-path "$lib_path" "$elf" 2>&1) || {
            echo "FAIL: relocation check exited non-zero for $elf:" >&2
            echo "$out" >&2
            return 1
        }
    fi
    if printf '%s\n' "$out" | grep -q 'not found'; then
        echo "FAIL: unresolved shared library in $elf:" >&2
        echo "$out" >&2
        return 1
    fi
    if printf '%s\n' "$out" | grep -q 'undefined symbol:'; then
        echo "FAIL: unresolved dynamic symbol in $elf:" >&2
        echo "$out" >&2
        return 1
    fi
    local bad_host
    bad_host=$(printf '%s\n' "$out" | grep -E '=> /(usr/)?lib' || true)
    if [ -n "$bad_host" ]; then
        echo "FAIL: $elf resolved against host sysroot instead of Runtime 1 / runtime.sqfs:" >&2
        echo "$bad_host" >&2
        return 1
    fi
}

# Negative test: prove check_elf_relocations rejects an ELF with an unresolved symbol.
cat > "$work/missing_sym.c" <<'EOF'
extern void gizlet_nonexistent_abi_symbol_v99(void);
void gizlet_probe(void) { gizlet_nonexistent_abi_symbol_v99(); }
EOF
gcc -shared -fPIC -o "$work/libmissing_sym.so" "$work/missing_sym.c"
neg_out=$(check_elf_relocations "$work/libmissing_sym.so" "$rt1/lib" 2>&1 || true)
if check_elf_relocations "$work/libmissing_sym.so" "$rt1/lib" >/dev/null 2>&1; then
    echo "FAIL: negative test did not reject unresolved symbol in libmissing_sym.so" >&2
    exit 1
fi
printf '%s\n' "$neg_out" | grep -q 'undefined symbol: gizlet_nonexistent_abi_symbol_v99' || {
    echo "FAIL: negative test failed for unexpected reason:" >&2
    echo "$neg_out" >&2
    exit 1
}
echo "PASS: relocation validator negative test rejected undefined symbol"

# 2a. bin/.java.real must resolve strictly with --library-path "$rt1/lib" (using $ORIGIN/../lib).
java_ld=$(env -i LD_TRACE_LOADED_OBJECTS=1 LD_BIND_NOW=1 LD_WARN=1 \
    "$ld_so" --inhibit-cache --library-path "$rt1/lib" "$rootfs/bin/.java.real" 2>&1)
echo "$java_ld"
check_elf_relocations "$rootfs/bin/.java.real" "$rt1/lib"
for rt1_sym in libc.so.6 libz.so.1; do
    printf '%s\n' "$java_ld" | grep -Fq "$rt1_sym => $rt1/lib/" || {
        echo "FAIL: bin/.java.real did not resolve $rt1_sym from Runtime 1 ($rt1/lib)" >&2
        exit 1
    }
done
for origin_sym in libjli.so libgizlet_java_env.so; do
    printf '%s\n' "$java_ld" | grep -Fq "$origin_sym => $rootfs/bin/../lib/" || {
        echo "FAIL: bin/.java.real did not resolve $origin_sym via \$ORIGIN/../lib" >&2
        exit 1
    }
done

# 2b. Validate EVERY dynamic executable and shared library in bin/, lib/, and lib/server/ with full
# symbol relocation against Runtime 1 and the JVM's actual global symbol scope.
checked=0
find "$rootfs/bin" "$rootfs/lib" -type f | sort > "$work/elfs.txt"
while IFS= read -r elf; do
    if ! readelf -h "$elf" >/dev/null 2>&1; then
        continue
    fi
    # Skip statically linked binaries (no dynamic section / NEEDED).
    if ! readelf -d "$elf" >/dev/null 2>&1 || ! readelf -d "$elf" 2>/dev/null | grep -q '(NEEDED)'; then
        continue
    fi
    checked=$((checked + 1))
    rel=${elf#"$rootfs"/}
    case "$rel" in
        bin/.*.real|lib/.jspawnhelper.real|lib/.jexec.real|lib/libjli.so|lib/libgizlet_java_env.so|lib/server/libjvm.so|lib/server/libjsig.so|\
        lib/libfreetype.so*|lib/libfontconfig.so*|lib/libharfbuzz.so*|lib/libgraphite2.so*|\
        lib/liblcms2.so*|lib/libjpeg.so*|lib/libpng16.so*|lib/libgif.so*|\
        lib/libpcsclite*.so*|lib/libXext.so*|lib/libXi.so*|lib/libXrender.so*|lib/libXtst.so*)
            # Standalone executables, JVM core, and bundled support libraries must relocate
            # with ONLY Runtime 1 in --library-path (relying on $ORIGIN for sibling libs).
            check_elf_relocations "$elf" "$rt1/lib"
            ;;
        lib/libawt.so|lib/libfontmanager.so)
            # libawt.so and libfontmanager.so resolve AWT toolkit hooks from whichever
            # toolkit library (libawt_headless.so or libawt_xawt.so) the JVM loaded first;
            # validate against BOTH headless and X11 toolkit global scopes.
            check_elf_relocations "$elf" "$rt1/lib:$rootfs/lib:$rootfs/lib/server" \
                "$rootfs/lib/server/libjvm.so:$rootfs/lib/libjava.so:$rootfs/lib/libawt_headless.so"
            check_elf_relocations "$elf" "$rt1/lib:$rootfs/lib:$rootfs/lib/server" \
                "$rootfs/lib/server/libjvm.so:$rootfs/lib/libjava.so:$rootfs/lib/libawt_xawt.so"
            ;;
        lib/libawt_headless.so|lib/libawt_xawt.so|lib/libjawt.so|lib/libsplashscreen.so)
            check_elf_relocations "$elf" "$rt1/lib:$rootfs/lib:$rootfs/lib/server" \
                "$rootfs/lib/server/libjvm.so:$rootfs/lib/libjava.so"
            ;;
        *)
            # Remaining OpenJDK JNI libraries load inside the JVM after libjvm.so is dlopen'd RTLD_GLOBAL.
            check_elf_relocations "$elf" "$rt1/lib:$rootfs/lib:$rootfs/lib/server" \
                "$rootfs/lib/server/libjvm.so:$rootfs/lib/libjava.so"
            ;;
    esac
done < "$work/elfs.txt"
echo "Verified full symbol relocations across $checked dynamic ELF binaries/libraries (0 unresolved, 0 host leaks)"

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
    out=$(env -i LD_TRACE_LOADED_OBJECTS=1 "$ld_so" --inhibit-cache \
        --library-path "$rt1/lib:$rootfs/lib:$rootfs/lib/server" "$rootfs/$rel")
    printf '%s\n' "$out" | grep -Fq "$sym => $rt1/lib/" || {
        echo "FAIL: $rel did not resolve $sym from Runtime 1 ($rt1/lib):" >&2
        echo "$out" >&2
        exit 1
    }
done

echo "=== [3/6] Verify static bin/java and lib/jspawnhelper delegate directly to Runtime 1 loader ==="
fake_rt1="$work/fake-rt1"
mkdir -p "$fake_rt1/lib"
cat > "$fake_rt1/lib/ld-linux-aarch64.so.1" <<'EOF'
#!/bin/sh
printf '%s\n' "$0" "$@" > "$TRACE_FILE"
EOF
chmod 0755 "$fake_rt1/lib/ld-linux-aarch64.so.1"

# 3a. Direct bin/java must route through Runtime 1 loader and preserve caller LD_LIBRARY_PATH after Runtime 1.
env -i GIZLET_RUNTIME_1="$fake_rt1" LD_LIBRARY_PATH="/opt/game/libs" TRACE_FILE="$work/java-trace.txt" \
    "$rootfs/bin/java" -version
java_trace=$(tr '\n' ' ' < "$work/java-trace.txt")
echo "bin/java trace: $java_trace"
expected_java="$fake_rt1/lib/ld-linux-aarch64.so.1 --inhibit-cache --library-path $fake_rt1/lib:/opt/game/libs --argv0 $rootfs/bin/java $rootfs/bin/.java.real -version "
[ "$java_trace" = "$expected_java" ] || {
    echo "FAIL: unexpected bin/java launcher invocation:" >&2
    echo "  got:      $java_trace" >&2
    echo "  expected: $expected_java" >&2
    exit 1
}

# 3b. Direct lib/jspawnhelper must route through Runtime 1 loader isolated from caller LD_LIBRARY_PATH.
env -i GIZLET_RUNTIME_1="$fake_rt1" LD_LIBRARY_PATH="/opt/game/libs" TRACE_FILE="$work/jspawn-trace.txt" \
    "$rootfs/lib/jspawnhelper" probe-ver 3:4
jspawn_trace=$(tr '\n' ' ' < "$work/jspawn-trace.txt")
echo "jspawnhelper trace: $jspawn_trace"
expected_jspawn="$fake_rt1/lib/ld-linux-aarch64.so.1 --inhibit-cache --library-path $fake_rt1/lib --argv0 $rootfs/lib/jspawnhelper $rootfs/lib/.jspawnhelper.real probe-ver 3:4 "
[ "$jspawn_trace" = "$expected_jspawn" ] || {
    echo "FAIL: unexpected jspawnhelper invocation:" >&2
    echo "  got:      $jspawn_trace" >&2
    echo "  expected: $expected_jspawn" >&2
    exit 1
}

echo "=== [4/6] Compile SmokeTest.java to real .class bytecode via direct bin/java ==="
env -i PATH="$rootfs/bin:/usr/bin:/bin" GIZLET_RUNTIME_1="$rt1" \
    "$rootfs/bin/java" -m jdk.compiler/com.sun.tools.javac.Main -d "$classes" "$smoke_src"
[ -f "$classes/SmokeTest.class" ] || { echo "FAIL: SmokeTest.class was not produced" >&2; exit 1; }

# Prepare non-root UID 20001 sandbox: runtime.sqfs and Runtime 1 are read-only,
# only GIZLET_SAVE_DIR, HOME, and TMPDIR are writable by UID 20001.
chmod 0755 "$work" "$classes"
chmod 0644 "$classes"/*.class
chmod -R a+rX,a-w "$rootfs" "$rt1"
chown -R 20001:20001 "$save_dir" "$home_dir" "$tmp_dir"

# Direct invocation without passing ld-linux-aarch64.so.1 explicitly:
# only GIZLET_RUNTIME_1 is provided; static bin/* wrappers route execution through
# Runtime 1's loader and configure FONTCONFIG_FILE, GIZLET_RUNTIME_1_LIB, and ALSA defaults.
run_nonroot_tool() {
    local tool=$1
    shift
    setpriv --reuid=20001 --regid=20001 --clear-groups --no-new-privs \
        env -i \
        PATH="$rootfs/bin:/usr/bin:/bin" \
        HOME="$home_dir" \
        TMPDIR="$tmp_dir" \
        JAVA_HOME="$rootfs" \
        GIZLET_RUNTIME_1="$rt1" \
        GIZLET_SAVE_DIR="$save_dir" \
        XDG_CONFIG_HOME="$home_dir/.config" \
        XDG_DATA_HOME="$home_dir/.local/share" \
        XDG_CACHE_HOME="$home_dir/.cache" \
        "$rootfs/bin/$tool" "$@"
}

echo "=== [5/6] Direct bin/java -version and bin/keytool under non-root UID 20001 + NoNewPrivileges ==="
ver_out=$(run_nonroot_tool java -Xshare:on -version 2>&1) || {
    echo "$ver_out" >&2
    exit 1
}
echo "$ver_out"
printf '%s\n' "$ver_out" | grep -q 'openjdk version "21\.'

kt_out=$(run_nonroot_tool keytool -list -keystore "$rootfs/lib/security/cacerts" -storepass changeit 2>&1) || {
    echo "$kt_out" >&2
    exit 1
}
printf '%s\n' "$kt_out" | grep -q 'Your keystore contains [0-9][0-9][0-9]* entries'

echo "=== [6/6] Execute compiled SmokeTest.class directly under non-root UID 20001 + NoNewPrivileges ==="
smoke_out=$(run_nonroot_tool java -Xshare:on -Djava.awt.headless=true -cp "$classes" SmokeTest 2>&1) || {
    echo "$smoke_out" >&2
    exit 1
}
echo "$smoke_out"

printf '%s\n' "$smoke_out" | grep -q '^SMOKE_JAVA_VERSION=21\.'
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_OS_ARCH=aarch64$'
printf '%s\n' "$smoke_out" | grep -q "^SMOKE_FONTCONFIG_OK=$rootfs/conf/fonts/fonts.conf$"
printf '%s\n' "$smoke_out" | grep -q "^SMOKE_RT1_LIB_OK=$rt1/lib$"
printf '%s\n' "$smoke_out" | grep -q "^SMOKE_RT1_LIBC_MAP=$rt1/lib/libc.so.6$"
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_PROC_UID=Uid:[[:space:]]*20001[[:space:]]*20001[[:space:]]*20001[[:space:]]*20001$'
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_PROC_NNP=NoNewPrivs:[[:space:]]*1$'
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_COMPUTE_OK=333833500:'
printf '%s\n' "$smoke_out" | grep -q "^SMOKE_SAVE_OK=$save_dir/smoke-result.txt$"
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_ZLIB_OK='
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_CACERTS_OK='
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_DRAWSTRING_OK='
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_IMAGEIO_OK='
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_SOUND_OK='
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_PCSC_OK='
printf '%s\n' "$smoke_out" | grep -q '^SMOKE_PROCESS_OK=PROC_OK:20001:unset$'
printf '%s\n' "$smoke_out" | grep -q "^SMOKE_CHILD_JVM_OK=CHILD_JVM_OK:21\..*:20001:$rt1/lib$"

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
