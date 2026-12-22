#include <fcntl.h>
#include <unistd.h>
#include "core_tun_fd.h"
int clashic_tun_duplicate_fd(int fd) { return fcntl(fd, F_DUPFD_CLOEXEC, 3); }
void clashic_tun_close_fd(int fd) { (void)close(fd); }
