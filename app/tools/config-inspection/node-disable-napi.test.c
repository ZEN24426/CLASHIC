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
static int calls,mode,observed; static unsigned char *watch; static size_t watch_size; static HANDLE entered,release_event;
static int napi_create_string_utf8(napi_env e,const char *s,size_t n,napi_value *v){(void)e;(void)s;(void)n;calls++;*v=(void*)1;return napi_ok;}
static int napi_create_error(napi_env e,napi_value a,napi_value b,napi_value *v){(void)e;(void)a;(void)b;calls++;*v=(void*)1;return napi_ok;}
static int napi_reject_deferred(napi_env e,napi_deferred d,napi_value v){(void)e;(void)d;(void)v;calls++;return napi_ok;}
static int napi_create_int32(napi_env e,int n,napi_value *v){(void)e;(void)n;calls++;*v=(void*)1;return napi_ok;}
static int napi_resolve_deferred(napi_env e,napi_deferred d,napi_value v){(void)e;(void)d;(void)v;calls++;return napi_ok;}
static int napi_delete_async_work(napi_env e,napi_async_work w){(void)e;(void)w;calls++;return napi_ok;}
static void tracked_free(void *p){ if(p==watch){for(size_t i=0;i<watch_size;i++) assert(watch[i]==0);observed++;watch=NULL;} free(p); }
static int fake_disable(void *items,size_t count,unsigned long long epoch);
static void *dlsym(void *handle,const char *name){(void)handle;assert(strcmp(name,"ClashicSetDisabledNodesAtEpoch")==0);return mode==3?NULL:(void*)fake_disable;}
#define free tracked_free
#define CLASHIC_NODE_DISABLE_UNIT_TEST 1
#include "../../entry/src/main/cpp/core_node_disable_napi.c"
#undef free
static int fake_disable(void *items,size_t count,unsigned long long epoch){
    assert(epoch==17 && count==1 && items); ClashicDisabledNodeSpan *v=items;
    assert(v[0].name_len==4 && memcmp(v[0].name,"test",4)==0);
    if(mode==2){assert(SetEvent(entered));assert(WaitForSingleObject(release_event,5000)==WAIT_OBJECT_0);}
    return mode==0?0:1;
}
static ClashicDisableWork *fixture(void){
    ClashicDisableWork *w=calloc(1,sizeof(*w));assert(w);w->epoch=17;w->work=(void*)1;w->deferred=(void*)1;
    w->nodes=calloc(1,sizeof(*w->nodes));assert(w->nodes);unsigned char *p=malloc(4);assert(p);memcpy(p,"test",4);
    w->nodes[0].name=p;w->nodes[0].name_len=4;w->count=1;watch=p;watch_size=4;atomic_store(&disable_busy,true);return w;
}
static DWORD WINAPI worker(LPVOID data){ExecuteDisable(NULL,data);return 0;}
int main(void){
    mode=1;ClashicDisableWork *w=fixture();ExecuteDisable(NULL,w);assert(w->result==1);CompleteDisable(NULL,napi_ok,w);assert(calls==0 && observed==1 && !atomic_load(&disable_busy));
    mode=0;w=fixture();ExecuteDisable(NULL,w);assert(w->result==0);CompleteDisable((void*)1,napi_ok,w);assert(calls==3 && observed==2 && !atomic_load(&disable_busy));
    mode=3;w=fixture();ExecuteDisable(NULL,w);assert(w->result==0);CompleteDisable(NULL,napi_ok,w);assert(observed==3 && !atomic_load(&disable_busy));
    mode=2;w=fixture();entered=CreateEventA(NULL,TRUE,FALSE,NULL);release_event=CreateEventA(NULL,TRUE,FALSE,NULL);assert(entered && release_event);
    HANDLE thread=CreateThread(NULL,0,worker,w,0,NULL);assert(thread && WaitForSingleObject(entered,5000)==WAIT_OBJECT_0);assert(atomic_load(&disable_busy));
    assert(SetEvent(release_event));assert(WaitForSingleObject(thread,5000)==WAIT_OBJECT_0);CompleteDisable(NULL,napi_ok,w);assert(observed==4 && !atomic_load(&disable_busy));
    CloseHandle(thread);CloseHandle(entered);CloseHandle(release_event);return 0;
}
