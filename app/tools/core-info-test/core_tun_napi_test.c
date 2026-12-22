#include <napi/native_api.h>
#include <stdint.h>
#include <stddef.h>
static union { void *align; unsigned char bytes[256]; } allocation;
static int free_count, throw_count, duplicated, closed, closed_fd, transferred, transferred_fd, deleted, resolved, rejected, value;
static int fail_stage, duplicate_result = 34, core_result, call_count;
static size_t mock_argc = 2;
static double fd_value = 12;
static const char *epoch_text = "18446744073709551615";
static unsigned long long transferred_epoch;
static napi_async_execute_callback execute_callback;
static napi_async_complete_callback complete_callback;
static void *async_data;
int _fltused = 0;
void *memset(void *destination, int value, size_t length) { volatile unsigned char *d=destination; for(size_t i=0;i<length;i++) d[i]=(unsigned char)value; return destination; }
void *calloc(size_t count, size_t size) { if(count != 1 || size > sizeof(allocation.bytes)) return NULL; for(size_t i=0;i<sizeof(allocation.bytes);i++) allocation.bytes[i]=0; return allocation.bytes; }
void free(void *p) { if(p==allocation.bytes) free_count++; }
int clashic_tun_duplicate_fd(int fd) { duplicated++; return fd==12 ? duplicate_result : -1; }
void clashic_tun_close_fd(int fd) { closed++; closed_fd=fd; }
int ClashicStartTunAtEpoch(int fd, unsigned long long epoch) { transferred++; transferred_fd=fd; transferred_epoch=epoch; return core_result; }
napi_status napi_get_cb_info(napi_env e,napi_callback_info i,size_t *n,napi_value *a,napi_value *t,void **d) { (void)e;(void)i;(void)t;(void)d;*n=mock_argc;if(mock_argc>0)a[0]=(void*)1;if(mock_argc>1)a[1]=(void*)2;return napi_ok; }
napi_status napi_get_value_double(napi_env e,napi_value v,double *out) { (void)e;if(v!=(void*)1)return napi_generic_failure;*out=fd_value;return napi_ok; }
napi_status napi_get_value_string_utf8(napi_env e,napi_value v,char *out,size_t size,size_t *written) { (void)e;if(v!=(void*)2)return napi_generic_failure;size_t n=0;while(epoch_text[n])n++;*written=n;if(out){if(size<=n)return napi_generic_failure;for(size_t i=0;i<=n;i++)out[i]=epoch_text[i];}return napi_ok; }
napi_status napi_throw_type_error(napi_env e,const char *c,const char *m) { (void)e;(void)c;(void)m;throw_count++;return napi_ok; }
napi_status napi_throw_error(napi_env e,const char *c,const char *m) { (void)e;(void)c;(void)m;throw_count++;return napi_ok; }
napi_status napi_create_promise(napi_env e,napi_deferred *d,napi_value *v) { (void)e;if(fail_stage==1)return napi_generic_failure;*d=(void*)3;*v=(void*)4;return napi_ok; }
napi_status napi_create_string_utf8(napi_env e,const char *s,unsigned long long n,napi_value *v) { (void)e;(void)s;(void)n;call_count++;if(fail_stage==2 && call_count==1)return napi_generic_failure;*v=(void*)5;return napi_ok; }
napi_status napi_create_error(napi_env e,napi_value c,napi_value m,napi_value *v) { (void)e;(void)c;(void)m;*v=(void*)6;return napi_ok; }
napi_status napi_create_int32(napi_env e,int n,napi_value *v) { (void)e;value=n;*v=(void*)7;return napi_ok; }
napi_status napi_resolve_deferred(napi_env e,napi_deferred d,napi_value v) { (void)e;(void)d;(void)v;resolved++;return napi_ok; }
napi_status napi_reject_deferred(napi_env e,napi_deferred d,napi_value v) { (void)e;(void)d;(void)v;rejected++;return napi_ok; }
napi_status napi_create_async_work(napi_env e,napi_value a,napi_value n,napi_async_execute_callback x,napi_async_complete_callback c,void *data,napi_async_work *work) { (void)e;(void)a;(void)n;if(fail_stage==3)return napi_generic_failure;execute_callback=x;complete_callback=c;async_data=data;*work=(void*)8;return napi_ok; }
napi_status napi_queue_async_work(napi_env e,napi_async_work w) { (void)e;(void)w;return fail_stage==4 ? napi_generic_failure : napi_ok; }
napi_status napi_delete_async_work(napi_env e,napi_async_work w) { (void)e;(void)w;deleted++;return napi_ok; }
#include "../../entry/src/main/cpp/core_tun_napi.c"
#define CHECK(x) do { if(!(x)) return __LINE__; } while(0)
int run_tests(void) {
  CHECK(ClashicTunStartAtEpochAsync(NULL,NULL)==(void*)4);
  CHECK(duplicated==1 && transferred==0 && closed==0);
  core_result=0; execute_callback(NULL,async_data);
  CHECK(transferred==1 && transferred_fd==34 && transferred_epoch==UINT64_MAX);
  complete_callback(NULL,napi_ok,async_data);
  CHECK(resolved==1 && value==0 && closed==0 && free_count==1 && deleted==1);
  CHECK(ClashicTunStartAtEpochAsync(NULL,NULL)==(void*)4);
  complete_callback(NULL,napi_generic_failure,async_data);
  CHECK(rejected==1 && closed==1 && closed_fd==34 && transferred==1);
  CHECK(ClashicTunStartAtEpochAsync(NULL,NULL)==(void*)4);
  core_result=1; execute_callback(NULL,async_data); complete_callback(NULL,napi_generic_failure,async_data);
  CHECK(rejected==2 && closed==1 && transferred==2);
  for(int i=1;i<=4;i++) { fail_stage=i;call_count=0;int before=closed;CHECK(ClashicTunStartAtEpochAsync(NULL,NULL)==NULL);CHECK(closed==before+1 && closed_fd==34); }
  fail_stage=0; duplicate_result=12; int before=closed;
  CHECK(ClashicTunStartAtEpochAsync(NULL,NULL)==NULL && closed==before);
  duplicate_result=-1; CHECK(ClashicTunStartAtEpochAsync(NULL,NULL)==NULL && closed==before);
  duplicate_result=34; int du=duplicated; fd_value=2147483648.0;
  CHECK(ClashicTunStartAtEpochAsync(NULL,NULL)==NULL && duplicated==du);
  fd_value=12.5; CHECK(ClashicTunStartAtEpochAsync(NULL,NULL)==NULL && duplicated==du);
  fd_value=12; epoch_text="01"; CHECK(ClashicTunStartAtEpochAsync(NULL,NULL)==NULL && duplicated==du);
  epoch_text="18446744073709551616"; CHECK(ClashicTunStartAtEpochAsync(NULL,NULL)==NULL && duplicated==du);
  return 0;
}
