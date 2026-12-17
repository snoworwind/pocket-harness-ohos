// common/archive_extract.cpp — see archive_extract.h.
//
// 使用 libarchive 的 archive_read_* 做流式解压缩与 tar 解析，但写盘直接走
// POSIX syscall（mkdir/open/write/close），不再经过 archive_write_disk：
//   * libarchive.so.13 为命令行工具链接了 fs/shim.c，archive_write_disk 的
//     每一次 lstat/open/chmod/utimensat 都会被 shim 逐级扫描 .IEC_SYMLINK
//     与 .IEC_CHMOD；首次解包 3 万余个文件时会放大成数百万次系统调用。
//   * IecExtractTar 只往全新目标目录解压，且已在本文件做 SafeJoinUnder /
//     SafeSymlinkTarget 安全校验；直接写盘 + 目录缓存可将每文件开销压到
//     open/write/close 三次系统调用，符号链接在 OHOS 上直接落为
//     <path>.IEC_SYMLINK 标记文件（与 fs/shim.c 规范一致）。
#include "common/archive_extract.h"

#include <dlfcn.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#include <cerrno>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>
#include <unordered_set>

#include "common/safe_path.h"
#include "logger/logger.h"

namespace {

struct Archive;
struct ArchiveEntry;

constexpr int kArchiveOk = 0;
constexpr int kArchiveEof = 1;
constexpr int kArchiveWarn = -20;

// libarchive filetype constants (standard POSIX S_IFMT values).
constexpr mode_t kAeIfmt = 0170000;
constexpr mode_t kAeIfreg = 0100000;
constexpr mode_t kAeIfdir = 0040000;
constexpr mode_t kAeIflnk = 0120000;

constexpr const char* kIecSymlinkSuffix = ".IEC_SYMLINK";
constexpr size_t kMaxDirDepth = 128;
constexpr size_t kMaxArchiveEntries = 500000;
constexpr uint64_t kMaxArchiveTotalBytes = 4ULL * 1024 * 1024 * 1024;

struct ArchiveApi {
    void* handle = nullptr;

    Archive* (*read_new)() = nullptr;
    int (*read_support_filter_all)(Archive*) = nullptr;
    int (*read_support_format_all)(Archive*) = nullptr;
    int (*read_open_memory)(Archive*, const void*, size_t) = nullptr;
    int (*read_next_header)(Archive*, ArchiveEntry**) = nullptr;
    int (*read_data_block)(Archive*, const void**, size_t*, int64_t*) = nullptr;
    int (*read_free)(Archive*) = nullptr;

    const char* (*error_string)(Archive*) = nullptr;
    const char* (*entry_pathname)(ArchiveEntry*) = nullptr;
    mode_t (*entry_filetype)(ArchiveEntry*) = nullptr;
    mode_t (*entry_perm)(ArchiveEntry*) = nullptr;
    const char* (*entry_hardlink)(ArchiveEntry*) = nullptr;
    const char* (*entry_symlink)(ArchiveEntry*) = nullptr;
    int64_t (*entry_size)(ArchiveEntry*) = nullptr;
};

template <typename T>
bool LoadSym(void* handle, const char* name, T* out)
{
    *out = reinterpret_cast<T>(dlsym(handle, name));
    return *out != nullptr;
}

const ArchiveApi& GetArchiveApi()
{
    static ArchiveApi api;
    static std::once_flag once;

    std::call_once(once, [] {
        static const char* const candidates[] = {
            "libarchive.so.13",
            "libarchive.so",
            "/data/storage/el1/bundle/libs/arm64/libarchive.so.13",
            "/data/storage/el1/bundle/libs/arm64/libarchive.so",
            "/data/storage/el1/bundle/libs/x86_64/libarchive.so.13",
            "/data/storage/el1/bundle/libs/x86_64/libarchive.so",
        };
        for (const char* name : candidates) {
            api.handle = dlopen(name, RTLD_NOW | RTLD_LOCAL);
            if (api.handle) break;
        }
        if (!api.handle) {
            Logger::GetInstance()->LogE("[iec] cannot dlopen libarchive: %s",
                                        dlerror());
            return;
        }

        bool ok = true;
        ok &= LoadSym(api.handle, "archive_read_new", &api.read_new);
        ok &= LoadSym(api.handle, "archive_read_support_filter_all",
                      &api.read_support_filter_all);
        ok &= LoadSym(api.handle, "archive_read_support_format_all",
                      &api.read_support_format_all);
        ok &= LoadSym(api.handle, "archive_read_open_memory",
                      &api.read_open_memory);
        ok &= LoadSym(api.handle, "archive_read_next_header",
                      &api.read_next_header);
        ok &= LoadSym(api.handle, "archive_read_data_block",
                      &api.read_data_block);
        ok &= LoadSym(api.handle, "archive_read_free", &api.read_free);
        ok &= LoadSym(api.handle, "archive_error_string", &api.error_string);
        ok &= LoadSym(api.handle, "archive_entry_pathname",
                      &api.entry_pathname);
        ok &= LoadSym(api.handle, "archive_entry_filetype",
                      &api.entry_filetype);
        ok &= LoadSym(api.handle, "archive_entry_perm", &api.entry_perm);
        ok &= LoadSym(api.handle, "archive_entry_hardlink",
                      &api.entry_hardlink);
        ok &= LoadSym(api.handle, "archive_entry_symlink", &api.entry_symlink);
        ok &= LoadSym(api.handle, "archive_entry_size", &api.entry_size);

        if (!ok) {
            Logger::GetInstance()->LogE(
                "[iec] libarchive is missing one or more entry points");
            dlclose(api.handle);
            api = ArchiveApi();
        }
    });

    return api;
}

std::string StripTrailingSlashes(std::string path) {
    while (path.size() > 1 && path.back() == '/') {
        path.pop_back();
    }
    return path;
}

std::string NormalizeJoinedPath(const std::string& clean_dest,
                                std::string path) {
    // 把 "<dest>/./foo" 规范为 "<dest>/foo"，让目录缓存能统一命中。
    const std::string prefix = clean_dest + "/./";
    while (path.size() > prefix.size() &&
           path.compare(0, prefix.size(), prefix) == 0) {
        path.erase(clean_dest.size() + 1, 2);
    }
    return StripTrailingSlashes(std::move(path));
}

bool WriteAll(int fd, const void* data, size_t size) {
    const char* p = static_cast<const char*>(data);
    size_t left = size;
    while (left > 0) {
        const ssize_t n = write(fd, p, left);
        if (n < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        p += n;
        left -= static_cast<size_t>(n);
    }
    return true;
}

// 缓存本次解包已确认存在的目录（使用 root_fd + openat(O_NOFOLLOW|O_DIRECTORY)
// 逐级打开/创建，杜绝中间符号链接目录引发的 Zip Slip，同时迭代实现并限制深度）。
class DirCache {
  public:
    explicit DirCache(const std::string& root)
        : root_(StripTrailingSlashes(root)) {
        if (mkdir(root_.c_str(), 0755) != 0 && errno != EEXIST) {
            Logger::GetInstance()->LogE("[iec] archive mkdir root %s: %s",
                                        root_.c_str(), strerror(errno));
            return;
        }
        root_fd_ = open(root_.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (root_fd_ < 0) {
            Logger::GetInstance()->LogE("[iec] archive open root %s: %s",
                                        root_.c_str(), strerror(errno));
        }
    }

    ~DirCache() {
        if (last_dir_fd_ >= 0 && last_dir_fd_ != root_fd_) close(last_dir_fd_);
        if (root_fd_ >= 0) close(root_fd_);
    }

    DirCache(const DirCache&) = delete;
    DirCache& operator=(const DirCache&) = delete;

    bool Valid() const { return root_fd_ >= 0; }

    // 确保相对路径 rel_dir 存在且所有中间段均为真实目录，返回对应目录 fd（由 DirCache 持有）。
    int EnsureRelDir(const std::string& rel_dir) {
        if (root_fd_ < 0) return -1;
        if (rel_dir.empty()) return root_fd_;
        if (last_dir_fd_ >= 0 && rel_dir == last_dir_) return last_dir_fd_;

        int cur_fd = OpenRelDirOwned(rel_dir, true);
        if (cur_fd < 0) return -1;

        if (last_dir_fd_ >= 0 && last_dir_fd_ != root_fd_) {
            close(last_dir_fd_);
        }
        last_dir_ = rel_dir;
        last_dir_fd_ = cur_fd;
        return last_dir_fd_;
    }

    // 打开相对路径 rel_dir，返回调用方必须关闭的独立 fd（当 rel_dir 为空时 dup root_fd_）。
    int OpenRelDirOwned(const std::string& rel_dir, bool create) {
        if (root_fd_ < 0) return -1;
        if (rel_dir.empty()) return fcntl(root_fd_, F_DUPFD_CLOEXEC, 0);

        int cur_fd = root_fd_;
        size_t depth = 0;
        size_t i = 0;
        while (i < rel_dir.size()) {
            while (i < rel_dir.size() && rel_dir[i] == '/') i++;
            if (i >= rel_dir.size()) break;
            size_t j = i;
            while (j < rel_dir.size() && rel_dir[j] != '/') j++;
            const std::string seg = rel_dir.substr(i, j - i);
            i = j;
            if (seg == ".") continue;
            if (seg == "..") {
                if (cur_fd != root_fd_) close(cur_fd);
                return -1;
            }
            if (++depth > kMaxDirDepth) {
                Logger::GetInstance()->LogE(
                    "[iec] archive dir depth exceeds limit (%zu): %s",
                    kMaxDirDepth, rel_dir.c_str());
                if (cur_fd != root_fd_) close(cur_fd);
                return -1;
            }

            int next_fd = openat(cur_fd, seg.c_str(),
                                 O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (next_fd < 0 && create && errno == ENOENT) {
                if (mkdirat(cur_fd, seg.c_str(), 0755) != 0 && errno != EEXIST) {
                    Logger::GetInstance()->LogE("[iec] archive mkdirat %s: %s",
                                                seg.c_str(), strerror(errno));
                    if (cur_fd != root_fd_) close(cur_fd);
                    return -1;
                }
                next_fd = openat(cur_fd, seg.c_str(),
                                 O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            }
            if (next_fd < 0) {
                Logger::GetInstance()->LogE("[iec] archive openat dir %s: %s",
                                            seg.c_str(), strerror(errno));
                if (cur_fd != root_fd_) close(cur_fd);
                return -1;
            }
            if (cur_fd != root_fd_) close(cur_fd);
            cur_fd = next_fd;
        }
        if (cur_fd == root_fd_) return fcntl(root_fd_, F_DUPFD_CLOEXEC, 0);
        return cur_fd;
    }

  private:
    std::string root_;
    int root_fd_ = -1;
    std::string last_dir_;
    int last_dir_fd_ = -1;
};

void SplitRelParentAndBase(const std::string& rel, std::string* parent,
                           std::string* base) {
    const size_t slash = rel.rfind('/');
    if (slash == std::string::npos) {
        parent->clear();
        *base = rel;
    } else {
        *parent = rel.substr(0, slash);
        *base = rel.substr(slash + 1);
    }
}

bool WriteSymlinkMarker(int dir_fd, const std::string& base,
                        const std::string& display_path, const char* target) {
    // 清理同名普通文件（如有），避免 marker 与同名文件并存。
    unlinkat(dir_fd, base.c_str(), 0);
    const std::string marker = base + kIecSymlinkSuffix;
    const int fd = openat(dir_fd, marker.c_str(),
                          O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC,
                          0600);
    if (fd < 0) {
        Logger::GetInstance()->LogE("[iec] archive symlink marker %s: %s",
                                    display_path.c_str(), strerror(errno));
        return false;
    }
    const size_t len = std::strlen(target);
    bool ok = WriteAll(fd, target, len);
    if (close(fd) != 0) ok = false;
    if (!ok) {
        unlinkat(dir_fd, marker.c_str(), 0);
        Logger::GetInstance()->LogE("[iec] archive symlink marker write %s: %s",
                                    display_path.c_str(), strerror(errno));
    }
    return ok;
}

bool CreateSymlink(int dir_fd, const std::string& base,
                   const std::string& display_path, const char* target) {
#ifdef __OHOS__
    // 鸿蒙沙箱禁止 symlink(2)，直接落 .IEC_SYMLINK 标记文件。
    return WriteSymlinkMarker(dir_fd, base, display_path, target);
#else
    unlinkat(dir_fd, base.c_str(), 0);
    if (symlinkat(target, dir_fd, base.c_str()) == 0) return true;
    if (errno == EACCES || errno == EPERM || errno == ENOSYS) {
        return WriteSymlinkMarker(dir_fd, base, display_path, target);
    }
    Logger::GetInstance()->LogE("[iec] archive symlink %s -> %s: %s",
                                display_path.c_str(), target, strerror(errno));
    return false;
#endif
}

bool ExtractRegularFile(const ArchiveApi& api, Archive* a,
                        int dir_fd, const std::string& base,
                        const std::string& display_path, mode_t perm,
                        int64_t expected_size, uint64_t* total_bytes) {
    if (expected_size < 0 ||
        static_cast<uint64_t>(expected_size) > kMaxArchiveTotalBytes ||
        *total_bytes > kMaxArchiveTotalBytes - static_cast<uint64_t>(expected_size)) {
        Logger::GetInstance()->LogE("[iec] archive size limit exceeded at %s",
                                    display_path.c_str());
        return false;
    }

    mode_t mode = perm & 0777;
    if (mode == 0) mode = 0644;
    mode |= 0600;

    // 清理可能残留的同名 .IEC_SYMLINK 标记，避免普通文件与模拟符号链接并存。
    unlinkat(dir_fd, (base + kIecSymlinkSuffix).c_str(), 0);

    int fd = openat(dir_fd, base.c_str(),
                    O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode);
    if (fd < 0 && errno == ELOOP) {
        unlinkat(dir_fd, base.c_str(), 0);
        fd = openat(dir_fd, base.c_str(),
                    O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode);
    }
    if (fd < 0) {
        Logger::GetInstance()->LogE("[iec] archive open %s: %s",
                                    display_path.c_str(), strerror(errno));
        return false;
    }

    int64_t written = 0;
    bool ok = true;
    if (expected_size != 0) {
        for (;;) {
            const void* buff = nullptr;
            size_t len = 0;
            int64_t offset = 0;
            const int r = api.read_data_block(a, &buff, &len, &offset);
            if (r == kArchiveEof) break;
            if (r < kArchiveOk) {
                const char* err = api.error_string(a);
                if (r == kArchiveWarn) {
                    Logger::GetInstance()->LogW("[iec] archive read warn: %s",
                                                err ? err : "(unknown)");
                } else {
                    Logger::GetInstance()->LogE("[iec] archive read data: %s",
                                                err ? err : "(unknown)");
                    ok = false;
                    break;
                }
            }
            if (offset < 0 ||
                static_cast<uint64_t>(offset) > kMaxArchiveTotalBytes ||
                len > kMaxArchiveTotalBytes - static_cast<uint64_t>(offset) ||
                *total_bytes + static_cast<uint64_t>(len) > kMaxArchiveTotalBytes) {
                Logger::GetInstance()->LogE(
                    "[iec] archive data exceeds total byte cap at %s",
                    display_path.c_str());
                ok = false;
                break;
            }
            if (offset > written) {
                if (lseek(fd, static_cast<off_t>(offset), SEEK_SET) < 0) {
                    Logger::GetInstance()->LogE("[iec] archive seek %s: %s",
                                                display_path.c_str(),
                                                strerror(errno));
                    ok = false;
                    break;
                }
                written = offset;
            }
            if (len > 0) {
                if (!WriteAll(fd, buff, len)) {
                    Logger::GetInstance()->LogE("[iec] archive write data %s: %s",
                                                display_path.c_str(),
                                                strerror(errno));
                    ok = false;
                    break;
                }
                written += static_cast<int64_t>(len);
                *total_bytes += static_cast<uint64_t>(len);
            }
        }
        if (ok && expected_size > written) {
            const uint64_t pad = static_cast<uint64_t>(expected_size - written);
            if (*total_bytes > kMaxArchiveTotalBytes - pad) {
                Logger::GetInstance()->LogE(
                    "[iec] archive sparse truncate exceeds cap at %s",
                    display_path.c_str());
                ok = false;
            } else if (ftruncate(fd, static_cast<off_t>(expected_size)) != 0) {
                Logger::GetInstance()->LogE("[iec] archive truncate %s: %s",
                                            display_path.c_str(),
                                            strerror(errno));
                ok = false;
            } else {
                *total_bytes += pad;
            }
        }
    }

    if (close(fd) != 0) {
        Logger::GetInstance()->LogE("[iec] archive close %s: %s",
                                    display_path.c_str(), strerror(errno));
        ok = false;
    }
    return ok;
}

// Extracts an archive using libarchive's reader and direct POSIX disk writes.
bool ExtractTar(const unsigned char* data, size_t size,
                const std::string& dest) {
    const ArchiveApi& api = GetArchiveApi();
    if (!api.handle) return false;

    Archive* a = api.read_new();
    if (!a) return false;

    api.read_support_filter_all(a);
    api.read_support_format_all(a);

    if (api.read_open_memory(a, data, size) != kArchiveOk) {
        const char* err = api.error_string(a);
        Logger::GetInstance()->LogE("[iec] archive open: %s",
                                    err ? err : "(unknown)");
        api.read_free(a);
        return false;
    }

    const std::string clean_dest = StripTrailingSlashes(dest);
    DirCache dirs(clean_dest);
    if (!dirs.Valid()) {
        api.read_free(a);
        return false;
    }

    bool ok = true;
    ArchiveEntry* entry = nullptr;
    std::string path;
    std::string rel_parent;
    std::string base;
    path.reserve(512);
    size_t entry_count = 0;
    uint64_t total_bytes = 0;

    for (;;) {
        const int r = api.read_next_header(a, &entry);
        if (r == kArchiveEof) break;
        if (r < kArchiveOk) {
            const char* err = api.error_string(a);
            Logger::GetInstance()->LogE("[iec] archive header: %s",
                                        err ? err : "(unknown)");
            ok = false;
            break;
        }
        if (++entry_count > kMaxArchiveEntries) {
            Logger::GetInstance()->LogE("[iec] archive exceeds max entry count (%zu)",
                                        kMaxArchiveEntries);
            ok = false;
            break;
        }

        const char* name = api.entry_pathname(entry);
        if (!iec::SafeJoinUnder(clean_dest, name, &path)) {
            Logger::GetInstance()->LogE("[iec] archive: unsafe path %s",
                                        name ? name : "(null)");
            ok = false;
            break;
        }
        path = NormalizeJoinedPath(clean_dest, std::move(path));

        // 跳过根目录自身（如 "." 或 "./"）。
        if (path == clean_dest ||
            (path.size() == clean_dest.size() + 2 &&
             path.compare(0, clean_dest.size(), clean_dest) == 0 &&
             path[clean_dest.size()] == '/' &&
             path[clean_dest.size() + 1] == '.')) {
            continue;
        }

        const std::string rel = path.substr(clean_dest.size() + 1);
        if (iec::HasIecSymlinkSuffix(rel)) {
            Logger::GetInstance()->LogE(
                "[iec] archive: rejecting .IEC_SYMLINK path %s",
                name ? name : "(null)");
            ok = false;
            break;
        }
        SplitRelParentAndBase(rel, &rel_parent, &base);
        if (base.empty() || base == "." || base == "..") continue;

        // 硬链接：校验目标仍在 dest 内，经 openat/linkat 避免中间符号链接穿越。
        const char* hardlink = api.entry_hardlink(entry);
        if (hardlink) {
            std::string target;
            if (!iec::SafeJoinUnder(clean_dest, hardlink, &target)) {
                Logger::GetInstance()->LogE(
                    "[iec] archive: unsafe hardlink %s -> %s",
                    name ? name : "(null)", hardlink);
                ok = false;
                break;
            }
            target = NormalizeJoinedPath(clean_dest, std::move(target));
            if (target.size() <= clean_dest.size() + 1) {
                ok = false;
                break;
            }
            const std::string target_rel = target.substr(clean_dest.size() + 1);
            if (iec::HasIecSymlinkSuffix(target_rel)) {
                Logger::GetInstance()->LogE(
                    "[iec] archive: rejecting .IEC_SYMLINK hardlink target %s",
                    hardlink);
                ok = false;
                break;
            }
            std::string target_parent, target_base;
            SplitRelParentAndBase(target_rel, &target_parent, &target_base);
            const int target_dir_fd = dirs.OpenRelDirOwned(target_parent, false);
            if (target_dir_fd < 0) {
                ok = false;
                break;
            }
            const int dir_fd = dirs.EnsureRelDir(rel_parent);
            if (dir_fd < 0) {
                close(target_dir_fd);
                ok = false;
                break;
            }
            unlinkat(dir_fd, (base + kIecSymlinkSuffix).c_str(), 0);
            unlinkat(dir_fd, base.c_str(), 0);
            if (linkat(target_dir_fd, target_base.c_str(), dir_fd, base.c_str(),
                       0) != 0) {
                Logger::GetInstance()->LogE(
                    "[iec] archive hardlink %s -> %s: %s",
                    path.c_str(), target.c_str(), strerror(errno));
                close(target_dir_fd);
                ok = false;
                break;
            }
            close(target_dir_fd);
            continue;
        }

        // 符号链接：校验目标不逃逸，OHOS 写 .IEC_SYMLINK 标记，宿主写真实 symlink。
        const char* symlink_target = api.entry_symlink(entry);
        const mode_t filetype = api.entry_filetype(entry) & kAeIfmt;
        if (symlink_target || filetype == kAeIflnk) {
            if (!symlink_target ||
                !iec::SafeSymlinkTarget(rel.c_str(), symlink_target)) {
                Logger::GetInstance()->LogE(
                    "[iec] archive: unsafe symlink %s -> %s",
                    name ? name : "(null)",
                    symlink_target ? symlink_target : "(null)");
                ok = false;
                break;
            }
            const int dir_fd = dirs.EnsureRelDir(rel_parent);
            if (dir_fd < 0 || !CreateSymlink(dir_fd, base, path, symlink_target)) {
                ok = false;
                break;
            }
            continue;
        }

        if (filetype == kAeIfdir) {
            if (dirs.EnsureRelDir(rel) < 0) {
                ok = false;
                break;
            }
            continue;
        }

        if (filetype == kAeIfreg || filetype == 0) {
            const int dir_fd = dirs.EnsureRelDir(rel_parent);
            if (dir_fd < 0 ||
                !ExtractRegularFile(api, a, dir_fd, base, path,
                                    api.entry_perm(entry),
                                    api.entry_size(entry), &total_bytes)) {
                ok = false;
                break;
            }
            continue;
        }

        Logger::GetInstance()->LogW("[iec] archive: skipping unsupported entry %s (type=0%o)",
                                    name ? name : "(null)",
                                    static_cast<unsigned>(filetype));
    }

    api.read_free(a);
    return ok;
}

}  // namespace

extern "C" int IecExtractTar(const void* data, size_t size, const char* dest) {
    if (!data || !dest || !*dest) return 1;
    return ExtractTar(static_cast<const unsigned char*>(data), size, dest) ? 0 : 1;
}
