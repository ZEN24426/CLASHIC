#include "clashic_vault_lock.h"
#include <stdatomic.h>
#include <stddef.h>
#include <string.h>

#ifndef CLASHIC_VAULT_LOCK_TESTING
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

struct clashic_vault_lock_ops {
    int (*open_dir)(const char *path);
    int (*open_lock)(int dirfd);
    int (*verify)(int fd);
    int (*try_lock)(int fd);
    int (*close_fd)(int fd);
};

static int real_open_dir(const char *path) {
    return open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
}
static int real_open_lock(int dirfd) {
    return openat(dirfd, ".clashic-profile.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
}
static int real_verify(int fd) {
    struct stat info;
    if (fstat(fd, &info) != 0) return 2;
    if (!S_ISREG(info.st_mode) || info.st_uid != geteuid() || info.st_nlink != 1 || (info.st_mode & 077) != 0) return 2;
    return 0;
}
static int real_try_lock(int fd) {
    struct flock request = {0};
    request.l_type = F_WRLCK;
    request.l_whence = SEEK_SET;
    request.l_start = 0;
    request.l_len = 0;
    if (fcntl(fd, F_SETLK, &request) == 0) return 0;
    return errno == EACCES || errno == EAGAIN ? 1 : 2;
}
static int real_close_fd(int fd) { return close(fd) == 0 ? 0 : 2; }
static const struct clashic_vault_lock_ops real_ops = {
    real_open_dir, real_open_lock, real_verify, real_try_lock, real_close_fd
};
static const struct clashic_vault_lock_ops *ops = &real_ops;
#else
static const struct clashic_vault_lock_ops *ops;
#endif

/* 0 idle, 1 transition, 2 held, 3 poisoned. Only a successful CAS holder
 * accesses owned_fd. The process-level guard is required because POSIX record
 * locks do not exclude another acquisition by the same process. */
static _Atomic int state = 0;
static int owned_fd = -1;

static int close_once(int fd) { return fd < 0 || ops->close_fd(fd) == 0 ? 0 : 2; }

int clashic_vault_lock_acquire(const char *path) {
    if (path == NULL || path[0] == '\0' || ops == NULL ||
        ops->open_dir == NULL || ops->open_lock == NULL || ops->verify == NULL ||
        ops->try_lock == NULL || ops->close_fd == NULL) return CLASHIC_VAULT_LOCK_ERROR;
    size_t length = 0;
    while (length <= 4096 && path[length] != '\0') length++;
    if (length > 4096) return CLASHIC_VAULT_LOCK_ERROR;
    int expected = 0;
    if (!atomic_compare_exchange_strong_explicit(&state, &expected, 1, memory_order_acq_rel, memory_order_acquire))
        return expected == 3 ? CLASHIC_VAULT_LOCK_POISONED : CLASHIC_VAULT_LOCK_BUSY;
    int dir = ops->open_dir(path);
    if (dir < 0) { atomic_store_explicit(&state, 0, memory_order_release); return CLASHIC_VAULT_LOCK_ERROR; }
    int fd = ops->open_lock(dir);
    if (fd >= 0 && fd == dir) {
        (void)close_once(dir); /* never close the same descriptor twice */
        atomic_store_explicit(&state, 3, memory_order_release);
        return CLASHIC_VAULT_LOCK_POISONED;
    }
    if (close_once(dir) != 0) {
        (void)close_once(fd);
        atomic_store_explicit(&state, 3, memory_order_release);
        return CLASHIC_VAULT_LOCK_POISONED;
    }
    if (fd < 0) { atomic_store_explicit(&state, 0, memory_order_release); return CLASHIC_VAULT_LOCK_ERROR; }
    int result = ops->verify(fd);
    if (result == 0) result = ops->try_lock(fd);
    if (result != 0) {
        if (close_once(fd) != 0) {
            atomic_store_explicit(&state, 3, memory_order_release);
            return CLASHIC_VAULT_LOCK_POISONED;
        }
        atomic_store_explicit(&state, 0, memory_order_release);
        return result == 1 ? CLASHIC_VAULT_LOCK_BUSY : CLASHIC_VAULT_LOCK_ERROR;
    }
    owned_fd = fd;
    atomic_store_explicit(&state, 2, memory_order_release);
    return CLASHIC_VAULT_LOCK_OK;
}

int clashic_vault_lock_release(void) {
    int expected = 2;
    if (!atomic_compare_exchange_strong_explicit(&state, &expected, 1, memory_order_acq_rel, memory_order_acquire))
        return expected == 3 ? CLASHIC_VAULT_LOCK_POISONED : CLASHIC_VAULT_LOCK_ERROR;
    int fd = owned_fd;
    owned_fd = -1;
    if (close_once(fd) != 0) {
        atomic_store_explicit(&state, 3, memory_order_release);
        return CLASHIC_VAULT_LOCK_POISONED;
    }
    atomic_store_explicit(&state, 0, memory_order_release);
    return CLASHIC_VAULT_LOCK_OK;
}

#ifdef CLASHIC_VAULT_LOCK_TESTING
void clashic_vault_lock_test_set_ops(const struct clashic_vault_lock_ops *new_ops) { ops = new_ops; }
/* Only legal in a test with no real descriptors held. */
void clashic_vault_lock_test_reset(void) { owned_fd = -1; atomic_store(&state, 0); }
#endif
