#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <dlfcn.h>

extern int guest_answer(void);

int main(int argc, char **argv)
{
    const char *expected = getenv("EXPECT_ARGV0");
    if (expected && (!argc || strcmp(argv[0], expected))) {
        fprintf(stderr, "expected argv[0] %s, got %s\n", expected, argc ? argv[0] : "(missing)");
        return 83;
    }
    if (guest_answer() != 42) return 80;
    void *lib = dlopen("libguest_plugin.so", RTLD_NOW);
    if (!lib) {
        fprintf(stderr, "%s\n", dlerror());
        return 81;
    }
    const char *(*greeting)(void) = dlsym(lib, "guest_greeting");
    if (!greeting) return 82;
    printf("%s %s\n", greeting(), argc > 1 ? argv[1] : "world");
    dlclose(lib);
    return 37;
}
