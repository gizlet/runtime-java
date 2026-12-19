# gizlet/runtime-java

Shared OpenJDK 21 LTS ARM64 JRE runtime for Gizlet OS (`io.gizlet.runtime-java`).

It is a Schema 3 `kind = "runtime"` package built with Bazel + `@gizlet_os` from Debian forky. It uses Gizlet OS `Runtime 1` for glibc, libstdc++, Mesa, ALSA, X11, GLib, OpenSSL, zlib, `libpng16`, `libfreetype`, `libjpeg.so.62` and more, and never bundles a Runtime 1 library. It requires Gizlet OS 0.11.9 or later.

Invariants for contributors: [AGENTS.md](AGENTS.md). Cross-repo runtime contract: [runtimes.md](https://github.com/gizlet/skill/blob/main/skills/gizlet-dev/references/runtimes.md).

## Using it from an app

This is a support-only runtime: it has no `entry`, so it cannot be a `runner`. An app declares it in `runtimes` and starts Java from its own launcher:

```toml
[[packages]]
target = "aarch64-unknown-linux-gnu"
tier = "lite"
entry = "bin/launch"
runtimes = ["github.com/gizlet/runtime-java"]
```

Gizlet OS mounts `runtime.sqfs` read-only and lists it in `GIZLET_RUNTIMES_JSON` (`id`, `mount_names` and mount `path`). The launcher sets `JAVA_HOME` to that `path` and runs `"$JAVA_HOME/bin/java" ...`.

`mount_names` (below) are only there for legacy compatibility with existing `io.gizlet.runtime-pm` ports, which reach the JRE under `/run/pm/runtimes/<mount_name>`. **`runtime-pm` is frozen**: it exists only so installed packages keep working, and new ports must not depend on it (see the [porting guide](https://github.com/gizlet/skill/blob/main/skills/gizlet-dev/references/porting.md)).

## Contents of `runtime.sqfs`

The JRE sits directly at the mount root (`bin/java`, `bin/keytool`, `lib/`, `conf/`, `legal/`, `release`), so `JAVA_HOME="$mount"` and `PATH="$mount/bin:$PATH"` work as PortMaster scripts expect. Legacy mount names:

- `zulu17.squashfs`
- `jre17.squashfs`
- `zulu17.48.15-ca-jre17.0.10-linux.squashfs`
- `zulu17.54.21-ca-jre17.0.13-linux.squashfs`

`lib/` bundles only the shared libraries that OpenJDK needs and Runtime 1 lacks (`libfontconfig`, `libharfbuzz`, `libgraphite2`, `liblcms2`, `libgif`, `libpcsclite`, `libXext`, `libXi`, `libXrender`, `libXtst`), with `$ORIGIN` `RUNPATH`. It also contains:

- A deterministic Mozilla root CA truststore at `lib/security/cacerts`.
- DejaVu fallback fonts (`share/fonts/truetype/dejavu/`) and a Fontconfig config (`conf/fonts/fonts.conf`). `lib/libgizlet_java_env.so` sets `FONTCONFIG_FILE` to it when unset.
- Statically linked musl Runtime 1 launchers for `bin/*` (`java`, `keytool`, `jpackage`, `rmiregistry`), `lib/jspawnhelper` and `lib/jexec`. They run the real binary through Runtime 1's `ld-linux-aarch64.so.1`, so direct `$JAVA_HOME/bin/java` invocations and `ProcessBuilder` child JVMs never use the host glibc.

## Commands

```sh
./scripts/dev.sh build      # Build bazel-bin/runtime/runtime.sqfs
./scripts/dev.sh test       # Lint, packaging unit tests, Bazel krun smoke test (UID 20001 + Runtime 1), build runtime.sqfs
./scripts/dev.sh package    # Stage and pack Schema 3 dist/*.gzl
./scripts/dev.sh smoke      # Verify .gzl CHECKSUMS and manifest, rerun the krun smoke test
./scripts/dev.sh sources    # Generate dist/sources/*-NOTICE.md and *-source.tar
./scripts/ci.sh             # Full CI pipeline: test, package, smoke, sources
```

`./scripts/dev.sh run` refuses to run, because the package has no `entry`. Set `BAZEL_JOBS=4` locally to limit parallel Bazel jobs on Apple Silicon. The Debian forky locks in `debian/` use the same snapshot as gizlet/os `runtime/packages.json`. Regenerate them with `debian/update_lock.py`.
