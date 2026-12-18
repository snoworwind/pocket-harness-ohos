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
#include "budget.h"
#include "grants.h"
#include "inspect.h"
#include "network/wasm_net.h"
#include "proposals/proposals.h"

#define MAX_MODULE_BYTES (64 * 1024 * 1024)
#define MAX_VALUES 128
static uint32_t module_limit = MAX_MODULE_BYTES;

typedef struct {
    Budget budget;
    WasmProposals proposals;
    WasmNet net;
    enum Inspection mode;
    const char *invoke;
    const char **dirs, **env;
    uint32_t ndirs, nenv;
} Options;

static void usage(FILE *out)
{
    fputs("Usage: wasm [options] [--] module.wasm [args...]\n"
          "  --inspect | --features | --imports | --exports | --validate   Load only, never run\n"
          "  --dir=PATH | --dir-rw=PATH | --dir-ro=PATH     Grant directory access\n"
          "  --mapdir=/guest::host | --mapdir-ro=/guest::host\n"
          "  --env=KEY=VALUE  Pass one environment entry (repeatable)\n"
          "  --invoke NAME    Call a numeric export instead of _start\n"
          "  --link=NAME=FILE | --threads=1..8 | --allow-net=HOST:PORT (pocket_net_v1 TCP)\n"
          "  --timeout=30s | --timeout=250ms   Exit 124 on deadline\n"
          "  --fuel=N         Interpreter dispatch budget, including initialization\n"
          "  --max-output=1M  WASI fd_write/pwrite requested bytes, all descriptors\n"
          "  --stack-size=512K (64K..16M)  --max-memory=256M (64K multiples)\n"
          "  --max-module=64M (up to 80M)  --stats  --trace (traps)\n"
          "  --help, --version\n"
          "Options stop at the module. No directories, environment or network by default.\n",
          out);
}

/* WAMR may modify the bytecode and reference it until unload. */
uint8_t *read_module(const char *path, uint32_t *size)
{
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    struct stat st;
    uint8_t *buf = NULL;
    if (fd < 0 || fstat(fd, &st) != 0) {
        fprintf(stderr, "wasm: %s: %s\n", path, strerror(errno));
        goto done;
    }
    if (!S_ISREG(st.st_mode) || st.st_size < 8 || st.st_size > module_limit) {
        fprintf(stderr, "wasm: %s: expected a regular Wasm file (8 bytes to %.6g MiB)\n",
                path, module_limit / 1048576.0);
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
static bool check_imports(wasm_module_t module, const Options *opts)
{
    int32_t count = wasm_runtime_get_import_count(module);
    if (count < 0) {
        fputs("wasm: cannot inspect imports\n", stderr);
        return false;
    }
    for (int32_t i = 0; i < count; i++) {
        wasm_import_t item = {0};
        wasm_runtime_get_import_type(module, i, &item);
        if (item.kind == WASM_IMPORT_EXPORT_KIND_FUNC && item.linked &&
            wasm_func_type_get_result_count(item.u.func_type) > 1) {
            fputs("wasm: native imports cannot have multiple results\n", stderr);
            return false;
        }
        if (proposals_allows(&opts->proposals, &item)) continue;
        if (opts->net.count && item.kind == WASM_IMPORT_EXPORT_KIND_FUNC && item.linked &&
            wasm_net_import(item.module_name, item.name) &&
            wasm_func_type_get_result_count(item.u.func_type) == 1) continue;
        if (item.kind != WASM_IMPORT_EXPORT_KIND_FUNC || !item.linked ||
            (strcmp(item.module_name, "wasi_snapshot_preview1") != 0 &&
             strcmp(item.module_name, "wasi_unstable") != 0)) {
            fputs("wasm: unsupported import: ", stderr);
            print_name(stderr, item.module_name);
            fputc('.', stderr);
            print_name(stderr, item.name);
            fputc('\n', stderr);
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

static int execute(wasm_module_inst_t inst, const Options *opts, int argc, char **argv)
{
    const char *name = opts->invoke;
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
        if (env && opts->budget.trace) {
            uint32_t n = wasm_runtime_get_call_stack_buf_size(env);
            char *stack = n && n <= 65536 ? malloc(n) : NULL;
            if (stack && wasm_runtime_dump_call_stack_to_buf(env, stack, n)) fputs(stack, stderr);
            free(stack);
        }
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

static int run(Options *opts, int argc, char **argv)
{
    module_limit = opts->budget.module_bytes;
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
    WasmGrants grants = {0};
    wasm_module_t module = NULL;
    if (!wasm_net_register(&opts->net) || !proposals_prepare(&opts->proposals)) goto cleanup;
    module = wasm_runtime_load(bytes, size, error, sizeof(error));
    if (!module) {
        fprintf(stderr, "wasm: %s: %s\n", argv[0], error);
    } else if (opts->mode != RUN) {
        status = describe_module(module, opts->mode, size);
    } else if (proposals_check(&opts->proposals, module) && check_imports(module, opts) &&
               wasm_grants_prepare(&grants, opts->dirs, opts->ndirs)) {
        wasm_grants_set_wasi_args(&grants, module, opts->env, opts->nenv, argv, argc);
        InstantiationArgs limits = { .default_stack_size = opts->budget.stack_bytes,
                                     .max_memory_pages = opts->budget.memory_pages };
        wasm_module_inst_t inst = wasm_runtime_instantiate_ex(module, &limits, error, sizeof(error));
        if (inst) {
            status = execute(inst, opts, argc - 1, argv + 1);
            proposals_finish(&opts->proposals, inst);
            if (opts->budget.stats) {
                wasm_memory_inst_t mem = wasm_runtime_get_default_memory(inst);
                uint64_t bytes_used = mem ? (uint64_t)wasm_memory_get_cur_page_count(mem) *
                                           wasm_memory_get_bytes_per_page(mem) : 0;
                fprintf(stderr, "wasm: module=%u linear-memory=%" PRIu64 "\n", size, bytes_used);
            }
            wasm_runtime_deinstantiate(inst);
        } else {
            fprintf(stderr, "wasm: %s: %s\n", argv[0], error);
        }
    }
cleanup:
    if (module) wasm_runtime_unload(module);
    wasm_grants_destroy(&grants);
    wasm_runtime_destroy();
    proposals_release(&opts->proposals);
    wasm_net_destroy(&opts->net);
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
    Options opts = { .dirs = options, .env = options + argc,
        .budget = { .memory_pages = IEC_WASM_MAX_PAGES, .module_bytes = MAX_MODULE_BYTES,
                    .stack_bytes = 512 * 1024 } };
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
        } else if (wasm_grant_option(arg)) {
            opts.dirs[opts.ndirs++] = arg;
        } else if (!strncmp(arg, "--env=", 6) && arg[6] && arg[6] != '=' && strchr(arg + 6, '=')) {
            opts.env[opts.nenv++] = arg + 6;
        } else if (!strcmp(arg, "--invoke") && !opts.invoke && i + 1 < argc && argv[i + 1][0]) {
            opts.invoke = argv[++i];
        } else {
            if (opts.mode == RUN) {
                if (!strcmp(arg, "--inspect")) opts.mode = INSPECT;
                else if (!strcmp(arg, "--imports")) opts.mode = IMPORTS;
                else if (!strcmp(arg, "--exports")) opts.mode = EXPORTS;
                else if (!strcmp(arg, "--features")) opts.mode = FEATURES;
                else if (!strcmp(arg, "--validate")) opts.mode = VALIDATE;
                if (opts.mode != RUN) continue;
            }
            int handled = budget_option(&opts.budget, arg);
            if (!handled) handled = proposals_parse(&opts.proposals, arg);
            if (!handled && !strncmp(arg, "--allow-net=", 12))
                handled = wasm_net_grant(&opts.net, arg + 12) ? 1 : -1;
            if (handled != 1) {
                fprintf(stderr, "wasm: unknown or invalid option: %s\n", arg);
                goto done;
            }
        }
    }
    if (i >= argc || (opts.mode != RUN && (opts.invoke || i + 1 != argc || opts.ndirs ||
        opts.nenv || opts.net.count || opts.proposals.threads || opts.proposals.count)) ||
        ((opts.net.count || opts.budget.trace) && (opts.proposals.threads || opts.proposals.count))) {
        usage(stderr);
        goto done;
    }
    Deadline timer = {0};
    if (!budget_start(&opts.budget, &timer)) {
        fputs("wasm: failed to initialize execution limits\n", stderr);
        goto done;
    }
    status = run(&opts, argc - i, argv + i);
    budget_finish(&opts.budget, &timer);
done:
    free(options);
    return status;
}
