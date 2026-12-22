#include <assert.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

typedef void *napi_env;
typedef void *napi_async_work;
typedef void *napi_deferred;
typedef void *napi_value;
typedef int napi_status;
enum { napi_ok = 0 };
#define NAPI_AUTO_LENGTH ((size_t)-1)

static int calls;
static int napi_create_string_utf8(napi_env e, const char *s, size_t n, napi_value *v) { (void)e; (void)s; (void)n; calls++; *v=(void*)1; return napi_ok; }
static int napi_create_error(napi_env e, napi_value a, napi_value b, napi_value *v) { (void)e; (void)a; (void)b; calls++; *v=(void*)1; return napi_ok; }
static int napi_reject_deferred(napi_env e, napi_deferred d, napi_value v) { (void)e; (void)d; (void)v; calls++; return napi_ok; }
static int napi_resolve_deferred(napi_env e, napi_deferred d, napi_value v) { (void)e; (void)d; (void)v; calls++; return napi_ok; }
static int napi_delete_async_work(napi_env e, napi_async_work w) { (void)e; (void)w; calls++; return napi_ok; }

static void *watched_input, *watched_work;
static size_t input_size, work_size;
static int input_freed, work_freed;
static void checked_free(void *p) {
  if (p == watched_input || p == watched_work) {
    size_t n = p == watched_input ? input_size : work_size;
    const unsigned char *bytes = p;
    for (size_t i=0; i<n; i++) assert(bytes[i] == 0);
    if (p == watched_input) input_freed++; else work_freed++;
  }
  free(p);
}

#define CLASHIC_COMPLETION_TEST 1
#define free checked_free
#include "../../entry/src/main/cpp/config_inspection.c"
#undef free

static ConfigWork *new_work(void) {
  ConfigWork *w = calloc(1, sizeof(*w)); assert(w);
  w->input = malloc(16); assert(w->input); memset(w->input, 0x5a, 16);
  w->length = 16; w->work = (void*)1; w->deferred = (void*)1; w->ok = 1;
  memcpy(w->result, "fixed", 6);
  watched_input = w->input; watched_work = w; input_size = 16; work_size = sizeof(*w);
  input_freed = 0; work_freed = 0; calls = 0;
  atomic_flag_test_and_set(&busy);
  return w;
}

int main(void) {
  int values[71] = {0}; char out[MAX_SUMMARY];
  /* An all-zero document has no controlled group, so its index is -1. */
  values[70] = -1;
  assert(safe_result(7, values, out));
  assert(strstr(out, "],\"health\":-1}") != NULL);
  ConfigWork *w = new_work();
  Complete(NULL, napi_ok, w);
  assert(calls == 0 && input_freed == 1 && work_freed == 1);
  assert(!atomic_flag_test_and_set(&busy)); atomic_flag_clear(&busy);
  w = new_work();
  Complete((void*)1, napi_ok, w);
  assert(calls == 3 && input_freed == 1 && work_freed == 1);
  assert(!atomic_flag_test_and_set(&busy)); atomic_flag_clear(&busy);
  return 0;
}
