#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>
typedef void *napi_env; typedef void *napi_async_work; typedef void *napi_deferred; typedef void *napi_value;
typedef int napi_status; enum { napi_ok=0 };
#define NAPI_AUTO_LENGTH ((size_t)-1)
#define RTLD_DEFAULT ((void*)0)
static int calls,freed,cancel_calls,fetch_calls,mode; static void *watched_url,*watched_body; static unsigned char *js_copy;
static HANDLE entered_event,release_event;
static char last_message[64];
static int (*busy_probe)(void);
static int napi_create_string_utf8(napi_env e,const char *s,size_t n,napi_value *v){(void)e;(void)n;calls++;strncpy(last_message,s,sizeof(last_message)-1);last_message[sizeof(last_message)-1]=0;*v=(void*)1;return napi_ok;}
static int napi_create_error(napi_env e,napi_value a,napi_value b,napi_value *v){(void)e;(void)a;(void)b;calls++;*v=(void*)1;return napi_ok;}
static int napi_reject_deferred(napi_env e,napi_deferred d,napi_value v){(void)e;(void)d;(void)v;calls++;return napi_ok;}
static int napi_resolve_deferred(napi_env e,napi_deferred d,napi_value v){(void)e;(void)d;(void)v;calls++;if(busy_probe)assert(busy_probe()==0);return napi_ok;}
static int napi_create_int32(napi_env e,int n,napi_value *v){(void)e;(void)n;calls++;*v=(void*)1;return napi_ok;}
static int napi_delete_async_work(napi_env e,napi_async_work w){(void)e;(void)w;calls++;return napi_ok;}
static int napi_create_arraybuffer(napi_env e,size_t n,void **data,napi_value *v){(void)e;calls++;js_copy=malloc(n);assert(js_copy);*data=js_copy;*v=(void*)1;return napi_ok;}
static int fake_fetch(unsigned char *url,size_t n,unsigned int behavior,unsigned long long epoch,unsigned char **out,size_t *len){
  assert(n==4 && memcmp(url,"url!",4)==0 && behavior==1 && epoch==17);fetch_calls++;
  if(mode==3){assert(SetEvent(entered_event));assert(WaitForSingleObject(release_event,5000)==WAIT_OBJECT_0);}
  *out=malloc(4);assert(*out);memcpy(*out,"body",4);*len=4;watched_body=*out;return mode==3?1:mode;
}
static int fake_cancel(unsigned long long epoch){assert(epoch==17);cancel_calls++;return 1;}
static void fake_free(unsigned char *p,size_t n){assert(p==watched_body && n==4);memset(p,0,n);for(size_t i=0;i<n;i++)assert(p[i]==0);freed++;free(p);}
static void *dlsym(void *handle,const char *name){(void)handle;if(mode==2)return NULL;if(strcmp(name,"ClashicFetchRuleAtEpoch")==0)return (void*)fake_fetch;if(strcmp(name,"ClashicCancelRuleFetchAtEpoch")==0)return (void*)fake_cancel;return (void*)fake_free;}
static void checked_free(void *p){if(p==watched_url){const unsigned char *v=p;for(int i=0;i<4;i++)assert(v[i]==0);freed++;}free(p);}
#define CLASHIC_FETCH_UNIT_TEST 1
#define free checked_free
#include "../../entry/src/main/cpp/core_rule_fetch_napi.c"
#undef free
static FetchWork *fixture(void){FetchWork *w=calloc(1,sizeof(*w));assert(w);w->url=malloc(4);assert(w->url);memcpy(w->url,"url!",4);w->url_len=4;watched_url=w->url;watched_body=NULL;js_copy=NULL;w->work=(void*)1;w->deferred=(void*)1;w->epoch=17;w->behavior=1;calls=0;freed=0;fetch_calls=0;atomic_store(&fetch_busy,true);return w;}
static int probe_fetch_busy(void){return atomic_load(&fetch_busy)?1:0;}
static int reserve_fetch_slot(void){
  bool expected=false;
  return atomic_compare_exchange_strong(&fetch_busy,&expected,true)?0:1;
}
static DWORD WINAPI worker(LPVOID data){ExecuteFetch(NULL,data);return 0;}
int main(void){
  mode=1;FetchWork *w=fixture();ExecuteFetch(NULL,w);assert(fetch_calls==1 && w->ok==1 && freed==1 && atomic_load(&fetch_busy));CompleteFetch(NULL,napi_ok,w);assert(calls==0 && freed==2 && !atomic_load(&fetch_busy));
  mode=1;w=fixture();ExecuteFetch(NULL,w);assert(w->ok==1 && w->reason==0);busy_probe=probe_fetch_busy;CompleteFetch((void*)1,napi_ok,w);busy_probe=NULL;assert(calls==3 && freed==2 && !atomic_load(&fetch_busy) && memcmp(js_copy,"body",4)==0);memset(js_copy,0,4);free(js_copy);
  mode=1;w=fixture();ExecuteFetch(NULL,w);busy_probe=reserve_fetch_slot;CompleteFetch((void*)1,napi_ok,w);
  busy_probe=NULL;assert(calls==3 && freed==2 && atomic_load(&fetch_busy));atomic_store(&fetch_busy,false);free(js_copy);
  mode=4;w=fixture();ExecuteFetch(NULL,w);assert(fetch_calls==1 && w->ok==0 && w->reason==4);CompleteFetch((void*)1,napi_ok,w);assert(calls==4 && freed==2 && !atomic_load(&fetch_busy) && strcmp(last_message,"resource unavailable 183")==0);
  mode=0;w=fixture();ExecuteFetch(NULL,w);assert(w->ok==0);CompleteFetch(NULL,napi_ok,w);assert(freed==2 && calls==0 && !atomic_load(&fetch_busy));
  mode=2;w=fixture();ExecuteFetch(NULL,w);assert(fetch_calls==0 && w->ok==0);CompleteFetch(NULL,napi_ok,w);assert(freed==1 && calls==0 && !atomic_load(&fetch_busy));
  mode=1;
  CancelWork *c=calloc(1,sizeof(*c));assert(c);c->epoch=17;c->work=(void*)1;c->deferred=(void*)1;cancel_calls=0;calls=0;atomic_store(&cancel_busy,true);ExecuteCancel(NULL,c);assert(cancel_calls==1 && c->ok==1);CompleteCancel(NULL,napi_ok,c);assert(calls==0 && !atomic_load(&cancel_busy));
  mode=3;w=fixture();entered_event=CreateEventA(NULL,TRUE,FALSE,NULL);release_event=CreateEventA(NULL,TRUE,FALSE,NULL);assert(entered_event && release_event);
  HANDLE thread=CreateThread(NULL,0,worker,w,0,NULL);assert(thread && WaitForSingleObject(entered_event,5000)==WAIT_OBJECT_0);assert(atomic_load(&fetch_busy));
  c=calloc(1,sizeof(*c));assert(c);c->epoch=17;c->work=(void*)1;c->deferred=(void*)1;atomic_store(&cancel_busy,true);ExecuteCancel(NULL,c);CompleteCancel(NULL,napi_ok,c);assert(atomic_load(&fetch_busy));
  assert(SetEvent(release_event));assert(WaitForSingleObject(thread,5000)==WAIT_OBJECT_0);CompleteFetch(NULL,napi_ok,w);assert(freed==2 && !atomic_load(&fetch_busy));
  CloseHandle(thread);CloseHandle(entered_event);CloseHandle(release_event);return 0;
}
