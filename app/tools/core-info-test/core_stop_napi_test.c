#include <napi/native_api.h>
#include <stdint.h>
#include <stddef.h>

static union { void *alignment; unsigned char bytes[256]; } allocation;
static int free_count, throw_count, stop_calls, deleted, resolved, rejected, int_value;
static int queue_fails, core_result;
static size_t mock_argc = 2;
static char observed_string[21];
static size_t observed_length;
static unsigned long long called_epoch;
static unsigned int called_timeout;
static const char *epoch_text = "18446744073709551615";
static double timeout_value = 12;
static napi_async_execute_callback execute_callback;
static napi_async_complete_callback complete_callback;
static void *async_data;
int _fltused = 0;
void *memset(void *destination, int value, size_t length)
{
  volatile unsigned char *dst = (volatile unsigned char *)destination;
  for (size_t i = 0; i < length; ++i) dst[i] = (unsigned char)value;
  return destination;
}

void *calloc(size_t count, size_t size)
{
  if (count != 1 || size > sizeof(allocation.bytes)) return NULL;
  for (size_t i = 0; i < sizeof(allocation.bytes); ++i) allocation.bytes[i] = 0;
  return allocation.bytes;
}
void free(void *value) { if (value == allocation.bytes) free_count++; }
int ClashicStopChecked(unsigned long long epoch, unsigned int timeout)
{ stop_calls++; called_epoch = epoch; called_timeout = timeout; return core_result; }
napi_status napi_get_cb_info(napi_env e, napi_callback_info i, size_t *n, napi_value *args, napi_value *t, void **d)
{ (void)e; (void)i; (void)t; (void)d; *n = mock_argc; if (mock_argc > 0) args[0] = (void *)1; if (mock_argc > 1) args[1] = (void *)2; return napi_ok; }
napi_status napi_get_value_string_utf8(napi_env e, napi_value v, char *out, size_t size, size_t *written)
{
  (void)e; if (v != (void *)1) return napi_generic_failure;
  size_t n = 0; while (epoch_text[n] != 0) n++;
  *written = n;
  if (out != NULL) { if (size <= n) return napi_generic_failure; for (size_t i = 0; i <= n; ++i) out[i] = epoch_text[i]; }
  return napi_ok;
}
napi_status napi_get_value_double(napi_env e, napi_value v, double *out)
{ (void)e; if (v != (void *)2) return napi_generic_failure; *out = timeout_value; return napi_ok; }
napi_status napi_throw_type_error(napi_env e, const char *c, const char *m)
{ (void)e; (void)c; (void)m; throw_count++; return napi_ok; }
napi_status napi_throw_error(napi_env e, const char *c, const char *m)
{ (void)e; (void)c; (void)m; throw_count++; return napi_ok; }
napi_status napi_create_promise(napi_env e, napi_deferred *d, napi_value *v)
{ (void)e; *d = (void *)3; *v = (void *)4; return napi_ok; }
napi_status napi_create_string_utf8(napi_env e, const char *s, unsigned long long n, napi_value *v)
{
  (void)e; *v = (void *)5;
  if (n <= 20) { observed_length = (size_t)n; for (size_t i = 0; i < observed_length; ++i) observed_string[i] = s[i]; observed_string[observed_length] = 0; }
  return napi_ok;
}
napi_status napi_create_error(napi_env e, napi_value c, napi_value m, napi_value *v)
{ (void)e; (void)c; (void)m; *v = (void *)6; return napi_ok; }
napi_status napi_create_int32(napi_env e, int n, napi_value *v)
{ (void)e; int_value = n; *v = (void *)7; return napi_ok; }
napi_status napi_resolve_deferred(napi_env e, napi_deferred d, napi_value v)
{ (void)e; (void)d; (void)v; resolved++; return napi_ok; }
napi_status napi_reject_deferred(napi_env e, napi_deferred d, napi_value v)
{ (void)e; (void)d; (void)v; rejected++; return napi_ok; }
napi_status napi_create_async_work(napi_env e, napi_value a, napi_value n, napi_async_execute_callback x,
                                   napi_async_complete_callback c, void *data, napi_async_work *work)
{ (void)e; (void)a; (void)n; execute_callback = x; complete_callback = c; async_data = data; *work = (void *)8; return napi_ok; }
napi_status napi_queue_async_work(napi_env e, napi_async_work w)
{ (void)e; (void)w; return queue_fails ? napi_generic_failure : napi_ok; }
napi_status napi_delete_async_work(napi_env e, napi_async_work w)
{ (void)e; (void)w; deleted++; return napi_ok; }

#include "../../entry/src/main/cpp/core_stop_napi.c"
#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)
int run_tests(void)
{
  /* Queue only: Go's potentially blocking call has not run on caller thread. */
  CHECK(ClashicStopCheckedAsync(NULL, NULL) == (void *)4);
  CHECK(stop_calls == 0 && execute_callback != NULL && complete_callback != NULL);
  core_result = 2;
  execute_callback(NULL, async_data);
  CHECK(stop_calls == 1 && called_epoch == UINT64_MAX && called_timeout == 12);
  complete_callback(NULL, napi_ok, async_data);
  CHECK(resolved == 1 && int_value == 2 && rejected == 0 && free_count == 1 && deleted == 1);

  /* Worker cancellation or completion error rejects rather than reports success. */
  CHECK(ClashicStopCheckedAsync(NULL, NULL) == (void *)4);
  complete_callback(NULL, napi_generic_failure, async_data);
  CHECK(resolved == 1 && rejected == 1 && free_count == 2 && deleted == 2);

  queue_fails = 1;
  CHECK(ClashicStopCheckedAsync(NULL, NULL) == NULL);
  CHECK(throw_count == 1 && free_count == 3 && deleted == 3 && stop_calls == 1);
  queue_fails = 0; epoch_text = "18446744073709551616";
  CHECK(ClashicStopCheckedAsync(NULL, NULL) == NULL);
  CHECK(throw_count == 2 && stop_calls == 1 && free_count == 3);
  epoch_text = "01";
  CHECK(ClashicStopCheckedAsync(NULL, NULL) == NULL);
  CHECK(throw_count == 3 && stop_calls == 1);
  epoch_text = "1"; timeout_value = 0.5;
  CHECK(ClashicStopCheckedAsync(NULL, NULL) == NULL);
  CHECK(throw_count == 4 && stop_calls == 1);
  return 0;
}
