cmake_minimum_required(VERSION 3.16)
project(mutsumi_runtime_napi LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(mutsumi_runtime SHARED mutsumi_runtime_napi.cpp)
target_include_directories(mutsumi_runtime PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_link_libraries(mutsumi_runtime PRIVATE dl)
