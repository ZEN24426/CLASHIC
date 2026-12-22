#include <napi/native_api.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

static int fail_stage, calls, throws, core_calls, core_frees, closes, resolved, rejected, result_value, wipe_failures;
static int secret_embedded_nul;
static const char *home = "/data/storage/el2/base/haps/entry/files/clashic-core";
static const char *secret = "synthetic-secret";
static const char *epoch = "18446744073709551615";
static char core_response[32];
static unsigned long long called_epoch;
static struct { void *p; size_t n; } bytes_alloc[16];
static napi_async_execute_callback execute_callback;
static napi_async_complete_callback complete_callback;
static void *async_data;
static void *checked_calloc(size_t n, size_t s) {
    void *p = calloc(n,s);
    if (p && s == 1) for (int i=0;i<16;i++) if (!bytes_alloc[i].p) { bytes_alloc[i].p=p; bytes_alloc[i].n=n; break; }
    return p;
}
static void checked_free(void *p) {
    for (int i=0;i<16;i++) if (bytes_alloc[i].p == p) {
        unsigned char *b=p;
        for (size_t j=0;j<bytes_alloc[i].n;j++) if (b[j] != 0) wipe_failures++;
        bytes_alloc[i].p=NULL; bytes_alloc[i].n=0; break;
    }
    free(p);
}
char *ClashicLaunchAtEpoch(char *h,char *s,unsigned long long e) {
    core_calls++; called_epoch=e;
    if (strcmp(h, home) || strcmp(s, secret)) wipe_failures++;
    return core_response;
}
void ClashicFree(char *p) { if (p == core_response) core_frees++; }
napi_status napi_get_cb_info(napi_env e,napi_callback_info i,size_t *n,napi_value *a,napi_value *t,void **d) {
    (void)e;(void)i;(void)t;(void)d; *n=3; a[0]=(void*)1;a[1]=(void*)2;a[2]=(void*)3; return napi_ok;
}
napi_status napi_get_value_string_utf8(napi_env e,napi_value v,char *out,size_t size,size_t *written) {
    (void)e; const char *p=v==(void*)1?home:v==(void*)2?secret:epoch;
    size_t n=strlen(p); *written=n;
    if(out) { if(size<=n)return napi_generic_failure; memcpy(out,p,n+1); if(v==(void*)2 && secret_embedded_nul)out[1]=0; }
    return napi_ok;
}
napi_status napi_throw_type_error(napi_env e,const char *c,const char *m) { (void)e;(void)c;(void)m;throws++;return napi_ok; }
napi_status napi_throw_error(napi_env e,const char *c,const char *m) { (void)e;(void)c;(void)m;throws++;return napi_ok; }
napi_status napi_create_promise(napi_env e,napi_deferred *d,napi_value *v) { (void)e;if(fail_stage==1)return napi_generic_failure;*d=(void*)4;*v=(void*)5;return napi_ok; }
napi_status napi_create_string_utf8(napi_env e,const char *s,unsigned long long n,napi_value *v) { (void)e;(void)n;calls++;if(fail_stage==2 && calls==1)return napi_generic_failure;if(strstr(s,secret)!=NULL)wipe_failures++;*v=(void*)6;return napi_ok; }
napi_status napi_create_error(napi_env e,napi_value c,napi_value m,napi_value *v) { (void)e;(void)c;(void)m;*v=(void*)7;return napi_ok; }
napi_status napi_create_int32(napi_env e,int n,napi_value *v) { (void)e;result_value=n;*v=(void*)8;return napi_ok; }
napi_status napi_resolve_deferred(napi_env e,napi_deferred d,napi_value v) { (void)e;(void)d;(void)v;resolved++;return napi_ok; }
napi_status napi_reject_deferred(napi_env e,napi_deferred d,napi_value v) { (void)e;(void)d;(void)v;rejected++;return napi_ok; }
napi_status napi_create_async_work(napi_env e,napi_value a,napi_value n,napi_async_execute_callback x,napi_async_complete_callback c,void *data,napi_async_work *work) { (void)e;(void)a;(void)n;if(fail_stage==3)return napi_generic_failure;execute_callback=x;complete_callback=c;async_data=data;*work=(void*)9;return napi_ok; }
napi_status napi_queue_async_work(napi_env e,napi_async_work w) { (void)e;(void)w;return fail_stage==4?napi_generic_failure:napi_ok; }
napi_status napi_delete_async_work(napi_env e,napi_async_work w) { (void)e;(void)w;closes++;return napi_ok; }
#define calloc checked_calloc
#define free checked_free
#include "../../entry/src/main/cpp/core_launch_napi.c"
#undef calloc
#undef free
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"line %d\n",__LINE__); return 1; } } while(0)
int main(void) {
    napi_env env=(void*)77;
    strcpy(core_response,"private core error");
    CHECK(ClashicLaunchAtEpochAsync(env,NULL)==(void*)5);
    CHECK(core_calls==0);
    execute_callback(env,async_data);
    CHECK(core_calls==1 && core_frees==1 && called_epoch==UINT64_MAX && wipe_failures==0);
    complete_callback(env,napi_ok,async_data);
    CHECK(resolved==1 && result_value==0 && rejected==0 && wipe_failures==0);
    core_response[0]=0;
    CHECK(ClashicLaunchAtEpochAsync(env,NULL)==(void*)5);
    execute_callback(env,async_data); complete_callback(env,napi_ok,async_data);
    CHECK(core_calls==2 && result_value==1 && wipe_failures==0);
    CHECK(ClashicLaunchAtEpochAsync(env,NULL)==(void*)5);
    complete_callback(env,napi_generic_failure,async_data);
    CHECK(core_calls==2 && rejected==1 && wipe_failures==0);
    CHECK(ClashicLaunchAtEpochAsync(env,NULL)==(void*)5);
    execute_callback(env,async_data); complete_callback(env,napi_generic_failure,async_data);
    CHECK(core_calls==3 && rejected==2 && wipe_failures==0);
    CHECK(ClashicLaunchAtEpochAsync(env,NULL)==(void*)5);
    int prev_rejected=rejected, prev_closes=closes;
    complete_callback(NULL,napi_generic_failure,async_data);
    CHECK(rejected==prev_rejected && closes==prev_closes && wipe_failures==0);
    for(int i=1;i<=4;i++) { fail_stage=i;calls=0;CHECK(ClashicLaunchAtEpochAsync(env,NULL)==NULL);CHECK(wipe_failures==0); }
    fail_stage=0; home="/data/storage/el2/base/haps/entry/files/../unsafe";
    CHECK(ClashicLaunchAtEpochAsync(env,NULL)==NULL && wipe_failures==0);
    home="/data/storage/el2/base/haps/entry/files/clashic-core"; epoch="01";
    CHECK(ClashicLaunchAtEpochAsync(env,NULL)==NULL);
    epoch="18446744073709551616"; CHECK(ClashicLaunchAtEpochAsync(env,NULL)==NULL);
    epoch="1"; secret_embedded_nul=1; CHECK(ClashicLaunchAtEpochAsync(env,NULL)==NULL && wipe_failures==0);
    secret_embedded_nul=0;
    static char oversized[1026]; memset(oversized, 'x', 1025); oversized[1025]=0; secret=oversized;
    CHECK(ClashicLaunchAtEpochAsync(env,NULL)==NULL && wipe_failures==0);
    secret="synthetic-" "\xe6\xb5\x8b\xe8\xaf\x95";
    CHECK(ClashicLaunchAtEpochAsync(env,NULL)==(void*)5);
    execute_callback(env,async_data); complete_callback(env,napi_ok,async_data);
    CHECK(result_value==1 && wipe_failures==0);
    CHECK(throws >= 8);
    return 0;
}



