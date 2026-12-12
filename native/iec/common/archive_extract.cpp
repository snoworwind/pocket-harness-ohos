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

// 缓存本次解包已确认存在的目录。tar 按路径排序，连续条目几乎总在同一父目录下，
// last_dir 快速路径可在绝大多数文件上以一次字符串比较跳过哈希与 mkdir。
class DirCache {
  public:
    explicit DirCache(const std::string& root)
        : root_(StripTrailingSlashes(root)) {
        known_.reserve(1024);
        known_.insert(root_);
        last_dir_ = root_;
    }

    bool EnsureDir(const std::string& raw_dir) {
        const std::string dir = StripTrailingSlashes(raw_dir);
        if (dir.empty() || dir == last_dir_) return true;
        if (known_.find(dir) != known_.end()) {
            last_dir_ = dir;
            return true;
        }

        // 先递归确保父目录存在，再建当前目录。
        const size_t slash = dir.rfind('/');
        if (slash != std::string::npos && slash > 0) {
            const std::string parent = dir.substr(0, slash);
            if (!EnsureDir(parent)) return false;
        }

        if (mkdir(dir.c_str(), 0755) != 0 && errno != EEXIST) {
            Logger::GetInstance()->LogE("[iec] archive mkdir %s: %s",
                                        dir.c_str(), strerror(errno));
            return false;
        }
        known_.insert(dir);
        last_dir_ = dir;
        return true;
    }

    bool EnsureParent(const std::string& path) {
        const size_t slash = path.rfind('/');
        if (slash == std::string::npos || slash == 0) return true;
        // 避免高频路径上的临时 std::string 分配：先与 last_dir_ 原地比对。
        if (last_dir_.size() == slash &&
            path.compare(0, slash, last_dir_) == 0) {
            return true;
        }
        return EnsureDir(path.substr(0, slash));
    }

  private:
    std::string root_;
    std::string last_dir_;
    std::unordered_set<std::string> known_;
};

bool WriteSymlinkMarker(const std::string& path, const char* target) {
    // 清理同名普通文件（如有），避免 marker 与同名文件并存。
    unlink(path.c_str());
    const std::string marker = path + kIecSymlinkSuffix;
    const int fd = open(marker.c_str(),
                        O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC,
                        0600);
    if (fd < 0) {
        Logger::GetInstance()->LogE("[iec] archive symlink marker %s: %s",
                                    marker.c_str(), strerror(errno));
        return false;
    }
    const size_t len = std::strlen(target);
    bool ok = WriteAll(fd, target, len);
    if (close(fd) != 0) ok = false;
    if (!ok) {
        unlink(marker.c_str());
        Logger::GetInstance()->LogE("[iec] archive symlink marker write %s: %s",
                                    marker.c_str(), strerror(errno));
    }
    return ok;
}

bool CreateSymlink(const std::string& path, const char* target) {
#ifdef __OHOS__
    // 鸿蒙沙箱禁止 symlink(2)，直接落 .IEC_SYMLINK 标记文件。
    return WriteSymlinkMarker(path, target);
#else
    unlink(path.c_str());
    if (symlink(target, path.c_str()) == 0) return true;
    if (errno == EACCES || errno == EPERM || errno == ENOSYS) {
        return WriteSymlinkMarker(path, target);
    }
    Logger::GetInstance()->LogE("[iec] archive symlink %s -> %s: %s",
                                path.c_str(), target, strerror(errno));
    return false;
#endif
}

bool ExtractRegularFile(const ArchiveApi& api, Archive* a,
                        const std::string& path, mode_t perm,
                        int64_t expected_size) {
    mode_t mode = perm & 0777;
    if (mode == 0) mode = 0644;
    mode |= 0600;

    int fd = open(path.c_str(),
                  O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode);
    if (fd < 0 && errno == ELOOP) {
        unlink(path.c_str());
        fd = open(path.c_str(),
                  O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode);
    }
    if (fd < 0) {
        Logger::GetInstance()->LogE("[iec] archive open %s: %s",
                                    path.c_str(), strerror(errno));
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
            if (offset > written) {
                if (lseek(fd, static_cast<off_t>(offset), SEEK_SET) < 0) {
                    Logger::GetInstance()->LogE("[iec] archive seek %s: %s",
                                                path.c_str(), strerror(errno));
                    ok = false;
                    break;
                }
                written = offset;
            }
            if (len > 0) {
                if (!WriteAll(fd, buff, len)) {
                    Logger::GetInstance()->LogE("[iec] archive write data %s: %s",
                                                path.c_str(), strerror(errno));
                    ok = false;
                    break;
                }
                written += static_cast<int64_t>(len);
            }
        }
        if (ok && expected_size > written) {
            if (ftruncate(fd, static_cast<off_t>(expected_size)) != 0) {
                Logger::GetInstance()->LogE("[iec] archive truncate %s: %s",
                                            path.c_str(), strerror(errno));
                ok = false;
            }
        }
    }

    if (close(fd) != 0) {
        Logger::GetInstance()->LogE("[iec] archive close %s: %s",
                                    path.c_str(), strerror(errno));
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

    bool ok = true;
    ArchiveEntry* entry = nullptr;
    std::string path;
    path.reserve(512);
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

        // 硬链接：校验目标仍在 dest 内，直接 link(2)。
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
            if (!dirs.EnsureParent(path)) {
                ok = false;
                break;
            }
            unlink(path.c_str());
            if (link(target.c_str(), path.c_str()) != 0) {
                Logger::GetInstance()->LogE(
                    "[iec] archive hardlink %s -> %s: %s",
                    path.c_str(), target.c_str(), strerror(errno));
                ok = false;
                break;
            }
            continue;
        }

        // 符号链接：校验目标不逃逸，OHOS 写 .IEC_SYMLINK 标记，宿主写真实 symlink。
        const char* symlink_target = api.entry_symlink(entry);
        const mode_t filetype = api.entry_filetype(entry) & kAeIfmt;
        if (symlink_target || filetype == kAeIflnk) {
            if (!symlink_target ||
                !iec::SafeSymlinkTarget(name ? name : "", symlink_target)) {
                Logger::GetInstance()->LogE(
                    "[iec] archive: unsafe symlink %s -> %s",
                    name ? name : "(null)",
                    symlink_target ? symlink_target : "(null)");
                ok = false;
                break;
            }
            if (!dirs.EnsureParent(path) ||
                !CreateSymlink(path, symlink_target)) {
                ok = false;
                break;
            }
            continue;
        }

        if (filetype == kAeIfdir) {
            if (!dirs.EnsureDir(path)) {
                ok = false;
                break;
            }
            continue;
        }

        if (filetype == kAeIfreg || filetype == 0) {
            if (!dirs.EnsureParent(path) ||
                !ExtractRegularFile(api, a, path, api.entry_perm(entry),
                                    api.entry_size(entry))) {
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
