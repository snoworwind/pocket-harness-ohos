// exec/exec_route.cpp — the kind decision, kept where a host test can reach it.
//
// ResolveKind() answers only "how would this path be entered?" from the path and
// the capability word; it starts nothing and touches no server state. It used to
// live in exec_server.cpp, where reaching it meant linking the whole service (and
// its sockets, threads and tables). The definition moved here so that
// scripts/test_iec_native_host.sh can pin the routing rules. One rule changed in
// the move: a #IECSOv2 launcher now resolves to kSo even when fork is unavailable,
// because gating it on fork was a real regression (every command on a no-fork
// device resolved to kUnexecutable even though the NCP route could start it).
#include "exec_route.h"

#include "caps.h"
#include "elf.h"
#include "exec_shebang.h"
#include "exec_so.h"

void ApplyLauncherDefaults(const std::string& entry, std::vector<std::string>& env) {
    if (entry == "iec_git_main") {
        // Git checks inode identity and retries by copying only if link() fails.
        for (auto& item : env) {
            if (item.rfind("IEC_SHIM_LINK_STRICT=", 0) == 0) {
                item = "IEC_SHIM_LINK_STRICT=1";
                return;
            }
        }
        env.emplace_back("IEC_SHIM_LINK_STRICT=1");
    } else if (entry == "iec_node_main" || entry == "iec_npm_main" ||
               entry == "iec_npx_main" || entry == "iec_pnpm_main") {
        // MCP clients can pass a minimal environment without NativeRuntime's flag.
        for (const auto& item : env) {
            if (item.rfind("IEC_NODE_JITLESS=", 0) == 0 ||
                item.rfind("BSH_NODE_JITLESS=", 0) == 0) return;
        }
        env.emplace_back("IEC_NODE_JITLESS=on");
    }
}

LaunchKind ResolveKind(const std::string& path) {
#if defined(__OHOS__)
    return ResolveKindForHost(path, {HOST_ARCH, true});
#else
    return ResolveKindForHost(path, {HOST_ARCH, false});
#endif
}

LaunchKind ResolveKindForHost(const std::string& path, ExecHost host) {
    const HostCapabilities& caps = Caps();

    if (caps.fork == 1 && ReadShebang(path))  return LaunchKind::kShebang;
    // A launcher is not an executable image: it is a text file naming a .so and an
    // entry point. Recognising it therefore must not depend on fork -- the native
    // child process route loads the same launcher (SpawnNcp handles kSo too), so
    // gating this on fork made every command on a no-fork device resolve to
    // kUnexecutable while an NCP route was available.
    if (IsSoLauncher(path)) return LaunchKind::kSo;
    // A file with a .iecso next to it is a dual-form command: its ELF is only a
    // front door for programs that execve() it, and the service must start the .so
    // the sidecar names. If the sidecar exists but does not parse, refuse instead of
    // routing to the ELF -- otherwise the ELF stub would ask the service again and
    // the two would keep starting each other.
    if (HasSoSidecar(path)) return LaunchKind::kUnexecutable;

    const uint16_t machine = ElfMachine(path);
    // An executable mapping does not imply Linux ABI compatibility. On the
    // ARM64 HAP only QEMU supplies the guest address space and interpreter
    // prefix. Never try the native loader (or execve) first, even for a
    // static binary without IEC_LINUX_ROOT.
    if (host.ohos && host.machine == EM_AARCH64 && machine == EM_AARCH64) {
        return LaunchKind::kQemu_aarch64;
    }

    // An executable bit that exists only in <path>.IEC_CHMOD is not visible to
    // execve(): the kernel will still see the old mode and fail. Route such a
    // file through a loader that does not ask the kernel about the bit.
    if (machine == host.machine && caps.fork == 1) {
        if (caps.exec == 2 && !EmulatedExecutable(path)) return LaunchKind::kExec;
        if (caps.jit > 0) return LaunchKind::kLoader;
    }

    if (machine == EM_AARCH64) return LaunchKind::kQemu_aarch64;
    if (machine == EM_X86_64) return LaunchKind::kQemu_x86_64;
    return LaunchKind::kUnexecutable;
}
