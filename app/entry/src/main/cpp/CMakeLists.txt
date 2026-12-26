cmake_minimum_required(VERSION 3.5.0)
project(clashic_core_info C)

# The core is built from pinned source with tools/build-integration-core.ps1.
add_library(clashic_core SHARED IMPORTED)
set_target_properties(clashic_core PROPERTIES
  IMPORTED_LOCATION ${CMAKE_CURRENT_SOURCE_DIR}/../../../libs/${OHOS_ARCH}/libclashic_core.so
  IMPORTED_NO_SONAME TRUE)
add_library(clashic_core_info SHARED clashic_core_info.c core_stop_napi.c core_lifecycle_napi.c core_stop_epoch.c core_tun_napi.c core_restricted_tun_napi.c core_tun_fd.c core_launch_napi.c core_bundle_napi.c core_plan_napi.c core_rule_fetch_napi.c core_health_napi.c core_node_disable_napi.c core_node_runtime_napi.c)
target_include_directories(clashic_core_info PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/prebuilt/${OHOS_ARCH})
target_link_libraries(clashic_core_info PRIVATE libace_napi.z.so libhilog_ndk.z.so clashic_core dl)
set_target_properties(clashic_core_info PROPERTIES BUILD_WITH_INSTALL_RPATH TRUE INSTALL_RPATH "$ORIGIN")

# The inspection bridge has no direct dependency on the Go core. It loads the
# same signed libclashic_core.so lazily after the user requests inspection.
add_library(clashic_config_inspection SHARED config_inspection.c node_names_napi.c clashic_vault_lock.c clashic_vault_temp.c)
target_link_libraries(clashic_config_inspection PRIVATE libace_napi.z.so libhilog_ndk.z.so dl)
set_target_properties(clashic_config_inspection PROPERTIES BUILD_WITH_INSTALL_RPATH TRUE INSTALL_RPATH "$ORIGIN")

# Standard HarmonyOS NAPI bridge wrapping libohos_app_cangjie_entry.so @C exports.
# Eliminates runtime dependency on missing libark_interop_loader.so in SDK 26.0.1.130.
# Also materialize gitignored libc++.so (from NDK libc++_shared.so) because
# libcangjie-runtime.so carries DT_NEEDED: libc++.so which HarmonyOS app namespace lacks.
set(CLASHIC_NDK_LIBCXX_SHARED "${CMAKE_SYSROOT}/../llvm/lib/aarch64-linux-ohos/libc++_shared.so")
set(CLASHIC_APP_LIBCXX_SHARED "${CMAKE_CURRENT_SOURCE_DIR}/../../../libs/${OHOS_ARCH}/libc++_shared.so")
set(CLASHIC_APP_LIBCXX_ALIAS "${CMAKE_CURRENT_SOURCE_DIR}/../../../libs/${OHOS_ARCH}/libc++.so")
if(EXISTS "${CLASHIC_APP_LIBCXX_SHARED}")
  configure_file("${CLASHIC_APP_LIBCXX_SHARED}" "${CLASHIC_APP_LIBCXX_ALIAS}" COPYONLY)
elseif(EXISTS "${CLASHIC_NDK_LIBCXX_SHARED}")
  configure_file("${CLASHIC_NDK_LIBCXX_SHARED}" "${CLASHIC_APP_LIBCXX_ALIAS}" COPYONLY)
endif()
add_library(clashic_control SHARED clashic_control_napi.c)
target_link_libraries(clashic_control PRIVATE libace_napi.z.so libhilog_ndk.z.so dl)
set_target_properties(clashic_control PROPERTIES BUILD_WITH_INSTALL_RPATH TRUE INSTALL_RPATH "$ORIGIN:$ORIGIN/runtime")




