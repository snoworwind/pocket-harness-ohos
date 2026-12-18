/* IEC command for standalone wasm32 modules and WASI Preview 1 programs. */
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "wasm_export.h"

#define MAX_MODULE_BYTES (64 * 1024 * 1024)
#define MAX_VALUES 128

static void usage(FILE *out)
{
    fputs("Usage: wasm [options] [--] module.wasm [args...]\n"
          "  --dir=PATH       Allow read/write access to PATH (repeatable)\n"
          "  --env=KEY=VALUE  Pass one environment entry (repeatable)\n"
          "  --invoke NAME    Call a numeric export instead of _start\n"
          "  --help, --version\n"
          "No directories or environment by default. No network support.\n"
          "Options stop at the module. Limits: 64 MiB file, 256 MiB linear memory.\n",
          out);
}

/* WAMR may modify the bytecode and reference it until unload. */
static uint8_t *read_module(const char *path, uint32_t *size)
{
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    struct stat st;
    uint8_t *buf = NULL;
    if (fd < 0 || fstat(fd, &st) != 0) {
        fprintf(stderr, "wasm: %s: %s\n", path, strerror(errno));
        goto done;
    }
    if (!S_ISREG(st.st_mode) || st.st_size < 8 || st.st_size > MAX_MODULE_BYTES) {
        fprintf(stderr, "wasm: %s: expected a regular Wasm file (8 bytes to 64 MiB)\n", path);
        goto done;
    }
    *size = (uint32_t)st.st_size;
    buf = malloc(*size);
    if (!buf) {
        fputs("wasm: out of memory\n", stderr);
        goto done;
    }
    for (uint32_t pos = 0; pos < *size;) {
        ssize_t n = read(fd, buf + pos, *size - pos);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            fprintf(stderr, "wasm: %s: %s\n", path, n < 0 ? strerror(errno) : "unexpected EOF");
            free(buf);
            buf = NULL;
            break;
        }
        pos += (uint32_t)n;
    }
done:
    if (fd >= 0) close(fd);
    return buf;
}

/* WAMR normally permits unresolved imports until first use. Reject them
 * before instantiation, which can itself execute a Wasm start section. */
static bool check_imports(wasm_module_t module)
{
    int32_t count = wasm_runtime_get_import_count(module);
    if (count < 0) {
        fputs("wasm: cannot inspect imports\n", stderr);
        return false;
    }
    for (int32_t i = 0; i < count; i++) {
        wasm_import_t item = {0};
        wasm_runtime_get_import_type(module, i, &item);
        if (item.kind != WASM_IMPORT_EXPORT_KIND_FUNC || !item.linked ||
            (strcmp(item.module_name, "wasi_snapshot_preview1") != 0 &&
             strcmp(item.module_name, "wasi_unstable") != 0)) {
            fprintf(stderr, "wasm: unsupported import: %.128s.%.128s\n", item.module_name, item.name);
            return false;
        }
    }
    return true;
}

static bool parse_number(const char *str, wasm_valkind_t type, wasm_val_t *val)
{
    char *end;
    val->kind = type;
    errno = 0;
    switch (type) {
        case WASM_I32:
        case WASM_I64: {
            intmax_t n = strtoimax(str, &end, 10);
            if (type == WASM_I32) {
                if (n < INT32_MIN || n > INT32_MAX) return false;
                val->of.i32 = (int32_t)n;
            } else {
                val->of.i64 = (int64_t)n;
            }
            break;
        }
        case WASM_F32: val->of.f32 = strtof(str, &end); break;
        case WASM_F64: val->of.f64 = strtod(str, &end); break;
        default: return false;
    }
    return end != str && !*end && errno != ERANGE;
}

static int execute(wasm_module_inst_t inst, const char *name, int argc, char **argv)
{
    const char *entry = name ? name : "_start";
    wasm_function_inst_t func = wasm_runtime_lookup_function(inst, entry);
    if (!func) {
        fprintf(stderr, "wasm: no exported function '%s'%s\n", entry,
                name ? "" : "; use --invoke NAME for a library");
        return 1;
    }
    uint32_t nargs = wasm_func_get_param_count(func, inst);
    uint32_t nresults = wasm_func_get_result_count(func, inst);
    if (!name && (nargs || nresults)) {
        fputs("wasm: _start must have no parameters or results\n", stderr);
        return 1;
    }
    if (name && nargs != (uint32_t)argc) {
        fprintf(stderr, "wasm: %s expects %" PRIu32 " arguments, got %d\n", entry, nargs, argc);
        return 2;
    }
    if (nargs > MAX_VALUES || nresults > MAX_VALUES) {
        fprintf(stderr, "wasm: at most %d parameters or results supported\n", MAX_VALUES);
        return 2;
    }
    wasm_valkind_t types[MAX_VALUES];
    wasm_val_t args[MAX_VALUES], results[MAX_VALUES];
    wasm_func_get_param_types(func, inst, types);
    for (uint32_t i = 0; i < nargs; i++) {
        if (!parse_number(argv[i], types[i], &args[i])) {
            fprintf(stderr, "wasm: invalid numeric argument %" PRIu32 " for %s\n", i + 1, entry);
            return 2;
        }
    }
    wasm_func_get_result_types(func, inst, types);
    for (uint32_t i = 0; i < nresults; i++) {
        if (types[i] > WASM_F64) {
            fputs("wasm: only i32, i64, f32 and f64 results are supported\n", stderr);
            return 2;
        }
    }
    wasm_exec_env_t env = wasm_runtime_get_exec_env_singleton(inst);
    if (!env || !wasm_runtime_call_wasm_a(env, func, nresults, results, nargs, args)) {
        const char *error = wasm_runtime_get_exception(inst);
        /* proc_exit unwinds the interpreter like a trap, even for exit(0). */
        if (error && strcmp(error, "Exception: wasi proc exit") == 0)
            return (int)(wasm_runtime_get_wasi_exit_code(inst) & 255);
        fprintf(stderr, "wasm: %s: %s\n", entry, error ? error : "execution failed");
        return 1;
    }
    for (uint32_t i = 0; i < nresults; i++) {
        if (i) putchar(' ');
        switch (types[i]) {
            case WASM_I32: printf("%" PRId32, results[i].of.i32); break;
            case WASM_I64: printf("%" PRId64, results[i].of.i64); break;
            case WASM_F32: printf("%.9g", results[i].of.f32); break;
            case WASM_F64: printf("%.17g", results[i].of.f64); break;
        }
    }
    if (nresults) putchar('\n');
    return 0;
}

static int run(const char *invoke, int argc, char **argv, const char **dirs,
               uint32_t ndirs, const char **env, uint32_t nenv)
{
    uint32_t size;
    uint8_t *bytes = read_module(argv[0], &size);
    if (!bytes) return 1;
    if (!wasm_runtime_init()) {
        fputs("wasm: WAMR initialization failed\n", stderr);
        free(bytes);
        return 1;
    }
    /* WAMR logs warnings to stdout, which belongs to the guest (binary pipes). */
    wasm_runtime_set_log_level(WASM_LOG_LEVEL_FATAL);
    int status = 1;
    char error[512] = {0};
    wasm_module_t module = wasm_runtime_load(bytes, size, error, sizeof(error));
    if (!module) {
        fprintf(stderr, "wasm: %s: %s\n", argv[0], error);
    } else if (check_imports(module)) {
        wasm_runtime_set_wasi_args(module, dirs, ndirs, NULL, 0, env, nenv, argv, argc);
        InstantiationArgs limits = { .default_stack_size = 512 * 1024,
                                     .max_memory_pages = IEC_WASM_MAX_PAGES };
        wasm_module_inst_t inst = wasm_runtime_instantiate_ex(module, &limits, error, sizeof(error));
        if (inst) {
            status = execute(inst, invoke, argc - 1, argv + 1);
            wasm_runtime_deinstantiate(inst);
        } else {
            fprintf(stderr, "wasm: %s: %s\n", argv[0], error);
        }
    }
    if (module) wasm_runtime_unload(module);
    wasm_runtime_destroy();
    free(bytes);
    return status;
}

__attribute__((visibility("default")))
int iec_wasm_main(int argc, char **argv)
{
    /* Options stop at the file name. In particular, untrusted guest arguments
     * after it must never be reinterpreted as directory or environment grants. */
    const char **options = calloc((size_t)argc, 2 * sizeof(*options));
    if (!options) {
        fputs("wasm: out of memory\n", stderr);
        return 1;
    }
    const char **dirs = options, **env = options + argc;
    const char *invoke = NULL;
    uint32_t ndirs = 0, nenv = 0;
    int status = 2, i = 1;
    for (; i < argc && argv[i][0] == '-'; i++) {
        const char *arg = argv[i];
        if (!strcmp(arg, "--")) {
            i++;
            break;
        } else if (!strcmp(arg, "--help") || !strcmp(arg, "-h")) {
            usage(stdout);
            status = 0;
            goto done;
        } else if (!strcmp(arg, "--version")) {
            uint32_t major, minor, patch;
            wasm_runtime_get_version(&major, &minor, &patch);
            printf("wasm (WAMR %u.%u.%u, interpreter, WASI Preview 1)\n", major, minor, patch);
            status = 0;
            goto done;
        } else if (!strncmp(arg, "--dir=", 6) && arg[6]) {
            dirs[ndirs++] = arg + 6;
        } else if (!strncmp(arg, "--env=", 6) && arg[6] && arg[6] != '=' && strchr(arg + 6, '=')) {
            env[nenv++] = arg + 6;
        } else if (!strcmp(arg, "--invoke") && !invoke && i + 1 < argc && argv[i + 1][0]) {
            invoke = argv[++i];
        } else {
            fprintf(stderr, "wasm: unknown or invalid option: %s\n", arg);
            goto done;
        }
    }
    if (i >= argc) {
        usage(stderr);
        goto done;
    }
    status = run(invoke, argc - i, argv + i, dirs, ndirs, env, nenv);
done:
    free(options);
    return status;
}
