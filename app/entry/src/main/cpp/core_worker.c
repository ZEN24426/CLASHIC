#include "core_worker.h"
#include <pthread.h>
#include <stdlib.h>

typedef struct ClashicWorkerJob {
    void (*fn)(void *ctx);
    void *ctx;
    int done;
    pthread_mutex_t mu;
    pthread_cond_t cv;
    struct ClashicWorkerJob *next;
} ClashicWorkerJob;

static pthread_once_t g_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t g_queue_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_queue_cv = PTHREAD_COND_INITIALIZER;
static ClashicWorkerJob *g_head = NULL;
static ClashicWorkerJob *g_tail = NULL;
static int g_started = 0;

static void *worker_main(void *unused)
{
    (void)unused;
    for (;;) {
        pthread_mutex_lock(&g_queue_mu);
        while (g_head == NULL) {
            pthread_cond_wait(&g_queue_cv, &g_queue_mu);
        }
        ClashicWorkerJob *job = g_head;
        g_head = job->next;
        if (g_head == NULL) {
            g_tail = NULL;
        }
        pthread_mutex_unlock(&g_queue_mu);

        if (job->fn != NULL) {
            job->fn(job->ctx);
        }

        pthread_mutex_lock(&job->mu);
        job->done = 1;
        pthread_cond_signal(&job->cv);
        pthread_mutex_unlock(&job->mu);
    }
    return NULL;
}

static void init_worker(void)
{
    pthread_t tid;
    pthread_attr_t attr;
    if (pthread_attr_init(&attr) != 0) {
        return;
    }
    (void)pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    /* Give the Cangjie/Go runtime plenty of stack space on the dedicated thread. */
    (void)pthread_attr_setstacksize(&attr, 8 * 1024 * 1024);
    if (pthread_create(&tid, &attr, worker_main, NULL) == 0) {
        g_started = 1;
    }
    (void)pthread_attr_destroy(&attr);
}

void clashic_core_run_sync(void (*fn)(void *ctx), void *ctx)
{
    if (fn == NULL) {
        return;
    }
    (void)pthread_once(&g_once, init_worker);
    if (!g_started) {
        fn(ctx);
        return;
    }

    ClashicWorkerJob job;
    job.fn = fn;
    job.ctx = ctx;
    job.done = 0;
    job.next = NULL;
    (void)pthread_mutex_init(&job.mu, NULL);
    (void)pthread_cond_init(&job.cv, NULL);

    pthread_mutex_lock(&g_queue_mu);
    if (g_tail == NULL) {
        g_head = &job;
        g_tail = &job;
    } else {
        g_tail->next = &job;
        g_tail = &job;
    }
    pthread_cond_signal(&g_queue_cv);
    pthread_mutex_unlock(&g_queue_mu);

    pthread_mutex_lock(&job.mu);
    while (!job.done) {
        pthread_cond_wait(&job.cv, &job.mu);
    }
    pthread_mutex_unlock(&job.mu);

    (void)pthread_cond_destroy(&job.cv);
    (void)pthread_mutex_destroy(&job.mu);
}
