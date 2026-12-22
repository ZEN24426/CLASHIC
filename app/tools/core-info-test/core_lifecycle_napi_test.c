/* Reuse N-API test doubles; this file tests a separate worker implementation. */
#define run_tests unused_stop_tests
#include "core_stop_napi_test.c"
#undef run_tests

static int epoch_calls, cancel_calls;
unsigned long long ClashicLifecycleEpoch(void) { epoch_calls++; return UINT64_MAX; }
unsigned long long ClashicCancelLifecycle(void) { cancel_calls++; return UINT64_C(9007199254740993); }
#include "../../entry/src/main/cpp/core_lifecycle_napi.c"

static int equal_text(const char *a, const char *b)
{ while (*a != 0 && *a == *b) { a++; b++; } return *a == *b; }

int run_tests(void)
{
  mock_argc = 0;
  CHECK(ClashicLifecycleEpochAsync(NULL, NULL) == (void *)4);
  CHECK(epoch_calls == 0 && cancel_calls == 0);
  execute_callback(NULL, async_data);
  CHECK(epoch_calls == 1 && cancel_calls == 0);
  complete_callback(NULL, napi_ok, async_data);
  CHECK(resolved == 1 && observed_length == 20 && equal_text(observed_string, "18446744073709551615"));
  CHECK(free_count == 1 && deleted == 1);

  CHECK(ClashicCancelLifecycleAsync(NULL, NULL) == (void *)4);
  CHECK(cancel_calls == 0);
  execute_callback(NULL, async_data);
  CHECK(cancel_calls == 1);
  complete_callback(NULL, napi_ok, async_data);
  CHECK(resolved == 2 && observed_length == 16 && equal_text(observed_string, "9007199254740993"));

  CHECK(ClashicCancelLifecycleAsync(NULL, NULL) == (void *)4);
  complete_callback(NULL, napi_generic_failure, async_data);
  CHECK(rejected == 1 && resolved == 2 && cancel_calls == 1);

  queue_fails = 1;
  CHECK(ClashicCancelLifecycleAsync(NULL, NULL) == NULL);
  CHECK(throw_count == 1 && cancel_calls == 1);
  queue_fails = 0; mock_argc = 1;
  CHECK(ClashicCancelLifecycleAsync(NULL, NULL) == NULL);
  CHECK(throw_count == 2 && cancel_calls == 1);
  return 0;
}
