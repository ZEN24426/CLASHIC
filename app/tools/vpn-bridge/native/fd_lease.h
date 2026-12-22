#ifndef CLASHIC_FD_LEASE_H
#define CLASHIC_FD_LEASE_H

#include <stdint.h>

/* Validate a JavaScript number before converting to the native fd ABI. */
int clashic_fd_from_number(double value, int32_t *result);

/* source_fd remains borrowed. Only the duplicate is owned by this lease. */
typedef int (*clashic_duplicate_fn)(int source_fd);
typedef int (*clashic_close_fn)(int fd);

typedef struct { int owned_fd; } ClashicFdLease;

void clashic_fd_init(ClashicFdLease *lease);
int clashic_fd_duplicate(ClashicFdLease *lease, int source_fd, clashic_duplicate_fn duplicate);
int clashic_fd_take(ClashicFdLease *lease);
void clashic_fd_release(ClashicFdLease *lease, clashic_close_fn close_fd);

#endif
