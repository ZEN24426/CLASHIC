#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef void *napi_env; typedef void *napi_async_work; typedef void *napi_deferred; typedef void *napi_value;
typedef void *napi_callback_info;
typedef enum { napi_null, napi_object } napi_valuetype;
typedef int napi_status; enum { napi_ok=0 };
#define NAPI_AUTO_LENGTH ((size_t)-1)
typedef struct { const unsigned char *name; size_t name_len; const unsigned char *data; size_t data_len; } ClashicRuleResourceSpan;
static int calls, native_calls, forced_result, expected_approval=1;
static int napi_create_string_utf8(napi_env e,const char *s,size_t n,napi_value *v){(void)e;(void)s;(void)n;calls++;*v=(void*)1;return napi_ok;}
static int napi_create_error(napi_env e,napi_value a,napi_value b,napi_value *v){(void)e;(void)a;(void)b;calls++;*v=(void*)1;return napi_ok;}
static int napi_reject_deferred(napi_env e,napi_deferred d,napi_value v){(void)e;(void)d;(void)v;calls++;return napi_ok;}
static int napi_create_int32(napi_env e,int n,napi_value *v){(void)e;(void)n;calls++;*v=(void*)1;return napi_ok;}
static int napi_resolve_deferred(napi_env e,napi_deferred d,napi_value v){(void)e;(void)d;(void)v;calls++;return napi_ok;}
static int napi_delete_async_work(napi_env e,napi_async_work w){(void)e;(void)w;calls++;return napi_ok;}

typedef struct { unsigned char *bytes; size_t length; } Buffer;
static Buffer doc_buffer, geo_buffer, digest_buffer, name_buffer, body_buffer;
static int resources, entry, epoch_value, approval_value;
static int borrowed_count, property_count, rejected_inputs;
static bool expire_buffer, invalid_name, fail_queue;
static void *queued_bundle;

static napi_status napi_get_cb_info(napi_env env, napi_callback_info info, size_t *count, napi_value *args,
    napi_value *receiver, void **data)
{
    (void)env; (void)receiver; (void)data;
    assert(*count >= 6);
    *count = 6;
    memcpy(args, info, 6 * sizeof(*args));
    return napi_ok;
}

static napi_status napi_is_array(napi_env env, napi_value value, bool *result)
{ (void)env; *result = value == &resources; return napi_ok; }

static napi_status napi_get_array_length(napi_env env, napi_value value, uint32_t *count)
{ (void)env; assert(value == &resources); *count = 1; return napi_ok; }

static napi_status napi_get_element(napi_env env, napi_value value, uint32_t index, napi_value *result)
{ (void)env; assert(value == &resources && index == 0 && borrowed_count == 0); *result = &entry; return napi_ok; }

static napi_status napi_get_named_property(napi_env env, napi_value value, const char *name, napi_value *result)
{
    (void)env;
    assert(value == &entry && borrowed_count == 0);
    if (property_count++ == 0) {
        assert(strcmp(name, "name") == 0);
        *result = invalid_name ? NULL : &name_buffer;
    } else {
        assert(strcmp(name, "data") == 0);
        *result = &body_buffer;
        if (expire_buffer) doc_buffer.bytes = NULL;
    }
    return napi_ok;
}

static napi_status napi_is_arraybuffer(napi_env env, napi_value value, bool *result)
{
    (void)env;
    *result = value == &doc_buffer || value == &geo_buffer || value == &digest_buffer ||
        value == &name_buffer || value == &body_buffer;
    return napi_ok;
}

static napi_status napi_get_arraybuffer_info(napi_env env, napi_value value, void **bytes, size_t *length)
{
    (void)env;
    Buffer *buffer = value;
    ++borrowed_count;
    *bytes = buffer->bytes;
    *length = buffer->length;
    return napi_ok;
}

static napi_status napi_typeof(napi_env env, napi_value value, napi_valuetype *type)
{ (void)env; *type = value == NULL ? napi_null : napi_object; return napi_ok; }

static bool clashic_napi_parse_epoch(napi_env env, napi_value value, uint64_t *epoch)
{ (void)env; assert(value == &epoch_value); *epoch = 17; return true; }

static napi_status napi_get_value_bool(napi_env env, napi_value value, bool *result)
{ (void)env; assert(value == &approval_value); *result = true; return napi_ok; }

static napi_status napi_create_promise(napi_env env, napi_deferred *deferred, napi_value *promise)
{ (void)env; *deferred = (void*)1; *promise = (void*)1; return napi_ok; }

static napi_status napi_create_async_work(napi_env env, napi_value resource, napi_value label,
    void (*execute)(napi_env, void *), void (*complete)(napi_env, napi_status, void *),
    void *data, napi_async_work *work)
{
    (void)env; (void)resource; (void)label;
    assert(execute != NULL && complete != NULL);
    *work = data;
    return napi_ok;
}

static napi_status napi_queue_async_work(napi_env env, napi_async_work work)
{
    (void)env;
    if (fail_queue) return 1;
    queued_bundle = work;
    return napi_ok;
}

static napi_status napi_throw_type_error(napi_env env, const char *code, const char *message)
{ (void)env; (void)code; (void)message; ++rejected_inputs; return napi_ok; }

static napi_status napi_throw_error(napi_env env, const char *code, const char *message)
{ (void)env; (void)code; (void)message; return napi_ok; }

static int ClashicLaunchBundleWithChoiceAtEpoch(unsigned char *doc,size_t n,ClashicRuleResourceSpan *r,size_t count,unsigned char *geo,size_t glen,unsigned char *digest,size_t dlen,unsigned long long epoch,int approved){
  native_calls++; assert(n==4 && memcmp(doc,"doc!",4)==0 && count==1 && r[0].name_len==4 && r[0].data_len==4);
  assert(memcmp(r[0].name,"name",4)==0 && memcmp(r[0].data,"body",4)==0 && glen==4 && dlen==32 && geo[0]==9 && digest[0]==7 && epoch==17 && approved==expected_approval); return forced_result;
}
static void *tracked[5]; static size_t sizes[5]; static int freed;
static void checked_free(void *p){ for(int i=0;i<5;i++) if(p==tracked[i]) {const unsigned char *v=p;for(size_t j=0;j<sizes[i];j++)assert(v[j]==0);freed++;} free(p);}
#define CLASHIC_BUNDLE_UNIT_TEST 1
#define free checked_free
#include "../../entry/src/main/cpp/core_bundle_napi.c"
#undef free

static void *make(const void *p,size_t n,int i){void *v=malloc(n);assert(v);memcpy(v,p,n);tracked[i]=v;sizes[i]=n;return v;}
static BundleWork *fixture(void){
  BundleWork *w=calloc(1,sizeof(*w));assert(w); unsigned char geo[4]={9,9,9,9},digest[32];memset(digest,7,sizeof(digest));
  w->doc=make("doc!",4,0);w->doc_len=4;w->count=1;w->entries[0].name=make("name",4,1);w->entries[0].name_len=4;
  w->entries[0].data=make("body",4,2);w->entries[0].data_len=4;w->geo=make(geo,4,3);w->geo_len=4;w->digest=make(digest,32,4);w->digest_len=32;
  w->epoch=17;w->approved=true;w->work=(void*)1;w->deferred=(void*)1;calls=0;native_calls=0;freed=0;atomic_store(&bundle_busy,true);return w;
}

static void check_input_handles(void)
{
    napi_env env = (napi_env)1;
    unsigned char doc[] = "doc!", name[] = "name", body[] = "body";
    unsigned char geo[] = {9, 9, 9, 9}, digest[32];
    memset(digest, 7, sizeof(digest));
    doc_buffer = (Buffer){doc, 4};
    name_buffer = (Buffer){name, 4};
    body_buffer = (Buffer){body, 4};
    geo_buffer = (Buffer){geo, sizeof(geo)};
    digest_buffer = (Buffer){digest, sizeof(digest)};
    napi_value args[] = {&doc_buffer, &resources, &geo_buffer, &digest_buffer, &epoch_value, &approval_value};

    expire_buffer = true;
    assert(ClashicBundleAtEpochAsync(env, args) == NULL);
    assert(property_count == 2 && borrowed_count == 1 && rejected_inputs == 1);
    assert(queued_bundle == NULL && native_calls == 0 && !atomic_load(&bundle_busy));
    expire_buffer = false;
    doc_buffer.bytes = doc;
    property_count = borrowed_count = 0;

    invalid_name = true;
    assert(ClashicBundleAtEpochAsync(env, args) == NULL);
    assert(property_count == 2 && rejected_inputs == 2);
    assert(queued_bundle == NULL && native_calls == 0 && !atomic_load(&bundle_busy));
    invalid_name = false;
    property_count = borrowed_count = 0;

    fail_queue = true;
    assert(ClashicBundleAtEpochAsync(env, args) == NULL);
    assert(property_count == 2 && borrowed_count == 5 && queued_bundle == NULL && !atomic_load(&bundle_busy));
    fail_queue = false;
    property_count = borrowed_count = 0;

    assert(ClashicBundleAtEpochAsync(env, args) != NULL);
    assert(property_count == 2 && borrowed_count == 5 && queued_bundle != NULL && atomic_load(&bundle_busy));
    BundleWork *work = queued_bundle;
    tracked[0] = work->doc; sizes[0] = 4;
    tracked[1] = (void *)work->entries[0].name; sizes[1] = 4;
    tracked[2] = (void *)work->entries[0].data; sizes[2] = 4;
    tracked[3] = work->geo; sizes[3] = sizeof(geo);
    tracked[4] = work->digest; sizes[4] = sizeof(digest);
    memset(doc, 0, sizeof(doc));
    memset(body, 0, sizeof(body));
    ExecuteBundle(NULL, work);
    CompleteBundle(NULL, napi_ok, work);
    assert(native_calls == 1 && freed == 5 && !atomic_load(&bundle_busy));
    queued_bundle = NULL;
}

int main(void){
  check_input_handles();
  forced_result=1;BundleWork *w=fixture();ExecuteBundle(NULL,w);assert(native_calls==1 && w->result==1 && freed==5);CompleteBundle(NULL,napi_ok,w);assert(calls==0 && !atomic_load(&bundle_busy));
  forced_result=0;w=fixture();ExecuteBundle(NULL,w);assert(native_calls==1 && w->result==0 && freed==5);CompleteBundle((void*)1,napi_ok,w);assert(calls==3 && !atomic_load(&bundle_busy));
  forced_result=12;w=fixture();ExecuteBundle(NULL,w);assert(native_calls==1 && w->result==12 && freed==5);CompleteBundle(NULL,napi_ok,w);assert(freed==5 && !atomic_load(&bundle_busy));
  expected_approval=0;w=fixture();w->approved=false;ExecuteBundle(NULL,w);assert(native_calls==1 && freed==5);CompleteBundle(NULL,napi_ok,w);
  w=fixture();CompleteBundle(NULL,1,w);assert(freed==5 && calls==0 && !atomic_load(&bundle_busy));return 0;
}
