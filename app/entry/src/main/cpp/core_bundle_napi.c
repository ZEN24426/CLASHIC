#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#ifndef CLASHIC_BUNDLE_UNIT_TEST
#include <napi/native_api.h>
#include "core_napi_epoch.h"
#include "libclashic_core.h"
#endif

#define BUNDLE_DOC_MAX (48u * 1024u)
#define BUNDLE_COUNT_MAX 32u
#define BUNDLE_NAME_MAX 512u
#define BUNDLE_ITEM_MAX (4u * 1024u * 1024u)
#define BUNDLE_TOTAL_MAX (16u * 1024u * 1024u)
#define BUNDLE_GEO_MAX (32u * 1024u * 1024u)

typedef struct { const void *data; size_t size; } View;
typedef struct {
    napi_async_work work; napi_deferred deferred; uint64_t epoch; int result; bool approved;
    unsigned char *doc; size_t doc_len; ClashicRuleResourceSpan entries[BUNDLE_COUNT_MAX]; size_t count;
    unsigned char *geo; size_t geo_len; unsigned char *digest; size_t digest_len;
} BundleWork;
static atomic_bool bundle_busy = false;

static void wipe_free(void *p, size_t n) {
    if (!p) return; volatile unsigned char *v=(volatile unsigned char *)p;
    for (size_t i=0;i<n;i++) v[i]=0; free(p);
}
static void cleanup(BundleWork *w) {
    if (!w) return;
    wipe_free(w->doc,w->doc_len); w->doc=NULL; w->doc_len=0;
    for (size_t i=0;i<w->count;i++) {
        wipe_free((void *)w->entries[i].name,w->entries[i].name_len);
        wipe_free((void *)w->entries[i].data,w->entries[i].data_len);
        w->entries[i].name=NULL; w->entries[i].data=NULL;
    }
    w->count=0; wipe_free(w->geo,w->geo_len); w->geo=NULL; w->geo_len=0;
    wipe_free(w->digest,w->digest_len); w->digest=NULL; w->digest_len=0;
}
static void release(BundleWork *w) { cleanup(w); free(w); atomic_store(&bundle_busy,false); }
static bool view_buffer(napi_env env, napi_value value, View *out, size_t max) {
    bool is_buffer=false; void *p=NULL; size_t n=0;
    if (napi_is_arraybuffer(env,value,&is_buffer)!=napi_ok || !is_buffer ||
        napi_get_arraybuffer_info(env,value,&p,&n)!=napi_ok || !p || n==0 || n>max) return false;
    out->data=p; out->size=n; return true;
}
static bool is_null(napi_env env, napi_value value) { napi_valuetype kind; return napi_typeof(env,value,&kind)==napi_ok && kind==napi_null; }
static unsigned char *copy_view(View v) {
    unsigned char *out=(unsigned char *)malloc(v.size); if (out) memcpy(out,v.data,v.size); return out;
}
static void ExecuteBundle(napi_env env, void *data) {
    (void)env; BundleWork *w=(BundleWork *)data;
    w->result=(int)ClashicLaunchBundleWithChoiceAtEpoch(w->doc,w->doc_len,w->entries,w->count,w->geo,w->geo_len,w->digest,w->digest_len,(unsigned long long)w->epoch,w->approved ? 1 : 0);
    cleanup(w);
}
static void RejectBundle(napi_env env,napi_deferred deferred) {
    napi_value message=NULL,error=NULL;
    if (napi_create_string_utf8(env,"bundle unavailable",NAPI_AUTO_LENGTH,&message)==napi_ok && napi_create_error(env,NULL,message,&error)==napi_ok) (void)napi_reject_deferred(env,deferred,error);
}
static void CompleteBundle(napi_env env,napi_status status,void *data) {
    BundleWork *w=(BundleWork *)data;
    if (env) {
        napi_value result=NULL;
        if (status==napi_ok && napi_create_int32(env,w->result,&result)==napi_ok) {
            if (napi_resolve_deferred(env,w->deferred,result)!=napi_ok) RejectBundle(env,w->deferred);
        } else RejectBundle(env,w->deferred);
        (void)napi_delete_async_work(env,w->work);
    }
    release(w);
}

napi_value ClashicBundleAtEpochAsync(napi_env env, napi_callback_info info) {
    size_t argc=6; napi_value args[6]={0}; uint64_t epoch=0; bool approved=false;
    napi_value name_values[BUNDLE_COUNT_MAX]={0}, body_values[BUNDLE_COUNT_MAX]={0};
    View doc={0},names[BUNDLE_COUNT_MAX]={0},bodies[BUNDLE_COUNT_MAX]={0},geo={0},digest={0};
    bool is_array=false; uint32_t count=0; size_t total=0;
    if (napi_get_cb_info(env,info,&argc,args,NULL,NULL)!=napi_ok || argc!=6 ||
        napi_is_array(env,args[1],&is_array)!=napi_ok || !is_array ||
        napi_get_array_length(env,args[1],&count)!=napi_ok || count>BUNDLE_COUNT_MAX ||
        !clashic_napi_parse_epoch(env,args[4],&epoch) || napi_get_value_bool(env,args[5],&approved)!=napi_ok) goto invalid;

    // Property reads may run JavaScript. Finish them before borrowing any buffers.
    for (uint32_t i=0; i<count; i++) {
        napi_value item=NULL;
        if (napi_get_element(env,args[1],i,&item)!=napi_ok ||
            napi_get_named_property(env,item,"name",&name_values[i])!=napi_ok ||
            napi_get_named_property(env,item,"data",&body_values[i])!=napi_ok) goto invalid;
    }
    if (!view_buffer(env,args[0],&doc,BUNDLE_DOC_MAX)) goto invalid;
    if (is_null(env,args[2])) { if (!is_null(env,args[3])) goto invalid; }
    else if (!view_buffer(env,args[2],&geo,BUNDLE_GEO_MAX) || !view_buffer(env,args[3],&digest,32) || digest.size!=32) goto invalid;
    for (uint32_t i=0;i<count;i++) {
        if (!view_buffer(env,name_values[i],&names[i],BUNDLE_NAME_MAX) ||
            !view_buffer(env,body_values[i],&bodies[i],BUNDLE_ITEM_MAX)) goto invalid;
        total+=bodies[i].size; if (total>BUNDLE_TOTAL_MAX) goto invalid;
    }
    bool expected=false;
    if (!atomic_compare_exchange_strong(&bundle_busy,&expected,true)) { napi_throw_error(env,NULL,"bundle unavailable"); return NULL; }
    BundleWork *w=(BundleWork *)calloc(1,sizeof(*w));
    if (!w) { atomic_store(&bundle_busy,false); napi_throw_error(env,NULL,"bundle unavailable"); return NULL; }
    w->epoch=epoch; w->approved=approved; w->doc_len=doc.size; w->doc=copy_view(doc); if (!w->doc) goto fail;
    for (uint32_t i=0;i<count;i++) {
        w->count=i+1; w->entries[i].name_len=names[i].size; w->entries[i].data_len=bodies[i].size;
        w->entries[i].name=copy_view(names[i]); w->entries[i].data=copy_view(bodies[i]);
        if (!w->entries[i].name || !w->entries[i].data) goto fail;
    }
    if (geo.size) { w->geo_len=geo.size; w->digest_len=digest.size; w->geo=copy_view(geo); w->digest=copy_view(digest); if (!w->geo || !w->digest) goto fail; }
    napi_value promise=NULL,label=NULL;
    if (napi_create_promise(env,&w->deferred,&promise)!=napi_ok ||
        napi_create_string_utf8(env,"clashic bundle",NAPI_AUTO_LENGTH,&label)!=napi_ok ||
        napi_create_async_work(env,NULL,label,ExecuteBundle,CompleteBundle,w,&w->work)!=napi_ok ||
        napi_queue_async_work(env,w->work)!=napi_ok) goto fail;
    return promise;
fail:
    if (w->work) (void)napi_delete_async_work(env,w->work); release(w);
    napi_throw_error(env,NULL,"bundle unavailable"); return NULL;
invalid:
    napi_throw_type_error(env,NULL,"invalid bundle arguments"); return NULL;
}
