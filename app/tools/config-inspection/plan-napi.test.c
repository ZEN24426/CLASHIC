#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
typedef void *napi_env; typedef void *napi_async_work; typedef void *napi_deferred; typedef void *napi_value;
typedef int napi_status; enum { napi_ok=0 };
#define NAPI_AUTO_LENGTH ((size_t)-1)
#define RTLD_DEFAULT ((void*)0)
static int calls,freed,expected_approval=1; static void *watched_doc,*watched_output; static unsigned char *js_copy;
static int napi_create_string_utf8(napi_env e,const char *s,size_t n,napi_value *v){(void)e;(void)s;(void)n;calls++;*v=(void*)1;return napi_ok;}
static int napi_create_error(napi_env e,napi_value a,napi_value b,napi_value *v){(void)e;(void)a;(void)b;calls++;*v=(void*)1;return napi_ok;}
static int napi_reject_deferred(napi_env e,napi_deferred d,napi_value v){(void)e;(void)d;(void)v;calls++;return napi_ok;}
static int napi_resolve_deferred(napi_env e,napi_deferred d,napi_value v){(void)e;(void)d;(void)v;calls++;return napi_ok;}
static int napi_delete_async_work(napi_env e,napi_async_work w){(void)e;(void)w;calls++;return napi_ok;}
static int napi_create_arraybuffer(napi_env e,size_t n,void **data,napi_value *v){(void)e;calls++;js_copy=malloc(n);assert(js_copy);*data=js_copy;*v=(void*)1;return napi_ok;}
static int fake_plan(unsigned char *doc,size_t n,unsigned char **out,size_t *len,unsigned long long epoch,int approved){assert(n==4 && memcmp(doc,"doc!",4)==0 && epoch==17 && approved==expected_approval);*len=4;*out=malloc(4);assert(*out);memcpy(*out,"plan",4);watched_output=*out;return 1;}
static void fake_plan_free(unsigned char *p,size_t n){assert(p==watched_output);for(size_t i=0;i<n;i++)p[i]=0;for(size_t i=0;i<n;i++)assert(p[i]==0);freed++;free(p);}
static void *dlsym(void *handle,const char *name){(void)handle;if(strcmp(name,"ClashicPlanRuleResourcesWithChoiceAtEpoch")==0)return (void*)fake_plan;return (void*)fake_plan_free;}
static void checked_free(void *p){if(p==watched_doc){const unsigned char *v=p;for(int i=0;i<4;i++)assert(v[i]==0);freed++;}free(p);}
#define CLASHIC_PLAN_UNIT_TEST 1
#define free checked_free
#include "../../entry/src/main/cpp/core_plan_napi.c"
#undef free
static PlanWork *fixture(void){PlanWork *w=calloc(1,sizeof(*w));assert(w);w->doc=malloc(4);assert(w->doc);memcpy(w->doc,"doc!",4);w->doc_len=4;w->epoch=17;w->approved=true;watched_doc=w->doc;watched_output=NULL;js_copy=NULL;w->work=(void*)1;w->deferred=(void*)1;calls=0;freed=0;atomic_store(&plan_busy,true);return w;}
int main(void){
  PlanWork *w=fixture();ExecutePlan(NULL,w);assert(w->ok==1 && freed==1);CompletePlan(NULL,napi_ok,w);assert(calls==0 && freed==2 && !atomic_load(&plan_busy));
  w=fixture();ExecutePlan(NULL,w);CompletePlan((void*)1,napi_ok,w);assert(calls==3 && freed==2 && !atomic_load(&plan_busy) && memcmp(js_copy,"plan",4)==0);memset(js_copy,0,4);free(js_copy);
  expected_approval=0;w=fixture();w->approved=false;ExecutePlan(NULL,w);assert(w->ok==1);CompletePlan(NULL,napi_ok,w);assert(freed==2);
  w=fixture();CompletePlan(NULL,1,w);assert(freed==1 && calls==0 && !atomic_load(&plan_busy));return 0;
}
