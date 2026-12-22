#include "fd_lease.h"

/* MSVC freestanding test executable uses floating-point conversion. */
#if defined(_MSC_VER)
int _fltused = 0;
#endif

static int dup_calls, close_calls, closed_fd, dup_result;
static int duplicate(int fd) { dup_calls++; return fd == 17 ? dup_result : -1; }
static int close_fd(int fd) { close_calls++; closed_fd = fd; return 0; }

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)

/* Runs as WebAssembly on the host; functions above inject all OS operations. */
int run_tests(void)
{
    int32_t numeric_fd = -1;
    CHECK(clashic_fd_from_number(0.0, &numeric_fd) == 0 && numeric_fd == 0);
    CHECK(clashic_fd_from_number(2147483647.0, &numeric_fd) == 0 && numeric_fd == 2147483647);
    CHECK(clashic_fd_from_number(2147483648.0, &numeric_fd) == -1);
    CHECK(clashic_fd_from_number(4294967303.0, &numeric_fd) == -1);
    CHECK(clashic_fd_from_number(-1.0, &numeric_fd) == -1);
    CHECK(clashic_fd_from_number(7.5, &numeric_fd) == -1);
    CHECK(clashic_fd_from_number(__builtin_nan(""), &numeric_fd) == -1);
    CHECK(clashic_fd_from_number(__builtin_inf(), &numeric_fd) == -1);
    CHECK(clashic_fd_from_number(7.0, 0) == -1);
    ClashicFdLease lease;
    clashic_fd_init(&lease);
    CHECK(clashic_fd_take(&lease) == -1);
    clashic_fd_release(&lease, close_fd);
    CHECK(close_calls == 0);
    CHECK(clashic_fd_duplicate(&lease, -1, duplicate) == -1);
    CHECK(dup_calls == 0);
    dup_result = -1;
    CHECK(clashic_fd_duplicate(&lease, 17, duplicate) == -1);
    clashic_fd_release(&lease, close_fd);
    CHECK(close_calls == 0);
    dup_result = 17; /* Never claim or close the borrowed source fd. */
    CHECK(clashic_fd_duplicate(&lease, 17, duplicate) == -1);
    clashic_fd_release(&lease, close_fd);
    CHECK(close_calls == 0);
    dup_result = 22;
    CHECK(clashic_fd_duplicate(&lease, 17, duplicate) == 0);
    CHECK(clashic_fd_duplicate(&lease, 17, duplicate) == -1);
    clashic_fd_release(&lease, close_fd); /* queue or setup failure */
    clashic_fd_release(&lease, close_fd); /* idempotent completion cleanup */
    CHECK(close_calls == 1 && closed_fd == 22);
    CHECK(clashic_fd_duplicate(&lease, 17, duplicate) == 0);
    CHECK(clashic_fd_take(&lease) == 22); /* handed to the consuming Go ABI */
    clashic_fd_release(&lease, close_fd);
    CHECK(close_calls == 1); /* never close the transferred duplicate twice */
    CHECK(closed_fd != 17); /* never close the system descriptor */
    return 0;
}
