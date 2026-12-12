/* Static AArch64 launcher for OpenJDK lib/jspawnhelper.
 *
 * OpenJDK ProcessBuilder invokes lib/jspawnhelper directly via posix_spawn,
 * which otherwise uses the host kernel PT_INTERP (/lib/ld-linux-aarch64.so.1)
 * instead of Gizlet OS Runtime 1's loader. This statically linked wrapper has
 * no PT_INTERP / glibc dependency and execs lib/jspawnhelper.real through
 * Runtime 1's ld-linux-aarch64.so.1 (--inhibit-cache --library-path <rt1_lib>),
 * preserving inherited pipe FDs, argv, and environment without polluting child
 * processes with LD_LIBRARY_PATH.
 */
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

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

int main(int argc, char **argv) {
    if (argc < 1) {
        return 127;
    }
    char self[PATH_MAX];
    ssize_t len = readlink("/proc/self/exe", self, sizeof(self) - 1);
    if (len <= 0 || (size_t)len >= sizeof(self)) {
        fputs("jspawnhelper: cannot resolve /proc/self/exe\n", stderr);
        return 127;
    }
    self[len] = '\0';

    char real_helper[PATH_MAX];
    int n = snprintf(real_helper, sizeof(real_helper), "%s.real", self);
    if (n <= 0 || (size_t)n >= sizeof(real_helper)) {
        fputs("jspawnhelper: helper path too long\n", stderr);
        return 127;
    }

    char loader[PATH_MAX];
    char libdir[PATH_MAX];
    if (find_runtime1(loader, libdir)) {
        char **exec_argv = calloc((size_t)argc + 5, sizeof(char *));
        if (!exec_argv) {
            fputs("jspawnhelper: out of memory\n", stderr);
            return 127;
        }
        exec_argv[0] = loader;
        exec_argv[1] = "--inhibit-cache";
        exec_argv[2] = "--library-path";
        exec_argv[3] = libdir;
        exec_argv[4] = real_helper;
        for (int i = 1; i < argc; i++) {
            exec_argv[i + 4] = argv[i];
        }
        exec_argv[argc + 4] = NULL;
        execv(loader, exec_argv);
        fprintf(stderr, "jspawnhelper: exec %s: %s\n", loader, strerror(errno));
        free(exec_argv);
        return 127;
    }

    char **fallback_argv = calloc((size_t)argc + 1, sizeof(char *));
    if (!fallback_argv) {
        fputs("jspawnhelper: out of memory\n", stderr);
        return 127;
    }
    fallback_argv[0] = real_helper;
    for (int i = 1; i < argc; i++) {
        fallback_argv[i] = argv[i];
    }
    fallback_argv[argc] = NULL;
    execv(real_helper, fallback_argv);
    fprintf(stderr, "jspawnhelper: exec %s: %s\n", real_helper, strerror(errno));
    free(fallback_argv);
    return 127;
}
