cmake_minimum_required(VERSION 3.25)
project(PlainCpmLibrary LANGUAGES CXX)

# A project that only uses CPM, and itself adds a lockstep project.
CPMAddPackage(NAME SecondLockstepLibrary
        SOURCE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../second-lockstep-library)

add_library(plain_cpm_library INTERFACE)
target_link_libraries(plain_cpm_library INTERFACE second_lockstep_library)
