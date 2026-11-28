cmake_minimum_required(VERSION 3.25)
# A real project has include(${CMAKE_CURRENT_LIST_DIR}/cmake/lockstep.cmake).
include(${LOCKSTEP_SHIM})
project(LockstepLibrary LANGUAGES CXX)

include(CPM)
lockstep_add_package(NAME testpack-adder GITHUB cpm-cmake/testpack-adder GIT_TAG v1.0.1)
CPMAddPackage("gh:cpm-cmake/testpack-fibadder@1.1.0")

add_library(lockstep_library STATIC AddThroughLockstepLibrary.cpp)
target_include_directories(lockstep_library PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(lockstep_library PUBLIC adder fibadder)
