#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#ifndef CLASHIC_HEALTH_UNIT_TEST
#include <napi/native_api.h>
#include <dlfcn.h>
#include "core_napi_epoch.h"
/* Link-time resolution; see clashic_core_sym.h. Unreferenced in host tests. */
extern int ClashicCheckHealthAtEpoch(unsigned long long, unsigned int, unsigned int);
extern int ClashicCancelHealthAtEpoch(unsigned long long);
#endif
#include "clashic_core_sym.h"

typedef int (*CheckFn)(unsigned long long,unsigned int,unsigned int);
typedef int (*CancelFn)(unsigned long long);
typedef struct { napi_async_work work; napi_deferred deferred; uint64_t epoch; unsigned int index,timeout; int result; } HealthWork;
typedef struct { napi_async_work work; napi_deferred deferred; uint64_t epoch; int result; } HealthCancelWork;
static atomic_bool health_busy=false, health_cancel_busy=false;
static void RejectHealth(napi_env env,napi_deferred deferred) {
    napi_value message=NULL,error=NULL;
    if(napi_create_string_utf8(env,"health unavailable",NAPI_AUTO_LENGTH,&message)==napi_ok && napi_create_error(env,NULL,message,&error)==napi_ok) (void)napi_reject_deferred(env,deferred,error);
}
static void ExecuteHealth(napi_env env,void *data) {
    (void)env; HealthWork *w=data; CheckFn check=CLASHIC_CORE_SYM(ClashicCheckHealthAtEpoch,CheckFn);
    int native=check ? check((unsigned long long)w->epoch,w->index,w->timeout) : 0;
    /* Preserve the core's fixed 2..38 stage/preparation/worker result. Only 1
       is success; an absent symbol or unexpected value remains the generic 0. */
    w->result=native>=0 && native<=38 ? native : 0;
}
static void CompleteHealth(napi_env env,napi_status status,void *data) {
    HealthWork *w=data;
    if(env) { napi_value value=NULL; if(status==napi_ok && napi_create_int32(env,w->result,&value)==napi_ok) {
        if(napi_resolve_deferred(env,w->deferred,value)!=napi_ok) RejectHealth(env,w->deferred);
    } else RejectHealth(env,w->deferred); (void)napi_delete_async_work(env,w->work); }
    free(w); atomic_store(&health_busy,false);
}
static void ExecuteHealthCancel(napi_env env,void *data) {
    (void)env; HealthCancelWork *w=data; CancelFn cancel=CLASHIC_CORE_SYM(ClashicCancelHealthAtEpoch,CancelFn);
    w->result=cancel && cancel((unsigned long long)w->epoch)==1 ? 1 : 0;
}
static void CompleteHealthCancel(napi_env env,napi_status status,void *data) {
    HealthCancelWork *w=data;
    if(env) { napi_value value=NULL; if(status==napi_ok && napi_create_int32(env,w->result,&value)==napi_ok) {
        if(napi_resolve_deferred(env,w->deferred,value)!=napi_ok) RejectHealth(env,w->deferred);
    } else RejectHealth(env,w->deferred); (void)napi_delete_async_work(env,w->work); }
    free(w); atomic_store(&health_cancel_busy,false);
}

static bool parse_integer(napi_env env,napi_value input,unsigned int min,unsigned int max,unsigned int *out) {
    double value=0; if(napi_get_value_double(env,input,&value)!=napi_ok || !(value>=min && value<=max)) return false;
    unsigned int n=(unsigned int)value; if((double)n!=value)return false; *out=n; return true;
}
#ifndef CLASHIC_HEALTH_UNIT_TEST
napi_value ClashicCheckHealthAtEpochAsync(napi_env env,napi_callback_info info) {
    size_t argc=3; napi_value args[3]={0}; uint64_t epoch=0; unsigned int index=0,timeout=0;
    if(napi_get_cb_info(env,info,&argc,args,NULL,NULL)!=napi_ok || argc!=3 || !clashic_napi_parse_epoch(env,args[0],&epoch) ||
       !parse_integer(env,args[1],0,255,&index) || !parse_integer(env,args[2],1,60000,&timeout)) { napi_throw_type_error(env,NULL,"invalid health arguments"); return NULL; }
    bool expected=false; if(!atomic_compare_exchange_strong(&health_busy,&expected,true)){napi_throw_error(env,NULL,"health unavailable");return NULL;}
    HealthWork *w=calloc(1,sizeof(*w)); if(!w){atomic_store(&health_busy,false);napi_throw_error(env,NULL,"health unavailable");return NULL;}
    w->epoch=epoch; w->index=index; w->timeout=timeout; napi_value promise=NULL,label=NULL;
    if(napi_create_promise(env,&w->deferred,&promise)!=napi_ok || napi_create_string_utf8(env,"clashic health",NAPI_AUTO_LENGTH,&label)!=napi_ok ||
       napi_create_async_work(env,NULL,label,ExecuteHealth,CompleteHealth,w,&w->work)!=napi_ok || napi_queue_async_work(env,w->work)!=napi_ok) {
        if(w->work)(void)napi_delete_async_work(env,w->work); free(w); atomic_store(&health_busy,false); napi_throw_error(env,NULL,"health unavailable"); return NULL;
    }
    return promise;
}
napi_value ClashicCancelHealthAtEpochAsync(napi_env env,napi_callback_info info) {
    size_t argc=1; napi_value arg=NULL; uint64_t epoch=0;
    if(napi_get_cb_info(env,info,&argc,&arg,NULL,NULL)!=napi_ok || argc!=1 || !clashic_napi_parse_epoch(env,arg,&epoch)) { napi_throw_type_error(env,NULL,"invalid health arguments"); return NULL; }
    bool expected=false; if(!atomic_compare_exchange_strong(&health_cancel_busy,&expected,true)){napi_throw_error(env,NULL,"health unavailable");return NULL;}
    HealthCancelWork *w=calloc(1,sizeof(*w)); if(!w){atomic_store(&health_cancel_busy,false);napi_throw_error(env,NULL,"health unavailable");return NULL;} w->epoch=epoch; napi_value promise=NULL,label=NULL;
    if(napi_create_promise(env,&w->deferred,&promise)!=napi_ok || napi_create_string_utf8(env,"clashic health cancel",NAPI_AUTO_LENGTH,&label)!=napi_ok ||
       napi_create_async_work(env,NULL,label,ExecuteHealthCancel,CompleteHealthCancel,w,&w->work)!=napi_ok || napi_queue_async_work(env,w->work)!=napi_ok) {
        if(w->work)(void)napi_delete_async_work(env,w->work); free(w); atomic_store(&health_cancel_busy,false); napi_throw_error(env,NULL,"health unavailable"); return NULL;
    }
    return promise;
}
#endif
