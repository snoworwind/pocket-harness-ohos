/* Only the guest syscall adapters use IEC filenames. QEMU's own libc calls
 * stay native. In particular IEC's command /bin and /proc/self/exe rewrites
 * do not belong in the guest namespace. */
#define _GNU_SOURCE 1
#include "iec_guest.h"
#include <stdlib.h>
#include <string.h>
#include <sys/xattr.h>

static int check_link(const char *link, const char *target, char *mapped);
static ssize_t link_text(const char *marker, char *out, size_t cap, ssize_t len);
static char *fs_env(const char *key)
{
    if (!strcmp(key, "IEC_SYSROOT") || !strcmp(key, "IEC_GUEST_EXE")) return NULL;
    return getenv(key);
}

#define INTERCEPT_H
#define IEC_EXPORT(name) iec_fs_##name
#define IEC_REAL(ptr, name) ((void)sizeof(ptr), name)
#define IEC_CHECK_LINK check_link
#define IEC_LINK_TEXT link_text
#define getenv fs_env
#include "../iec/fs/shim.c"
#undef getenv

static int inside(const char *path, const char *root)
{
    size_t n = strlen(root);
    return n && !strncmp(path, root, n) && (!path[n] || path[n] == '/');
}

/* Check both new and pre-existing markers. Keep relative targets within the
 * selected library tree or working tree. This is a link policy, not chroot.
 * Check existing native symlink components too, even for a dangling leaf. */
static int check_link(const char *link, const char *target, char *mapped)
{
    const char *base, *root = iec_guest_root;
    char dir[IEC_BUF], parent[IEC_BUF], cwd[IEC_BUF], resolved[IEC_BUF];
    if (split_last(link, dir, sizeof dir, &base)) goto denied;
    if (!realpath(dir, parent)) return -1;
    if (inside(parent, iec_link_root) && strcmp(iec_link_root, iec_guest_root)) {
        root = iec_link_root;
    } else if (!inside(parent, root)) {
        root = getcwd(cwd, sizeof cwd);
        if (!root || !inside(parent, root)) root = parent;
    }
    char work[IEC_BUF];
    /* Absolute markers provided by a base image belong to the loader
     * tree. Package installs below use relative markers instead. */
    if (*target == '/') {
        if (!mapped || root != iec_guest_root) goto denied;
        strcpy(work, root);
    } else {
        strcpy(work, parent);
    }
    for (const char *p = target; *p;) {
        p += strspn(p, "/");
        size_t n = strcspn(p, "/");
        if (!n) break;
        if (n == 2 && !memcmp(p, "..", 2)) {
            if (!strcmp(work, root)) goto denied;
            char *end = strrchr(work, '/');
            if (!end || end == work) goto denied;
            *end = 0;
        } else if (n != 1 || *p != '.') {
            size_t len = strlen(work);
            if (cat_sep(work, &len, sizeof work) ||
                cat_raw(work, &len, sizeof work, p, n)) {
                errno = ENAMETOOLONG;
                return -1;
            }
            struct stat st;
            if (lstat(work, &st) == 0 && S_ISLNK(st.st_mode)) {
                if (!realpath(work, resolved) || !inside(resolved, root)) goto denied;
                strcpy(work, resolved);
            }
        }
        p += n;
    }
    if (*target == '/') {
        size_t n = strlen(root), len = strlen(target);
        if (n + len >= IEC_BUF) { errno = ENAMETOOLONG; return -1; }
        memmove(mapped + n, target, len + 1);
        memcpy(mapped, root, n);
    }
    return 0;
denied:
    errno = EACCES;
    return -1;
}

/* Package paths are evaluated against the installation directory, which
 * can differ from the loader's --root. Do not require the target to exist:
 * apk creates temporary links before committing the other package files. */
static int package_target(const char *parent, const char *target, char *out)
{
    const char *p = target + strspn(target, "/");
    if (p - target > 2 ||
        (strncmp(p, "bin/", 4) && strncmp(p, "sbin/", 5) &&
         strncmp(p, "lib/", 4) && strncmp(p, "lib64/", 6) &&
         strncmp(p, "usr/", 4))) goto denied;
    for (const char *s = p;;) {
        size_t n = strcspn(s, "/");
        if (!n || (n == 1 && *s == '.') || (n == 2 && !memcmp(s, "..", 2))) goto denied;
        if (!s[n]) break;
        s += n + 1;
    }

    /* Drop the common directory prefix, keeping the target's basename.
     * Both the host IEC shim and a later Linux invocation can then resolve
     * the marker without knowing the original extraction path. */
    const char *dir = parent + strlen(iec_link_root);
    if (*dir == '/') ++dir;
    while (*dir) {
        size_t n = strcspn(dir, "/");
        if (strncmp(dir, p, n) || p[n] != '/') break;
        dir += n;
        if (*dir) ++dir;
        p += n + 1;
    }
    size_t len = 0;
    while (*dir) {
        if (cat_raw(out, &len, IEC_BUF, "../", 3)) goto too_long;
        dir += strcspn(dir, "/");
        if (*dir) ++dir;
    }
    if (cat_raw(out, &len, IEC_BUF, p, strlen(p))) goto too_long;
    return 0;
too_long:
    errno = ENAMETOOLONG;
    return -1;
denied:
    errno = EACCES;
    return -1;
}

/* apk checksums the literal link target, including a possible second slash.
 * Keep it on the same inode so that rename and unlink need no extra files.
 * Only report it if it still denotes the exact relative marker on disk. */
#define LINK_TARGET_ATTR "user.iec.linux_target"

static ssize_t link_text(const char *marker, char *out, size_t cap, ssize_t len)
{
    if (!iec_link_root[0] || *out == '/' || (size_t)len != strlen(out)) return len;
    char target[IEC_BUF], dir[IEC_BUF], parent[IEC_BUF], relative[IEC_BUF];
    const char *base;
    ssize_t n = lgetxattr(marker, LINK_TARGET_ATTR, target, sizeof target - 1);
    if (n <= 0 || (size_t)n >= cap || *target != '/' || memchr(target, 0, n)) return len;
    target[n] = 0;
    if (split_last(marker, dir, sizeof dir, &base) || !realpath(dir, parent) ||
        !inside(parent, iec_link_root) || package_target(parent, target, relative) ||
        strcmp(relative, out)) return len;
    memcpy(out, target, n + 1);
    return n;
}

int iec_guest_symlinkat(const char *target, int d, const char *path)
{
    if (*target != '/') return iec_fs_symlinkat(target, d, path);
    if (!iec_link_root[0]) { errno = EACCES; return -1; }
    if (strlen(target) > IEC_MAX_TARGET) { errno = ENAMETOOLONG; return -1; }
    char cand[IEC_BUF], marker[IEC_BUF], dir[IEC_BUF], parent[IEC_BUF], relative[IEC_BUF];
    const char *base;
    int link = 0;
    int rc = last_component_cand(d, path, cand, sizeof cand, marker, sizeof marker, &link);
    if (rc < 0) return -1;
    if (rc || split_last(cand, dir, sizeof dir, &base)) { errno = EACCES; return -1; }
    if (!realpath(dir, parent)) return -1;
    if (!inside(parent, iec_link_root)) { errno = EACCES; return -1; }
    if (package_target(parent, target, relative)) return -1;
    if (link) { errno = EEXIST; return -1; }
    if (!strcmp(base, relative)) { errno = ELOOP; return -1; }
    if (marker_name(cand, marker, sizeof marker)) return -1;
    if (iec_fs_symlinkat(relative, d, path)) return -1;
    /* Filesystems without user xattrs retain a fully usable relative link.
     * In that case readlink and lstat expose its real relative spelling. */
    (void)lsetxattr(marker, LINK_TARGET_ATTR, target, strlen(target), XATTR_CREATE);
    return 0;
}

/* Leave the actual open to safe_openat: QEMU must still be able to
 * interrupt a blocking open. A dirfd path may become absolute in resolve_at. */
const char *iec_guest_open_path(int d, const char *path, int flags, char *out)
{
    if (!*path) return path;
    if ((flags & O_NOFOLLOW) || (flags & (O_CREAT | O_EXCL)) == (O_CREAT | O_EXCL)) {
        char marker[IEC_BUF];
        int link = 0;
        int r = last_component_cand(d, path, out, IEC_BUF, marker, sizeof marker, &link);
        if (r < 0) return NULL;
        if (r > 0) return path;
        if (!link) return out;
        errno = (flags & O_CREAT) ? EEXIST : ELOOP;
        return NULL;
    }
    int changed = 0;
    if (resolve_at(d, path, out, IEC_BUF, &changed) < 0) return NULL;
    return changed ? out : path;
}

int iec_guest_mkdirat(int d, const char *path, mode_t mode)
{
    char buf[IEC_BUF];
    const char *p = iec_guest_open_path(d, path, O_CREAT | O_EXCL, buf);
    return p ? mkdirat(d, p, mode) : -1;
}

int iec_guest_chdir(const char *path)
{
    char buf[IEC_BUF];
    const char *p = iec_guest_open_path(AT_FDCWD, path, 0, buf);
    return p ? chdir(p) : -1;
}

int iec_guest_fstatat(int d, const char *path, struct stat *st, int flags)
{
    if (!*path && d != AT_FDCWD &&
        (flags == AT_EMPTY_PATH || flags == (AT_EMPTY_PATH | AT_SYMLINK_NOFOLLOW))) {
        return iec_fs_fstat(d, st);
    }
    return iec_fs_fstatat(d, path, st, flags);
}

int iec_guest_fchmodat(int d, const char *path, mode_t mode)
{
    /* Keep the mode sidecar next to the dirfd-relative file, even when
     * its name needs no other rewriting. */
    char buf[IEC_BUF];
    if (!*path) { errno = ENOENT; return -1; }
    int r = norm_at(d, path, buf, sizeof buf);
    if (r < 0) return -1;
    return r ? fchmodat(d, path, mode, 0) : iec_fs_fchmodat(AT_FDCWD, buf, mode, 0);
}

/* An unprivileged package install can ask to keep root-owned entries under
 * the app's real account. Leave stat, process identity and other owners alone.
 * Never retry a failed ownership change as a fabricated success. */
int iec_guest_fchownat(int d, const char *path, uid_t uid, gid_t gid, int flags)
{
    if (iec_map_root_owner && (!uid || !gid)) {
        if (uid == 0) uid = geteuid();
        if (gid == 0) gid = getegid();
        /* Some sandboxes reject even a redundant chown. Only skip it
         * when the kernel already reports the requested ownership. */
        struct stat st;
        if (!(flags & ~AT_SYMLINK_NOFOLLOW) &&
            !(path ? iec_guest_fstatat(d, path, &st, flags) : fstat(d, &st)) &&
            (uid == (uid_t)-1 || st.st_uid == uid) &&
            (gid == (gid_t)-1 || st.st_gid == gid)) return 0;
    }
    if (!path) return fchown(d, uid, gid);
    if (!*path) return fchownat(d, path, uid, gid, flags);
    char buf[IEC_BUF], marker[IEC_BUF];
    if (flags & AT_SYMLINK_NOFOLLOW) {
        int link = 0;
        int r = last_component_cand(d, path, buf, sizeof buf, marker, sizeof marker, &link);
        if (r < 0) return -1;
        if (!r) path = link ? marker : buf;
    } else {
        path = iec_guest_open_path(d, path, 0, buf);
        if (!path) return -1;
    }
    return fchownat(d, path, uid, gid, flags);
}

int iec_guest_dirent(char *name, unsigned char *type)
{
    if (is_chmod_marker_name(name)) return 0;
    if (name_has_suffix(name)) {
        name[strlen(name) - IEC_SUFFIX_LEN] = 0;
        *type = DT_LNK;
    }
    return 1;
}
