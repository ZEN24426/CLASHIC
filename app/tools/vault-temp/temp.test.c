#include <assert.h>
#include <string.h>
#include "../../entry/src/main/cpp/clashic_vault_temp.h"

static int directory_calls, create_calls, verify_calls, close_calls;
static int result_dir, result_create, result_verify, result_close;
static int closed[4];
static char created_name[48];
static const char *token = "0123456789abcdef0123456789abcdef";
static int open_dir(const char *path) { directory_calls++; assert(strcmp(path, "scope") == 0); return result_dir; }
static int create_file(int dir, const char *name) { create_calls++; assert(dir == result_dir); strcpy(created_name, name); return result_create; }
static int verify_file(int fd) { verify_calls++; assert(fd == result_create); return result_verify; }
static int close_file(int fd) { closed[close_calls++] = fd; return result_close; }
static const struct clashic_vault_temp_ops ops = { open_dir, create_file, verify_file, close_file };

static void reset(void) {
    directory_calls = create_calls = verify_calls = close_calls = 0;
    result_dir = 4; result_create = 7; result_verify = result_close = 0;
    created_name[0] = '\0';
}
int main(void) {
    clashic_vault_temp_set_ops(&ops);
    reset(); assert(clashic_vault_create_temp("scope", "../a", token) == -1); assert(directory_calls == 0);
    reset(); assert(clashic_vault_create_temp("scope", "a", "short") == -1); assert(directory_calls == 0);
    reset(); assert(clashic_vault_create_temp("scope", "a", "0123456789abcdef0123456789abcde/") == -1); assert(directory_calls == 0);
    reset(); assert(clashic_vault_create_temp("scope", "a", token) == 7);
    assert(strcmp(created_name, "a.tmp.0123456789abcdef0123456789abcdef") == 0 && verify_calls == 1 && close_calls == 1 && closed[0] == 4);
    reset(); result_create = -1; assert(clashic_vault_create_temp("scope", "marker", token) == -1);
    assert(strcmp(created_name, "marker.tmp.0123456789abcdef0123456789abcdef") == 0 && verify_calls == 0 && close_calls == 1);
    reset(); result_verify = -1; assert(clashic_vault_create_temp("scope", "b", token) == -1);
    assert(close_calls == 2 && closed[0] == 4 && closed[1] == 7);
    reset(); result_close = -1; assert(clashic_vault_create_temp("scope", "a", token) == -1);
    assert(close_calls == 2 && verify_calls == 0);
    reset(); result_create = 4; assert(clashic_vault_create_temp("scope", "a", token) == -1);
    assert(close_calls == 1 && verify_calls == 0);
    return 0;
}
