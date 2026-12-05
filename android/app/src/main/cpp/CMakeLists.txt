cmake_minimum_required(VERSION 3.22.1)
project(concord_host C)
# Thin JNI shim. libconcord.so itself is dlopen()ed at runtime, so the app
# builds even when jniLibs/<abi>/libconcord.so is absent.
add_library(concord_host SHARED concord_host.c)
target_link_libraries(concord_host log dl)
