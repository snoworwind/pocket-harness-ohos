// misc/account.c — synthetic passwd entries for the sandbox.
//
// OpenSSH looks up the local uid before reading ~/.ssh/config and keys.
// The app uid has no system passwd record. Expose just this uid, its stable
// HOME and the IEC shell. Identity changes are forbidden by the sandbox.
#include <pwd.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "constant.h"

#define IEC_SSH_DEFAULT_USER "user"
#define IEC_SSH_SHELL "sh"

static const char* IecUserName(void) {
    const char* u = getenv("IEC_SSH_USER");
    return (u && *u) ? u : IEC_SSH_DEFAULT_USER;
}

static const char* IecHomeDir(void) {
    const char* h = getenv("HOME");
    return (h && *h) ? h : IEC_DEFAULT_HOME;
}

static struct passwd* IecFillPasswd(struct passwd* pw) {
    pw->pw_name   = (char*)IecUserName();
    pw->pw_passwd = (char*)"x";
    pw->pw_uid    = getuid();
    pw->pw_gid    = getgid();
    pw->pw_gecos  = (char*)"";
    pw->pw_dir    = (char*)IecHomeDir();
    pw->pw_shell  = (char*)IEC_SSH_SHELL;
    return pw;
}

struct passwd* getpwuid(uid_t uid) {
    static struct passwd pw;
    if (uid != getuid()) return NULL;
    return IecFillPasswd(&pw);
}

struct passwd* getpwnam(const char* name) {
    static struct passwd pw;
    if (strcmp(name, IecUserName()) != 0) return NULL;
    return IecFillPasswd(&pw);
}

int seteuid(uid_t uid) { return (uid == geteuid()) ? 0 : -1; }
int setegid(gid_t gid) { return (gid == getegid()) ? 0 : -1; }
