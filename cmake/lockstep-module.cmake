# Written by `lockstep cmake-module`, included by the bootstrap. Each command
# forwards to the binary, which writes the CMake to run to <state>/add.cmake.
# At the top level every package call goes to lockstep. In a lockstep project
# added as a dependency of a build that does not use lockstep, only calls made
# in that project's directory tree do; every other call reaches the command
# defined before lockstep, normally the real CPM's.

get_cmake_property(_lockstep_variables VARIABLES)
list(FILTER _lockstep_variables INCLUDE REGEX "^(LOCKSTEP|CPM)_.+_SOURCE$")
set(_lockstep_overrides)
foreach (variable IN LISTS _lockstep_variables)
    list(APPEND _lockstep_overrides "--override=${variable}=${${variable}}")
endforeach ()

# Pasted into each command, so the arguments expand once and "a\;b" stays whole.
set(_lockstep_run [=[
    _lockstep_list_packages_added_elsewhere(_lockstep_added_elsewhere)
    execute_process(COMMAND ${_LOCKSTEP_COMMAND} ${_lockstep_subcommand}
            "--requested-by=${CMAKE_CURRENT_SOURCE_DIR}" "--requested-by-file=${CMAKE_CURRENT_LIST_FILE}"
            "--requested-binary-dir=${CMAKE_CURRENT_BINARY_DIR}"
            "--output=${_LOCKSTEP_STATE_DIR}/add.cmake" ${_lockstep_added_elsewhere}
            -- ${_lockstep_arguments}
            RESULT_VARIABLE _lockstep_result ERROR_VARIABLE _lockstep_error)
    _lockstep_report()
    include("${_LOCKSTEP_STATE_DIR}/add.cmake")]=])

get_property(_lockstep_helpers_defined GLOBAL PROPERTY LOCKSTEP_HELPERS_DEFINED SET)
if (NOT _lockstep_helpers_defined)
    set_property(GLOBAL PROPERTY LOCKSTEP_HELPERS_DEFINED TRUE)

    macro(_lockstep_report)
        string(STRIP "${_lockstep_error}" _lockstep_error)
        if (_lockstep_error)
            message("${_lockstep_error}")
        endif ()
        if (NOT _lockstep_result EQUAL 0)
            message(FATAL_ERROR "lockstep stopped the configure; its message is above.")
        endif ()
    endmacro()

    # What a lockstep dependency must reuse instead of adding: the real CPM's
    # packages and other lockstep dependencies' packages.
    function(_lockstep_list_packages_added_elsewhere output)
        set(arguments)
        if (DEFINED _LOCKSTEP_DEPENDENCY_SOURCE_DIR)
            get_property(dependency_packages GLOBAL PROPERTY LOCKSTEP_DEPENDENCY_PACKAGES)
            foreach (package IN LISTS CPM_PACKAGES dependency_packages)
                get_property(project GLOBAL PROPERTY LOCKSTEP_DEPENDENCY_PACKAGE_${package}_PROJECT)
                if (NOT project STREQUAL _LOCKSTEP_DEPENDENCY_SOURCE_DIR)
                    list(APPEND arguments "--added-elsewhere=${package}")
                endif ()
            endforeach ()
        endif ()
        set(${output} "${arguments}" PARENT_SCOPE)
    endfunction()

    macro(_lockstep_use_package_added_elsewhere name)
        get_property(_lockstep_project GLOBAL PROPERTY LOCKSTEP_DEPENDENCY_PACKAGE_${name}_PROJECT)
        if (_lockstep_project)
            get_property(${name}_SOURCE_DIR GLOBAL PROPERTY LOCKSTEP_DEPENDENCY_PACKAGE_${name}_SOURCE_DIR)
            get_property(${name}_BINARY_DIR GLOBAL PROPERTY LOCKSTEP_DEPENDENCY_PACKAGE_${name}_BINARY_DIR)
        else ()
            set(${name}_SOURCE_DIR "${CPM_PACKAGE_${name}_SOURCE_DIR}")
            set(${name}_BINARY_DIR "${CPM_PACKAGE_${name}_BINARY_DIR}")
        endif ()
        set(${name}_ADDED NO)
        set(CPM_LAST_PACKAGE_NAME ${name})
        set(CPM_PACKAGE_${name}_SOURCE_DIR "${${name}_SOURCE_DIR}")
        set(CPM_PACKAGE_${name}_BINARY_DIR "${${name}_BINARY_DIR}")
    endmacro()
endif ()

if (DEFINED _LOCKSTEP_DEPENDENCY_SOURCE_DIR)
    include("${CMAKE_CURRENT_LIST_DIR}/lockstep-dependency.cmake")
    return()
endif ()

include_guard(GLOBAL)
set_property(GLOBAL PROPERTY LOCKSTEP_TOP_LEVEL_LOADED TRUE)

set(LOCKSTEP_MODE locked CACHE STRING "locked, update or offline")
option(LOCKSTEP_CI "Refuse <Name>_SOURCE overrides in locked mode" OFF)
set(LOCKSTEP_LOCK_FILE "${CMAKE_SOURCE_DIR}/lockstep.lock" CACHE FILEPATH
        "The lock file lockstep reads and, in update mode, writes")
set(_LOCKSTEP_STATE_DIR "${CMAKE_BINARY_DIR}/_lockstep")

set(_LOCKSTEP_COMMAND "${CMAKE_COMMAND}" -E env "LOCKSTEP_EXECUTABLE=${LOCKSTEP_EXECUTABLE}"
        "${LOCKSTEP_EXECUTABLE}" "--mode=${LOCKSTEP_MODE}" "--ci=${LOCKSTEP_CI}"
        "--lock=${LOCKSTEP_LOCK_FILE}" "--cache=${LOCKSTEP_CACHE}" "--cmake=${CMAKE_COMMAND}"
        "--source-dir=${CMAKE_SOURCE_DIR}" "--build-dir=${CMAKE_BINARY_DIR}"
        "--bootstrap=${LOCKSTEP_BOOTSTRAP}")

# The library cache settings this build directory defines, even as empty, which
# win over the environment and lockstep.json.
set(_lockstep_cache_variables)
foreach (name LOCKSTEP_LIBRARY_CACHE LOCKSTEP_LIBRARY_CACHE_LOCATION
        LOCKSTEP_LIBRARY_CACHE_COMPILER_RANGE LOCKSTEP_LIBRARY_CACHE_SDK_RANGE
        LOCKSTEP_LIBRARY_CACHE_MAX_SIZE LOCKSTEP_LIBRARY_CACHE_LOCATION_MAX_SIZE)
    if (DEFINED CACHE{${name}})
        list(APPEND _lockstep_cache_variables "--cache-variable=${name}=${${name}}")
    endif ()
endforeach ()

execute_process(COMMAND ${_LOCKSTEP_COMMAND} begin ${_lockstep_overrides} ${_lockstep_cache_variables}
        "--top-level-includes=${CMAKE_PROJECT_TOP_LEVEL_INCLUDES}"
        RESULT_VARIABLE _lockstep_result ERROR_VARIABLE _lockstep_error)
_lockstep_report()
# Sets _lockstep_library_cache from a -D, the environment or lockstep.json.
include("${CMAKE_BINARY_DIR}/_lockstep/library-cache-switch.cmake")
# CPMFindPackage always fetches, never find_package(), so the build stays hermetic.
foreach (command lockstep_add_package CPMAddPackage CPMFindPackage)
    cmake_language(EVAL CODE "function(${command})
        set(_lockstep_subcommand add)
        set(_lockstep_arguments \"\${ARGN}\")\n${_lockstep_run}\nendfunction()")
endforeach ()
function(CPMDeclarePackage name)
    set_property(GLOBAL PROPERTY LOCKSTEP_DECLARED_${name} "${ARGN}")
endfunction()
function(CPMGetPackage name)
    get_property(declared GLOBAL PROPERTY LOCKSTEP_DECLARED_${name})
    set(_lockstep_subcommand add)
    set(_lockstep_arguments NAME ${name} ${declared})
    cmake_language(EVAL CODE "${_lockstep_run}")
endfunction()
function(CPMUsePackageLock)
endfunction()
# include(CPM) finds this stub; a dependency's CPM.cmake returns when CPM_INITIALIZED.
file(WRITE "${CMAKE_BINARY_DIR}/_lockstep/cpm/CPM.cmake" "# lockstep defines CPMAddPackage\n")
list(PREPEND CMAKE_MODULE_PATH "${CMAKE_BINARY_DIR}/_lockstep/cpm")
set(CPM_DIRECTORY "${CMAKE_BINARY_DIR}/_lockstep/cpm")
set(CPM_VERSION 999999.0.0)
set(CPM_FILE "${LOCKSTEP_BOOTSTRAP}")
set(CPM_DOWNLOAD_LOCATION "${LOCKSTEP_BOOTSTRAP}")
set_property(GLOBAL PROPERTY CPM_INITIALIZED true)
macro(_lockstep_provide method name)
    set(_lockstep_subcommand provide)
    set(_lockstep_arguments NAME ${name} ${ARGN})
    cmake_language(EVAL CODE "${_lockstep_run}")
endmacro()
cmake_language(SET_DEPENDENCY_PROVIDER _lockstep_provide
        SUPPORTED_METHODS FETCHCONTENT_MAKEAVAILABLE_SERIAL)
cmake_language(DEFER DIRECTORY "${CMAKE_SOURCE_DIR}" CALL
        execute_process COMMAND ${_LOCKSTEP_COMMAND} root --announce)
if (_lockstep_library_cache)
    include("${CMAKE_CURRENT_LIST_DIR}/lockstep-library-cache.cmake")
endif ()
