#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#ifndef CLASHIC_FETCH_UNIT_TEST
#include <napi/native_api.h>
#include <dlfcn.h>
#include "core_napi_epoch.h"
/* Link-time resolution; see clashic_core_sym.h. Unreferenced in host tests. */
extern int ClashicFetchRuleAtEpoch(unsigned char *, size_t, unsigned int, unsigned long long, unsigned char **, size_t *);
extern int ClashicCancelRuleFetchAtEpoch(unsigned long long);
extern void ClashicFreeRuleBody(unsigned char *, size_t);
#endif
#include "clashic_core_sym.h"

#define FETCH_URL_MAX 4096u
#define FETCH_BODY_MAX (4u*1024u*1024u)
typedef int (*FetchFn)(unsigned char *,size_t,unsigned int,unsigned long long,unsigned char **,size_t *);
typedef int (*CancelFn)(unsigned long long);
typedef void (*FreeFn)(unsigned char *,size_t);
typedef struct { napi_async_work work; napi_deferred deferred; uint64_t epoch; unsigned int behavior;
    unsigned char *url; size_t url_len; unsigned char *body; size_t body_len; FreeFn free_body; int ok; int reason; } FetchWork;
typedef struct { napi_async_work work; napi_deferred deferred; uint64_t epoch; int ok; } CancelWork;
static atomic_bool fetch_busy=false, cancel_busy=false;

static void wipe_free(void *p,size_t n) { if(!p)return; volatile unsigned char *v=p; for(size_t i=0;i<n;i++)v[i]=0; free(p); }
static void free_fetch(FetchWork *w) {
    wipe_free(w->url, w->url_len);
    if (w->body && w->free_body) w->free_body(w->body, w->body_len);
    free(w);
}
/* Fixed failure classes from ClashicFetchRuleAtEpoch (2..7). The message keeps
 * a fixed prefix and a fixed three-digit code only; no URL, address, body or
 * lower-level error text is transferred. */
static const char *fetch_failure_message(int result) {
    switch (result) {
        case 2: return "resource unavailable 181";
        case 3: return "resource unavailable 182";
        case 4: return "resource unavailable 183";
        case 5: return "resource unavailable 184";
        case 6: return "resource unavailable 185";
        case 7: return "resource unavailable 186";
        case 8: return "resource unavailable 191";
        case 9: return "resource unavailable 192";
        case 10: return "resource unavailable 204";
        case 11: return "resource unavailable 205";
        case 20: return "resource unavailable 207";
        case 21: return "resource unavailable 208";
        case 22: return "resource unavailable 209";
        case 23: return "resource unavailable 210";
        case 24: return "resource unavailable 211";
        case 25: return "resource unavailable 212";
        case 26: return "resource unavailable 213";
        case 27: return "resource unavailable 214";
        case 28: return "resource unavailable 215";
        case 29: return "resource unavailable 216";
        case 30: return "resource unavailable 217";
        case 31: return "resource unavailable 218";
        case 32: return "resource unavailable 219";
        case 33: return "resource unavailable 220";
        case 34: return "resource unavailable 221";
        case 35: return "resource unavailable 222";
        default: return "resource unavailable";
    }
}
static void reject_class(napi_env env,napi_deferred deferred,int reason) {
    napi_value message=NULL,error=NULL;
    if(napi_create_string_utf8(env,fetch_failure_message(reason),NAPI_AUTO_LENGTH,&message)==napi_ok && napi_create_error(env,NULL,message,&error)==napi_ok) (void)napi_reject_deferred(env,deferred,error);
}
static void reject(napi_env env,napi_deferred deferred) {
    reject_class(env,deferred,0);
}
static void ExecuteFetch(napi_env env,void *data) {
    (void)env; FetchWork *w=data;
    FetchFn fetch=CLASHIC_CORE_SYM(ClashicFetchRuleAtEpoch,FetchFn);
    w->free_body=CLASHIC_CORE_SYM(ClashicFreeRuleBody,FreeFn);
    int result = (fetch && w->free_body) ? fetch(w->url,w->url_len,w->behavior,(unsigned long long)w->epoch,&w->body,&w->body_len) : 0;
    if(result==1 && w->body && w->body_len>0 && w->body_len<=FETCH_BODY_MAX) w->ok=1;
    else if(result>=2 && result<=35) w->reason=result;
    else if(result==1) w->reason=10; /* success result with rejected body */
    else w->reason=11;               /* symbol missing or generic zero */
    wipe_free(w->url,w->url_len); w->url=NULL; w->url_len=0;
}
static void CompleteFetch(napi_env env,napi_status status,void *data) {
    FetchWork *w=data;
    /* The Go work has finished before this callback runs. Release the
     * single-flight flag before settling the promise: the JS caller can issue
     * the next sequential request as soon as it observes the settlement, and
     * clearing later (in release_fetch) made that next call see a false
     * "busy" rejection on device (step 200, 2026-11-25). Only release once:
     * settling the promise may allow another request to claim the flag. */
    atomic_store(&fetch_busy,false);
    if(env) {
        napi_value result=NULL; void *dest=NULL; bool resolved=false;
        if(status==napi_ok && w->ok && napi_create_arraybuffer(env,w->body_len,&dest,&result)==napi_ok && dest) {
            memcpy(dest,w->body,w->body_len); resolved=napi_resolve_deferred(env,w->deferred,result)==napi_ok;
            if(!resolved){volatile unsigned char *v=dest;for(size_t i=0;i<w->body_len;i++)v[i]=0;}
        }
        if(!resolved)reject_class(env,w->deferred,w->reason); (void)napi_delete_async_work(env,w->work);
    }
    free_fetch(w);
}
#ifndef CLASHIC_FETCH_UNIT_TEST
napi_value ClashicFetchProtectedRuleAsync(napi_env env,napi_callback_info info) {
    size_t argc=3,n=0; napi_value args[3]={0}; bool buffer=false; void *url=NULL; int32_t behavior=0; uint64_t epoch=0;
    if(napi_get_cb_info(env,info,&argc,args,NULL,NULL)!=napi_ok || argc!=3 || napi_is_arraybuffer(env,args[0],&buffer)!=napi_ok || !buffer ||
       napi_get_arraybuffer_info(env,args[0],&url,&n)!=napi_ok || !url || n==0 || n>FETCH_URL_MAX ||
       napi_get_value_int32(env,args[1],&behavior)!=napi_ok || (behavior!=1 && behavior!=2) || !clashic_napi_parse_epoch(env,args[2],&epoch)) {
        napi_throw_type_error(env,NULL,"invalid resource arguments"); return NULL;
    }
    bool expected=false; if(!atomic_compare_exchange_strong(&fetch_busy,&expected,true)){napi_throw_error(env,NULL,"resource busy");return NULL;}
    FetchWork *w=calloc(1,sizeof(*w)); if(!w){atomic_store(&fetch_busy,false);napi_throw_error(env,NULL,"resource allocation");return NULL;}
    w->url=malloc(n); w->url_len=n; w->behavior=(unsigned int)behavior; w->epoch=epoch; if(!w->url)goto fail; memcpy(w->url,url,n);
    napi_value promise=NULL,label=NULL;
    if(napi_create_promise(env,&w->deferred,&promise)!=napi_ok || napi_create_string_utf8(env,"clashic resource",NAPI_AUTO_LENGTH,&label)!=napi_ok ||
       napi_create_async_work(env,NULL,label,ExecuteFetch,CompleteFetch,w,&w->work)!=napi_ok || napi_queue_async_work(env,w->work)!=napi_ok) goto fail;
    return promise;
fail:
    if (w->work) (void)napi_delete_async_work(env, w->work);
    free_fetch(w);
    atomic_store(&fetch_busy, false);
    napi_throw_error(env, NULL, "resource allocation");
    return NULL;
}
#endif
static void ExecuteCancel(napi_env env,void *data) {
    (void)env; CancelWork *w=data; CancelFn cancel=CLASHIC_CORE_SYM(ClashicCancelRuleFetchAtEpoch,CancelFn);
    w->ok=cancel && cancel((unsigned long long)w->epoch)==1 ? 1 : 0;
}
static void CompleteCancel(napi_env env,napi_status status,void *data) {
    CancelWork *w=data;
    if(env) { napi_value result=NULL; if(status==napi_ok && napi_create_int32(env,w->ok,&result)==napi_ok) {
        if(napi_resolve_deferred(env,w->deferred,result)!=napi_ok)reject(env,w->deferred);
    } else reject(env,w->deferred); (void)napi_delete_async_work(env,w->work); }
    free(w); atomic_store(&cancel_busy,false);
}
#ifndef CLASHIC_FETCH_UNIT_TEST
napi_value ClashicCancelProtectedRuleFetchAsync(napi_env env,napi_callback_info info) {
    size_t argc=1; napi_value arg=NULL; uint64_t epoch=0;
    if(napi_get_cb_info(env,info,&argc,&arg,NULL,NULL)!=napi_ok || argc!=1 || !clashic_napi_parse_epoch(env,arg,&epoch)) { napi_throw_type_error(env,NULL,"invalid resource arguments"); return NULL; }
    bool expected=false; if(!atomic_compare_exchange_strong(&cancel_busy,&expected,true)){napi_throw_error(env,NULL,"resource unavailable");return NULL;}
    CancelWork *w=calloc(1,sizeof(*w)); if(!w){atomic_store(&cancel_busy,false);napi_throw_error(env,NULL,"resource unavailable");return NULL;} w->epoch=epoch;
    napi_value promise=NULL,label=NULL;
    if(napi_create_promise(env,&w->deferred,&promise)!=napi_ok || napi_create_string_utf8(env,"clashic resource cancel",NAPI_AUTO_LENGTH,&label)!=napi_ok ||
       napi_create_async_work(env,NULL,label,ExecuteCancel,CompleteCancel,w,&w->work)!=napi_ok || napi_queue_async_work(env,w->work)!=napi_ok) {
        if(w->work)(void)napi_delete_async_work(env,w->work);free(w);atomic_store(&cancel_busy,false);napi_throw_error(env,NULL,"resource unavailable");return NULL;
    }
    return promise;
}
#endif
