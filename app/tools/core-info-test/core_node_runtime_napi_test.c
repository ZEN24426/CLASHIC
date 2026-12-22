#include <stdint.h>
#include <napi/native_api.h>

void *malloc(size_t size);
void *memcpy(void *destination, const void *source, size_t length);
int ClashicNodeRuntimeAtEpoch(unsigned int, unsigned char *, size_t, unsigned int,
    unsigned long long, unsigned char *, size_t, size_t *);

#define CLASHIC_NODE_RUNTIME_UNIT_TEST
#include "../../entry/src/main/cpp/core_node_runtime_napi.c"

typedef struct {
    const char *epoch;
    double operation;
    double timeout;
    unsigned char *name;
    size_t length;
    size_t argc;
} TestRequest;

static NodeRuntimeWork work_slots[2];
static unsigned char output_slot[NODE_OUTPUT_MAX];
static unsigned char js_buffer[4];
static bool used[2], output_used, fail_queue, fail_resolution, overflow_output, fail_core;
static size_t expected_output_wipe;
static int resolved, rejected, thrown, deletes, dirty_frees, core_calls;
static unsigned int last_operation, last_timeout;
static unsigned long long last_epoch;
static unsigned char first_name_byte;
static bool saw_null_empty_name;

/* The freestanding Windows host test provides the few CRT symbols Clang emits. */
int _fltused = 0;

void *memcpy(void *destination, const void *source, size_t length)
{
    volatile unsigned char *to = destination;
    const volatile unsigned char *from = source;
    for (size_t i = 0; i < length; ++i) to[i] = from[i];
    return destination;
}

void *memset(void *destination, int value, size_t length)
{
    volatile unsigned char *bytes = destination;
    for (size_t i = 0; i < length; ++i) bytes[i] = (unsigned char)value;
    return destination;
}

void *calloc(size_t count, size_t size)
{
    if (count == 1 && size == sizeof(NodeRuntimeWork)) {
        for (size_t i = 0; i < 2; ++i) if (!used[i]) {
            used[i] = true;
            return memset(&work_slots[i], 0, size);
        }
    }
    return NULL;
}

void *malloc(size_t size)
{
    if (size == NODE_OUTPUT_MAX && !output_used) {
        output_used = true;
        expected_output_wipe = size;
        return memset(output_slot, 0xA5, size);
    }
    return NULL;
}

static void check_wipe(const void *data, size_t length)
{
    const unsigned char *bytes = data;
    for (size_t i = 0; i < length; ++i) if (bytes[i] != 0) { ++dirty_frees; return; }
}

void free(void *data)
{
    if (data == output_slot) {
        check_wipe(data, expected_output_wipe);
        if (expected_output_wipe < NODE_OUTPUT_MAX &&
            (output_slot[expected_output_wipe] != 0xA5 || output_slot[NODE_OUTPUT_MAX - 1] != 0xA5)) {
            ++dirty_frees;
        }
        output_used = false;
    } else {
        for (size_t i = 0; i < 2; ++i) if (data == &work_slots[i]) {
            check_wipe(data, sizeof(NodeRuntimeWork));
            used[i] = false;
        }
    }
}

int ClashicNodeRuntimeAtEpoch(unsigned int operation, unsigned char *name, size_t length, unsigned int timeout,
    unsigned long long epoch, unsigned char *output, size_t capacity, size_t *written)
{
    ++core_calls;
    last_operation = operation;
    last_timeout = timeout;
    last_epoch = epoch;
    saw_null_empty_name = length == 0 && name == NULL;
    if (length != 0) first_name_byte = name[0];
    if (capacity != NODE_OUTPUT_MAX) return 0;
    output[0] = '{';
    output[1] = '}';
    if (overflow_output || fail_core) {
        output[capacity - 1] = 0xAB;
        *written = overflow_output ? capacity + 1 : 0;
        return fail_core ? 0 : 1;
    }
    expected_output_wipe = 2;
    *written = 2;
    return 1;
}

napi_status napi_get_cb_info(napi_env env, napi_callback_info info, size_t *argc, napi_value *argv,
    napi_value *this_arg, void **data)
{
    (void)env; (void)this_arg; (void)data;
    TestRequest *request = info;
    if (*argc < request->argc) return napi_generic_failure;
    *argc = request->argc;
    argv[0] = (napi_value)request->epoch;
    argv[1] = &request->operation;
    argv[2] = request;
    argv[3] = &request->timeout;
    return napi_ok;
}
napi_status napi_get_value_string_utf8(napi_env env, napi_value value, char *dest, size_t cap, size_t *written)
{
    (void)env;
    const char *text = value;
    size_t n = 0;
    while (text[n] != 0) ++n;
    *written = n;
    if (dest == NULL) return napi_ok;
    if (n >= cap) return napi_generic_failure;
    for (size_t i = 0; i <= n; ++i) dest[i] = text[i];
    return napi_ok;
}
napi_status napi_get_value_double(napi_env env, napi_value value, double *out)
{ (void)env; *out = *(double *)value; return napi_ok; }
napi_status napi_is_arraybuffer(napi_env env, napi_value value, bool *out)
{ (void)env; *out = value != NULL; return napi_ok; }
napi_status napi_get_arraybuffer_info(napi_env env, napi_value value, void **data, size_t *size)
{ (void)env; TestRequest *request = value; *data = request->name; *size = request->length; return napi_ok; }
napi_status napi_create_arraybuffer(napi_env env, size_t size, void **data, napi_value *value)
{
    (void)env;
    if (size != 2) return napi_generic_failure;
    *data = js_buffer;
    *value = js_buffer;
    return napi_ok;
}
napi_status napi_throw_error(napi_env env, const char *code, const char *message)
{ (void)env; (void)code; (void)message; ++thrown; return napi_ok; }
napi_status napi_throw_type_error(napi_env env, const char *code, const char *message)
{ return napi_throw_error(env, code, message); }
napi_status napi_create_promise(napi_env env, napi_deferred *deferred, napi_value *promise)
{ (void)env; *deferred = (napi_deferred)1; *promise = (napi_value)2; return napi_ok; }
napi_status napi_create_string_utf8(napi_env env, const char *s, unsigned long long length, napi_value *value)
{ (void)env; (void)s; (void)length; *value = (napi_value)3; return napi_ok; }
napi_status napi_create_error(napi_env env, napi_value code, napi_value message, napi_value *error)
{ (void)env; (void)code; (void)message; *error = (napi_value)4; return napi_ok; }
napi_status napi_create_async_work(napi_env env, napi_value resource, napi_value name,
    napi_async_execute_callback execute, napi_async_complete_callback complete, void *data, napi_async_work *work)
{
    (void)env; (void)resource; (void)name;
    if (execute != execute_work || complete != complete_work) return napi_generic_failure;
    *work = data;
    return napi_ok;
}
napi_status napi_queue_async_work(napi_env env, napi_async_work work)
{ (void)env; (void)work; return fail_queue ? napi_generic_failure : napi_ok; }
napi_status napi_delete_async_work(napi_env env, napi_async_work work)
{ (void)env; (void)work; ++deletes; return napi_ok; }
napi_status napi_resolve_deferred(napi_env env, napi_deferred deferred, napi_value value)
{
    (void)env; (void)deferred;
    if (fail_resolution || value != js_buffer) return napi_generic_failure;
    ++resolved;
    return napi_ok;
}
napi_status napi_reject_deferred(napi_env env, napi_deferred deferred, napi_value error)
{ (void)env; (void)deferred; (void)error; ++rejected; return napi_ok; }

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)
int run_tests(void)
{
    napi_env env = (napi_env)1;
    unsigned char name[] = {'A', 'B'};
    TestRequest probe = {"18446744073709551615", NODE_PROBE, 5000, name, sizeof(name), 4};
    TestRequest snapshot = {"0", NODE_SNAPSHOT, 0, NULL, 0, 4};
    TestRequest sweep = {"0", NODE_PROBE_ALL, NODE_BATCH_PROBE_TIMEOUT_MS, NULL, 0, 4};
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &probe) != NULL);
    name[0] = 'X';
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &probe) == NULL && thrown == 1);
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &sweep) == NULL && thrown == 2);
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &snapshot) != NULL);
    execute_work(env, &work_slots[0]);
    CHECK(core_calls == 1 && last_operation == NODE_PROBE && last_timeout == 5000 &&
        last_epoch == UINT64_MAX && first_name_byte == 'A' && work_slots[0].name[0] == 0);
    complete_work(env, napi_ok, &work_slots[0]);
    CHECK(resolved == 1 && js_buffer[0] == '{' && js_buffer[1] == '}' && !output_used && !probe_busy);

    overflow_output = true;
    execute_work(env, &work_slots[1]);
    CHECK(core_calls == 2 && saw_null_empty_name && last_operation == NODE_SNAPSHOT);
    complete_work(env, napi_ok, &work_slots[1]);
    CHECK(rejected == 1 && !control_busy && !output_used);

    overflow_output = false;
    fail_resolution = true;
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &snapshot) != NULL);
    execute_work(env, &work_slots[0]);
    complete_work(env, napi_ok, &work_slots[0]);
    CHECK(rejected == 2 && js_buffer[0] == 0 && js_buffer[1] == 0);

    fail_queue = true;
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &snapshot) == NULL && thrown == 3 && !control_busy);
    CHECK(dirty_frees == 0 && deletes == 4 && !used[0] && !used[1] && !output_used);
    probe.epoch = "01";
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &probe) == NULL && thrown == 4);
    probe.epoch = "0";
    probe.timeout = 0;
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &probe) == NULL && thrown == 5);
    probe.timeout = 5;
    name[0] = 0;
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &probe) == NULL && thrown == 6);
    CHECK(core_calls == 3);

    fail_queue = false;
    fail_resolution = false;
    sweep.timeout = NODE_BATCH_PROBE_TIMEOUT_MS + 1;
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &sweep) == NULL && thrown == 7);
    sweep.timeout = 0;
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &sweep) == NULL && thrown == 8);
    sweep.timeout = NODE_BATCH_PROBE_TIMEOUT_MS;
    sweep.name = name;
    sweep.length = sizeof(name);
    name[0] = 'A';
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &sweep) == NULL && thrown == 9);
    sweep.name = NULL;
    sweep.length = 0;
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &sweep) != NULL && probe_busy && !control_busy);
    execute_work(env, &work_slots[0]);
    CHECK(core_calls == 4 && last_operation == NODE_PROBE_ALL &&
        last_timeout == NODE_BATCH_PROBE_TIMEOUT_MS && saw_null_empty_name);
    complete_work(env, napi_ok, &work_slots[0]);
    CHECK(resolved == 2 && !probe_busy && dirty_frees == 0);

    fail_core = true;
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &snapshot) != NULL);
    execute_work(env, &work_slots[0]);
    complete_work(env, napi_ok, &work_slots[0]);
    CHECK(rejected == 3 && !control_busy && !output_used && dirty_frees == 0);

    fail_core = false;
    CHECK(ClashicNodeRuntimeAtEpochAsync(env, &snapshot) != NULL);
    execute_work(env, &work_slots[0]);
    complete_work(env, napi_generic_failure, &work_slots[0]);
    CHECK(rejected == 4 && !control_busy && !output_used && dirty_frees == 0);
    return 0;
}
