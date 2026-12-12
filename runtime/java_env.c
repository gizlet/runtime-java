/* Preloaded runtime environment initializer for Gizlet OS OpenJDK 21.
 *
 * Linked into bin/{java,keytool,jpackage,rmiregistry} via DT_NEEDED so that
 * before main() runs (and before Fontconfig or ProcessBuilder initializes):
 *   1. FONTCONFIG_FILE defaults to <runtime_root>/conf/fonts/fonts.conf when
 *      unset, enabling AWT/Swing font discovery from bundled DejaVu fonts and
 *      Gizlet OS Runtime 1 fonts regardless of mount path.
 *   2. GIZLET_RUNTIME_1_LIB records the active Runtime 1 lib directory (from
 *      the loaded libc.so.6) so static lib/jspawnhelper invokes jspawnhelper.real
 *      through Runtime 1's ld-linux-aarch64.so.1 even on hosts with older glibc.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <limits.h>
#include <link.h>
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

static int strip_tail_components(char *path, int count) {
    for (int i = 0; i < count; i++) {
        char *slash = strrchr(path, '/');
        if (!slash) {
            return -1;
        }
        if (slash == path) {
            path[1] = '\0';
        } else {
            *slash = '\0';
        }
    }
    return 0;
}

static int ends_with(const char *str, const char *suffix) {
    size_t slen = strlen(str);
    size_t xlen = strlen(suffix);
    return slen >= xlen && strcmp(str + slen - xlen, suffix) == 0;
}

static int find_libc_cb(struct dl_phdr_info *info, size_t size, void *data) {
    (void)size;
    char *out = (char *)data;
    if (!info->dlpi_name || !info->dlpi_name[0]) {
        return 0;
    }
    if (!ends_with(info->dlpi_name, "/libc.so.6")) {
        return 0;
    }
    char resolved[PATH_MAX];
    if (!realpath(info->dlpi_name, resolved)) {
        return 0;
    }
    if (strip_tail_components(resolved, 1) != 0) {
        return 0;
    }
    char loader[PATH_MAX + 32];
    int n = snprintf(loader, sizeof(loader), "%s/ld-linux-aarch64.so.1", resolved);
    if (n > 0 && (size_t)n < sizeof(loader) && access(loader, X_OK) == 0) {
        snprintf(out, PATH_MAX, "%s", resolved);
        return 1;
    }
    return 0;
}

__attribute__((constructor))
static void gizlet_java_env_init(void) {
    Dl_info self_info;
    if (dladdr((const void *)gizlet_java_env_init, &self_info) && self_info.dli_fname) {
        char resolved[PATH_MAX];
        if (realpath(self_info.dli_fname, resolved) && strip_tail_components(resolved, 2) == 0) {
            char fc_path[PATH_MAX + 64];
            int n = snprintf(fc_path, sizeof(fc_path), "%s/conf/fonts/fonts.conf", resolved);
            if (n > 0 && (size_t)n < sizeof(fc_path) && access(fc_path, R_OK) == 0) {
                set_env_if_missing("FONTCONFIG_FILE", fc_path);
            }
        }
    }

    char rt1_lib[PATH_MAX];
    rt1_lib[0] = '\0';
    dl_iterate_phdr(find_libc_cb, rt1_lib);
    if (rt1_lib[0]) {
        set_env_if_missing("GIZLET_RUNTIME_1_LIB", rt1_lib);
    }
}
