#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "../../entry/src/main/cpp/core_napi_epoch.h"

#define RTLD_DEFAULT ((void*)0)
static int closed, consumed, duplicated, called, failqueue, missing, statusCode, n_calls; static double fdvalue=5; static char *epochtext="17";
static void (*execute_fn)(napi_env,void*); static void (*complete_fn)(napi_env,napi_status,void*); static void *workdata;
static int clashic_tun_duplicate_fd(int fd){assert(fd==5);duplicated++;return 37;}
static void clashic_tun_close_fd(int fd){assert(fd==37);closed++;}
static int native_start(int fd,unsigned long long epoch){assert(fd==37 && epoch==17);called++;consumed++;return statusCode;}
static void *dlsym(void *x,const char *n){(void)x;assert(strcmp(n,"ClashicStartRestrictedTunAtEpoch")==0);return missing?NULL:(void*)native_start;}
napi_status napi_get_cb_info(napi_env e,napi_callback_info i,size_t *n,napi_value *a,napi_value *b,void **c){(void)e;(void)i;(void)b;(void)c;*n=2;a[0]=&fdvalue;a[1]=epochtext;return napi_ok;}
napi_status napi_get_value_double(napi_env e,napi_value v,double *x){(void)e;*x=*(double*)v;return napi_ok;}
napi_status napi_get_value_string_utf8(napi_env e,napi_value v,char *out,size_t cap,size_t *n){(void)e;const char *s=v;*n=strlen(s);if(out){assert(cap>*n);memcpy(out,s,*n+1);}return napi_ok;}
napi_status napi_throw_type_error(napi_env e,const char *c,const char *s){(void)e;(void)c;(void)s;n_calls++;return napi_ok;}
napi_status napi_throw_error(napi_env e,const char *c,const char *s){return napi_throw_type_error(e,c,s);}
napi_status napi_create_promise(napi_env e,napi_deferred *d,napi_value *p){(void)e;*d=(void*)1;*p=(void*)1;return napi_ok;}
napi_status napi_create_string_utf8(napi_env e,const char *s,unsigned long long n,napi_value *v){(void)e;(void)s;(void)n;n_calls++;*v=(void*)1;return napi_ok;}
napi_status napi_create_error(napi_env e,napi_value a,napi_value b,napi_value *v){(void)e;(void)a;(void)b;n_calls++;*v=(void*)1;return napi_ok;}
napi_status napi_reject_deferred(napi_env e,napi_deferred d,napi_value v){(void)e;(void)d;(void)v;n_calls++;return napi_ok;}
napi_status napi_create_int32(napi_env e,int n,napi_value *v){(void)e;(void)n;n_calls++;*v=(void*)1;return napi_ok;}
napi_status napi_resolve_deferred(napi_env e,napi_deferred d,napi_value v){(void)e;(void)d;(void)v;n_calls++;return napi_ok;}
napi_status napi_create_async_work(napi_env e,napi_value r,napi_value name,napi_async_execute_callback x,napi_async_complete_callback c,void *data,napi_async_work *work){(void)e;(void)r;(void)name;execute_fn=x;complete_fn=c;workdata=data;*work=(void*)1;return napi_ok;}
napi_status napi_queue_async_work(napi_env e,napi_async_work w){(void)e;(void)w;return failqueue?napi_generic_failure:napi_ok;}
napi_status napi_delete_async_work(napi_env e,napi_async_work w){(void)e;(void)w;n_calls++;return napi_ok;}
#define CLASHIC_RESTRICTED_TUN_TEST 1
#include "../../entry/src/main/cpp/core_restricted_tun_napi.c"
int main(void){
 napi_env env=(void*)1;
 fdvalue=NAN;assert(!ClashicRestrictedTunStartAtEpochAsync(env,NULL));fdvalue=5.5;assert(!ClashicRestrictedTunStartAtEpochAsync(env,NULL));fdvalue=-1;assert(!ClashicRestrictedTunStartAtEpochAsync(env,NULL));fdvalue=5;
 epochtext="01";assert(!ClashicRestrictedTunStartAtEpochAsync(env,NULL));
 epochtext="18446744073709551616";assert(!ClashicRestrictedTunStartAtEpochAsync(env,NULL));
 epochtext="184467440737095516150";assert(!ClashicRestrictedTunStartAtEpochAsync(env,NULL));
 assert(duplicated==0);epochtext="17";
 failqueue=1;assert(!ClashicRestrictedTunStartAtEpochAsync(env,NULL));assert(closed==1 && duplicated==1 && !atomic_load(&restricted_tun_busy));failqueue=0;
 missing=1;assert(ClashicRestrictedTunStartAtEpochAsync(env,NULL));assert(!ClashicRestrictedTunStartAtEpochAsync(env,NULL));assert(duplicated==2);execute_fn(NULL,workdata);assert(called==0);complete_fn(env,napi_ok,workdata);assert(closed==2 && !atomic_load(&restricted_tun_busy));
 missing=0;statusCode=0;assert(ClashicRestrictedTunStartAtEpochAsync(env,NULL));execute_fn(NULL,workdata);assert(called==1 && consumed==1);assert(atomic_load(&restricted_tun_busy));assert(!ClashicRestrictedTunStartAtEpochAsync(env,NULL));complete_fn(env,napi_ok,workdata);assert(closed==2);
 statusCode=1;assert(ClashicRestrictedTunStartAtEpochAsync(env,NULL));execute_fn(NULL,workdata);assert(called==2 && consumed==2);n_calls=0;complete_fn(NULL,napi_ok,workdata);assert(n_calls==0 && closed==2 && !atomic_load(&restricted_tun_busy));
 assert(ClashicRestrictedTunStartAtEpochAsync(env,NULL));n_calls=0;complete_fn(NULL,1,workdata);assert(n_calls==0 && closed==3 && called==2 && !atomic_load(&restricted_tun_busy));
 return 0;
}

