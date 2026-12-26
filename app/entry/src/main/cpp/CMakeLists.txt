cmake_minimum_required(VERSION 3.5.0)
project(clashic_core_info C)

# Pure 10-symbol mutsumi_embed.h NAPI bridge.
# libclashic_core.so is loaded dynamically at runtime via dlopen/dlsym
# (after InitCJRuntime + LoadCJLibraryWithInit) with no legacy Clashic* symbols.
add_library(clashic_core_info SHARED clashic_core_info.c)
target_include_directories(clashic_core_info PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}/include
  ${CMAKE_CURRENT_SOURCE_DIR}/prebuilt/${OHOS_ARCH})
target_link_libraries(clashic_core_info PRIVATE libace_napi.z.so libhilog_ndk.z.so dl pthread)
set_target_properties(clashic_core_info PROPERTIES
  BUILD_WITH_INSTALL_RPATH TRUE
  INSTALL_RPATH "$ORIGIN")
