/* Static AArch64 Runtime 1 launcher for OpenJDK bin/ tools and lib/jspawnhelper.
 *
 * OpenJDK's Debian forky ELF binaries have PT_INTERP=/lib/ld-linux-aarch64.so.1.
 * Direct execution (e.g. $JAVA_HOME/bin/java, PortMaster scripts, or ProcessBuilder
 * spawning lib/jspawnhelper or a child JVM) would otherwise use the host loader and
 * older host glibc (e.g. Debian trixie on Gizlet OS) instead of Runtime 1.
 *
 * This statically linked musl wrapper has no PT_INTERP / glibc dependency. It:
 *   1. Locates its sibling .<name>.real ELF binary via /proc/self/exe.
 *   2. Configures FONTCONFIG_FILE (<runtime_root>/conf/fonts/fonts.conf) and
 *      Runtime 1 ALSA config defaults when unset.
 *   3. Locates Runtime 1 (GIZLET_RUNTIME_1_LIB -> $GIZLET_RUNTIME_1/lib ->
 *      /data/device/runtime/1/lib), exports GIZLET_RUNTIME_1_LIB for child
 *      processes, and execs the real ELF through Runtime 1's ld-linux-aarch64.so.1
 *      with --inhibit-cache --library-path <rt1_lib>[:$LD_LIBRARY_PATH].
 */
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static void set_env_if_missing(const char *name, const char *value) {
    const char *cur = getenv(name);
    if (!cur || !cur[0]) {
        setenv(name, value, 1);
    }
}

static int try_loader_dir(const char *dir, char loader[PATH_MAX], char libdir[PATH_MAX]) {
    if (!dir || !dir[0]) {
        return 0;
    }
    int n1 = snprintf(loader, PATH_MAX, "%s/ld-linux-aarch64.so.1", dir);
    int n2 = snprintf(libdir, PATH_MAX, "%s", dir);
    if (n1 <= 0 || n1 >= PATH_MAX || n2 <= 0 || n2 >= PATH_MAX) {
        return 0;
    }
    return access(loader, X_OK) == 0;
}

static int find_runtime1(char loader[PATH_MAX], char libdir[PATH_MAX]) {
    if (try_loader_dir(getenv("GIZLET_RUNTIME_1_LIB"), loader, libdir)) {
        return 1;
    }
    const char *rt1 = getenv("GIZLET_RUNTIME_1");
    if (rt1 && rt1[0]) {
        char candidate[PATH_MAX];
        int n = snprintf(candidate, sizeof(candidate), "%s/lib", rt1);
        if (n > 0 && (size_t)n < sizeof(candidate) && try_loader_dir(candidate, loader, libdir)) {
            return 1;
        }
    }
    if (try_loader_dir("/data/device/runtime/1/lib", loader, libdir)) {
        return 1;
    }
    return 0;
}

static void configure_defaults(const char *dir_path, const char *rt1_lib) {
    /* Strip "/bin" or "/lib" from dir_path to get the mounted runtime root. */
    const char *slash = strrchr(dir_path, '/');
    if (slash && slash > dir_path) {
        char fc_path[PATH_MAX];
        int n = snprintf(
            fc_path,
            sizeof(fc_path),
            "%.*s/conf/fonts/fonts.conf",
            (int)(slash - dir_path),
            dir_path);
        if (n > 0 && (size_t)n < sizeof(fc_path) && access(fc_path, R_OK) == 0) {
            set_env_if_missing("FONTCONFIG_FILE", fc_path);
        }
    }

    if (rt1_lib && rt1_lib[0]) {
        set_env_if_missing("GIZLET_RUNTIME_1_LIB", rt1_lib);
        const char *rt1_slash = strrchr(rt1_lib, '/');
        if (rt1_slash && rt1_slash > rt1_lib) {
            char alsa_dir[PATH_MAX];
            char alsa_conf[PATH_MAX];
            int n1 = snprintf(
                alsa_dir,
                sizeof(alsa_dir),
                "%.*s/share/alsa",
                (int)(rt1_slash - rt1_lib),
                rt1_lib);
            int n2 = snprintf(
                alsa_conf,
                sizeof(alsa_conf),
                "%.*s/share/alsa/alsa.conf",
                (int)(rt1_slash - rt1_lib),
                rt1_lib);
            if (n1 > 0 && (size_t)n1 < sizeof(alsa_dir) &&
                n2 > 0 && (size_t)n2 < sizeof(alsa_conf) &&
                access(alsa_conf, R_OK) == 0) {
                set_env_if_missing("ALSA_CONFIG_DIR", alsa_dir);
                set_env_if_missing("ALSA_CONFIG_PATH", alsa_conf);
            }
        }
    }
}

int main(int argc, char **argv) {
    if (argc < 1) {
        return 127;
    }

    char self[PATH_MAX];
    ssize_t len = readlink("/proc/self/exe", self, sizeof(self) - 1);
    if (len <= 0 || (size_t)len >= sizeof(self)) {
        fputs("rt1_launcher: cannot resolve /proc/self/exe\n", stderr);
        return 127;
    }
    self[len] = '\0';

    char *slash = strrchr(self, '/');
    if (!slash || !slash[1]) {
        fputs("rt1_launcher: invalid executable path\n", stderr);
        return 127;
    }
    const char *base = slash + 1;
    char dir_path[PATH_MAX];
    if (slash == self) {
        dir_path[0] = '/';
        dir_path[1] = '\0';
    } else {
        size_t dlen = (size_t)(slash - self);
        if (dlen >= sizeof(dir_path)) {
            fputs("rt1_launcher: directory path too long\n", stderr);
            return 127;
        }
        memcpy(dir_path, self, dlen);
        dir_path[dlen] = '\0';
    }

    char real_bin[PATH_MAX];
    int n = snprintf(real_bin, sizeof(real_bin), "%s/.%s.real", dir_path, base);
    if (n <= 0 || (size_t)n >= sizeof(real_bin)) {
        fputs("rt1_launcher: real binary path too long\n", stderr);
        return 127;
    }

    char loader[PATH_MAX];
    char libdir[PATH_MAX];
    if (find_runtime1(loader, libdir)) {
        configure_defaults(dir_path, libdir);

        /* Preserve caller LD_LIBRARY_PATH (e.g. PortMaster game libs / gl4es) after
         * Runtime 1 for bin/ tools; keep jspawnhelper isolated to Runtime 1 only. */
        char *combined_lib_path = NULL;
        const char *lib_path_arg = libdir;
        if (strcmp(base, "jspawnhelper") != 0) {
            const char *caller_ld = getenv("LD_LIBRARY_PATH");
            if (caller_ld && caller_ld[0]) {
                size_t total = strlen(libdir) + 1 + strlen(caller_ld) + 1;
                combined_lib_path = malloc(total);
                if (!combined_lib_path) {
                    fputs("rt1_launcher: out of memory\n", stderr);
                    return 127;
                }
                snprintf(combined_lib_path, total, "%s:%s", libdir, caller_ld);
                lib_path_arg = combined_lib_path;
            }
        }

        char **exec_argv = calloc((size_t)argc + 7, sizeof(char *));
        if (!exec_argv) {
            free(combined_lib_path);
            fputs("rt1_launcher: out of memory\n", stderr);
            return 127;
        }
        exec_argv[0] = loader;
        exec_argv[1] = "--inhibit-cache";
        exec_argv[2] = "--library-path";
        exec_argv[3] = (char *)lib_path_arg;
        exec_argv[4] = "--argv0";
        exec_argv[5] = argv[0];
        exec_argv[6] = real_bin;
        for (int i = 1; i < argc; i++) {
            exec_argv[i + 6] = argv[i];
        }
        exec_argv[argc + 6] = NULL;
        execv(loader, exec_argv);
        fprintf(stderr, "rt1_launcher: exec %s: %s\n", loader, strerror(errno));
        free(exec_argv);
        free(combined_lib_path);
        return 127;
    }

    configure_defaults(dir_path, NULL);
    execv(real_bin, argv);
    fprintf(stderr, "rt1_launcher: exec %s: %s\n", real_bin, strerror(errno));
    return 127;
}
