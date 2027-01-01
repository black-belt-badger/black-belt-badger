/* Linux only. Test component, never linked into the installed programs. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/openat2.h>
#include <stdint.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/syscall.h>
#include <unistd.h>

static int entry(int parent, const char *name, int flags) {
    if (!*name || strchr(name, '/') || !strcmp(name, ".") || !strcmp(name, "..")) {
        errno = EINVAL;
        return -1;
    }
    struct open_how how = {
        .flags = flags | O_CLOEXEC,
        .resolve = RESOLVE_BENEATH | RESOLVE_NO_XDEV | RESOLVE_NO_SYMLINKS
    };
    return syscall(SYS_openat2, parent, name, &how, sizeof how);
}

/* Inspect with O_PATH before opening for I/O. Never read a FIFO or device. */
int fixture_open(int parent, const char *name, int directory, int journal) {
    int probe = entry(parent, name, O_PATH);
    if (probe < 0) return -1;
    struct stat expected, actual;
    int ok = fstat(probe, &expected) == 0 &&
             expected.st_uid == geteuid() && geteuid() != 0 &&
             (directory ? S_ISDIR(expected.st_mode) :
              S_ISREG(expected.st_mode) && expected.st_nlink == 1) &&
             (expected.st_mode & 07777) == (directory ? 0700 : 0600);
    close(probe);
    if (!ok) { errno = EPERM; return -1; }
    int flags = journal ? O_RDWR | O_APPEND : O_RDONLY;
    int fd = entry(parent, name, flags | O_NONBLOCK | (directory ? O_DIRECTORY : 0));
    if (fd < 0) return -1;
    if (fstat(fd, &actual) != 0 || actual.st_dev != expected.st_dev ||
        actual.st_ino != expected.st_ino || actual.st_mode != expected.st_mode ||
        actual.st_uid != expected.st_uid || actual.st_nlink != expected.st_nlink) {
        close(fd);
        errno = ESTALE;
        return -1;
    }
    return fd;
}

int fixture_lock(int fd, int shared) {
    return flock(fd, (shared ? LOCK_SH : LOCK_EX) | LOCK_NB);
}

int64_t fixture_allocated(int fd) {
    struct stat s;
    if (fstat(fd, &s) < 0) return -1;
    return (int64_t)s.st_blocks * 512;
}

int64_t fixture_available(int fd) {
    struct statvfs v;
    if (fstatvfs(fd, &v) < 0) return -1;
    return (int64_t)v.f_frsize * (int64_t)v.f_bavail;
}

/* Linux has no unlink-by-open-fd. The private domain and the exclusive
   worker lease must remain in force across this last lookup and unlink. */
int fixture_unlink(int parent, const char *name, int pinned, int directory) {
    int fresh = fixture_open(parent, name, directory, 0);
    if (fresh < 0) return -1;
    struct stat a, b;
    int same = fstat(pinned, &a) == 0 && fstat(fresh, &b) == 0 &&
               a.st_dev == b.st_dev && a.st_ino == b.st_ino;
    close(fresh);
    if (!same) { errno = ESTALE; return -1; }
    if (unlinkat(parent, name, directory ? AT_REMOVEDIR : 0) < 0) return -1;
    return fsync(parent);
}
