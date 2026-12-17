// logger/logger.cpp — see logger/logger.h.
#include "logger/logger.h"

#include "common/constant.h"

#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <utility>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {

// Rotation: one file per process, at most this many bytes before it becomes
// <name>.1; the previous .1 becomes .2 and the oldest is dropped. Two rotated
// files bound one service's log to 3 * 4 MiB even if it runs for days.
constexpr off_t kMaxFileBytes = 4 * 1024 * 1024;
constexpr int kMaxRotations = 2;

char LevelTag(int level) {
    if (level >= 3) return 'D';
    if (level >= 2) return 'E';
    if (level == 1) return 'W';
    return 'I';
}

char Lower(char c) {
    return static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
}

bool StartsWithIgnoreCase(const std::string& text, size_t pos, const char* word) {
    for (size_t i = 0; word[i] != '\0'; i++) {
        if (pos + i >= text.size() || Lower(text[pos + i]) != Lower(word[i]))
            return false;
    }
    return true;
}

bool IsSensitiveKey(const std::string& key) {
    std::string k;
    k.reserve(key.size());
    for (char c : key) k.push_back(Lower(c));

    if (k == "authorization" || k == "proxy-authorization" || k == "cookie" ||
        k == "set-cookie" || k == "password" || k == "passwd" ||
        k == "secret" || k == "token" || k == "api_key" || k == "apikey" ||
        k == "access_token" || k == "refresh_token" || k == "private_key") {
        return true;
    }

    auto ends_with = [&k](const char* suffix) {
        const size_t n = std::strlen(suffix);
        return k.size() >= n && k.compare(k.size() - n, n, suffix) == 0;
    };
    return ends_with("_key") || ends_with("-key") || ends_with("_token") ||
           ends_with("-token") || ends_with("_secret") || ends_with("_password");
}

// Header-style keys whose value may contain spaces ("Bearer ..."), so the mask
// has to run to the end of the line rather than to the first space.
bool IsWholeLineKey(const std::string& key) {
    std::string k;
    k.reserve(key.size());
    for (char c : key) k.push_back(Lower(c));
    return k == "authorization" || k == "proxy-authorization" ||
           k == "cookie" || k == "set-cookie";
}

bool IsValueDelimiter(char c) {
    return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '&' ||
           c == ';' || c == ',' || c == '"' || c == '\'';
}

}  // namespace

std::string Logger::Redact(const std::string& text) {
    std::string out;
    out.reserve(text.size());

    auto redact_value = [&](size_t value, bool whole_line) -> size_t {
        if (whole_line) {
            while (value < text.size() && text[value] != '\r' &&
                   text[value] != '\n') {
                value++;
            }
            out.append("***");
            return value;
        }
        if (value < text.size() && (text[value] == '"' || text[value] == '\'')) {
            const char q = text[value];
            out.push_back(q);
            value++;
            while (value < text.size() && text[value] != q &&
                   text[value] != '\r' && text[value] != '\n') {
                if (text[value] == '\\' && value + 1 < text.size()) {
                    value += 2;
                } else {
                    value++;
                }
            }
            out.append("***");
            return value;
        }
        while (value < text.size() && !IsValueDelimiter(text[value])) value++;
        out.append("***");
        return value;
    };

    for (size_t i = 0; i < text.size();) {
        // URL userinfo: "scheme://user:pass@host" -> "scheme://user:***@host".
        if (i + 2 < text.size() && text[i] == ':' && text[i + 1] == '/' &&
            text[i + 2] == '/') {
            out.append("://");
            size_t auth_start = i + 3;
            size_t scan = auth_start;
            size_t at_pos = std::string::npos;
            while (scan < text.size()) {
                const char c = text[scan];
                if (c == '@') {
                    at_pos = scan;
                    break;
                }
                if (c == '/' || c == '?' || c == '#' || IsValueDelimiter(c)) {
                    break;
                }
                scan++;
            }
            if (at_pos != std::string::npos) {
                size_t colon = text.find(':', auth_start);
                if (colon != std::string::npos && colon < at_pos) {
                    out.append(text, auth_start, colon - auth_start + 1);
                    out.append("***");
                    i = at_pos;
                    continue;
                }
            }
            i += 3;
            continue;
        }

        // "KEY=VALUE", "KEY: VALUE", "\"password\": \"secret\"", "--password=...", "?token=...":
        // the key is the identifier immediately before the separator (allowing optional quotes).
        if (text[i] == '=' || text[i] == ':') {
            size_t key_end = i;
            while (key_end > 0 &&
                   (text[key_end - 1] == ' ' || text[key_end - 1] == '\t')) {
                key_end--;
            }
            if (key_end > 0 &&
                (text[key_end - 1] == '"' || text[key_end - 1] == '\'')) {
                key_end--;
            }
            size_t key_start = key_end;
            while (key_start > 0) {
                const char c = text[key_start - 1];
                if (std::isalnum(static_cast<unsigned char>(c)) || c == '_' ||
                    c == '-' || c == '.') {
                    key_start--;
                } else {
                    break;
                }
            }
            const std::string key = text.substr(key_start, key_end - key_start);
            out.push_back(text[i]);
            if (IsSensitiveKey(key)) {
                size_t value = i + 1;
                while (value < text.size() &&
                       (text[value] == ' ' || text[value] == '\t')) {
                    out.push_back(text[value]);
                    value++;
                }
                i = redact_value(value, IsWholeLineKey(key));
                continue;
            }
            i++;
            continue;
        }

        // CLI flag with space-separated value: "--token <val>", "--api-key <val>".
        if (text[i] == '-' && i + 1 < text.size() && text[i + 1] == '-' &&
            (i == 0 || std::isspace(static_cast<unsigned char>(text[i - 1])))) {
            size_t name_start = i + 2;
            size_t name_end = name_start;
            while (name_end < text.size()) {
                const char c = text[name_end];
                if (std::isalnum(static_cast<unsigned char>(c)) || c == '_' ||
                    c == '-') {
                    name_end++;
                } else {
                    break;
                }
            }
            if (name_end > name_start && name_end < text.size() &&
                (text[name_end] == ' ' || text[name_end] == '\t')) {
                const std::string key =
                    text.substr(name_start, name_end - name_start);
                if (IsSensitiveKey(key)) {
                    out.append(text, i, name_end - i);
                    size_t value = name_end;
                    while (value < text.size() &&
                           (text[value] == ' ' || text[value] == '\t')) {
                        out.push_back(text[value]);
                        value++;
                    }
                    if (value < text.size() && text[value] != '\r' &&
                        text[value] != '\n') {
                        i = redact_value(value, false);
                        continue;
                    }
                    i = value;
                    continue;
                }
            }
        }

        // A bare "Bearer <token>" or "Basic <b64>" outside an Authorization header.
        const char* auth_scheme = nullptr;
        size_t auth_len = 0;
        if (StartsWithIgnoreCase(text, i, "bearer")) {
            auth_scheme = "bearer";
            auth_len = 6;
        } else if (StartsWithIgnoreCase(text, i, "basic")) {
            auth_scheme = "basic";
            auth_len = 5;
        }
        if (auth_scheme &&
            (i == 0 || !std::isalnum(static_cast<unsigned char>(text[i - 1]))) &&
            i + auth_len < text.size() &&
            (text[i + auth_len] == ' ' || text[i + auth_len] == '\t')) {
            out.append(text, i, auth_len);
            size_t value = i + auth_len;
            while (value < text.size() &&
                   (text[value] == ' ' || text[value] == '\t')) {
                out.push_back(text[value]);
                value++;
            }
            if (value < text.size() && !IsValueDelimiter(text[value])) {
                while (value < text.size() && !IsValueDelimiter(text[value])) value++;
                out.append("***");
                i = value;
                continue;
            }
            i = value;
            continue;
        }

        out.push_back(text[i]);
        i++;
    }
    return out;
}

// The directory comes from the compile-time IEC_LOG_DIR when the platform
// defines it, otherwise from $IEC_LOG_DIR or $HOME/logs. The file name is
// assembled at runtime from the pid and a timestamp.
std::string LogDirectory() {
#ifdef IEC_LOG_DIR
    return IEC_LOG_DIR;
#else
    const char* dir = getenv("IEC_LOG_DIR");
    if (dir && *dir) return dir;
    const char* home = getenv("HOME");
    if (home && *home) return std::string(home) + "/logs";
    return std::string();
#endif
}

std::string DefaultLogPath() {
    std::string base = LogDirectory();
    if (base.empty()) return std::string();
    while (base.size() > 1 && base.back() == '/') base.pop_back();

    char stamp[32];
    const time_t now = time(nullptr);
    struct tm tmv;
    localtime_r(&now, &tmv);
    if (strftime(stamp, sizeof stamp, "%Y%m%d-%H%M%S", &tmv) == 0) {
        std::snprintf(stamp, sizeof stamp, "%lu", (unsigned long)now);
    }

    return base + "/iec-" + std::to_string((long)getpid()) + "-" + stamp + ".log";
}

Logger::Logger() : file_path_(DefaultLogPath()) {
    const char* debug = getenv("IEC_LOG_DEBUG");
    debug_ = debug != nullptr && *debug != '\0' && std::strcmp(debug, "0") != 0;
}

Logger* Logger::GetInstance() {
    static Logger instance;
    return &instance;
}

void Logger::LogD(const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    LogV(3, fmt, ap);
    va_end(ap);
}

void Logger::LogI(const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    LogV(0, fmt, ap);
    va_end(ap);
}

void Logger::LogW(const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    LogV(1, fmt, ap);
    va_end(ap);
}

void Logger::LogE(const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    LogV(2, fmt, ap);
    va_end(ap);
}

void Logger::LogV(int level, const char* fmt, va_list ap) {
    if (!fmt) return;
    // Debug carries argv/env; keep it out of every sink unless asked for.
    if (level >= 3) {
        std::lock_guard<std::mutex> lk(mu_);
        if (!debug_) return;
    }

    char buf[2048];
    vsnprintf(buf, sizeof buf, fmt, ap);
    const std::string tagged =
        Redact(std::string("[") + LevelTag(level) + "] " + buf);

    CustomWriter custom_writer;
    {
        std::lock_guard<std::mutex> lk(mu_);

        if (log_stderr_) {
            fprintf(stderr, "%s\n", tagged.c_str());
            fflush(stderr);
        }

        custom_writer = custom_writer_;

        if (log_file_ && !file_path_.empty()) {
            const size_t slash = file_path_.find_last_of('/');
            if (slash != std::string::npos) {
                mkdir(file_path_.substr(0, slash).c_str(), 0755);  // EEXIST is fine
            }

            const off_t add = static_cast<off_t>(tagged.size()) + 1;
            if (!file_size_known_) {
                struct stat st {};
                file_bytes_ = stat(file_path_.c_str(), &st) == 0 ? st.st_size : 0;
                file_size_known_ = true;
            }
            if (file_bytes_ > 0 && file_bytes_ + add > kMaxFileBytes) {
                // .2 is the oldest; drop it, shift .1 down, then the live file.
                const std::string oldest = file_path_ + "." + std::to_string(kMaxRotations);
                unlink(oldest.c_str());
                for (int i = kMaxRotations - 1; i >= 1; i--) {
                    const std::string from = file_path_ + "." + std::to_string(i);
                    const std::string to = file_path_ + "." + std::to_string(i + 1);
                    rename(from.c_str(), to.c_str());
                }
                rename(file_path_.c_str(), (file_path_ + ".1").c_str());
                file_bytes_ = 0;
            }
            const int log_fd = open(file_path_.c_str(),
                                    O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC,
                                    0600);
            if (log_fd >= 0) {
                FILE* f = fdopen(log_fd, "a");
                if (f) {
                    fprintf(f, "%s\n", tagged.c_str());
                    fclose(f);
                    file_bytes_ += add;
                } else {
                    close(log_fd);
                }
            }
        }
    }

    if (custom_writer) {
        try {
            custom_writer(level, tagged);
        } catch (...) {
            // A sink must not take the process down.
        }
    }
}

void Logger::SetStderr(bool on) { std::lock_guard<std::mutex> lk(mu_); log_stderr_ = on; }
void Logger::SetFile(bool on)   { std::lock_guard<std::mutex> lk(mu_); log_file_ = on; }
void Logger::SetDebug(bool on)  { std::lock_guard<std::mutex> lk(mu_); debug_ = on; }

void Logger::SetCustomWriter(CustomWriter writer) {
    std::lock_guard<std::mutex> lk(mu_);
    custom_writer_ = std::move(writer);
}

bool Logger::StderrEnabled() const { std::lock_guard<std::mutex> lk(mu_); return log_stderr_; }
bool Logger::FileEnabled() const   { std::lock_guard<std::mutex> lk(mu_); return log_file_; }
bool Logger::DebugEnabled() const  { std::lock_guard<std::mutex> lk(mu_); return debug_; }

void Logger::SetLogFilePath(const std::string& path) {
    std::lock_guard<std::mutex> lk(mu_);
    if (!path.empty()) {
        file_path_ = path;
        file_bytes_ = 0;
        file_size_known_ = false;
    }
}

std::string Logger::LogFilePath() const {
    std::lock_guard<std::mutex> lk(mu_);
    return file_path_;
}
