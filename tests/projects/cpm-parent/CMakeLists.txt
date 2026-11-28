cmake_minimum_required(VERSION 3.25)
project(CpmParentSample LANGUAGES CXX)

# The top level uses the real CPM.cmake; lockstep comes in only with the two
# lockstep projects, one added here and one by plain-cpm-library.
set(real_cpm_version 0.42.0)
set(real_cpm_sha256 2020b4fc42dba44817983e06342e682ecfc3d2f484a581f11cc5731fbe4dce8a)
set(real_cpm_file "${CMAKE_BINARY_DIR}/cmake/CPM.cmake")
file(DOWNLOAD
        https://github.com/cpm-cmake/CPM.cmake/releases/download/v${real_cpm_version}/CPM.cmake
        "${real_cpm_file}" EXPECTED_HASH SHA256=${real_cpm_sha256})
include("${real_cpm_file}")

CPMAddPackage("gh:cpm-cmake/testpack-fibonacci@2.0")
CPMAddPackage(NAME LockstepLibrary SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/lockstep-library")
CPMAddPackage(NAME PlainCpmLibrary SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/plain-cpm-library")
CPMAddPackage("gh:cpm-cmake/testpack-adder@1.0.1")

set(CPM_PARENT_FIBADDER_SOURCES_VERSION 1.0.0 CACHE STRING
        "The fibadder version the CPM call after the lockstep projects asks for")
CPMAddPackage(NAME fibadder_sources GITHUB_REPOSITORY cpm-cmake/testpack-fibadder
        VERSION ${CPM_PARENT_FIBADDER_SOURCES_VERSION} DOWNLOAD_ONLY YES)

set(arguments_with_list_separators_and_empty_values "a;b" "" "x y" "]=]")
CPMDeclarePackage(declared_through_lockstep ${arguments_with_list_separators_and_empty_values})
_CPMDeclarePackage(declared_through_cpm ${arguments_with_list_separators_and_empty_values})

# SOURCE_SUBDIR names a directory with no CMakeLists.txt, so this only populates.
include(FetchContent)
FetchContent_Declare(adder_archive
        URL https://github.com/cpm-cmake/testpack-adder/archive/refs/tags/v1.0.1.tar.gz
        URL_HASH SHA256=59a1299b9d4e067183c9f5eb96420c90935d7c7c74e1470c999989f6228727cc
        SOURCE_SUBDIR code)
FetchContent_MakeAvailable(adder_archive)

add_executable(sample main.cpp)
target_link_libraries(sample PRIVATE lockstep_library plain_cpm_library)
target_compile_features(sample PRIVATE cxx_std_17)

function(assert_cpm_is_the_real_one)
    if (NOT CPM_VERSION STREQUAL real_cpm_version)
        message(FATAL_ERROR "CPM_VERSION is '${CPM_VERSION}', not the real CPM's ${real_cpm_version}; lockstep's stub sets 999999.0.0")
    endif ()
    if (NOT CPM_FILE STREQUAL real_cpm_file)
        message(FATAL_ERROR "CPM_FILE is '${CPM_FILE}', not the real CPM at ${real_cpm_file}")
    endif ()
    get_filename_component(real_cpm_directory "${real_cpm_file}" DIRECTORY)
    if (NOT CPM_DIRECTORY STREQUAL real_cpm_directory)
        message(FATAL_ERROR "CPM_DIRECTORY is '${CPM_DIRECTORY}', not the real CPM's ${real_cpm_directory}")
    endif ()
    if (CMAKE_MODULE_PATH MATCHES "_lockstep")
        message(FATAL_ERROR "CMAKE_MODULE_PATH holds lockstep's CPM stub: ${CMAKE_MODULE_PATH}")
    endif ()
endfunction()

function(assert_cpm_added_only_the_packages_outside_lockstep)
    set(expected_packages testpack-fibonacci Format.cmake LockstepLibrary PlainCpmLibrary
            SecondLockstepLibrary fibadder_sources)
    if (NOT CPM_PACKAGES STREQUAL "${expected_packages}")
        message(FATAL_ERROR "CPM_PACKAGES is '${CPM_PACKAGES}', not the packages outside the lockstep projects: '${expected_packages}'")
    endif ()
endfunction()

function(assert_cpm_calls_set_their_variables_here)
    if (NOT fibadder_sources_ADDED STREQUAL "YES" OR NOT EXISTS "${fibadder_sources_SOURCE_DIR}/CMakeLists.txt")
        message(FATAL_ERROR "the CPM call for fibadder_sources did not set fibadder_sources_ADDED and fibadder_sources_SOURCE_DIR here: '${fibadder_sources_ADDED}', '${fibadder_sources_SOURCE_DIR}'")
    endif ()
    get_target_property(adder_source_directory adder SOURCE_DIR)
    if (NOT testpack-adder_ADDED STREQUAL "NO" OR NOT testpack-adder_SOURCE_DIR STREQUAL adder_source_directory)
        message(FATAL_ERROR "the CPM call for testpack-adder, which lockstep-library added, did not report the reused copy: testpack-adder_ADDED is '${testpack-adder_ADDED}', testpack-adder_SOURCE_DIR '${testpack-adder_SOURCE_DIR}'")
    endif ()
    if (NOT CPM_DECLARATION_declared_through_lockstep STREQUAL CPM_DECLARATION_declared_through_cpm)
        message(FATAL_ERROR "CPMDeclarePackage through lockstep declared '${CPM_DECLARATION_declared_through_lockstep}', but the real CPM declares '${CPM_DECLARATION_declared_through_cpm}'")
    endif ()
endfunction()

function(assert_fetchcontent_populated_adder_archive)
    set(expected_source_directory "${CMAKE_BINARY_DIR}/_deps/adder_archive-src")
    if (NOT adder_archive_SOURCE_DIR STREQUAL expected_source_directory)
        message(FATAL_ERROR "adder_archive_SOURCE_DIR is '${adder_archive_SOURCE_DIR}', not FetchContent's own ${expected_source_directory}")
    endif ()
    if (NOT EXISTS "${expected_source_directory}/code/adder/adder.hpp")
        message(FATAL_ERROR "FetchContent did not populate ${expected_source_directory}")
    endif ()
endfunction()

function(print_where_targets_come_from)
    foreach (target adder fibadder fibonacci)
        get_target_property(source_directory ${target} SOURCE_DIR)
        message(STATUS "cpm-parent: target ${target} from ${source_directory}")
    endforeach ()
    message(STATUS "cpm-parent: fibadder_sources from ${fibadder_sources_SOURCE_DIR}")
endfunction()

assert_cpm_is_the_real_one()
assert_cpm_added_only_the_packages_outside_lockstep()
assert_cpm_calls_set_their_variables_here()
assert_fetchcontent_populated_adder_archive()
print_where_targets_come_from()
message(STATUS "cpm-parent: the real CPM ${CPM_VERSION} added ${CPM_PACKAGES}")
