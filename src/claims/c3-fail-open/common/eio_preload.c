#define _GNU_SOURCE
#include <dlfcn.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef RTLD_NEXT
#define RTLD_NEXT ((void *)-1l)
#endif

static const char *mark(void) {
    const char *m = getenv("EIO_MARK");
    return (m && *m) ? m : "POISON";
}
static long env_long(const char *k) {
    const char *v = getenv(k);
    return v ? atol(v) : 0;
}
static int basename_is_mark(const char *path) {
    if (!path) return 0;
    const char *b = strrchr(path, '/');
    b = b ? b + 1 : path;
    return strcmp(b, mark()) == 0;
}

#define MAXFD 65536
static char     poisoned_fd[MAXFD];
static long     bytes_read[MAXFD];
#define MAXDIR 256
static void    *poison_dirp[MAXDIR];
static long     dir_entries[MAXDIR];

static void mark_dir(void *dirp) {
    for (int i = 0; i < MAXDIR; i++)
        if (poison_dirp[i] == NULL) { poison_dirp[i] = dirp; dir_entries[i] = 0; return; }
}
static int dir_slot(void *dirp) {
    for (int i = 0; i < MAXDIR; i++) if (poison_dirp[i] == dirp) return i;
    return -1;
}

#define REAL(name) ((typeof(&name))dlsym(RTLD_NEXT, #name))

static void tag_fd(int fd, const char *path) {
    if (fd >= 0 && fd < MAXFD) { poisoned_fd[fd] = basename_is_mark(path); bytes_read[fd] = 0; }
}
int open(const char *path, int flags, ...) {
    mode_t m = 0; va_list ap; va_start(ap, flags); m = va_arg(ap, int); va_end(ap);
    int fd = REAL(open)(path, flags, m);
    tag_fd(fd, path); return fd;
}
int open64(const char *path, int flags, ...) {
    mode_t m = 0; va_list ap; va_start(ap, flags); m = va_arg(ap, int); va_end(ap);
    int (*real)(const char *, int, ...) = (void *)dlsym(RTLD_NEXT, "open64");
    int fd = real(path, flags, m); tag_fd(fd, path); return fd;
}
int openat(int dfd, const char *path, int flags, ...) {
    mode_t m = 0; va_list ap; va_start(ap, flags); m = va_arg(ap, int); va_end(ap);
    int (*real)(int, const char *, int, ...) = (void *)dlsym(RTLD_NEXT, "openat");
    int fd = real(dfd, path, flags, m); tag_fd(fd, path); return fd;
}
int close(int fd) {
    if (fd >= 0 && fd < MAXFD) { poisoned_fd[fd] = 0; bytes_read[fd] = 0; }
    return REAL(close)(fd);
}

ssize_t read(int fd, void *buf, size_t n) {
    if (fd >= 0 && fd < MAXFD && poisoned_fd[fd] && bytes_read[fd] >= env_long("EIO_AFTER")) {
        errno = EIO; return -1;
    }
    ssize_t r = REAL(read)(fd, buf, n);
    if (r > 0 && fd >= 0 && fd < MAXFD && poisoned_fd[fd]) bytes_read[fd] += r;
    return r;
}
ssize_t pread(int fd, void *buf, size_t n, off_t off) {
    if (fd >= 0 && fd < MAXFD && poisoned_fd[fd]) { errno = EIO; return -1; }
    return REAL(pread)(fd, buf, n, off);
}
ssize_t pread64(int fd, void *buf, size_t n, off64_t off) {
    if (fd >= 0 && fd < MAXFD && poisoned_fd[fd]) { errno = EIO; return -1; }
    ssize_t (*real)(int, void *, size_t, off64_t) = (void *)dlsym(RTLD_NEXT, "pread64");
    return real(fd, buf, n, off);
}

DIR *opendir(const char *path) {
    DIR *d = REAL(opendir)(path);
    if (d && basename_is_mark(path)) mark_dir(d);
    return d;
}
static struct dirent *readdir_common(DIR *dirp, void *(*real)(DIR *)) {
    int s = dir_slot(dirp);
    if (s >= 0 && dir_entries[s] >= env_long("EIO_ENTRIES")) { errno = EIO; return NULL; }
    struct dirent *e = real(dirp);
    if (e && s >= 0) dir_entries[s]++;
    return e;
}
struct dirent *readdir(DIR *dirp) {
    return readdir_common(dirp, (void *(*)(DIR *))dlsym(RTLD_NEXT, "readdir"));
}
struct dirent64 *readdir64(DIR *dirp) {
    return (struct dirent64 *)readdir_common(dirp, (void *(*)(DIR *))dlsym(RTLD_NEXT, "readdir64"));
}
int closedir(DIR *dirp) {
    int s = dir_slot(dirp);
    if (s >= 0) poison_dirp[s] = NULL;
    return REAL(closedir)(dirp);
}

int stat(const char *path, struct stat *st) {
    if (basename_is_mark(path)) { errno = EIO; return -1; }
    return REAL(stat)(path, st);
}
int lstat(const char *path, struct stat *st) {
    if (basename_is_mark(path)) { errno = EIO; return -1; }
    return REAL(lstat)(path, st);
}
int fstatat(int dfd, const char *path, struct stat *st, int flags) {
    if (basename_is_mark(path)) { errno = EIO; return -1; }
    return REAL(fstatat)(dfd, path, st, flags);
}
int __fxstatat(int ver, int dfd, const char *path, struct stat *st, int flags) {
    if (basename_is_mark(path)) { errno = EIO; return -1; }
    int (*real)(int, int, const char *, struct stat *, int) = (void *)dlsym(RTLD_NEXT, "__fxstatat");
    return real(ver, dfd, path, st, flags);
}
int statx(int dfd, const char *path, int flags, unsigned mask, struct statx *stx) {
    if (basename_is_mark(path)) { errno = EIO; return -1; }
    int (*real)(int, const char *, int, unsigned, struct statx *) = (void *)dlsym(RTLD_NEXT, "statx");
    return real(dfd, path, flags, mask, stx);
}
int stat64(const char *path, struct stat64 *st) {
    if (basename_is_mark(path)) { errno = EIO; return -1; }
    int (*real)(const char *, struct stat64 *) = (void *)dlsym(RTLD_NEXT, "stat64");
    return real(path, st);
}
int lstat64(const char *path, struct stat64 *st) {
    if (basename_is_mark(path)) { errno = EIO; return -1; }
    int (*real)(const char *, struct stat64 *) = (void *)dlsym(RTLD_NEXT, "lstat64");
    return real(path, st);
}
int fstatat64(int dfd, const char *path, struct stat64 *st, int flags) {
    if (basename_is_mark(path)) { errno = EIO; return -1; }
    int (*real)(int, const char *, struct stat64 *, int) = (void *)dlsym(RTLD_NEXT, "fstatat64");
    return real(dfd, path, st, flags);
}
int __xstat64(int ver, const char *path, struct stat64 *st) {
    if (basename_is_mark(path)) { errno = EIO; return -1; }
    int (*real)(int, const char *, struct stat64 *) = (void *)dlsym(RTLD_NEXT, "__xstat64");
    return real(ver, path, st);
}
int __lxstat64(int ver, const char *path, struct stat64 *st) {
    if (basename_is_mark(path)) { errno = EIO; return -1; }
    int (*real)(int, const char *, struct stat64 *) = (void *)dlsym(RTLD_NEXT, "__lxstat64");
    return real(ver, path, st);
}
int __fxstatat64(int ver, int dfd, const char *path, struct stat64 *st, int flags) {
    if (basename_is_mark(path)) { errno = EIO; return -1; }
    int (*real)(int, int, const char *, struct stat64 *, int) = (void *)dlsym(RTLD_NEXT, "__fxstatat64");
    return real(ver, dfd, path, st, flags);
}
