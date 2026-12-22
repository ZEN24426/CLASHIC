#include <stdbool.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#ifndef CLASHIC_NODE_DISABLE_UNIT_TEST
#include <napi/native_api.h>
#include <dlfcn.h>
#include "core_napi_epoch.h"
#endif
#include "clashic_core_sym.h"

#define CLASHIC_NODE_COUNT_MAX 1000u
#define CLASHIC_NODE_NAME_MAX 512u
#define CLASHIC_NODE_BYTES_MAX (CLASHIC_NODE_COUNT_MAX * CLASHIC_NODE_NAME_MAX)
typedef struct { const unsigned char *name; size_t name_len; } ClashicDisabledNodeSpan;
#ifndef CLASHIC_NODE_DISABLE_UNIT_TEST
/* Link-time resolution; see clashic_core_sym.h. Unreferenced in host tests. */
extern int ClashicSetDisabledNodesAtEpoch(ClashicDisabledNodeSpan *, size_t, unsigned long long);
#endif
typedef int (*ClashicDisableFn)(ClashicDisabledNodeSpan *,size_t,unsigned long long);
typedef struct {
    napi_async_work work;
    napi_deferred deferred;
    ClashicDisabledNodeSpan *nodes;
    size_t count;
    uint64_t epoch;
    int result;
} ClashicDisableWork;
static atomic_bool disable_busy = false;
static void wipe(void *data,size_t size) { volatile unsigned char *p=data; while(size-- > 0) *p++=0; }
static void release_disable(ClashicDisableWork *w) {
    if (!w) return;
    if (w->nodes) {
        for(size_t i=0;i<w->count;i++) if(w->nodes[i].name) {
            wipe((void *)w->nodes[i].name,w->nodes[i].name_len);
            free((void *)w->nodes[i].name);
        }
        free(w->nodes);
    }
    wipe(w,sizeof(*w)); free(w); atomic_store(&disable_busy,false);
}
static void ExecuteDisable(napi_env env,void *data) {
    (void)env; ClashicDisableWork *w=data;
    ClashicDisableFn fn=CLASHIC_CORE_SYM(ClashicSetDisabledNodesAtEpoch,ClashicDisableFn);
    w->result=fn && fn(w->nodes,w->count,(unsigned long long)w->epoch)==1 ? 1:0;
}
static void RejectDisable(napi_env env,napi_deferred deferred) {
    napi_value message=NULL,error=NULL;
    if(napi_create_string_utf8(env,"node selection unavailable",NAPI_AUTO_LENGTH,&message)==napi_ok &&
       napi_create_error(env,NULL,message,&error)==napi_ok) (void)napi_reject_deferred(env,deferred,error);
}
static void CompleteDisable(napi_env env,napi_status status,void *data) {
    ClashicDisableWork *w=data;
    napi_deferred deferred=w->deferred;
    napi_async_work work=w->work;
    int result=w->result;
    // Release the single-flight slot before promise continuations can run.
    release_disable(w);
    if (env) {
        napi_value value=NULL;
        if(status==napi_ok && napi_create_int32(env,result,&value)==napi_ok) {
            if(napi_resolve_deferred(env,deferred,value)!=napi_ok) RejectDisable(env,deferred);
        } else RejectDisable(env,deferred);
        (void)napi_delete_async_work(env,work);
    }
}
#ifndef CLASHIC_NODE_DISABLE_UNIT_TEST
napi_value ClashicSetDisabledNodesAtEpochAsync(napi_env env,napi_callback_info info) {
    size_t argc=2,total=0; napi_value args[2]={0}; uint64_t epoch=0;
    bool is_array=false; uint32_t count=0;
    if(napi_get_cb_info(env,info,&argc,args,NULL,NULL)!=napi_ok || argc!=2 ||
       napi_is_array(env,args[0],&is_array)!=napi_ok || !is_array || napi_get_array_length(env,args[0],&count)!=napi_ok || count>CLASHIC_NODE_COUNT_MAX ||
       !clashic_napi_parse_epoch(env,args[1],&epoch)) goto invalid;
    bool expected=false;
    if(!atomic_compare_exchange_strong(&disable_busy,&expected,true)) { napi_throw_error(env,NULL,"node selection unavailable"); return NULL; }
    ClashicDisableWork *w=calloc(1,sizeof(*w));
    if(!w) { atomic_store(&disable_busy,false); napi_throw_error(env,NULL,"node selection unavailable"); return NULL; }
    w->epoch=epoch;
    if(count>0) { w->nodes=calloc(count,sizeof(*w->nodes)); if(!w->nodes) goto fail; }
    for(uint32_t i=0;i<count;i++) {
        napi_value item=NULL; bool buffer=false; void *source=NULL; size_t size=0;
        if(napi_get_element(env,args[0],i,&item)!=napi_ok || napi_is_arraybuffer(env,item,&buffer)!=napi_ok || !buffer ||
           napi_get_arraybuffer_info(env,item,&source,&size)!=napi_ok || !source || size==0 || size>CLASHIC_NODE_NAME_MAX) goto fail;
        total+=size; if(total>CLASHIC_NODE_BYTES_MAX) goto fail;
        unsigned char *copy=malloc(size); if(!copy) goto fail;
        memcpy(copy,source,size); w->nodes[i].name=copy; w->nodes[i].name_len=size; w->count=i+1;
    }
    napi_value promise=NULL,label=NULL;
    if(napi_create_promise(env,&w->deferred,&promise)!=napi_ok ||
       napi_create_string_utf8(env,"clashic node selection",NAPI_AUTO_LENGTH,&label)!=napi_ok ||
       napi_create_async_work(env,NULL,label,ExecuteDisable,CompleteDisable,w,&w->work)!=napi_ok ||
       napi_queue_async_work(env,w->work)!=napi_ok) goto fail;
    return promise;
fail:
    if(w->work) (void)napi_delete_async_work(env,w->work);
    release_disable(w); napi_throw_error(env,NULL,"node selection unavailable"); return NULL;
invalid:
    napi_throw_type_error(env,NULL,"invalid node selection"); return NULL;
}
#endif

