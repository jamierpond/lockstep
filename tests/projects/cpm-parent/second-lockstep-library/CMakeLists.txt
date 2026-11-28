cmake_minimum_required(VERSION 3.25)
include(${LOCKSTEP_SHIM})
project(SecondLockstepLibrary LANGUAGES CXX)

CPMAddPackage(NAME fibonacci_headers GITHUB_REPOSITORY cpm-cmake/testpack-fibonacci
        GIT_TAG v1.0 DOWNLOAD_ONLY YES)
lockstep_add_package(NAME testpack-adder GITHUB cpm-cmake/testpack-adder GIT_TAG v1.0.1)

add_library(second_lockstep_library STATIC AddFibonacciNumbers.cpp)
target_include_directories(second_lockstep_library
        PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}
        PRIVATE ${fibonacci_headers_SOURCE_DIR}/include)
target_link_libraries(second_lockstep_library PRIVATE adder)
