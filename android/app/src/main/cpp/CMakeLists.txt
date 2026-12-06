cmake_minimum_required(VERSION 3.22.1)
project(concord_host C CXX)
# Thin JNI shim. libconcord.so itself is dlopen()ed at runtime, so the app
# builds even when jniLibs/<abi>/libconcord.so is absent.
add_library(concord_host SHARED concord_host.c)
# Concord 的预编译核心依赖共享 C++ 运行库；由 NDK/AGP 一同打包。
set_target_properties(concord_host PROPERTIES LINKER_LANGUAGE CXX)
target_link_libraries(concord_host log dl c++_shared)
