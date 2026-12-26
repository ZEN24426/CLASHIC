#ifndef CLASHIC_CORE_WORKER_H
#define CLASHIC_CORE_WORKER_H

/*
 * Executes a blocking mutsumi/Cangjie core call on a single dedicated
 * persistent pthread that never exits during the process lifetime.
 *
 * HarmonyOS napi_async_work executes on ephemeral FFRT worker threads.
 * When an idle FFRT thread exits (~20s after launch), musl runs
 * CleanThreadLocalData::~CleanThreadLocalData() -> CJ_ScheduleCJThreadFree ->
 * MutatorManager::DestroyMutator -> free_default_body, triggering SIGTRAP
 * (TRAP_BRKPT) and killing :vpn. Pinning all core calls to a persistent
 * thread eliminates that crash completely.
 */
void clashic_core_run_sync(void (*fn)(void *ctx), void *ctx);

#endif
