#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef void *napi_env;
typedef void *napi_value;
typedef void *napi_deferred;
typedef void *napi_async_work;
typedef int napi_status;
enum { napi_ok = 0 };
#define NAPI_AUTO_LENGTH ((size_t)-1)
static int calls, releases, output_freed, input_freed, work_freed;
static void *input_ptr, *work_ptr;
static size_t input_len, work_len;
static int napi_create_array_with_length(napi_env e,size_t n,napi_value *v) { (void)e; (void)n; calls++; *v=(void*)1; return napi_ok; }
static int napi_create_string_utf8(napi_env e,const char *s,size_t n,napi_value *v) { (void)e; (void)s; (void)n; calls++; *v=(void*)1; return napi_ok; }
static int napi_set_element(napi_env e,napi_value v,uint32_t i,napi_value x) { (void)e; (void)v; (void)i; (void)x; calls++; return napi_ok; }
static int napi_create_error(napi_env e,napi_value a,napi_value b,napi_value *v) { (void)e;(void)a;(void)b;calls++;*v=(void*)1;return napi_ok; }
static int napi_resolve_deferred(napi_env e,napi_deferred d,napi_value v) { (void)e;(void)d;(void)v;calls++;return napi_ok; }
static int napi_reject_deferred(napi_env e,napi_deferred d,napi_value v) { (void)e;(void)d;(void)v;calls++;return napi_ok; }
static int napi_delete_async_work(napi_env e,napi_async_work w) { (void)e;(void)w;calls++;return napi_ok; }
void ClashicInspectionRelease(void) { releases++; }
static void checked_free(void *p) {
    if (p==input_ptr || p==work_ptr) {
        size_t n=p==input_ptr?input_len:work_len;
        for (size_t i=0;i<n;i++) assert(((unsigned char*)p)[i]==0);
        if (p==input_ptr) input_freed++; else work_freed++;
    }
    free(p);
}
static void free_output(unsigned char *p,size_t n) { memset(p,0,n); output_freed++; free(p); }
#define CLASHIC_NODE_NAMES_TEST 1
#define free checked_free
#include "../../entry/src/main/cpp/node_names_napi.c"
#undef free

static NameWork *work(void) {
    NameWork *w=calloc(1,sizeof(*w)); assert(w);
    w->input=malloc(8); assert(w->input); memset(w->input,0x55,8); w->length=8;
    w->output=malloc(5); assert(w->output); memcpy(w->output,"\1\0\1\0X",5);
    w->output_len=5; w->output_free=free_output; w->ok=1; w->work=(void*)1;
    input_ptr=w->input; input_len=8; work_ptr=w; work_len=sizeof(*w);
    calls=releases=input_freed=work_freed=output_freed=0;
    return w;
}
int main(void) {
    napi_value result=NULL;
    const uint8_t good[]={2,0,1,0,'A',1,0,'B'};
    const uint8_t truncated[]={1,0,4,0,'A'};
    const uint8_t empty[]={0,0};
    const uint8_t nul[]={1,0,1,0,0};
    assert(parse_names((void*)1,good,sizeof(good),&result));
    assert(!parse_names((void*)1,truncated,sizeof(truncated),&result));
    assert(!parse_names((void*)1,empty,sizeof(empty),&result));
    assert(!parse_names((void*)1,nul,sizeof(nul),&result));
    NameWork *w=work(); complete(NULL,napi_ok,w);
    assert(calls==0 && releases==1 && input_freed==1 && work_freed==1 && output_freed==1);
    w=work(); complete((void*)1,napi_ok,w);
    assert(calls>0 && releases==1 && input_freed==1 && work_freed==1 && output_freed==1);
    return 0;
}
