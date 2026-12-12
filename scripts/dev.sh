#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
project=$PWD
dist=${GIZLET_DIST:-"$project/dist"}
if [ -z "${PYTHON:-}" ]; then
    for cand in python3 python3.14 python3.13 python3.12 python3.11 /opt/homebrew/bin/python3 /usr/local/bin/python3; do
        if command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
            python=$cand
            break
        fi
    done
    [ -n "${python:-}" ] || { echo "Python 3.11 or newer is required." >&2; exit 1; }
else
    python=$PYTHON
fi
target=aarch64-unknown-linux-gnu

bazel_jobs_flag=""
if [ -n "${BAZEL_JOBS:-}" ]; then
    bazel_jobs_flag="--jobs=$BAZEL_JOBS"
fi

case ${1:-} in
    build)
        if [ -n "$bazel_jobs_flag" ]; then
            bazel build "$bazel_jobs_flag" //runtime:runtime
        else
            bazel build //runtime:runtime
        fi
        ;;
    test)
        sh -n runtime/package_java.sh \
            bazel/build_sysroot.sh bazel/build_runtime1_fixture.sh \
            scripts/dev.sh scripts/ci.sh
        bash -n runtime/smoke_java.sh
        "$python" -m py_compile \
            runtime/build_cacerts.py debian/update_lock.py \
            scripts/manifest.py scripts/pack.py scripts/notice.py scripts/sources.py scripts/test_packaging.py
        "$python" scripts/test_packaging.py
        if [ -n "$bazel_jobs_flag" ]; then
            bazel test "$bazel_jobs_flag" --test_output=errors //runtime:java_smoke_test
            bazel build "$bazel_jobs_flag" //runtime:runtime
        else
            bazel test --test_output=errors //runtime:java_smoke_test
            bazel build //runtime:runtime
        fi
        ;;
    package)
        if [ "$#" -gt 2 ] || [ "${2:-$target}" != "$target" ]; then
            echo "This project packages $target." >&2
            exit 2
        fi
        if [ -n "$bazel_jobs_flag" ]; then
            bazel build "$bazel_jobs_flag" //runtime:runtime
        else
            bazel build //runtime:runtime
        fi
        mkdir -p "$dist"
        staging=$(mktemp -d)
        trap 'rm -rf "$staging"' EXIT
        mkdir -p "$staging/licenses"
        install -m 0644 bazel-bin/runtime/runtime.sqfs "$staging/runtime.sqfs"
        install -m 0644 LICENSE "$staging/LICENSE"
        install -m 0644 LICENSE "$staging/licenses/runtime-java-MIT.txt"
        "$python" scripts/manifest.py gizlet.toml "$staging/manifest.json"
        version=$("$python" -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$staging/manifest.json")
        "$python" scripts/notice.py "$project" "$version" "$staging/NOTICE.md"
        "$python" scripts/pack.py "$staging" "$dist"
        ;;
    smoke)
        gzl=$(ls -t "$dist"/io.gizlet.runtime-java-*-"$target"-lite.gzl 2>/dev/null | head -n 1 || true)
        [ -n "$gzl" ] || { echo "No .gzl package found in $dist; run '$0 package' first." >&2; exit 2; }
        work=$(mktemp -d)
        trap 'rm -rf "$work"' EXIT
        "$python" -I -m zipfile -e "$gzl" "$work/pkg"
        if command -v sha256sum >/dev/null 2>&1; then
            (cd "$work/pkg" && sha256sum --quiet -c CHECKSUMS)
        else
            (cd "$work/pkg" && shasum -a 256 -c CHECKSUMS >/dev/null)
        fi
        cmp -s "$work/pkg/runtime.sqfs" "$project/bazel-bin/runtime/runtime.sqfs" || {
            echo "Packaged runtime.sqfs differs from bazel-bin/runtime/runtime.sqfs" >&2
            exit 1
        }
        "$python" - "$work/pkg/manifest.json" "$project/gizlet.toml" <<'PY'
import json, sys, tomllib
m = json.loads(open(sys.argv[1], encoding="utf-8").read())
t = tomllib.loads(open(sys.argv[2], encoding="utf-8").read())
pkg = t["packages"][0]
assert m["schema"] == 3, m
assert m["kind"] == "runtime", m
assert m["id"] == t["id"] == "io.gizlet.runtime-java", m
assert m["name"] == t["name"], m
assert m["version"] == t["version"], m
assert m["runtime"] == t.get("runtime", 1) == 1, m
assert m["target"] == pkg["target"], m
assert m["tier"] == pkg["tier"], m
assert m["rootfs"] == pkg["rootfs"] == "runtime.sqfs", m
assert m["mount_names"] == pkg["mount_names"] == [
    "zulu17.squashfs",
    "jre17.squashfs",
    "zulu17.48.15-ca-jre17.0.10-linux.squashfs",
    "zulu17.54.21-ca-jre17.0.13-linux.squashfs",
], m
assert "entry" not in m, m
PY
        if [ -n "$bazel_jobs_flag" ]; then
            bazel test "$bazel_jobs_flag" --test_output=errors //runtime:java_smoke_test
        else
            bazel test --test_output=errors //runtime:java_smoke_test
        fi
        echo "Smoke verification passed for $gzl"
        ;;
    sources)
        "$python" scripts/sources.py
        ;;
    run)
        echo "io.gizlet.runtime-java is a shared engine runtime mounted by Gizlet OS / io.gizlet.runtime-pm." >&2
        exit 2
        ;;
    *)
        echo "Usage: $0 build|test|package [TARGET]|smoke|sources|run" >&2
        exit 2
        ;;
esac
