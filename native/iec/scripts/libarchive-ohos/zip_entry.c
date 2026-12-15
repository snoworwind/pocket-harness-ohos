// scripts/libarchive-ohos/zip_entry.c — a small `zip` command built on libarchive.
//
// Usage:
//   zip [-r] [-q] [-0] [-j] archive.zip file...
//
//   -r  recurse into directories
//   -q  quiet
//   -0  store without compression
//   -j  junk paths (use the basename for entries)
//
// The command is linked into libzipcmd.so with the IEC shims, so the archive
// file and the input paths go through __wrap_open/stat/symlink. Reading an
// .IEC_SYMLINK marker yields the stored target and writes a zip symlink entry.
//
// This is deliberately a subset of Info-ZIP's UI. The companion `unzip` command
// is the upstream libarchive bsdunzip front end.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif

#include <archive.h>
#include <archive_entry.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <fnmatch.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int g_quiet;

static const char* BaseName(const char* path);

/* Info-ZIP's -x patterns. Everything after the first -x on the command line is a
 * pattern, not an input file, which is why these are collected separately from
 * the paths. A pattern with no '/' is also matched against the basename, so the
 * common `-x '*.log'` works without spelling out the directory. */
#define MAX_EXCLUDES 64
static const char* g_exclude[MAX_EXCLUDES];
static int g_nexclude;

static int Excluded(const char* arc)
{
    char name[PATH_MAX];
    size_t n;

    if (g_nexclude == 0) return 0;
    if (snprintf(name, sizeof name, "%s", arc) < 0) return 0;
    n = strlen(name);
    while (n > 0 && name[n - 1] == '/') name[--n] = '\0';

    for (int i = 0; i < g_nexclude; i++) {
        const char* pat = g_exclude[i];
        if (fnmatch(pat, name, 0) == 0) return 1;
        if (strchr(pat, '/') == NULL && fnmatch(pat, BaseName(name), 0) == 0) return 1;
    }
    return 0;
}

static void complain(const char* path, const char* what)
{
    if (!g_quiet) fprintf(stderr, "zip: %s: %s\n", path, what);
}

static const char* BaseName(const char* path)
{
    const char* slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

// Strip leading "/" and "./", collapse "//", and sanitize ".." components so
// archive member names cannot escape the extraction directory.
static int ArchiveName(const char* path, char* out, size_t outsz)
{
    if (!path || outsz < 2) return -1;
    size_t o = 0;
    const char* p = path;
    while (*p) {
        while (*p == '/') p++;
        if (!*p) break;
        const char* s = p;
        while (*p && *p != '/') p++;
        size_t len = (size_t)(p - s);
        if (len == 1 && s[0] == '.') continue;
        if (len == 2 && s[0] == '.' && s[1] == '.') {
            // Pop previous segment if any; never emit ".." into the archive.
            while (o > 0 && out[o - 1] != '/') o--;
            if (o > 0 && out[o - 1] == '/') o--;
            out[o] = '\0';
            continue;
        }
        size_t need = (o > 0 ? 1u : 0u) + len + 1u;
        if (o + need > outsz) return -1;
        if (o > 0) out[o++] = '/';
        memcpy(out + o, s, len);
        o += len;
        out[o] = '\0';
    }
    return o == 0 ? -1 : 0;
}

static int WriteEntry(struct archive* a, const char* fs_path,
                      const char* arc_path, const struct stat* st,
                      const char* symlink_target)
{
    struct archive_entry* e = archive_entry_new();
    if (!e) return -1;

    archive_entry_set_pathname(e, arc_path);
    archive_entry_set_filetype(e, st->st_mode & S_IFMT);
    archive_entry_set_perm(e, st->st_mode & 07777);
    archive_entry_set_mtime(e, st->st_mtime, 0);
    archive_entry_set_uid(e, st->st_uid);
    archive_entry_set_gid(e, st->st_gid);

    if (symlink_target) {
        archive_entry_set_size(e, 0);
        archive_entry_set_symlink(e, symlink_target);
    } else if (S_ISREG(st->st_mode)) {
        archive_entry_set_size(e, st->st_size);
    } else {
        archive_entry_set_size(e, 0);
    }

    int r = archive_write_header(a, e);
    if (r != ARCHIVE_OK) {
        complain(fs_path, archive_error_string(a));
        archive_entry_free(e);
        return -1;
    }

    if (S_ISREG(st->st_mode)) {
        const int fd = open(fs_path, O_RDONLY);
        if (fd < 0) {
            complain(fs_path, strerror(errno));
            archive_entry_free(e);
            return -1;
        }
        enum { kCopyBufSize = 64 * 1024 };
        char* buf = (char*)malloc(kCopyBufSize);
        if (!buf) {
            close(fd);
            archive_entry_free(e);
            return -1;
        }
        int ok = 0;
        for (;;) {
            const ssize_t n = read(fd, buf, kCopyBufSize);
            if (n < 0) {
                if (errno == EINTR) continue;
                complain(fs_path, strerror(errno));
                break;
            }
            if (n == 0) {
                ok = 1;
                break;
            }
            if (archive_write_data(a, buf, (size_t)n) < 0) {
                complain(fs_path, archive_error_string(a));
                break;
            }
        }
        free(buf);
        close(fd);
        if (!ok) {
            archive_entry_free(e);
            return -1;
        }
    }

    r = archive_write_finish_entry(a);
    archive_entry_free(e);
    if (r != ARCHIVE_OK) {
        complain(fs_path, archive_error_string(a));
        return -1;
    }
    return 0;
}

enum { kMaxZipDepth = 128 };

static int AddPath(struct archive* a, const char* fs_path,
                   const char* arc_hint, int recurse, int junk, int depth)
{
    if (depth > kMaxZipDepth) {
        complain(fs_path, "directory nesting too deep");
        return -1;
    }

    struct stat st;
    char* arc = (char*)malloc(PATH_MAX);
    if (!arc) return -1;

    if (junk) {
        if (ArchiveName(BaseName(fs_path), arc, PATH_MAX) != 0) {
            free(arc);
            return -1;
        }
    } else if (arc_hint) {
        const int n = snprintf(arc, PATH_MAX, "%s", arc_hint);
        if (n < 0 || (size_t)n >= PATH_MAX) {
            free(arc);
            return -1;
        }
    } else if (ArchiveName(fs_path, arc, PATH_MAX) != 0) {
        free(arc);
        return -1;
    }

    if (lstat(fs_path, &st) != 0) {
        complain(fs_path, strerror(errno));
        free(arc);
        return -1;
    }

    /* A directory that matches an exclusion is skipped with its whole subtree,
     * which is what `-x 'node_modules/*'` needs; files are skipped one by one. */
    if (Excluded(arc)) {
        free(arc);
        return 0;
    }

    if (S_ISLNK(st.st_mode)) {
        char* target = (char*)malloc(PATH_MAX);
        if (!target) {
            free(arc);
            return -1;
        }
        const ssize_t n = readlink(fs_path, target, PATH_MAX - 1);
        if (n < 0) {
            complain(fs_path, strerror(errno));
            free(target);
            free(arc);
            return -1;
        }
        target[n] = '\0';
        const int rc = WriteEntry(a, fs_path, arc, &st, target);
        free(target);
        free(arc);
        return rc;
    }

    if (S_ISDIR(st.st_mode)) {
        if (!recurse) {
            complain(fs_path, "is a directory (use -r)");
            free(arc);
            return -1;
        }

        char* dir_arc = (char*)malloc(PATH_MAX);
        if (!dir_arc) {
            free(arc);
            return -1;
        }
        const int dan = snprintf(dir_arc, PATH_MAX, "%s", arc);
        if (dan < 0 || (size_t)dan >= PATH_MAX) {
            free(dir_arc);
            free(arc);
            return -1;
        }

        // A directory member ends with '/'.
        size_t alen = strlen(arc);
        if (alen + 1 < PATH_MAX) {
            arc[alen++] = '/';
            arc[alen] = '\0';
        }
        if (WriteEntry(a, fs_path, arc, &st, NULL) != 0) {
            free(dir_arc);
            free(arc);
            return -1;
        }
        free(arc);

        DIR* d = opendir(fs_path);
        if (!d) {
            complain(fs_path, strerror(errno));
            free(dir_arc);
            return -1;
        }
        char* child_fs = (char*)malloc(PATH_MAX);
        char* child_arc = (char*)malloc(PATH_MAX);
        if (!child_fs || !child_arc) {
            free(child_fs);
            free(child_arc);
            closedir(d);
            free(dir_arc);
            return -1;
        }
        int rc = 0;
        struct dirent* de;
        while ((de = readdir(d)) != NULL) {
            if (!strcmp(de->d_name, ".") || !strcmp(de->d_name, "..")) continue;

            const int n1 = snprintf(child_fs, PATH_MAX, "%s/%s",
                                    fs_path, de->d_name);
            const int n2 = snprintf(child_arc, PATH_MAX, "%s/%s",
                                    dir_arc, de->d_name);
            if (n1 < 0 || (size_t)n1 >= PATH_MAX ||
                n2 < 0 || (size_t)n2 >= PATH_MAX) {
                rc = -1;
                break;
            }
            if (AddPath(a, child_fs, child_arc, recurse, junk, depth + 1) != 0)
                rc = -1;
        }
        free(child_fs);
        free(child_arc);
        closedir(d);
        free(dir_arc);
        return rc;
    }

    if (S_ISREG(st.st_mode)) {
        const int rc = WriteEntry(a, fs_path, arc, &st, NULL);
        free(arc);
        return rc;
    }

    complain(fs_path, "unsupported file type");
    free(arc);
    return -1;
}

int main(int argc, char** argv)
{
    int recurse = 0, junk = 0, store = 0;
    int want_version = 0, want_help = 0;
    int i = 1;

    g_quiet = 0;
    g_nexclude = 0;
    memset(g_exclude, 0, sizeof g_exclude);

    for (; i < argc; i++) {
        if (argv[i][0] != '-' || argv[i][1] == '\0') break;
        if (!strcmp(argv[i], "--")) {
            i++;
            break;
        }
        // Long options are accepted for compatibility probes (`zip --version`),
        // which Info-ZIP also answers without an archive operand.
        if (!strcmp(argv[i], "--version")) {
            want_version = 1;
            continue;
        }
        if (!strcmp(argv[i], "--help")) {
            want_help = 1;
            continue;
        }
        // Info-ZIP accepts bundled short options ("zip -qr out.zip dir"). The
        // parser used to compare whole words, so the common -qr form failed
        // with "unknown option".
        for (const char* p = argv[i] + 1; *p; p++) {
            if (*p == 'r') recurse = 1;
            else if (*p == 'q') g_quiet = 1;
            else if (*p == 'j') junk = 1;
            else if (*p == '0') store = 1;
            // -v is Info-ZIP's "show version and exit"; scripts use it to probe
            // for a working zip. It used to be rejected as an unknown option.
            else if (*p == 'v') want_version = 1;
            else if (*p == 'h') want_help = 1;
            else {
                fprintf(stderr, "zip: unknown option -%c\n", *p);
                return 2;
            }
        }
    }

    if (want_version) {
        printf("Pocket Harness zip 1.0 (libarchive %s)\n",
               archive_version_string());
        printf("Usage: zip [-rq0j] archive.zip file...\n");
        return 0;
    }
    if (want_help) {
        printf("Usage: zip [-rq0jv] archive.zip file...\n"
               "  -r  recurse into directories\n"
               "  -q  quiet\n"
               "  -0  store without compression\n"
               "  -j  junk paths (use the basename for entries)\n"
               "  -v  show version and exit\n");
        return 0;
    }

    if (i + 1 >= argc) {
        fprintf(stderr, "usage: zip [-rq0j] archive.zip file...\n");
        return 2;
    }

    const char* archive_path = argv[i++];

    struct archive* a = archive_write_new();
    if (!a) return 1;
    archive_write_set_format_zip(a);
    archive_write_set_format_option(a, "zip", "compression",
                                    store ? "store" : "deflate");

    if (archive_write_open_filename(a, archive_path) != ARCHIVE_OK) {
        fprintf(stderr, "zip: %s: %s\n", archive_path, archive_error_string(a));
        archive_write_free(a);
        return 1;
    }

    int rc = 0;
    // `-x` comes after the paths in the usual `zip -r out.zip dir -x 'pat'`
    // form, so the patterns have to be collected before any path is walked:
    // adding `dir` first would already have archived the file the pattern is
    // meant to exclude. Pass one finds the first -x and records the patterns;
    // pass two adds the paths that precede it.
    int xidx = argc;
    const int first = i;
    for (int j = first; j < argc; j++) {
        if (strcmp(argv[j], "-x") == 0 ||
            (strncmp(argv[j], "-x", 2) == 0 && argv[j][2] != '\0')) {
            xidx = j;
            break;
        }
    }
    for (int j = xidx; j < argc; j++) {
        const char* pat = argv[j];
        if (j == xidx && strcmp(pat, "-x") == 0) continue;
        if (j == xidx) pat += 2;   // -xPATTERN attached form
        if (g_nexclude < MAX_EXCLUDES) g_exclude[g_nexclude++] = pat;
        else fprintf(stderr, "zip: too many -x patterns (max %d)\n", MAX_EXCLUDES);
    }
    for (i = first; i < xidx; i++) {
        if (AddPath(a, argv[i], NULL, recurse, junk, 0) != 0) rc = 1;
    }

    if (archive_write_close(a) != ARCHIVE_OK) {
        complain(archive_path, archive_error_string(a));
        rc = 1;
    }
    archive_write_free(a);
    g_quiet = 0;
    g_nexclude = 0;
    memset(g_exclude, 0, sizeof g_exclude);
    return rc;
}
