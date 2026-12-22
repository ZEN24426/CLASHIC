#ifndef CLASHIC_VAULT_LOCK_H
#define CLASHIC_VAULT_LOCK_H

enum clashic_vault_lock_result {
    CLASHIC_VAULT_LOCK_OK = 0,
    CLASHIC_VAULT_LOCK_BUSY = 1,
    CLASHIC_VAULT_LOCK_ERROR = 2,
    CLASHIC_VAULT_LOCK_POISONED = 3
};

/* app_files_dir must be the trusted local application-owned vault directory,
 * not a document-picker URI or caller-supplied arbitrary path. Nonblocking. */
int clashic_vault_lock_acquire(const char *app_files_dir);
/* Releases only the lock owned by this process. A failed close is never retried
 * and permanently poisons this process instance. */
int clashic_vault_lock_release(void);

#ifdef CLASHIC_VAULT_LOCK_TESTING
struct clashic_vault_lock_ops {
    int (*open_dir)(const char *path);
    int (*open_lock)(int dirfd);
    int (*verify)(int fd);
    int (*try_lock)(int fd); /* 0 success, 1 busy, 2 error */
    int (*close_fd)(int fd); /* 0 success, otherwise uncertain */
};
void clashic_vault_lock_test_set_ops(const struct clashic_vault_lock_ops *ops);
void clashic_vault_lock_test_reset(void);
#endif
#endif
