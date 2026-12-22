#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>
#include <math.h>
typedef void *napi_env; typedef void *napi_async_work; typedef void *napi_deferred; typedef void *napi_value;
typedef int napi_status; enum { napi_ok=0 };
#define NAPI_AUTO_LENGTH ((size_t)-1)
#define RTLD_DEFAULT ((void*)0)
static int calls,check_calls,cancel_calls,mode; static HANDLE entered,release_event;
static int napi_create_string_utf8(napi_env e,const char *s,size_t n,napi_value *v){(void)e;(void)s;(void)n;calls++;*v=(void*)1;return napi_ok;}
static int napi_create_error(napi_env e,napi_value a,napi_value b,napi_value *v){(void)e;(void)a;(void)b;calls++;*v=(void*)1;return napi_ok;}
static int napi_reject_deferred(napi_env e,napi_deferred d,napi_value v){(void)e;(void)d;(void)v;calls++;return napi_ok;}
static int napi_create_int32(napi_env e,int n,napi_value *v){(void)e;(void)n;calls++;*v=(void*)1;return napi_ok;}
static int napi_get_value_double(napi_env e,napi_value v,double *out){(void)e;*out=*(double*)v;return napi_ok;}
static int napi_resolve_deferred(napi_env e,napi_deferred d,napi_value v){(void)e;(void)d;(void)v;calls++;return napi_ok;}
static int napi_delete_async_work(napi_env e,napi_async_work w){(void)e;(void)w;calls++;return napi_ok;}
static int fake_check(unsigned long long epoch,unsigned int group,unsigned int timeout){
  assert(epoch==17 && group==3 && timeout==60000);check_calls++;
  if(mode==2){assert(SetEvent(entered));assert(WaitForSingleObject(release_event,5000)==WAIT_OBJECT_0);}
  if(mode==4)return 19;
  if(mode==5)return 39;
  if(mode==6)return 21;
  if(mode==7)return 26;
  if(mode==8)return 27;
  if(mode==9)return 28;
  if(mode==10)return 32;
  if(mode==11)return 33;
  if(mode>=12 && mode<=17)return mode+21;
  if(mode==18)return 40;
  return mode==0?0:1;
}
static int fake_cancel(unsigned long long epoch){assert(epoch==17);cancel_calls++;return 1;}
static void *dlsym(void *handle,const char *name){(void)handle;if(mode==3)return NULL;if(strcmp(name,"ClashicCheckHealthAtEpoch")==0)return (void*)fake_check;return (void*)fake_cancel;}
#define CLASHIC_HEALTH_UNIT_TEST 1
#include "../../entry/src/main/cpp/core_health_napi.c"
static HealthWork *fixture(void){HealthWork *w=calloc(1,sizeof(*w));assert(w);w->epoch=17;w->index=3;w->timeout=60000;w->work=(void*)1;w->deferred=(void*)1;calls=0;check_calls=0;atomic_store(&health_busy,true);return w;}
static DWORD WINAPI worker(LPVOID data){ExecuteHealth(NULL,data);return 0;}
int main(void){
  unsigned int parsed=0;double value=0;assert(parse_integer(NULL,&value,0,255,&parsed) && parsed==0);value=255;assert(parse_integer(NULL,&value,0,255,&parsed) && parsed==255);
  value=256;assert(!parse_integer(NULL,&value,0,255,&parsed));value=-1;assert(!parse_integer(NULL,&value,0,255,&parsed));value=1.5;assert(!parse_integer(NULL,&value,0,255,&parsed));value=NAN;assert(!parse_integer(NULL,&value,0,255,&parsed));value=INFINITY;assert(!parse_integer(NULL,&value,0,255,&parsed));
  value=1;assert(parse_integer(NULL,&value,1,60000,&parsed));value=60000;assert(parse_integer(NULL,&value,1,60000,&parsed));value=60001;assert(!parse_integer(NULL,&value,1,60000,&parsed));value=0;assert(!parse_integer(NULL,&value,1,60000,&parsed));
  mode=1;HealthWork *w=fixture();ExecuteHealth(NULL,w);assert(w->result==1 && check_calls==1);CompleteHealth(NULL,napi_ok,w);assert(calls==0 && !atomic_load(&health_busy));
  mode=0;w=fixture();ExecuteHealth(NULL,w);assert(w->result==0);CompleteHealth((void*)1,napi_ok,w);assert(calls==3 && !atomic_load(&health_busy));
  mode=4;w=fixture();ExecuteHealth(NULL,w);assert(w->result==19 && check_calls==1);CompleteHealth((void*)1,napi_ok,w);assert(calls==3 && !atomic_load(&health_busy));
  mode=5;w=fixture();ExecuteHealth(NULL,w);assert(w->result==0 && check_calls==1);CompleteHealth((void*)1,napi_ok,w);assert(calls==3 && !atomic_load(&health_busy));
  mode=6;w=fixture();ExecuteHealth(NULL,w);assert(w->result==21 && check_calls==1);CompleteHealth((void*)1,napi_ok,w);assert(calls==3 && !atomic_load(&health_busy));
  mode=7;w=fixture();ExecuteHealth(NULL,w);assert(w->result==26 && check_calls==1);CompleteHealth((void*)1,napi_ok,w);assert(calls==3 && !atomic_load(&health_busy));
  mode=8;w=fixture();ExecuteHealth(NULL,w);assert(w->result==27 && check_calls==1);CompleteHealth((void*)1,napi_ok,w);assert(calls==3 && !atomic_load(&health_busy));
  mode=9;w=fixture();ExecuteHealth(NULL,w);assert(w->result==28 && check_calls==1);CompleteHealth((void*)1,napi_ok,w);assert(calls==3 && !atomic_load(&health_busy));
  mode=10;w=fixture();ExecuteHealth(NULL,w);assert(w->result==32 && check_calls==1);CompleteHealth((void*)1,napi_ok,w);assert(calls==3 && !atomic_load(&health_busy));
  mode=11;w=fixture();ExecuteHealth(NULL,w);assert(w->result==33 && check_calls==1);CompleteHealth((void*)1,napi_ok,w);assert(calls==3 && !atomic_load(&health_busy));
  for(mode=12;mode<=17;mode++){w=fixture();ExecuteHealth(NULL,w);assert(w->result==mode+21 && check_calls==1);CompleteHealth((void*)1,napi_ok,w);assert(calls==3 && !atomic_load(&health_busy));}
  mode=18;w=fixture();ExecuteHealth(NULL,w);assert(w->result==0 && check_calls==1);CompleteHealth((void*)1,napi_ok,w);assert(calls==3 && !atomic_load(&health_busy));
  mode=3;w=fixture();ExecuteHealth(NULL,w);assert(w->result==0 && check_calls==0);CompleteHealth(NULL,napi_ok,w);assert(!atomic_load(&health_busy));
  mode=2;w=fixture();entered=CreateEventA(NULL,TRUE,FALSE,NULL);release_event=CreateEventA(NULL,TRUE,FALSE,NULL);assert(entered && release_event);
  HANDLE thread=CreateThread(NULL,0,worker,w,0,NULL);assert(thread && WaitForSingleObject(entered,5000)==WAIT_OBJECT_0);assert(atomic_load(&health_busy));
  HealthCancelWork *c=calloc(1,sizeof(*c));assert(c);c->epoch=17;c->work=(void*)1;c->deferred=(void*)1;cancel_calls=0;atomic_store(&health_cancel_busy,true);ExecuteHealthCancel(NULL,c);assert(cancel_calls==1 && c->result==1);CompleteHealthCancel(NULL,napi_ok,c);assert(!atomic_load(&health_cancel_busy) && atomic_load(&health_busy));
  assert(SetEvent(release_event));assert(WaitForSingleObject(thread,5000)==WAIT_OBJECT_0);CompleteHealth(NULL,napi_ok,w);assert(!atomic_load(&health_busy));
  CloseHandle(thread);CloseHandle(entered);CloseHandle(release_event);return 0;
}
