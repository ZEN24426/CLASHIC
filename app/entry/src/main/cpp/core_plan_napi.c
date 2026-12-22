#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#ifndef CLASHIC_PLAN_UNIT_TEST
#include <napi/native_api.h>
#include <dlfcn.h>
#include "core_napi_epoch.h"
/* Link-time resolution: RTLD_DEFAULT cannot see the core's exports from the
 * RTLD_LOCAL NAPI module (device step171, 2026-11-25). Signatures match the
 * cgo-generated prebuilt/libclashic_core.h exactly. Unreferenced in host tests. */
extern int ClashicPlanRuleResourcesWithChoiceAtEpoch(unsigned char *, size_t, unsigned char **, size_t *, unsigned long long, int);
extern void ClashicFreeRuleResourcePlan(unsigned char *, size_t);
#endif
#include "clashic_core_sym.h"

#define PLAN_DOC_MAX (48u*1024u)
#define PLAN_OUT_MAX (256u*1024u)
typedef int (*PlanFn)(unsigned char *,size_t,unsigned char **,size_t *,unsigned long long,int);
typedef void (*FreePlanFn)(unsigned char *,size_t);
typedef struct { napi_async_work work; napi_deferred deferred; unsigned char *doc; size_t doc_len; unsigned char *out; size_t out_len; FreePlanFn free_plan; uint64_t epoch; bool approved; int ok; int reason; } PlanWork;
/* Fixed failure reasons only; never configuration content. */
#define CLASHIC_PLAN_REASON_REJECTED 1
#define CLASHIC_PLAN_REASON_MISSING 2
#define CLASHIC_PLAN_REASON_INVALID 3
static atomic_bool plan_busy=false;
static void wipe_free(void *p,size_t n) { if (!p) return; volatile unsigned char *v=p; for(size_t i=0;i<n;i++)v[i]=0; free(p); }
static void release(PlanWork *w) { if(!w)return; wipe_free(w->doc,w->doc_len); if(w->out && w->free_plan)w->free_plan(w->out,w->out_len); free(w); atomic_store(&plan_busy,false); }
static void ExecutePlan(napi_env env,void *data) {
    (void)env; PlanWork *w=data;
    PlanFn plan=CLASHIC_CORE_SYM(ClashicPlanRuleResourcesWithChoiceAtEpoch,PlanFn);
    w->free_plan=CLASHIC_CORE_SYM(ClashicFreeRuleResourcePlan,FreePlanFn);
    if(!plan || !w->free_plan) { w->reason=CLASHIC_PLAN_REASON_MISSING; }
    else if(plan(w->doc,w->doc_len,&w->out,&w->out_len,(unsigned long long)w->epoch,w->approved ? 1 : 0)!=1) { w->reason=CLASHIC_PLAN_REASON_REJECTED; }
    else if(!w->out || w->out_len==0 || w->out_len>PLAN_OUT_MAX) { w->reason=CLASHIC_PLAN_REASON_INVALID; }
    else w->ok=1;
    wipe_free(w->doc,w->doc_len); w->doc=NULL; w->doc_len=0;
}
static void RejectPlanReason(napi_env env,napi_deferred deferred,int reason) {
    napi_value message=NULL,error=NULL;
    const char *text = reason==CLASHIC_PLAN_REASON_MISSING ? "resource plan symbol missing"
        : reason==CLASHIC_PLAN_REASON_REJECTED ? "resource plan policy rejected"
        : reason==CLASHIC_PLAN_REASON_INVALID ? "resource plan output invalid"
        : "resource plan unavailable";
    if(napi_create_string_utf8(env,text,NAPI_AUTO_LENGTH,&message)==napi_ok && napi_create_error(env,NULL,message,&error)==napi_ok) (void)napi_reject_deferred(env,deferred,error);
}
static void CompletePlan(napi_env env,napi_status status,void *data) {
    PlanWork *w=data;
    if(env) {
        napi_value result=NULL; void *dest=NULL; bool resolved=false;
        if(status==napi_ok && w->ok && napi_create_arraybuffer(env,w->out_len,&dest,&result)==napi_ok && dest) {
            memcpy(dest,w->out,w->out_len); resolved=napi_resolve_deferred(env,w->deferred,result)==napi_ok;
            if(!resolved) { volatile unsigned char *v=dest; for(size_t i=0;i<w->out_len;i++)v[i]=0; }
        }
        if(!resolved) RejectPlanReason(env,w->deferred,w->reason);
        (void)napi_delete_async_work(env,w->work);
    }
    release(w);
}
#ifndef CLASHIC_PLAN_UNIT_TEST
napi_value ClashicResourcePlanAsync(napi_env env,napi_callback_info info) {
    size_t argc=3,n=0; napi_value args[3]={0}; bool buffer=false, approved=false; void *source=NULL;
    uint64_t epoch=0;
    if(napi_get_cb_info(env,info,&argc,args,NULL,NULL)!=napi_ok || argc!=3 || napi_is_arraybuffer(env,args[0],&buffer)!=napi_ok || !buffer ||
       napi_get_arraybuffer_info(env,args[0],&source,&n)!=napi_ok || !source || n==0 || n>PLAN_DOC_MAX ||
       !clashic_napi_parse_epoch(env,args[1],&epoch) || napi_get_value_bool(env,args[2],&approved)!=napi_ok) { napi_throw_type_error(env,NULL,"invalid resource plan arguments"); return NULL; }
    bool expected=false; if(!atomic_compare_exchange_strong(&plan_busy,&expected,true)){napi_throw_error(env,NULL,"resource plan unavailable");return NULL;}
    PlanWork *w=calloc(1,sizeof(*w)); if(!w){atomic_store(&plan_busy,false);napi_throw_error(env,NULL,"resource plan unavailable");return NULL;}
    w->epoch=epoch; w->approved=approved; w->doc=malloc(n); w->doc_len=n; if(!w->doc)goto fail; memcpy(w->doc,source,n);
    napi_value promise=NULL,label=NULL;
    if(napi_create_promise(env,&w->deferred,&promise)!=napi_ok || napi_create_string_utf8(env,"clashic resource plan",NAPI_AUTO_LENGTH,&label)!=napi_ok ||
       napi_create_async_work(env,NULL,label,ExecutePlan,CompletePlan,w,&w->work)!=napi_ok || napi_queue_async_work(env,w->work)!=napi_ok) goto fail;
    return promise;
fail:
    if(w->work)(void)napi_delete_async_work(env,w->work); release(w); napi_throw_error(env,NULL,"resource plan unavailable");return NULL;
}
#endif
