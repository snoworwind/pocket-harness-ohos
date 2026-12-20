/* Host types only. QEMU owns guest pointers and byte-order conversion. */
#ifndef IEC_GUEST_H
#define IEC_GUEST_H
#include <sys/stat.h>
#include <unistd.h>

/* Linux UAPI values, also used when the host SDK lacks statx. */
enum { IEC_STATX_BASIC = 0x7ff, IEC_STATX_SYNC = 0x6000 };

extern char iec_guest_root[];
extern char iec_link_root[];
extern int iec_map_root_owner;
char *iec_fs_realpath(const char *, char *);
int iec_fs_fstat(int, struct stat *);
int iec_guest_fstatat(int, const char *, struct stat *, int);
int iec_fs_fchmod(int, mode_t);
int iec_guest_fchmodat(int, const char *, mode_t);
int iec_fs_faccessat(int, const char *, int, int);
int iec_guest_symlinkat(const char *, int, const char *);
ssize_t iec_fs_readlinkat(int, const char *, char *, size_t);
int iec_fs_unlinkat(int, const char *, int);
int iec_fs_renameat(int, const char *, int, const char *);
int iec_fs_linkat(int, const char *, int, const char *, int);
int iec_fs_utimensat(int, const char *, const struct timespec [2], int);
int iec_guest_mkdirat(int, const char *, mode_t);
int iec_guest_chdir(const char *);
int iec_guest_dirent(char *, unsigned char *);
int iec_guest_access(int, const char *, int, int);
int iec_guest_fchownat(int, const char *, uid_t, gid_t, int);
const char *iec_guest_open_path(int, const char *, int, char *);
int iec_guest_ioctl(int, unsigned long, void *, size_t, int *);
void iec_guest_foreground(void);
int iec_guest_eof(int);
#endif
