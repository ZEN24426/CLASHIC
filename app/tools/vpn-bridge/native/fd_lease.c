#include "fd_lease.h"

int clashic_fd_from_number(double value, int32_t *result)
{
    if (result == 0 || !(value >= 0.0 && value <= (double)INT32_MAX)) return -1;
    int32_t converted = (int32_t)value;
    if ((double)converted != value) return -1;
    *result = converted;
    return 0;
}

void clashic_fd_init(ClashicFdLease *lease) { lease->owned_fd = -1; }

int clashic_fd_duplicate(ClashicFdLease *lease, int source_fd, clashic_duplicate_fn duplicate)
{
    if (lease->owned_fd >= 0 || source_fd < 0 || duplicate == 0) return -1;
    int copy = duplicate(source_fd);
    /* An invalid duplicate result must never be treated as ownership of the
     * borrowed source descriptor, even if an adapter violates its contract. */
    if (copy < 0 || copy == source_fd) return -1;
    lease->owned_fd = copy;
    return 0;
}

int clashic_fd_take(ClashicFdLease *lease)
{
    int copy = lease->owned_fd;
    lease->owned_fd = -1;
    return copy;
}

void clashic_fd_release(ClashicFdLease *lease, clashic_close_fn close_fd)
{
    int copy = clashic_fd_take(lease);
    if (copy >= 0 && close_fd != 0) (void)close_fd(copy);
}
