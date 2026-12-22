#ifndef CLASHIC_VAULT_TEMP_H
#define CLASHIC_VAULT_TEMP_H

/* Returns an owned writable descriptor or -1. Never replaces an existing file. */
int clashic_vault_create_temp(const char *directory, const char *name, const char *token);

#ifdef CLASHIC_VAULT_TEMP_TESTING
struct clashic_vault_temp_ops {
    int (*open_directory)(const char *path);
    int (*create)(int dirfd, const char *name);
    int (*verify)(int fd);
    int (*close_fd)(int fd);
};
void clashic_vault_temp_set_ops(const struct clashic_vault_temp_ops *ops);
#endif
#endif
