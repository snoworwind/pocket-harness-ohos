// bridge.go — start the runtime's command launchers without execve.
//
// HarmonyOS denies execve() of ELF files in every path the app can see, so Go's
// os/exec cannot start <sysroot>/bin/git. IEC's own command objects ask the exec
// service over a Unix socket instead; this package does the same from gh:
//
//   * fork() in C (the child runs only C code; see iec_fork_exec.c),
//   * the child calls the linked exec shim, sends the request and becomes the
//     stand-in for the program the service started,
//   * the parent keeps an ordinary child pid, so os.Process.Wait works and
//     stdout/stderr flow through ordinary pipes.
package ghohos

/*
#include <stdlib.h>
#include <sys/types.h>
pid_t iec_fork_exec(const char *file, char **argv, char **envp, const char *cwd,
                    int in_fd, int out_fd, int err_fd);
*/
import "C"

import (
	"bytes"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"unsafe"
)

// IsLauncher reports whether path is one of the runtime's command entry points.
func IsLauncher(path string) bool {
	root := strings.TrimRight(os.Getenv("IEC_SYSROOT"), "/")
	if root == "" {
		return false
	}
	clean := filepath.Clean(path)
	if strings.HasPrefix(clean, root+"/bin/") {
		return true
	}
	if strings.HasPrefix(clean, "/bin/") {
		if fi, err := os.Stat(filepath.Join(root, clean)); err == nil && !fi.IsDir() {
			return true
		}
	}
	return false
}

// Executable returns the runtime launcher path for gh instead of os.Executable().
// libghcmd.so is dlopen'd inside the host appspawn process without execve, so
// /proc/self/exe resolves to /system/bin/appspawn and `gh auth setup-git` would
// otherwise write appspawn into ~/.gitconfig.
//
// When running under an IEC runtime (IEC_SYSROOT set and <IEC_SYSROOT>/bin/<fallback>
// exists), return the stable virtual path "/bin/<fallback>" rather than the versioned
// files/runtime-<ver>/bin/<fallback> path so ~/.gitconfig survives runtime upgrades;
// the exec service maps /bin/<fallback> to the active IEC_SYSROOT on each launch.
func Executable(fallback string) string {
	if fallback == "" {
		fallback = "gh"
	}
	root := strings.TrimRight(os.Getenv("IEC_SYSROOT"), "/")
	hasSysrootBin := false
	sysrootBin := ""
	if root != "" {
		sysrootBin = filepath.Join(root, "bin", fallback)
		if fi, err := os.Stat(sysrootBin); err == nil && !fi.IsDir() {
			hasSysrootBin = true
		}
	}
	virtualBin := "/bin/" + fallback

	if len(os.Args) > 0 && os.Args[0] != "" {
		arg0 := os.Args[0]
		if filepath.IsAbs(arg0) || strings.ContainsRune(arg0, os.PathSeparator) {
			candidate := filepath.Clean(arg0)
			if !filepath.IsAbs(candidate) {
				if abs, err := filepath.Abs(candidate); err == nil {
					candidate = abs
				}
			}
			if filepath.Base(candidate) == fallback {
				if hasSysrootBin && (candidate == sysrootBin || candidate == virtualBin) {
					return virtualBin
				}
				if fi, err := os.Stat(candidate); err == nil && !fi.IsDir() {
					return candidate
				}
			}
		}
	}
	if hasSysrootBin {
		return virtualBin
	}
	if p, err := exec.LookPath(fallback); err == nil {
		if abs, err := filepath.Abs(p); err == nil {
			return abs
		}
		return p
	}
	return fallback
}

type state struct {
	wg sync.WaitGroup
}

func cStringArray(values []string) ([]*C.char, func()) {
	arr := make([]*C.char, len(values)+1)
	for i, v := range values {
		arr[i] = C.CString(v)
	}
	return arr, func() {
		for _, p := range arr {
			if p != nil {
				C.free(unsafe.Pointer(p))
			}
		}
	}
}

func cArray(values []*C.char) **C.char {
	return (**C.char)(unsafe.Pointer(&values[0]))
}

// closeChildPipe closes a pipe end installed by exec.Cmd.*Pipe: the forked child
// holds the dup, so the parent's copy has to go or the reader never sees EOF.
func closeChildPipe(v any) {
	f, ok := v.(*os.File)
	if !ok {
		return
	}
	st, err := f.Stat()
	if err != nil {
		return
	}
	if st.Mode()&os.ModeNamedPipe != 0 {
		f.Close()
	}
}

// Start forks a child that asks the exec service to start cmd.Path with cmd.Args.
func Start(cmd *exec.Cmd) error {
	if cmd.Path == "" {
		return errors.New("ghohos: empty command path")
	}
	env := cmd.Env
	if env == nil {
		env = os.Environ()
	}
	st := &state{}

	inFd := -1
	switch v := cmd.Stdin.(type) {
	case nil:
	case *os.File:
		inFd = int(v.Fd())
	default:
		pr, pw, err := os.Pipe()
		if err != nil {
			return err
		}
		inFd = int(pr.Fd())
		st.wg.Add(1)
		go func() {
			defer st.wg.Done()
			_, _ = io.Copy(pw, v)
			pw.Close()
		}()
		defer pr.Close()
	}

	outFd := -1
	var stdoutPipe *os.File
	switch v := cmd.Stdout.(type) {
	case nil:
	case *os.File:
		outFd = int(v.Fd())
	default:
		pr, pw, err := os.Pipe()
		if err != nil {
			return err
		}
		outFd = int(pw.Fd())
		stdoutPipe = pw
		st.wg.Add(1)
		go func() {
			defer st.wg.Done()
			_, _ = io.Copy(v, pr)
			pr.Close()
		}()
	}

	errFd := -1
	var stderrPipe *os.File
	switch v := cmd.Stderr.(type) {
	case nil:
	case *os.File:
		errFd = int(v.Fd())
	default:
		pr, pw, err := os.Pipe()
		if err != nil {
			return err
		}
		errFd = int(pw.Fd())
		stderrPipe = pw
		st.wg.Add(1)
		go func() {
			defer st.wg.Done()
			_, _ = io.Copy(v, pr)
			pr.Close()
		}()
	}

	var cwd *C.char
	if cmd.Dir != "" {
		cwd = C.CString(cmd.Dir)
		defer C.free(unsafe.Pointer(cwd))
	}
	file := C.CString(cmd.Path)
	defer C.free(unsafe.Pointer(file))
	argv, freeArgv := cStringArray(cmd.Args)
	defer freeArgv()
	envv, freeEnv := cStringArray(env)
	defer freeEnv()

	pid := C.iec_fork_exec(file, cArray(argv), cArray(envv), cwd,
		C.int(inFd), C.int(outFd), C.int(errFd))

	if stdoutPipe != nil {
		stdoutPipe.Close()
	}
	if stderrPipe != nil {
		stderrPipe.Close()
	}
	closeChildPipe(cmd.Stdin)
	closeChildPipe(cmd.Stdout)
	closeChildPipe(cmd.Stderr)
	if pid < 0 {
		return errors.New("ghohos: cannot start " + cmd.Path)
	}

	cmd.Process, _ = os.FindProcess(int(pid))
	return nil
}

// Wait waits for the stand-in child and records its status on cmd.
func Wait(cmd *exec.Cmd) error {
	if cmd.Process == nil {
		return errors.New("ghohos: command was not started")
	}
	ps, err := cmd.Process.Wait()
	cmd.ProcessState = ps
	if err != nil {
		return err
	}
	if ps == nil || !ps.Success() {
		return &exec.ExitError{ProcessState: ps}
	}
	return nil
}

// Run starts cmd and waits for it. Non-launcher commands use os/exec unchanged.
func Run(cmd *exec.Cmd) error {
	if !IsLauncher(cmd.Path) {
		return cmd.Run()
	}
	if err := Start(cmd); err != nil {
		return err
	}
	return Wait(cmd)
}

// Output is exec.Cmd.Output for a launcher, including Stderr on the returned
// *exec.ExitError (gh builds its user-facing errors from it).
func Output(cmd *exec.Cmd) ([]byte, error) {
	if !IsLauncher(cmd.Path) {
		return cmd.Output()
	}
	var out, errb bytes.Buffer
	if cmd.Stdout == nil {
		cmd.Stdout = &out
	}
	if cmd.Stderr == nil {
		cmd.Stderr = &errb
	}
	err := Run(cmd)
	if ee, ok := err.(*exec.ExitError); ok {
		ee.Stderr = errb.Bytes()
	}
	return out.Bytes(), err
}
