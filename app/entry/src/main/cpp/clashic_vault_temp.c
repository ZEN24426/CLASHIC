#include "clashic_vault_temp.h"
#include <stdio.h>
#include <string.h>

#ifndef CLASHIC_VAULT_TEMP_TESTING
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
struct clashic_vault_temp_ops {
    int (*open_directory)(const char *path);
    int (*create)(int dirfd, const char *name);
    int (*verify)(int fd);
    int (*close_fd)(int fd);
};
static int open_directory(const char *path) {
    return open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
}
static int create_temp(int dirfd, const char *name) {
    return openat(dirfd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
}
static int verify_temp(int fd) {
    struct stat info;
    if (fstat(fd, &info) != 0) return -1;
    return S_ISREG(info.st_mode) && info.st_uid == geteuid() && info.st_nlink == 1 &&
        (info.st_mode & 077) == 0 && info.st_size == 0 ? 0 : -1;
}
static int close_fd(int fd) { return close(fd); }
static const struct clashic_vault_temp_ops real_ops = { open_directory, create_temp, verify_temp, close_fd };
static const struct clashic_vault_temp_ops *ops = &real_ops;
#else
static const struct clashic_vault_temp_ops *ops;
void clashic_vault_temp_set_ops(const struct clashic_vault_temp_ops *value) { ops = value; }
#endif

int clashic_vault_create_temp(const char *directory, const char *name, const char *token) {
    if (!directory || !directory[0] || !name || !token || !ops || !ops->open_directory || !ops->create ||
        !ops->verify || !ops->close_fd) return -1;
    if (strcmp(name, "marker") != 0 && strcmp(name, "a") != 0 && strcmp(name, "b") != 0) return -1;
    for (int i = 0; i < 32; i++) {
        if (!((token[i] >= '0' && token[i] <= '9') || (token[i] >= 'a' && token[i] <= 'f'))) return -1;
    }
    if (token[32] != '\0') return -1;
    char temp[48];
    int length = snprintf(temp, sizeof(temp), "%s.tmp.%s", name, token);
    if (length < 0 || (size_t)length >= sizeof(temp)) return -1;
    int dir = ops->open_directory(directory);
    if (dir < 0) return -1;
    int fd = ops->create(dir, temp);
    if (fd == dir) { (void)ops->close_fd(dir); return -1; }
    if (ops->close_fd(dir) != 0) {
        if (fd >= 0) (void)ops->close_fd(fd);
        return -1;
    }
    if (fd < 0) return -1;
    if (ops->verify(fd) != 0) { (void)ops->close_fd(fd); return -1; }
    return fd;
}
