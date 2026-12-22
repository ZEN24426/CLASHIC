#ifndef CLASHIC_TEST_NATIVE_API_H
#define CLASHIC_TEST_NATIVE_API_H
#include <stddef.h>
/* Minimal test doubles: not a substitute for the platform N-API headers. */
typedef void *napi_env;
typedef void *napi_value;
typedef void *napi_callback_info;
typedef void *napi_async_work;
typedef void *napi_deferred;
typedef int napi_status;
typedef napi_value (*napi_callback)(napi_env, napi_callback_info);
typedef void (*napi_async_execute_callback)(napi_env, void *);
typedef void (*napi_async_complete_callback)(napi_env, napi_status, void *);
enum { napi_ok = 0, napi_generic_failure = 1, napi_default = 0 };
#define NAPI_AUTO_LENGTH ((unsigned long long)-1)
typedef struct {
  const char *utf8name; void *name; napi_callback method; void *getter;
  void *setter; void *value; int attributes; void *data;
} napi_property_descriptor;
typedef struct {
  int nm_version; unsigned int nm_flags; const char *nm_filename;
  napi_value (*nm_register_func)(napi_env, napi_value);
  const char *nm_modname; void *nm_priv; void *reserved[4];
} napi_module;
napi_status napi_throw_error(napi_env env, const char *code, const char *message);
napi_status napi_create_string_utf8(napi_env env, const char *value, unsigned long long length, napi_value *result);
napi_status napi_define_properties(napi_env env, napi_value exports, unsigned long long count,
                                   const napi_property_descriptor *properties);
void napi_module_register(napi_module *module);
napi_status napi_get_cb_info(napi_env, napi_callback_info, size_t *, napi_value *, napi_value *, void **);
napi_status napi_get_value_string_utf8(napi_env, napi_value, char *, size_t, size_t *);
napi_status napi_get_value_double(napi_env, napi_value, double *);
napi_status napi_is_arraybuffer(napi_env, napi_value, _Bool *);
napi_status napi_get_arraybuffer_info(napi_env, napi_value, void **, size_t *);
napi_status napi_create_arraybuffer(napi_env, size_t, void **, napi_value *);
napi_status napi_create_promise(napi_env, napi_deferred *, napi_value *);
napi_status napi_create_error(napi_env, napi_value, napi_value, napi_value *);
napi_status napi_create_int32(napi_env, int, napi_value *);
napi_status napi_resolve_deferred(napi_env, napi_deferred, napi_value);
napi_status napi_reject_deferred(napi_env, napi_deferred, napi_value);
napi_status napi_create_async_work(napi_env, napi_value, napi_value, napi_async_execute_callback,
                                   napi_async_complete_callback, void *, napi_async_work *);
napi_status napi_queue_async_work(napi_env, napi_async_work);
napi_status napi_delete_async_work(napi_env, napi_async_work);
napi_status napi_throw_type_error(napi_env, const char *, const char *);
#endif
