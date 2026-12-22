#include <napi/native_api.h>

/* The freestanding Windows host test has no C runtime. */
void *memcpy(void *destination, const void *source, size_t length)
{
  volatile unsigned char *dst = (volatile unsigned char *)destination;
  const volatile unsigned char *src = (const volatile unsigned char *)source;
  for (size_t i = 0; i < length; ++i) dst[i] = src[i];
  return destination;
}

static int get_null, string_failure, define_failure, free_count, errors, registered, defined;
#define STUB_CALLBACK(name) \
  napi_value name(napi_env env, napi_callback_info info) { (void)env; (void)info; return 0; }
STUB_CALLBACK(ClashicStopCheckedAsync)
STUB_CALLBACK(ClashicLifecycleEpochAsync)
STUB_CALLBACK(ClashicCancelLifecycleAsync)
STUB_CALLBACK(ClashicTunStartAtEpochAsync)
STUB_CALLBACK(ClashicRestrictedTunStartAtEpochAsync)
STUB_CALLBACK(ClashicLaunchAtEpochAsync)
STUB_CALLBACK(ClashicBundleAtEpochAsync)
STUB_CALLBACK(ClashicResourcePlanAsync)
STUB_CALLBACK(ClashicFetchProtectedRuleAsync)
STUB_CALLBACK(ClashicCancelProtectedRuleFetchAsync)
STUB_CALLBACK(ClashicCheckHealthAtEpochAsync)
STUB_CALLBACK(ClashicCancelHealthAtEpochAsync)
STUB_CALLBACK(ClashicSetDisabledNodesAtEpochAsync)
STUB_CALLBACK(ClashicNodeRuntimeAtEpochAsync)
#undef STUB_CALLBACK

static napi_value CoreGoVersion(napi_env env, napi_callback_info info);
static char version[] = "test-go-version";
static char *last_freed;
static napi_value expected_value = (napi_value)0x1234;
char *ClashicCoreRuntimeVersion(void) { return get_null ? 0 : version; }
void ClashicFree(char *value) { free_count++; last_freed = value; }
napi_status napi_throw_error(napi_env env, const char *code, const char *message)
{ (void)env; (void)code; (void)message; errors++; return napi_ok; }
napi_status napi_create_string_utf8(napi_env env, const char *value, unsigned long long length, napi_value *result)
{
  (void)env;
  if (value != version || length != NAPI_AUTO_LENGTH) return napi_generic_failure;
  if (string_failure) return napi_generic_failure;
  *result = expected_value;
  return napi_ok;
}

static int same_name(const char *actual, const char *expected)
{
  if (actual == 0) return 0;
  while (*actual != '\0' && *actual == *expected) {
    actual++;
    expected++;
  }
  return *actual == *expected;
}

napi_status napi_define_properties(napi_env env, napi_value exports, unsigned long long count,
                                   const napi_property_descriptor *properties)
{
  static const struct {
    const char *name;
    napi_callback callback;
  } expected[] = {
    { "goRuntimeVersion", CoreGoVersion },
    { "stopCheckedAsync", ClashicStopCheckedAsync },
    { "lifecycleEpochAsync", ClashicLifecycleEpochAsync },
    { "cancelLifecycleAsync", ClashicCancelLifecycleAsync },
    { "startTunAtEpochAsync", ClashicTunStartAtEpochAsync },
    { "startRestrictedTunAtEpochAsync", ClashicRestrictedTunStartAtEpochAsync },
    { "launchAtEpochAsync", ClashicLaunchAtEpochAsync },
    { "launchBundleAtEpochAsync", ClashicBundleAtEpochAsync },
    { "planRuleResourcesAsync", ClashicResourcePlanAsync },
    { "fetchProtectedRuleAsync", ClashicFetchProtectedRuleAsync },
    { "cancelProtectedRuleFetchAsync", ClashicCancelProtectedRuleFetchAsync },
    { "checkHealthAtEpochAsync", ClashicCheckHealthAtEpochAsync },
    { "cancelHealthAtEpochAsync", ClashicCancelHealthAtEpochAsync },
    { "setDisabledNodesAtEpochAsync", ClashicSetDisabledNodesAtEpochAsync },
    { "nodeRuntimeAtEpochAsync", ClashicNodeRuntimeAtEpochAsync },
  };
  (void)env; (void)exports;
  if (count != sizeof(expected) / sizeof(expected[0])) return napi_generic_failure;
  for (size_t i = 0; i < count; ++i) {
    if (!same_name(properties[i].utf8name, expected[i].name) ||
        properties[i].method != expected[i].callback) return napi_generic_failure;
  }
  defined++;
  return define_failure ? napi_generic_failure : napi_ok;
}
void napi_module_register(napi_module *module) { if (module != 0 && module->nm_register_func != 0) registered++; }

/* Test the production C translation unit with injected N-API and core stubs. */
#include "../../entry/src/main/cpp/clashic_core_info.c"

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)
int run_tests(void)
{
  napi_value result = CoreGoVersion(0, 0);
  CHECK(result == expected_value && free_count == 1 && last_freed == version && errors == 0);
  string_failure = 1;
  result = CoreGoVersion(0, 0);
  CHECK(result == 0 && free_count == 2 && errors == 1);
  get_null = 1;
  result = CoreGoVersion(0, 0);
  CHECK(result == 0 && free_count == 2 && errors == 2);
  CHECK(Init(0, expected_value) == expected_value && defined == 1);
  define_failure = 1;
  CHECK(Init(0, expected_value) == 0 && defined == 2);
  RegisterClashicCoreInfo();
  CHECK(registered >= 1);
  return 0;
}
