// tools/iec_native_host_selftest.cpp — 宿主机回归：exec 路由、cwd 校验、NCP 拒绝分类。
//
// 不需要设备、不需要 OHOS SDK。两件事在同一个进程里做：
//
//   1. 直接调用生产代码里的纯函数，把这几处“以后很容易改回去”的判据钉住：
//        - ResolveKind()：fork=0 时 #IECSOv2 启动器仍须判成 kSo；普通 ELF 不能被
//          当成启动器；脚本仍按 shebang 走。
//        - IsNcpPlatformRefusal()：只有三类平台级前缀算“设备拒绝”，请求级错误
//          （"only so file for now!" / "bad launcher ..."）不能把 NCP 路线熔断。
//   2. 真的拉起 dist/iec_server，用 exec_session 的公开 API 验证 cwd 校验：
//        目录存在但没有搜索(x)权限 → 必须拒绝；不存在、不是目录 → 拒绝；正常目录 → 通过。
//      （这条判据在 onExecute() 里，只有让真实服务收到一次 EXECUTE 请求才能验到。）
//
// 构建与运行见 scripts/test_iec_native_host.sh；失败行以 FAIL 开头，退出码非 0。
#include <signal.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

#include "common/constant.h"
extern "C" {
#include "common/rpc.h"
}
#include "common/safe_path.h"
#include "common/sock_operation.h"
#include "exec/caps.h"
#include "exec/elf.h"
#include "exec/exec_ncp_refusal.h"
#include "exec/exec_route.h"
#include "exec/exec_session.h"
#include "exec/exec_so.h"
#include "exec/py_runner.h"
#include "logger/logger.h"

namespace {

int g_checks = 0;
int g_failures = 0;
int g_skips = 0;

void Check(bool ok, const std::string& what) {
    g_checks++;
    if (!ok) {
        g_failures++;
        std::printf("FAIL  %s\n", what.c_str());
    } else {
        std::printf("ok    %s\n", what.c_str());
    }
}

// 宿主环境构造不出某个场景时的明确跳过（例如以 root 跑，CAP_DAC_OVERRIDE 会绕过
// 目录的 mode 位）；跳过不影响退出码，但一定打印原因，避免看起来像“测过了”。
void Skip(const std::string& why) {
    g_skips++;
    std::printf("SKIP  %s\n", why.c_str());
}

int64_t NowMs() {
    using namespace std::chrono;
    return duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
}

bool WriteFile(const std::string& path, const std::string& data) {
    FILE* f = std::fopen(path.c_str(), "wb");
    if (f == nullptr) return false;
    const bool ok = std::fwrite(data.data(), 1, data.size(), f) == data.size();
    std::fclose(f);
    return ok;
}

std::string TempDir() {
    char tmpl[] = "/tmp/iec-native-host.XXXXXX";
    char* dir = mkdtemp(tmpl);
    return dir == nullptr ? std::string() : std::string(dir);
}

// 一个“看起来像可执行 ELF”的 64 字节文件头：magic 正确、e_machine 是本机架构。
// ResolveKind() 只读头部，所以不需要拼出能真正加载的完整 ELF。
std::string ElfHeaderBytes(uint16_t machine = HOST_ARCH) {
    std::string bytes(64, '\0');
    bytes[0] = '\x7f';
    bytes[1] = 'E';
    bytes[2] = 'L';
    bytes[3] = 'F';
    bytes[4] = 2;   // ELFCLASS64
    bytes[5] = 1;   // ELFDATA2LSB
    bytes[6] = 1;   // EV_CURRENT
    bytes[18] = static_cast<char>(machine & 0xff);
    bytes[19] = static_cast<char>((machine >> 8) & 0xff);
    return bytes;
}

bool WaitForSocket(const char* path, int timeout_ms) {
    const int64_t deadline = NowMs() + timeout_ms;
    while (NowMs() < deadline) {
        struct stat st {};
        if (stat(path, &st) == 0) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
    return false;
}

/* ------------------------------------------------------------------ */
/* 1. ResolveKind                                                      */
/* ------------------------------------------------------------------ */

// 能力字打包格式见 exec/caps.h：ncp<<20 | chmod<<16 | fork<<12 | exec<<8 | jit<<4 | path。
// 0x11202 = chmod 1、fork 1、exec 2、path 2（宿主上 fork/execve 都可用）。
// 0x10102 = chmod 1、fork 0、exec 1、path 2（无 fork 设备；launcher 必须仍能识别）。
constexpr uint64_t kCapsWithFork = 0x11202;
constexpr uint64_t kCapsNoFork = 0x10102;

void TestResolveKind(const std::string& dir) {
    const std::string launcher = dir + "/launcher";
    const std::string elf = dir + "/plain-elf";
    const std::string script = dir + "/script.sh";

    // 启动器是纯文本，不需要可执行位：识别只看第一行。
    Check(WriteFile(launcher, "#IECSOv2\n/tmp/libdoesnotexist.so\nentry\n2\n0\n"),
          "构造 #IECSOv2 启动器文件");
    Check(WriteFile(elf, ElfHeaderBytes()), "构造普通 ELF 头");
    Check(WriteFile(script, "#!/bin/sh\necho hi\n"), "构造 shebang 脚本");

    // 本轮修复的回归点：启动器识别不能依赖 fork。旧代码把 IsSoLauncher() 放在
    // `caps.fork == 1` 分支里，fork=0 的设备会把它判成 kUnexecutable，命令全起不来。
    setCaps(kCapsNoFork);
    Check(ResolveKind(launcher) == LaunchKind::kSo,
          "fork=0 时 #IECSOv2 启动器仍判为 kSo（不能被 fork 门控）");

    setCaps(kCapsWithFork);
    Check(ResolveKind(launcher) == LaunchKind::kSo, "fork=1 时启动器判为 kSo");

    // 普通 ELF 不能因为“文件开头可读”被误判成启动器；fork=1、exec=2 时应走 kExec。
    Check(ResolveKind(elf) == LaunchKind::kExec, "普通 ELF 判为 kExec，而不是 kSo");

    constexpr ExecHost phone{EM_AARCH64, true};
    const std::string guest = dir + "/aarch64";
    Check(WriteFile(guest, ElfHeaderBytes(EM_AARCH64)), "构造 ARM64 ELF 头");
    setCaps(0x11032);  // fork=1, exec=0, jit=3: used to enter kLoader on device.
    Check(ResolveKindForHost(guest, phone) == LaunchKind::kQemu_aarch64,
          "ARM64 鸿蒙允许可执行映射时，直接执行 ELF 仍走 QEMU");
    Check(ResolveKindForHost(guest, {EM_AARCH64, false}) == LaunchKind::kLoader,
          "相同能力字下保留 Linux 宿主的 loader 路由");
    Check(ResolveKindForHost(launcher, phone) == LaunchKind::kSo &&
          ResolveKindForHost(script, phone) == LaunchKind::kShebang,
          "ARM64 鸿蒙优先解析启动器和脚本");
    setCaps(0x11112);
    Check(ResolveKindForHost(guest, phone) == LaunchKind::kQemu_aarch64,
          "ARM64 鸿蒙仅系统路径可执行时仍走 QEMU");
    setCaps(kCapsWithFork);
    Check(ResolveKindForHost(guest, phone) == LaunchKind::kQemu_aarch64 &&
          ResolveKindForHost(guest, {EM_AARCH64, false}) == LaunchKind::kExec,
          "exec 探测值不改变 ARM64 鸿蒙路由，Linux 宿主仍可直接执行");
    Check(WriteFile(guest + ".iecso", "invalid\n") &&
          ResolveKindForHost(guest, phone) == LaunchKind::kUnexecutable,
          "错误 sidecar 不回退到 QEMU");

    // 无 fork 时普通 ELF 会落到 qemu 路线（现有行为）；这里只钉住“不是 kSo”。
    setCaps(kCapsNoFork);
    Check(ResolveKind(elf) != LaunchKind::kSo, "fork=0 时普通 ELF 也不会被误判成 kSo");

    // shebang 仍按原逻辑：fork 可用时走 kShebang，fork 不可用时维持原有结果。
    setCaps(kCapsWithFork);
    Check(ResolveKind(script) == LaunchKind::kShebang, "shebang 脚本判为 kShebang");
    setCaps(kCapsNoFork);
    Check(ResolveKind(script) == LaunchKind::kUnexecutable,
          "fork=0 时 shebang 维持原逻辑（kUnexecutable）");

    // 不存在的路径不能意外落到某个路线。
    Check(ResolveKind(dir + "/no-such-file") == LaunchKind::kUnexecutable,
          "不存在的路径判为 kUnexecutable");
}

/* ------------------------------------------------------------------ */
/* 1b. 启动器的两种“活法”：sidecar 与符号链接                          */
/* ------------------------------------------------------------------ */

// 一个命令可以同时是「真 ELF」（Go 的 os/exec 直接 execve 能跑）和「.so 启动器」
// （服务端照旧走 kSo）。后者放在 <path>.iecso，路由与解析都必须认它。
void TestSidecarLauncher(const std::string& dir) {
    const std::string stub = dir + "/git-stub";
    const std::string sidecar = stub + ".iecso";

    Check(WriteFile(stub, ElfHeaderBytes()), "构造带 sidecar 的 ELF");
    Check(WriteFile(sidecar, "#IECSOv2\n/tmp/libgit.so\niec_git_main\n2\n2\n"),
          "构造 sidecar 启动器");

    setCaps(kCapsWithFork);
    Check(ResolveKind(stub) == LaunchKind::kSo,
          "普通 ELF 旁边有 .iecso 时判为 kSo（正常路由仍走 .so）");

    SoLauncher launcher;
    std::string err;
    const bool ok = ResolveSoLauncher(stub, launcher, &err);
    Check(ok && launcher.so == "/tmp/libgit.so" && launcher.entry == "iec_git_main" &&
              launcher.arity == 2 && launcher.primary == PrimaryLaunchKind::kNcp,
          "ResolveSoLauncher 从 sidecar 读出目标 .so 与入口" + (ok ? "" : (": " + err)));

    // 没有 sidecar 的 ELF 不能被误判。
    Check(ResolveKind(dir + "/plain-elf") == LaunchKind::kExec,
          "没有 sidecar 的普通 ELF 仍是 kExec");

    // sidecar 存在但内容坏了：必须拒绝，而不是把 ELF 桩再执行一遍（那会形成
    // 「桩 → 服务 → 桩」的循环）。
    const std::string broken = dir + "/broken-stub";
    Check(WriteFile(broken, ElfHeaderBytes()), "构造 sidecar 损坏的 ELF");
    Check(WriteFile(broken + ".iecso", "not a launcher\n"), "构造损坏的 sidecar");
    Check(ResolveKind(broken) == LaunchKind::kUnexecutable,
          "sidecar 存在但格式错误时拒绝该 ELF（防启动器循环）");
}

// 符号链接有两种：内核能跟随的真实链接，和 fs shim 在沙箱里写的
// `<name>.IEC_SYMLINK` 标记文件。后者对内核不可见，必须由服务端解析。
void TestSymlinkLauncher(const std::string& dir) {
    const std::string target = dir + "/ls-launcher";
    const std::string marker_link = dir + "/myls";
    const std::string real_link = dir + "/real-myls";

    Check(WriteFile(target, "#IECSOv2\n/tmp/libtoybox.so\nbsh_toybox_main\n2\n2\n"),
          "构造符号链接的目标启动器");
    Check(WriteFile(marker_link + ".IEC_SYMLINK", "ls-launcher"),
          "构造 .IEC_SYMLINK 标记文件");
    Check(symlink("ls-launcher", real_link.c_str()) == 0, "构造真实符号链接");

    setCaps(kCapsWithFork);

    const std::string marked = ResolveLaunchPath(marker_link, "");
    Check(marked == target, "ResolveLaunchPath 解析 .IEC_SYMLINK 标记（得到 " + marked + "）");
    Check(ResolveKind(marked) == LaunchKind::kSo,
          "经由标记链接找到的启动器判为 kSo");

    const std::string real = ResolveLaunchPath(real_link, "");
    Check(real == target, "ResolveLaunchPath 跟随真实符号链接（得到 " + real + "）");

    Check(ResolveLaunchPath(target, "") == target, "普通文件路径原样返回");
    Check(ResolveLaunchPath("/proc/self/exe", "") == "/proc/self/exe",
          "/proc 路径不跟随（magic link）");
}

// UnderFakeRoot / SysrootForEnv / ResolveFilePath 回归（Issue #54）：
// 运行时位于 files/runtime-<ver>/ 并经 IEC_SYSROOT 传入，不能写死 FAKE_SYSROOT，
// 也不能因 Caps().path != 0 就放行不可执行的宿主 /bin/sh。
void TestUnderFakeRoot(const std::string& dir) {
    const std::string sysroot = dir + "/runtime-0.3.0";
    const std::string bindir = sysroot + "/bin";
    Check(mkdir(sysroot.c_str(), 0755) == 0 && mkdir(bindir.c_str(), 0755) == 0,
          "创建临时 runtime sysroot/bin");

    const std::string sh_launcher = bindir + "/sh";
    Check(WriteFile(sh_launcher, "#IECSOv2\n/tmp/libmksh.so\nmksh_main\n2\n2\n"),
          "构造 runtime/bin/sh 启动器");
    Check(chmod(sh_launcher.c_str(), 0755) == 0, "给 runtime/bin/sh 设置可执行位");

    // 1. SysrootForEnv 从环境提取 IEC_SYSROOT 并去掉尾部斜杠，缺省/空值/相对路径回退 FAKE_SYSROOT。
    Check(SysrootForEnv({"PATH=/bin", "IEC_SYSROOT=" + sysroot + "/"}) == sysroot,
          "SysrootForEnv 读取 IEC_SYSROOT 并去掉尾部斜杠");
    Check(SysrootForEnv({"PATH=/bin", "IEC_SYSROOT="}) == std::string(FAKE_SYSROOT),
          "SysrootForEnv 在 IEC_SYSROOT 为空时回退 FAKE_SYSROOT");
    Check(SysrootForEnv({"PATH=/bin", "IEC_SYSROOT=relative/root"}) == std::string(FAKE_SYSROOT),
          "SysrootForEnv 在 IEC_SYSROOT 为相对路径时回退 FAKE_SYSROOT");
    Check(SysrootForEnv({"PATH=/bin"}) == std::string(FAKE_SYSROOT),
          "SysrootForEnv 在缺少 IEC_SYSROOT 时回退 FAKE_SYSROOT");

    // 2. Caps().path != 0 但 Caps().exec < 2（如真机可 stat /bin/sh 但无法 execve）：
    //    不能短路放行宿主 /bin/sh，必须改写到 IEC_SYSROOT（含非规范路径）。
    HostCapabilities restricted{};
    restricted.chmod = 1;
    restricted.fork = 1;
    restricted.exec = 0;
    restricted.path = 2;
    setCaps(PackCaps(restricted));

    Check(UnderFakeRoot("/bin/sh", sysroot) == sh_launcher,
          "exec=0 且 path=2 时 /bin/sh 必须改写到 IEC_SYSROOT/bin/sh");
    Check(UnderFakeRoot("//bin/./sh", sysroot) == sh_launcher,
          "exec=0 时非规范路径 //bin/./sh 也改写到 IEC_SYSROOT/bin/sh");
    Check(UnderFakeRoot("/usr/../bin/sh", sysroot) == sh_launcher,
          "exec=0 时含 .. 的系统路径也改写到 IEC_SYSROOT/bin/sh");
    Check(UnderFakeRoot("/usr/bin/env", sysroot) == sysroot + "/usr/bin/env",
          "exec=0 且 path=2 时 /usr/bin/env 也改写到 IEC_SYSROOT");
    Check(UnderFakeRoot(sh_launcher, sysroot) == sh_launcher,
          "已在 IEC_SYSROOT 下的路径不重复加前缀");

    HostCapabilities restricted_exec1{};
    restricted_exec1.chmod = 1;
    restricted_exec1.fork = 1;
    restricted_exec1.exec = 1;
    restricted_exec1.path = 1;
    setCaps(PackCaps(restricted_exec1));
    Check(UnderFakeRoot("/bin/sh", sysroot) == sh_launcher,
          "exec=1 且 path=1 时 /bin/sh 同样改写到 IEC_SYSROOT/bin/sh");

    // 3. Caps().exec == 2 且 <sysroot>/bin 存在启动器时优先改写到 <sysroot>，
    //    支持中间目录 .IEC_SYMLINK 跳转，sysroot 中不存在的系统二进制仍回退宿主路径。
    setCaps(kCapsWithFork);
    Check(mkdir((sysroot + "/usr").c_str(), 0755) == 0 &&
              WriteFile(sysroot + "/usr/bin.IEC_SYMLINK", "/bin"),
          "构造中间目录标记 runtime/usr/bin.IEC_SYMLINK -> /bin");
    Check(UnderFakeRoot("/bin/sh", sysroot) == sh_launcher,
          "exec=2 且 sysroot/bin 有启动器时 /bin/sh 优先改写到 IEC_SYSROOT/bin/sh");
    Check(UnderFakeRoot("/usr/bin/sh", sysroot) == sh_launcher,
          "exec=2 时经中间 .IEC_SYMLINK 目录 /usr/bin/sh 解析到 IEC_SYSROOT/bin/sh");
    Check(UnderFakeRoot("/bin/iec_nonexistent_bin_54", sysroot) == "/bin/iec_nonexistent_bin_54",
          "exec=2 时 sysroot 中不存在的系统路径回退宿主路径");

    // 4. ResolveFilePath 使用请求 env 中的 IEC_SYSROOT 搜索 PATH=/bin，
    //    exec=2 时若 sysroot 缺失该命令仍可回退宿主 PATH。
    const std::vector<std::string> env_with_root = {
        "PATH=/bin:/usr/bin",
        "IEC_SYSROOT=" + sysroot,
    };
    Check(ResolveFilePath("sh", env_with_root, dir) == sh_launcher,
          "ResolveFilePath 按请求 IEC_SYSROOT 命中 runtime/bin/sh");
    Check(ResolveFilePath("true", env_with_root, dir) == "/bin/true" ||
              ResolveFilePath("true", env_with_root, dir) == "/usr/bin/true",
          "ResolveFilePath 在 exec=2 且 sysroot 缺失命令时回退宿主 PATH");

    // 5. SysrootHasLauncher 识别非 sh 的 .IEC_SYMLINK 启动器与 .iecso 伴随文件。
    const std::string alt_root = dir + "/alt-sysroot";
    Check(mkdir(alt_root.c_str(), 0755) == 0 &&
              mkdir((alt_root + "/bin").c_str(), 0755) == 0 &&
              mkdir((alt_root + "/libexec").c_str(), 0755) == 0 &&
              WriteFile(alt_root + "/libexec/real_tool", "#IECSOv2\n/tmp/libtool.so\ntool_main\n2\n2\n") &&
              WriteFile(alt_root + "/bin/tool.IEC_SYMLINK", "../libexec/real_tool"),
          "构造仅含 .IEC_SYMLINK 启动器的 sysroot");
    Check(UnderFakeRoot("/bin/tool", alt_root) == alt_root + "/libexec/real_tool",
          "exec=2 时通过 .IEC_SYMLINK 识别启动器并改写 /bin/tool");

    // 6. Caps().exec == 2 且空 sysroot（无启动器）时不改写宿主路径。
    const std::string empty_root = dir + "/empty-sysroot";
    Check(mkdir(empty_root.c_str(), 0755) == 0 &&
              mkdir((empty_root + "/bin").c_str(), 0755) == 0,
          "创建不含启动器的空 sysroot");
    Check(UnderFakeRoot("/bin/sh", empty_root) == "/bin/sh",
          "exec=2 且 sysroot/bin 无启动器时不改写 /bin/sh");
}

/* ------------------------------------------------------------------ */
/* 2. NCP 拒绝分类                                                     */
/* ------------------------------------------------------------------ */

void TestNcpRefusal() {
    const char* platform[] = {
        "start native child failed: 16010004, pid -1",
        "cannot register the exit callback: 16010004",
        "the platform has no native child process API",
    };
    for (const char* text : platform)
        Check(IsNcpPlatformRefusal(text), std::string("平台级拒绝判真: ") + text);

    // 这两条描述的是“这一次请求”，不是设备。把它们也当成平台拒绝，会让一次
    // 非 .so 请求永久关掉整条 NCP 路线。
    Check(!IsNcpPlatformRefusal("only so file for now!"),
          "only so file for now! 不熔断");
    Check(!IsNcpPlatformRefusal("bad launcher /tmp/x: the first line is not #IECSOv2"),
          "bad launcher ... 不熔断");
    Check(!IsNcpPlatformRefusal(""), "空错误串不熔断");
    Check(!IsNcpPlatformRefusal("not a HarmonyOS build"), "非 OHOS 构建的错误串不熔断");
}

/* ------------------------------------------------------------------ */
/* 3. cwd 校验（真的服务 + 公开 API）                                   */
/* ------------------------------------------------------------------ */

// 发一次 Start，预期被服务拒绝。若没拒绝（回归了），也要把会话收干净再判失败。
void ExpectStartRefused(const iec::ExecOptions& options, const std::string& what) {
    iec::ExecState state;
    std::string error;
    const int id = iec::Start(options, &state, &error);
    if (id >= 0) {
        iec::Wait(id, 5000, &state);
        iec::Release(id);
    }
    if (id < 0) {
        std::printf("      拒绝原因: %s\n", error.c_str());
    }
    Check(id < 0 && !error.empty(), what + "（必须拒绝且给出原因）");
}

void TestCwdValidation() {
    const std::string base = TempDir();
    if (base.empty()) {
        Check(false, "mkdir -p 临时目录");
        return;
    }

    // 没有搜索权限的目录：stat() 能成功、S_ISDIR 为真，但 chdir()/access(X_OK) 会被拒。
    // 这正是本轮加 access(X_OK) 要挡的情况。
    const std::string no_search = base + "/no-search";
    const bool made = mkdir(no_search.c_str(), 0700) == 0;
    Check(made, "创建无搜索权限目录");
    if (made && geteuid() != 0) {
        chmod(no_search.c_str(), 0);
        iec::ExecOptions options;
        options.cmd = "sh";
        options.args = {"-c", "pwd"};
        options.cwd = no_search;
        ExpectStartRefused(options, "cwd 目录存在但无 x 权限被拒绝");
        chmod(no_search.c_str(), 0700);   // 先恢复，否则后面 rmdir 删不掉
    } else if (made) {
        Skip("cwd 无搜索权限场景：以 root 运行，CAP_DAC_OVERRIDE 会绕过目录 mode 位，"
             "宿主构造不出来");
    }

    // 不存在的目录。
    {
        iec::ExecOptions options;
        options.cmd = "sh";
        options.args = {"-c", "pwd"};
        options.cwd = base + "/does-not-exist";
        ExpectStartRefused(options, "不存在的 cwd 被拒绝");
    }

    // 存在但不是目录。
    {
        const std::string file = base + "/a-regular-file";
        Check(WriteFile(file, "not a directory\n"), "构造普通文件作为 cwd");
        iec::ExecOptions options;
        options.cmd = "sh";
        options.args = {"-c", "pwd"};
        options.cwd = file;
        ExpectStartRefused(options, "不是目录的 cwd 被拒绝");
    }

    // 正常目录：必须能起来，并且真的在新 cwd 里执行（/bin/pwd 打印物理路径）。
    {
        const std::string good = base + "/good";
        const bool ok = mkdir(good.c_str(), 0700) == 0;
        Check(ok, "创建正常 cwd 目录");
        if (ok) {
            iec::ExecOptions options;
            options.cmd = "/bin/pwd";
            options.cwd = good;
            iec::ExecState state;
            std::string error;
            const int id = iec::Start(options, &state, &error);
            Check(id > 0, "正常目录的 cwd 被接受" +
                              (id < 0 ? (": " + error) : std::string()));
            if (id > 0) {
                iec::Wait(id, 5000, &state);
                std::string out;
                for (;;) {
                    iec::ExecChunk chunk;
                    iec::Poll(id, 1u << 20, 1u << 20, &chunk, &state);
                    out += chunk.out;
                    if (state.exited && chunk.out.empty() && state.out_eof) break;
                    std::this_thread::sleep_for(std::chrono::milliseconds(5));
                }
                Check(state.exited && state.exit_code == 0 && out == good + "\n",
                      "程序在请求的 cwd 中执行（pwd 输出 " +
                          std::string(out.empty() ? "<空>" : out.substr(0, out.size() - 1)) +
                          "）");
                iec::Release(id);
            }
        }
    }

    // 子进程必须拿回 SIGPIPE 的默认处置。会话的 stdin feeder 在**应用进程**里
    // 忽略 SIGPIPE（写无读者管道不能杀整个应用），而 execve 不会复位被忽略的
    // 信号；exec_server 的复位循环若不显式恢复 SIGPIPE，所有命令都会继承
    // “忽略”，`kill -PIPE $$` 杀不死自己，`yes | head` 这类管道语义也会变。
    {
        // 先触发一次带 stdin 的 Start，让会话实现把 SIGPIPE 设为忽略；接下来
        // 的子进程才是“继承 SIG_IGN”的被测对象。
        iec::ExecOptions warm;
        warm.cmd = "/bin/true";
        warm.stdin_data = std::string(4096, 'x');
        iec::ExecState warm_state;
        std::string warm_error;
        const int warm_id = iec::Start(warm, &warm_state, &warm_error);
        Check(warm_id > 0, "SIGPIPE 用例预热（带 stdin 的 Start）");
        if (warm_id > 0) {
            iec::Wait(warm_id, 5000, &warm_state);
            iec::Release(warm_id);
        }

        iec::ExecOptions options;
        options.cmd = "sh";
        options.args = {"-c", "kill -PIPE $$; echo survived"};
        iec::ExecState state;
        std::string error;
        const int id = iec::Start(options, &state, &error);
        Check(id > 0, "SIGPIPE 用例启动" +
                          (id < 0 ? (": " + error) : std::string()));
        if (id > 0) {
            iec::Wait(id, 5000, &state);
            std::string out;
            for (;;) {
                iec::ExecChunk chunk;
                iec::Poll(id, 1u << 20, 1u << 20, &chunk, &state);
                out += chunk.out;
                if (state.exited && chunk.out.empty() && state.out_eof) break;
                std::this_thread::sleep_for(std::chrono::milliseconds(5));
            }
            Check(state.signal == SIGPIPE,
                  "命令收到 SIGPIPE 并按默认处置终止（signal=" +
                      std::to_string(state.signal) + "）");
            Check(out.find("survived") == std::string::npos,
                  "没有继承“忽略 SIGPIPE”的旧行为（无 survived 输出）");
            iec::Release(id);
        }
    }

    // 恢复权限并删除临时树。
    chmod(no_search.c_str(), 0700);
    std::string cmd = "rm -rf '" + base + "'";
    if (std::system(cmd.c_str()) != 0)
        std::printf("note: 临时目录未删净: %s\n", base.c_str());
}

/* ------------------------------------------------------------------ */
/* 4. 归档路径 / 链接目标判据（纯函数）                                 */
/* ------------------------------------------------------------------ */

void TestSafeArchivePaths() {
    std::string out;

    Check(iec::SafeJoinUnder("/dest", "a/b.txt", &out) && out == "/dest/a/b.txt",
          "普通归档成员拼到目标目录下");
    Check(!iec::SafeJoinUnder("/dest", "../etc/passwd", &out),
          "含 .. 的归档成员被拒绝");
    Check(!iec::SafeJoinUnder("/dest", "a/../../etc/passwd", &out),
          "中间 .. 越界的归档成员被拒绝");
    Check(iec::SafeJoinUnder("/dest", "/etc/passwd", &out) &&
              out == "/dest/etc/passwd",
          "绝对成员被重定位到目标目录（不越界）");

    // Python stdlib 里真实存在的相对链接必须仍然允许。
    Check(iec::SafeSymlinkTarget("lib/python3.12", "../python/lib/python3.12"),
          "链接目标在根内（lib/../python/...）被接受");
    Check(!iec::SafeSymlinkTarget("a/b", "../../etc/passwd"),
          "链接目标向上越界被拒绝");
    Check(!iec::SafeSymlinkTarget("a/b", "/etc/passwd"),
          "绝对链接目标被拒绝");
    Check(iec::SafeSymlinkTarget("a/b", "c/d"),
          "普通相对链接目标被接受");
}

/* ------------------------------------------------------------------ */
/* 5. 日志脱敏（纯函数）                                                */
/* ------------------------------------------------------------------ */

void TestRedaction() {
    Check(Logger::Redact("OPENAI_API_KEY=sk-123") == "OPENAI_API_KEY=***",
          "脱敏 *_KEY=value");
    Check(Logger::Redact("?token=abc&x=1") == "?token=***&x=1",
          "脱敏 token= 只到下一个分隔符");
    Check(Logger::Redact("Authorization: Bearer abc") == "Authorization: ***",
          "脱敏 Authorization 头");
    Check(Logger::Redact("password=hunter2") == "password=***",
          "脱敏 password=");
    Check(Logger::Redact("GITHUB_TOKEN=ghp_x") == "GITHUB_TOKEN=***",
          "脱敏 *_TOKEN=");
    Check(Logger::Redact("PATH=/usr/bin:/bin") == "PATH=/usr/bin:/bin",
          "普通环境变量不被改动");
    Check(Logger::Redact("Bearer abc def") == "Bearer *** def",
          "脱敏裸 Bearer 值");
}

/* ------------------------------------------------------------------ */
/* 6. 进程身份（/proc starttime）                                       */
/* ------------------------------------------------------------------ */

void TestProcessIdentity() {
    const unsigned long long self = iec::ProcStartTime(getpid());
    Check(self > 0, "能读到 /proc/self/stat 的 starttime");
    Check(iec::ProcStartTime(getpid()) == self, "同一进程的 starttime 稳定");
    Check(iec::ProcStartTimeMatches(getpid(), self), "自己的 starttime 匹配");
    Check(!iec::ProcStartTimeMatches(getpid(), self + 1),
          "不同的 starttime 不匹配");
    Check(!iec::ProcStartTimeMatches(-1, self), "非法 pid 不匹配");
}

/* ------------------------------------------------------------------ */
/* 7. 启动器只按普通文件读取（TOCTOU）                                  */
/* ------------------------------------------------------------------ */

void TestLauncherFileType(const std::string& dir) {
    const std::string fifo = dir + "/launcher-fifo";
    unlink(fifo.c_str());
    Check(mkfifo(fifo.c_str(), 0600) == 0, "构造 FIFO 启动器路径");
    // O_NONBLOCK 让这次 open 立即返回；旧实现会在这里阻塞整个服务线程。
    Check(!IsSoLauncher(fifo), "FIFO 不会被当成启动器，也不阻塞");

    const std::string target = dir + "/launcher";
    const std::string link = dir + "/launcher-link";
    unlink(link.c_str());
    Check(symlink(target.c_str(), link.c_str()) == 0, "构造启动器符号链接");
    Check(!IsSoLauncher(link), "O_NOFOLLOW 下符号链接本身不算启动器");
    Check(IsSoLauncher(target), "符号链接的目标仍是启动器");
}

/* ------------------------------------------------------------------ */
/* 8. TTY 归属校验（真实 tty 服务）                                     */
/* ------------------------------------------------------------------ */

void TestTtyOwnership() {
    uint32_t pts = 0;
    const int master = iec_rpc_take_fd(TTY_SOCK_PATH, OP_OPENPTMX, nullptr, 0, &pts);
    Check(master >= 0, "TTY：归属者可以分配 pts");
    if (master < 0) return;

    uint8_t req[4];
    iec_put32(req, pts);
    const int slave = iec_rpc_take_fd(TTY_SOCK_PATH, OP_OPENPTS, req, sizeof req, nullptr);
    Check(slave >= 0, "TTY：归属者可以取走 slave");

    struct winsize ws {};
    ws.ws_row = 40;
    ws.ws_col = 100;
    uint8_t body[4 + sizeof ws];
    iec_put32(body, pts);
    memcpy(body + 4, &ws, sizeof ws);
    Check(iec_rpc_call(TTY_SOCK_PATH, OP_SETWINSZ, body, sizeof body, nullptr, 0,
                       nullptr) == 0,
          "TTY：归属者可以修改窗口大小");

    const pid_t child = fork();
    if (child == 0) {
        // The child inherited the descriptors through fork(); close them so it
        // is genuinely not a holder of this pty.
        close(master);
        if (slave >= 0) close(slave);
        const int rc = iec_rpc_call(TTY_SOCK_PATH, OP_SETWINSZ, body, sizeof body,
                                    nullptr, 0, nullptr);
        _exit(rc == 0 ? 0 : 1);
    }
    if (child > 0) {
        int status = 0;
        waitpid(child, &status, 0);
        Check(WIFEXITED(status) && WEXITSTATUS(status) == 1,
              "TTY：非归属者的属性修改被拒绝");
    } else {
        Check(false, "TTY：无法 fork 非归属者用例");
    }

    close(master);
    if (slave >= 0) close(slave);
}

/* ------------------------------------------------------------------ */
/* 9. py_runner 协议上限（纯函数）                                      */
/* ------------------------------------------------------------------ */

void TestPyRunnerLimits() {
    Check(IecPyRequestLimitsOk(1, 0, 0), "py_runner 最小合法请求");
    Check(!IecPyRequestLimitsOk(0, 0, 0), "py_runner argc=0 被拒绝");
    Check(!IecPyRequestLimitsOk(257, 0, 0), "py_runner argc 超限被拒绝");
    Check(!IecPyRequestLimitsOk(1, 257, 0), "py_runner envc 超限被拒绝");
    Check(!IecPyRequestLimitsOk(1, 0, 16u * 1024u * 1024u + 1),
          "py_runner 内联 stdin 超限被拒绝");
    Check(IecPyRequestLimitsOk(1, 0, 0xffffffffu),
          "py_runner 文件 stdin 形态仍被接受");
}

static const auto build_exec_req = [](const std::vector<uint32_t>& targets,
                             const std::string& file,
                             const std::vector<std::string>& argv) {
        std::vector<uint8_t> buf;
        auto put32_be = [&](uint32_t v) {
            uint8_t b[4];
            iec_put32(b, v);
            buf.insert(buf.end(), b, b + 4);
        };
        auto put_cstr = [&](const std::string& s) {
            buf.insert(buf.end(), s.begin(), s.end());
            buf.push_back('\0');
        };
        put32_be(1u | (targets.empty() ? 0u : 2u));  // WAIT | STDIO
        put32_be(static_cast<uint32_t>(CALL_EXECVP));
        put32_be(static_cast<uint32_t>(argv.size()));
        put32_be(0u);  // envc
        put32_be(static_cast<uint32_t>(targets.size()));
        for (uint32_t t : targets) put32_be(t);
        put_cstr(file);
        put_cstr("");  // cwd = inherit
        for (const std::string& a : argv) put_cstr(a);
        return buf;
    };

void TestProcessTable() {
    const auto req = build_exec_req({}, "/bin/false", {"false"});
    constexpr int count = 1100;  // 超过 1024，且远短于终态 TTL。
    for (bool collect : {true, false}) {
        int started = 0;
        for (; started < count; ++started) {
            uint8_t pid[4], answer[8];
            if (iec_rpc_fixed(EXEC_SOCK_PATH, OP_EXECUTE, req.data(), req.size(),
                              pid, sizeof pid) != 0 || !iec_get32(pid)) break;
            // 第二轮不取历史状态，只验证最后一次启动仍可正常等待。
            if (!collect && started != count - 1) continue;
            bool done = false;
            for (int retry = 0; retry < 2000; ++retry) {
                if (iec_rpc_fixed(EXEC_SOCK_PATH, OP_WAIT, pid, sizeof pid,
                                  answer, sizeof answer) != 0) break;
                if (iec_get32(answer) == 1) {
                    const int status = iec_get32(answer + 4);
                    done = WIFEXITED(status) && WEXITSTATUS(status) == 1;
                    break;
                }
                std::this_thread::sleep_for(std::chrono::milliseconds(1));
            }
            if (!done) break;
            if (started == count - 1) {
                Check(iec_rpc_fixed(EXEC_SOCK_PATH, OP_WAIT, pid, sizeof pid,
                                    answer, sizeof answer) < 0,
                      "OP_WAIT 收取终态后不能再次等待同一 pid");
            }
        }
        Check(started == count, std::string(collect ? "逐个等待" : "不取历史状态") +
              "连续启动短进程: " + std::to_string(started) + "/" + std::to_string(count));
    }
}

void TestExtraFds() {
    // 1) 正向：转发额外 fd（目标 58），子进程 `sh -c 'cat <&58'` 能读出完整内容。
    {
        int in_pipe[2] = {-1, -1};
        int out_pipe[2] = {-1, -1};
        Check(pipe(in_pipe) == 0 && pipe(out_pipe) == 0, "extra_fds 创建管道");
        if (in_pipe[0] >= 0 && out_pipe[0] >= 0) {
            const char msg[] = "extra-fd-58-ok\n";
            (void)!write(in_pipe[1], msg, sizeof msg - 1);
            close(in_pipe[1]);
            in_pipe[1] = -1;

            int fds[2] = {out_pipe[1], in_pipe[0]};
            std::vector<uint8_t> req = build_exec_req(
                {1u, 58u}, "/bin/cat", {"cat", "/proc/self/fd/58"});
            uint8_t ans[8] = {};
            uint32_t ans_len = 0;
            int rc = iec_rpc_call_fds(EXEC_SOCK_PATH, OP_EXECUTE,
                                      req.data(), static_cast<uint32_t>(req.size()),
                                      fds, 2, ans, sizeof ans, &ans_len);
            close(in_pipe[0]);
            close(out_pipe[1]);
            Check(rc == 0 && ans_len == 4, "extra_fds 转发请求被接受");
            if (rc == 0 && ans_len == 4) {
                uint32_t rpid = iec_get32(ans);
                uint8_t wreq[4];
                iec_put32(wreq, rpid);
                for (int tries = 0; tries < 200; tries++) {
                    uint8_t wans[8] = {};
                    uint32_t wlen = 0;
                    if (iec_rpc_call(EXEC_SOCK_PATH, OP_WAIT, wreq, 4,
                                     wans, sizeof wans, &wlen) == 0 &&
                        wlen >= 8 && iec_get32(wans) == 1) {
                        break;
                    }
                    std::this_thread::sleep_for(std::chrono::milliseconds(10));
                }
            }
            char buf[64] = {};
            ssize_t got = read(out_pipe[0], buf, sizeof buf - 1);
            close(out_pipe[0]);
            std::string output = got > 0 ? std::string(buf, static_cast<size_t>(got)) : "";
            Check(output == "extra-fd-58-ok\n",
                  "子进程从继承的 fd 58 读出预期数据（实际: " + output + "）");
        }
    }

    // 2) 重复 target fd 必须拒绝。
    {
        int p[2] = {-1, -1};
        if (pipe(p) == 0) {
            int fds[2] = {p[0], p[0]};
            std::vector<uint8_t> req = build_exec_req({10u, 10u}, "/bin/true", {"true"});
            uint8_t ans[8] = {};
            uint32_t ans_len = 0;
            int rc = iec_rpc_call_fds(EXEC_SOCK_PATH, OP_EXECUTE,
                                      req.data(), static_cast<uint32_t>(req.size()),
                                      fds, 2, ans, sizeof ans, &ans_len);
            close(p[0]);
            close(p[1]);
            Check(rc != 0 || ans_len == 0 || (ans_len >= 8 && iec_get32(ans) == 0),
                  "重复的 target fd 被服务端拒绝");
        }
    }

    // 3) 越界 target fd（>= 4096）必须拒绝。
    {
        int p[2] = {-1, -1};
        if (pipe(p) == 0) {
            int fds[1] = {p[0]};
            std::vector<uint8_t> req = build_exec_req({5000u}, "/bin/true", {"true"});
            uint8_t ans[8] = {};
            uint32_t ans_len = 0;
            int rc = iec_rpc_call_fds(EXEC_SOCK_PATH, OP_EXECUTE,
                                      req.data(), static_cast<uint32_t>(req.size()),
                                      fds, 1, ans, sizeof ans, &ans_len);
            close(p[0]);
            close(p[1]);
            Check(rc != 0 || ans_len == 0 || (ans_len >= 8 && iec_get32(ans) == 0),
                  "越界的 target fd (>= 4096) 被服务端拒绝");
        }
    }

    // 4) 非控制终端子进程（controlling_tty=false）也不得继承服务端或测试进程里的多余 fd。
    {
        int out_pipe[2] = {-1, -1};
        if (pipe(out_pipe) == 0) {
            int fds[1] = {out_pipe[1]};
            std::vector<uint8_t> req = build_exec_req(
                {1u}, "/bin/sh", {"sh", "-c", "ls /proc/self/fd | wc -l"});
            uint8_t ans[8] = {};
            uint32_t ans_len = 0;
            int rc = iec_rpc_call_fds(EXEC_SOCK_PATH, OP_EXECUTE,
                                      req.data(), static_cast<uint32_t>(req.size()),
                                      fds, 1, ans, sizeof ans, &ans_len);
            close(out_pipe[1]);
            if (rc == 0 && ans_len == 4) {
                uint32_t rpid = iec_get32(ans);
                uint8_t wreq[4];
                iec_put32(wreq, rpid);
                for (int tries = 0; tries < 200; tries++) {
                    uint8_t wans[8] = {};
                    uint32_t wlen = 0;
                    if (iec_rpc_call(EXEC_SOCK_PATH, OP_WAIT, wreq, 4,
                                     wans, sizeof wans, &wlen) == 0 &&
                        wlen >= 8 && iec_get32(wans) == 1) {
                        break;
                    }
                    std::this_thread::sleep_for(std::chrono::milliseconds(10));
                }
            }
            char buf[64] = {};
            ssize_t got = read(out_pipe[0], buf, sizeof buf - 1);
            close(out_pipe[0]);
            int fd_count = got > 0 ? std::atoi(buf) : -1;
            Check(fd_count > 0 && fd_count <= 8,
                  "非终端子进程没有继承多余 fd（/proc/self/fd 数量=" +
                      std::to_string(fd_count) + "）");
        }
    }

    // 5) 非终端子进程内的管道（两段及三段 `printf ... | cat | cat`）在清理宿主机 fd 后仍正常工作。
    {
        for (const char* cmd : {"printf 'pipe-ok\\n' | cat",
                                "printf 'pipe-ok\\n' | cat | cat"}) {
            int out_pipe[2] = {-1, -1};
            if (pipe(out_pipe) == 0) {
                int fds[1] = {out_pipe[1]};
                std::vector<uint8_t> req = build_exec_req(
                    {1u}, "/bin/sh", {"sh", "-c", cmd});
                uint8_t ans[8] = {};
                uint32_t ans_len = 0;
                int rc = iec_rpc_call_fds(EXEC_SOCK_PATH, OP_EXECUTE,
                                          req.data(), static_cast<uint32_t>(req.size()),
                                          fds, 1, ans, sizeof ans, &ans_len);
                close(out_pipe[1]);
                if (rc == 0 && ans_len == 4) {
                    uint32_t rpid = iec_get32(ans);
                    uint8_t wreq[4];
                    iec_put32(wreq, rpid);
                    for (int tries = 0; tries < 200; tries++) {
                        uint8_t wans[8] = {};
                        uint32_t wlen = 0;
                        if (iec_rpc_call(EXEC_SOCK_PATH, OP_WAIT, wreq, 4,
                                         wans, sizeof wans, &wlen) == 0 &&
                            wlen >= 8 && iec_get32(wans) == 1) {
                            break;
                        }
                        std::this_thread::sleep_for(std::chrono::milliseconds(10));
                    }
                }
                char buf[64] = {};
                ssize_t got = read(out_pipe[0], buf, sizeof buf - 1);
                close(out_pipe[0]);
                std::string output = got > 0 ? std::string(buf, static_cast<size_t>(got)) : "";
                Check(output == "pipe-ok\n",
                      std::string("非终端子进程管道输出正常 [") + cmd + "]（实际: " + output + "）");
            }
        }
    }
}

void TestExecSysroot(const std::string& dir) {
    auto run_script_with_env = [&](const std::string& script,
                                   const std::vector<std::string>& argv,
                                   const std::vector<std::string>& env,
                                   std::string* out_text) -> bool {
        int out_pipe[2] = {-1, -1};
        if (pipe(out_pipe) != 0) return false;

        std::vector<uint8_t> buf;
        auto put32_be = [&](uint32_t v) {
            uint8_t b[4];
            iec_put32(b, v);
            buf.insert(buf.end(), b, b + 4);
        };
        auto put_cstr = [&](const std::string& s) {
            buf.insert(buf.end(), s.begin(), s.end());
            buf.push_back('\0');
        };
        put32_be(1u | 2u);  // WAIT | STDIO
        put32_be(static_cast<uint32_t>(CALL_EXECVE));
        put32_be(static_cast<uint32_t>(argv.size()));
        put32_be(static_cast<uint32_t>(env.size()));
        put32_be(1u);       // target fd 1 (stdout)
        put32_be(1u);
        put_cstr(script);
        put_cstr(dir);
        for (const std::string& a : argv) put_cstr(a);
        for (const std::string& e : env) put_cstr(e);

        int fds[1] = {out_pipe[1]};
        uint8_t ans[8] = {};
        uint32_t ans_len = 0;
        int rc = iec_rpc_call_fds(EXEC_SOCK_PATH, OP_EXECUTE,
                                  buf.data(), static_cast<uint32_t>(buf.size()),
                                  fds, 1, ans, sizeof ans, &ans_len);
        close(out_pipe[1]);
        if (rc != 0 || ans_len != 4) {
            close(out_pipe[0]);
            return false;
        }
        uint32_t rpid = iec_get32(ans);
        uint8_t wreq[4];
        iec_put32(wreq, rpid);
        for (int tries = 0; tries < 200; tries++) {
            uint8_t wans[8] = {};
            uint32_t wlen = 0;
            if (iec_rpc_call(EXEC_SOCK_PATH, OP_WAIT, wreq, 4,
                             wans, sizeof wans, &wlen) == 0 &&
                wlen >= 8 && iec_get32(wans) == 1) {
                break;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        }
        char rbuf[512] = {};
        ssize_t got = read(out_pipe[0], rbuf, sizeof rbuf - 1);
        close(out_pipe[0]);
        *out_text = got > 0 ? std::string(rbuf, static_cast<size_t>(got)) : "";
        return true;
    };

    const std::string hook = dir + "/hook_54.sh";
    Check(WriteFile(hook, "#!/bin/sh\nprintf '%s|%s\n' \"$1\" \"$IEC_SYSROOT\"\n") &&
              chmod(hook.c_str(), 0755) == 0,
          "创建端到端 #!/bin/sh 钩子脚本");

    const std::string e2e_root = dir + "/e2e-runtime-0.3.0";
    Check(mkdir(e2e_root.c_str(), 0755) == 0, "创建端到端 IEC_SYSROOT 目录");

    std::string out1;
    const bool ok1 = run_script_with_env(
        hook, {hook, "hello-54"},
        {"PATH=/bin:/usr/bin", "IEC_SYSROOT=" + e2e_root}, &out1);
    Check(ok1 && out1 == "hello-54|" + e2e_root + "\n",
          "端到端 #!/bin/sh 经 exec 服务正确传递参数与 IEC_SYSROOT（实际: " + out1 + "）");

    std::string out2;
    const bool ok2 = run_script_with_env(
        hook, {hook, "empty-54"},
        {"PATH=/bin:/usr/bin", "IEC_SYSROOT="}, &out2);
    Check(ok2 && out2 == "empty-54|" + std::string(FAKE_SYSROOT) + "\n",
          "端到端空 IEC_SYSROOT= 被服务端原地替换为 FAKE_SYSROOT（实际: " + out2 + "）");
}

}  // namespace

int main(int argc, char** argv) {
    const char* server_path =
        argc > 1 ? argv[1] : "build-cmake/dist/iec_server";
    const char* sock = "/tmp/exec_service.sock";

    const std::string dir = TempDir();
    if (dir.empty()) {
        std::printf("FAIL  创建临时目录失败\n");
        return 1;
    }

    std::vector<std::string> env{"HOME=/tmp"};
    ApplyLauncherDefaults("iec_python_main", env);
    Check(env.size() == 1, "unrelated launchers keep their environment");
    ApplyLauncherDefaults("iec_git_main", env);
    Check(env.size() == 2 && env.back() == "IEC_SHIM_LINK_STRICT=1", "Git requires real hard links");
    env.back() = "IEC_SHIM_LINK_STRICT=0";
    ApplyLauncherDefaults("iec_git_main", env);
    Check(env.size() == 2 && env.back() == "IEC_SHIM_LINK_STRICT=1", "Git rejects simulated links");
    for (const char* entry : {"iec_node_main", "iec_npm_main", "iec_npx_main", "iec_pnpm_main"}) {
        env.clear();
        ApplyLauncherDefaults(entry, env);
        Check(env.size() == 1 && env.front() == "IEC_NODE_JITLESS=on", std::string(entry) + " minimal env");
        env.front() = "IEC_NODE_JITLESS=off";
        ApplyLauncherDefaults(entry, env);
        Check(env.size() == 1 && env.front() == "IEC_NODE_JITLESS=off", "explicit Node mode preserved");
    }
    TestResolveKind(dir);
    TestSidecarLauncher(dir);
    TestSymlinkLauncher(dir);
    TestUnderFakeRoot(dir);
    TestNcpRefusal();
    TestSafeArchivePaths();
    TestRedaction();
    TestProcessIdentity();
    TestLauncherFileType(dir);
    TestPyRunnerLimits();

    // cwd 校验必须经过真实服务：请求解析和拒绝都在 onExecute() 里。
    unlink(sock);
    unlink("/tmp/tty_service.sock");

    const pid_t server = fork();
    if (server == 0) {
        execl(server_path, server_path, static_cast<char*>(nullptr));
        std::perror("exec iec_server");
        _exit(127);
    }
    if (server < 0) {
        std::perror("fork");
        return 2;
    }
    if (!WaitForSocket(sock, 5000)) {
        std::printf("FAIL  exec 服务未在 %s 起来（服务器二进制: %s）\n", sock, server_path);
        kill(server, SIGKILL);
        waitpid(server, nullptr, 0);
        return 2;
    }

    TestCwdValidation();
    TestExtraFds();
    TestExecSysroot(dir);

    // The tty ownership check needs the real service too, and it runs after the
    // cwd cases so a failure there cannot leave pty descriptors behind.
    TestTtyOwnership();
    TestProcessTable();

    // 服务端故意屏蔽 SIGTERM/SIGINT，收尾只能 SIGKILL；这里两边都属于本测试。
    kill(server, SIGKILL);
    int status = 0;
    waitpid(server, &status, 0);

    {
        std::string cmd = "rm -rf '" + dir + "'";
        if (std::system(cmd.c_str()) != 0)
            std::printf("note: 临时目录未删净: %s\n", dir.c_str());
    }

    std::printf("\n=== iec native host: %d checks, %d failed, %d skipped ===\n",
                g_checks, g_failures, g_skips);
    return g_failures == 0 ? 0 : 1;
}
