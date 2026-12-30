cmake_minimum_required(VERSION 3.22.1)
project(clashic_jni C)

add_library(clashic_jni SHARED clashic_jni.c)

target_compile_options(clashic_jni PRIVATE -O2 -Wall -Wextra)
target_link_options(clashic_jni PRIVATE "-Wl,-z,max-page-size=16384")

find_library(log-lib log)
find_library(dl-lib dl)

target_link_libraries(clashic_jni ${log-lib} ${dl-lib})
