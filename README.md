# gizlet/runtime-java

Shared OpenJDK 21 LTS ARM64 JRE runtime for Gizlet OS (`io.gizlet.runtime-java`).

Built with Bazel + `@gizlet_os` as a Schema 3 `kind = "runtime"` package sharing Gizlet OS `Runtime 1` (`libc6`, `libstdc++6`, `libgcc_s`, `zlib1g`, Mesa, ALSA, core X11, GLib, Expat, bz2, Brotli, OpenSSL).

This revision requires Runtime 1 from Gizlet OS v0.11.9 or later, providing `libjpeg.so.62`, `libpng16.so.16` and `libfreetype.so.6` ([Gizlet OS #217](https://github.com/gizlet/os/pull/217)). Update the system runtime before installing this revision on an older card. The ARM64 smoke test loads the shared libraries from the Runtime 1 fixture.

## Layout & PortMaster Compatibility

`runtime.sqfs` exposes the JRE directly at its mount root (`bin/java`, `bin/keytool`, `lib/`, `conf/`, `legal/`, `release`), so `JAVA_HOME="$mount"` and `PATH="$mount/bin:$PATH"` work out of the box with PortMaster mount aliases:

- `zulu17.squashfs`
- `jre17.squashfs`
- `zulu17.48.15-ca-jre17.0.10-linux.squashfs`
- `zulu17.54.21-ca-jre17.0.13-linux.squashfs`

Only the non-Runtime-1 shared libraries needed by OpenJDK (`libfontconfig`, `libharfbuzz`, `libgraphite2`, `liblcms2`, `libgif`, `libpcsclite`, `libXext`, `libXi`, `libXrender`, `libXtst`) are bundled under `lib/` with `$ORIGIN` `RUNPATH`, along with:

- A deterministic Mozilla root CA truststore at `lib/security/cacerts`.
- Bundled DejaVu fallback fonts (`share/fonts/truetype/dejavu/`) and Fontconfig config (`conf/fonts/fonts.conf`), auto-configured via `lib/libgizlet_java_env.so` when `FONTCONFIG_FILE` is unset.
- Statically linked musl Runtime 1 wrappers for `bin/*` (`java`, `keytool`, `jpackage`, `rmiregistry`), `lib/jspawnhelper`, and `lib/jexec` that route execution through Runtime 1's `ld-linux-aarch64.so.1`, so direct `$JAVA_HOME/bin/java` invocations and `ProcessBuilder` child JVMs never bypass Runtime 1 on hosts with older glibc.

## Commands

```sh
./scripts/dev.sh test       # Lint, unit tests, Bazel krun smoke test (UID 20001 + Runtime 1), build runtime.sqfs
./scripts/dev.sh package    # Stage and pack Schema 3 dist/*.gzl
./scripts/dev.sh smoke      # Verify .gzl CHECKSUMS, manifest, and krun smoke test
./scripts/dev.sh sources    # Generate dist/sources/*-NOTICE.md and *-source.tar
./scripts/ci.sh             # Full CI pipeline
```

Set `BAZEL_JOBS=4` locally to bound parallel Bazel jobs on Apple Silicon.
