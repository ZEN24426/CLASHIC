cmake_minimum_required(VERSION 3.5.0)
project(clashic_core_info C)

# The core is built from pinned source with tools/build-integration-core.ps1.
add_library(clashic_core SHARED IMPORTED)
set_target_properties(clashic_core PROPERTIES
  IMPORTED_LOCATION ${CMAKE_CURRENT_SOURCE_DIR}/../../../libs/${OHOS_ARCH}/libclashic_core.so
  IMPORTED_NO_SONAME TRUE)

# Minimal NAPI bridge for mutsumi v1.3.1 (libclashic_core.so).
add_library(clashic_core_info SHARED clashic_core_info.c core_worker.c core_stop_napi.c core_lifecycle_napi.c core_stop_epoch.c core_tun_napi.c core_restricted_tun_napi.c core_tun_fd.c core_launch_napi.c core_bundle_napi.c core_plan_napi.c core_rule_fetch_napi.c core_health_napi.c core_node_disable_napi.c core_node_runtime_napi.c)
target_include_directories(clashic_core_info PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/prebuilt/${OHOS_ARCH})
target_link_libraries(clashic_core_info PRIVATE libace_napi.z.so libhilog_ndk.z.so clashic_core dl pthread)
set_target_properties(clashic_core_info PROPERTIES BUILD_WITH_INSTALL_RPATH TRUE INSTALL_RPATH "$ORIGIN")
