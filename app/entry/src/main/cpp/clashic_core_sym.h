#ifndef CLASHIC_CORE_SYM_H
#define CLASHIC_CORE_SYM_H

/* Symbol acquisition for the Go core's cgo exports.
 *
 * On device the NAPI modules are loaded with RTLD_LOCAL, so dlsym(RTLD_DEFAULT,
 * ...) cannot see libclashic_core.so's exported symbols (observed on device as
 * plan step 171, 2026-11-25). The symbols are present in .dynsym and the
 * library is a DT_NEEDED dependency, so link-time resolution is the reliable
 * path — the same mechanism core_lifecycle_napi.c and core_bundle_napi.c
 * already use on device.
 *
 * Host unit tests define one of the CLASHIC_*_UNIT_TEST macros and supply their
 * own dlsym/RTLD_DEFAULT mocks, which resolve by exported name instead; those
 * branches keep byte-identical behavior with the previous code.
 *
 * CLASHIC_CORE_SYM(function_identifier, function_pointer_type) evaluates to a
 * function pointer of the given type in both modes. */

#if defined(CLASHIC_PLAN_UNIT_TEST) || defined(CLASHIC_HEALTH_UNIT_TEST) || \
    defined(CLASHIC_FETCH_UNIT_TEST) || defined(CLASHIC_RESTRICTED_TUN_TEST) || \
    defined(CLASHIC_NODE_DISABLE_UNIT_TEST)
#define CLASHIC_CORE_SYM(fn, type) ((type)dlsym(RTLD_DEFAULT, #fn))
#else
#define CLASHIC_CORE_SYM(fn, type) ((type)(fn))
#endif

#endif
