// grep_entry.c — IEC 入口封装：导出 iec_grep_main / iec_egrep_main / iec_fgrep_main。
//
// GNU grep 3.8+ 的 egrep/fgrep 默认是会打印弃用告警的 shell wrapper；在 IEC 下
// 直接通过薄 C 入口把 -E/-F 插到 argv[1] 后转调 gnu_grep_main，避免额外拉起
// 子 shell 且不污染 stderr。
#include <stdlib.h>
#include <string.h>

extern char* __progname;
extern int gnu_grep_main(int argc, char** argv);

static void sync_progname(char* arg0, const char* fallback) {
    char* name = (arg0 != NULL && arg0[0] != '\0') ? arg0 : (char*)fallback;
    const char* slash = strrchr(name, '/');
    __progname = (char*)(slash != NULL ? slash + 1 : name);
}

static int run_with_mode(int argc, char** argv, char* mode_flag, const char* fallback) {
    int n = argc > 0 ? argc : 1;
    char** nargv = (char**)malloc((size_t)(n + 2) * sizeof(char*));
    if (nargv == NULL) return 2;
    nargv[0] = (argc > 0 && argv[0] != NULL) ? argv[0] : (char*)fallback;
    sync_progname(nargv[0], fallback);
    nargv[1] = mode_flag;
    for (int i = 1; i < argc; i++) nargv[i + 1] = argv[i];
    nargv[n + 1] = NULL;
    int rc = gnu_grep_main(n + 1, nargv);
    free(nargv);
    return rc;
}

int iec_grep_main(int argc, char** argv) {
    sync_progname(argc > 0 ? argv[0] : NULL, "grep");
    return gnu_grep_main(argc, argv);
}

int iec_egrep_main(int argc, char** argv) {
    return run_with_mode(argc, argv, (char*)"-E", "egrep");
}

int iec_fgrep_main(int argc, char** argv) {
    return run_with_mode(argc, argv, (char*)"-F", "fgrep");
}
