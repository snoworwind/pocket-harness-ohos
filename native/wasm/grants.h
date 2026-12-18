/* IEC CLI directory capabilities. All validation and pinning happens before
 * instantiation (even the module's start section must see restricted fds). */
#ifndef IEC_WASM_GRANTS_H
#define IEC_WASM_GRANTS_H

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "wasm_export.h"

typedef struct {
    struct iec_wasi_preopen *items;
    uint32_t count;
} WasmGrants;

static bool wasm_grant_option(const char *s)
{
    return !strncmp(s, "--dir=", 6) || !strncmp(s, "--dir-ro=", 9)
           || !strncmp(s, "--dir-rw=", 9) || !strncmp(s, "--mapdir=", 9)
           || !strncmp(s, "--mapdir-ro=", 12);
}

static void wasm_grants_destroy(WasmGrants *grants)
{
    for (uint32_t i = 0; i < grants->count; ++i) {
        struct iec_wasi_preopen *item = &grants->items[i];
        if (item->fd >= 0) close(item->fd);
        free(item->guest);
    }
    free(grants->items);
    *grants = (WasmGrants){0};
}

/* Guest names are POSIX preopen names, never paths to resolve on the host.
 * For explicit mappings require an unambiguous absolute name, including /. */
static bool wasm_valid_mapping(const char *guest)
{
    if (*guest != '/' || strchr(guest, '\\') || strchr(guest, ':')) return false;
    if (!guest[1]) return true;
    for (const char *p = guest + 1;;) {
        size_t len = strcspn(p, "/");
        if (!len || (len == 1 && *p == '.') || (len == 2 && !memcmp(p, "..", 2)))
            return false;
        if (!p[len]) return true;
        p += len + 1;
    }
}

/* Match aliases such as 'data', './data/' and '/data' in guest libc without
 * changing the name returned by fd_prestat_dir_name for legacy --dir. */
static char *wasm_guest_key(const char *guest)
{
    char *key = strdup(guest);
    if (!key) return NULL;
    char *out = key;
    while (*guest) {
        guest += strspn(guest, "/");
        size_t len = strcspn(guest, "/");
        if (len && !(len == 1 && *guest == '.')) {
            if (out != key) *out++ = '/';
            memcpy(out, guest, len);
            out += len;
        }
        guest += len;
    }
    *out = '\0';
    return key;
}

static bool wasm_host_contains(const char *parent, const char *path)
{
    size_t n = strlen(parent);
    return !strncmp(parent, path, n) && (n == 1 || !path[n] || path[n] == '/');
}

static bool wasm_grants_prepare(WasmGrants *grants, const char **options, uint32_t count)
{
    if (!count) return true;
    struct grant_path {
        char *host, *key;
        struct stat st;
    } *paths = calloc(count, sizeof(*paths));
    bool ok = false;
    grants->items = calloc(count, sizeof(*grants->items));
    if (!paths || !grants->items) goto oom;

    for (uint32_t i = 0; i < count; ++i) {
        struct iec_wasi_preopen *item = &grants->items[grants->count++];
        item->fd = -1;
        const char *arg = options[i], *guest = strchr(arg, '=') + 1;
        bool mapped = !strncmp(arg, "--mapdir", 8);
        item->read_only = !strncmp(arg, "--dir-ro=", 9) || !strncmp(arg, "--mapdir-ro=", 12);
        const char *sep = mapped ? strstr(guest, "::") : NULL;
        const char *host = sep ? sep + 2 : guest;
        if (!*host || (mapped && (!sep || *host == ':' || strstr(host, "::")))) goto invalid;
        size_t len = sep ? (size_t)(sep - guest) : strlen(guest);
        if (!len || len >= PATH_MAX) goto invalid;
        item->guest = strndup(guest, len);
        if (!item->guest) goto oom;
        if (mapped && !wasm_valid_mapping(item->guest)) goto invalid;
        paths[i].key = wasm_guest_key(item->guest);
        if (!paths[i].key) goto oom;

        /* Pin the descriptor, not a name to be opened again by WAMR. Check
         * aliases against the object actually opened, not a lexical prefix. */
        item->fd = open(host, O_DIRECTORY | O_RDONLY | O_CLOEXEC);
        if (item->fd >= 0 && item->fd < 3) {
            int tmp = item->fd;
            item->fd = fcntl(tmp, F_DUPFD_CLOEXEC, 3);
            close(tmp);
        }
        struct stat resolved;
        if (item->fd < 0 || fstat(item->fd, &paths[i].st)
            || !(paths[i].host = realpath(host, NULL)) || stat(paths[i].host, &resolved)) {
            fprintf(stderr, "wasm: cannot preopen directory %s: %s\n", host, strerror(errno));
            goto done;
        }
        if (resolved.st_dev != paths[i].st.st_dev || resolved.st_ino != paths[i].st.st_ino) {
            fprintf(stderr, "wasm: directory changed while opening %s\n", host);
            goto done;
        }
        for (uint32_t j = 0; j < i; ++j) {
            if (!strcmp(paths[i].key, paths[j].key)) {
                fprintf(stderr, "wasm: duplicate guest directory: %s\n", item->guest);
                goto done;
            }
            if (item->read_only == grants->items[j].read_only) continue;
            if ((paths[i].st.st_dev == paths[j].st.st_dev && paths[i].st.st_ino == paths[j].st.st_ino)
                || wasm_host_contains(paths[i].host, paths[j].host)
                || wasm_host_contains(paths[j].host, paths[i].host)) {
                fputs("wasm: overlapping read-only and writable host directories\n", stderr);
                goto done;
            }
        }
    }
    ok = true;
    goto done;
invalid:
    fputs("wasm: expected a directory or a mapping /guest::host\n", stderr);
    goto done;
oom:
    fputs("wasm: out of memory preparing directory grants\n", stderr);
done:
    for (uint32_t i = 0; i < grants->count; ++i) {
        free(paths[i].host);
        free(paths[i].key);
    }
    free(paths);
    return ok;
}

static void wasm_grants_set_wasi_args(const WasmGrants *grants, wasm_module_t module,
                                      const char **env, uint32_t nenv, char **argv, int argc)
{
    wasm_runtime_set_wasi_args(module, NULL, 0, NULL, 0, env, nenv, argv, argc);
    iec_wasi_set_preopens(module, grants->items, grants->count);
}

#endif
