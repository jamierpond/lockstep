# Written by `lockstep cmake-module` beside lockstep-module.cmake, which includes it
# in the directory of a lockstep project added as a dependency of a build whose
# top level does not use lockstep. Commands are global in CMake but variables
# belong to a directory and its subdirectories, so the project's lockstep state
# lives in variables here: package calls in this tree, and in the packages it
# adds, see _LOCKSTEP_DEPENDENCY_SOURCE_DIR and go to lockstep with this
# project's lock. Calls anywhere else go on, unchanged, to the command defined
# before lockstep, normally the real CPM's.

set(_lockstep_state_id_length 12)
string(SHA1 _lockstep_state_id "${_LOCKSTEP_DEPENDENCY_SOURCE_DIR}")
string(SUBSTRING "${_lockstep_state_id}" 0 ${_lockstep_state_id_length} _lockstep_state_id)
get_filename_component(_lockstep_project_name "${_LOCKSTEP_DEPENDENCY_SOURCE_DIR}" NAME)
set(_LOCKSTEP_STATE_DIR
        "${CMAKE_BINARY_DIR}/_lockstep/dependencies/${_lockstep_project_name}-${_lockstep_state_id}")

set(_lockstep_mode locked)
if (DEFINED LOCKSTEP_MODE)
    set(_lockstep_mode "${LOCKSTEP_MODE}")
endif ()
set(_LOCKSTEP_COMMAND "${CMAKE_COMMAND}" -E env "LOCKSTEP_EXECUTABLE=${LOCKSTEP_EXECUTABLE}"
        "${LOCKSTEP_EXECUTABLE}" "--mode=${_lockstep_mode}" "--ci=${LOCKSTEP_CI}"
        "--lock=${_LOCKSTEP_DEPENDENCY_SOURCE_DIR}/lockstep.lock" "--cache=${LOCKSTEP_CACHE}"
        "--cmake=${CMAKE_COMMAND}" "--source-dir=${_LOCKSTEP_DEPENDENCY_SOURCE_DIR}"
        "--build-dir=${_LOCKSTEP_STATE_DIR}" "--bootstrap=${LOCKSTEP_BOOTSTRAP}" --dependency)

execute_process(COMMAND ${_LOCKSTEP_COMMAND} begin ${_lockstep_overrides}
        RESULT_VARIABLE _lockstep_result ERROR_VARIABLE _lockstep_error)
_lockstep_report()

# include(CPM) in this tree finds this stub, and a CPM.cmake a package carries
# returns at once because CPM_DIRECTORY names another directory.
file(WRITE "${_LOCKSTEP_STATE_DIR}/cpm/CPM.cmake" "# lockstep defines CPMAddPackage\n")
list(PREPEND CMAKE_MODULE_PATH "${_LOCKSTEP_STATE_DIR}/cpm")
set(CPM_DIRECTORY "${_LOCKSTEP_STATE_DIR}/cpm")
set(CPM_VERSION 999999.0.0)
set(CPM_FILE "${LOCKSTEP_BOOTSTRAP}")
set(CPM_DOWNLOAD_LOCATION "${LOCKSTEP_BOOTSTRAP}")

cmake_language(DEFER CALL execute_process COMMAND ${_LOCKSTEP_COMMAND} root --announce)

# A bracket argument holding the value exactly; the newline after the opening
# bracket is dropped by CMake, so a value starting with one keeps it.
function(_lockstep_quote_argument value output)
    set(equals "=")
    while (value MATCHES "]${equals}(]|$)")
        string(APPEND equals "=")
    endwhile ()
    set(${output} "[${equals}[\n${value}]${equals}]" PARENT_SCOPE)
endfunction()

function(_lockstep_get_version_of_ref ref output)
    set(version "${ref}")
    if (COMMAND cpm_get_version_from_git_tag)
        cpm_get_version_from_git_tag("${ref}" version)
    endif ()
    set(${output} "${version}" PARENT_SCOPE)
endfunction()

# Runs in the dispatching function, which put the exact call to the previous
# command in _lockstep_forward_call: lists the lockstep dependencies' packages
# in CPM's records for the call, so CPM reuses them instead of adding a second
# copy, then hands the caller every variable the call set, as if CPM's own
# command had been called there.
macro(_lockstep_forward_to_previous_command command)
    get_property(_lockstep_dependency_packages GLOBAL PROPERTY LOCKSTEP_DEPENDENCY_PACKAGES)
    set(_lockstep_listed_packages)
    foreach (_lockstep_package IN LISTS _lockstep_dependency_packages)
        if (NOT _lockstep_package IN_LIST CPM_PACKAGES)
            list(APPEND _lockstep_listed_packages ${_lockstep_package})
            set(_lockstep_property LOCKSTEP_DEPENDENCY_PACKAGE_${_lockstep_package})
            get_property(CPM_PACKAGE_${_lockstep_package}_SOURCE_DIR GLOBAL PROPERTY ${_lockstep_property}_SOURCE_DIR)
            get_property(CPM_PACKAGE_${_lockstep_package}_BINARY_DIR GLOBAL PROPERTY ${_lockstep_property}_BINARY_DIR)
            get_property(_lockstep_ref GLOBAL PROPERTY ${_lockstep_property}_REF)
            _lockstep_get_version_of_ref("${_lockstep_ref}" CPM_PACKAGE_${_lockstep_package}_VERSION)
        endif ()
    endforeach ()
    if (_lockstep_listed_packages)
        set(_lockstep_cpm_packages "$CACHE{CPM_PACKAGES}")
        list(APPEND _lockstep_cpm_packages ${_lockstep_listed_packages})
        set(CPM_PACKAGES "${_lockstep_cpm_packages}" CACHE INTERNAL "")
    endif ()

    get_cmake_property(_lockstep_variables_before VARIABLES)
    foreach (_lockstep_variable IN LISTS _lockstep_variables_before)
        set("_lockstep_before_${_lockstep_variable}" "${${_lockstep_variable}}")
    endforeach ()

    cmake_language(EVAL CODE "${_lockstep_forward_call})")

    if (_lockstep_listed_packages)
        set(_lockstep_cpm_packages "$CACHE{CPM_PACKAGES}")
        list(REMOVE_ITEM _lockstep_cpm_packages ${_lockstep_listed_packages})
        set(CPM_PACKAGES "${_lockstep_cpm_packages}" CACHE INTERNAL "")
    endif ()
    _lockstep_warn_about_reused_dependency_package(${command})
    _lockstep_hand_variables_to_caller()
endmacro()

macro(_lockstep_warn_about_reused_dependency_package command)
    if (CPM_LAST_PACKAGE_NAME IN_LIST _lockstep_listed_packages
            AND NOT "${CPM_LAST_PACKAGE_NAME}" STREQUAL "${_lockstep_before_CPM_LAST_PACKAGE_NAME}")
        set(_lockstep_property LOCKSTEP_DEPENDENCY_PACKAGE_${CPM_LAST_PACKAGE_NAME})
        get_property(_lockstep_project GLOBAL PROPERTY ${_lockstep_property}_PROJECT)
        get_property(_lockstep_ref GLOBAL PROPERTY ${_lockstep_property}_REF)
        message(WARNING "${command} in ${CMAKE_CURRENT_LIST_FILE} asks for "
                "${CPM_LAST_PACKAGE_NAME}, which the lockstep project ${_lockstep_project} "
                "already added at '${_lockstep_ref}', as its lockstep.lock pins; CPM reuses that copy.")
    endif ()
endmacro()

# A variable the call left as the caller already sees it, through its own scope
# or the cache, is not handed on.
macro(_lockstep_hand_variables_to_caller)
    get_cmake_property(_lockstep_variables_after VARIABLES)
    foreach (_lockstep_variable IN LISTS _lockstep_variables_after)
        if (_lockstep_variable MATCHES "^_lockstep_")
            continue()
        endif ()
        if (DEFINED "_lockstep_before_${_lockstep_variable}"
                AND "${${_lockstep_variable}}" STREQUAL "${_lockstep_before_${_lockstep_variable}}")
            continue()
        endif ()
        if (DEFINED CACHE{${_lockstep_variable}}
                AND "${${_lockstep_variable}}" STREQUAL "$CACHE{${_lockstep_variable}}")
            continue()
        endif ()
        set("${_lockstep_variable}" "${${_lockstep_variable}}" PARENT_SCOPE)
    endforeach ()
    foreach (_lockstep_variable IN LISTS _lockstep_variables_before)
        if (NOT _lockstep_variable MATCHES "^_lockstep_" AND NOT DEFINED "${_lockstep_variable}")
            unset("${_lockstep_variable}" PARENT_SCOPE)
        endif ()
    endforeach ()
endmacro()

# The CPM commands, called inside a lockstep dependency's tree; CPMFindPackage
# always fetches, never find_package(), so the tree stays hermetic.
set(_lockstep_add_in_dependency "set(_lockstep_subcommand add)
    set(_lockstep_arguments \"\${ARGN}\")\n${_lockstep_run}")

# Replaced again only when CPM.cmake was included after the last time, which
# redefined them. Replacing them twice otherwise would make _CPMAddPackage the
# dispatcher itself, which then calls itself forever.
get_property(_lockstep_dispatchers_defined GLOBAL PROPERTY LOCKSTEP_DISPATCHERS_DEFINED SET)
get_property(_lockstep_dispatchers_over_cpm GLOBAL PROPERTY LOCKSTEP_DISPATCHERS_DEFINED)
get_property(_lockstep_cpm_loaded GLOBAL PROPERTY CPM_INITIALIZED SET)
if (_lockstep_dispatchers_defined AND (_lockstep_dispatchers_over_cpm OR NOT _lockstep_cpm_loaded))
    return()
endif ()
set_property(GLOBAL PROPERTY LOCKSTEP_DISPATCHERS_DEFINED ${_lockstep_cpm_loaded})

set(_lockstep_dispatcher [=[
function(@command@)
    if (DEFINED _LOCKSTEP_DEPENDENCY_SOURCE_DIR)
        @in_dependency@
        return()
    endif ()
    if (NOT COMMAND _@command@)
        message(FATAL_ERROR "@command@ in ${CMAKE_CURRENT_LIST_FILE} is outside every "
                "lockstep project, and no CPM.cmake was loaded before lockstep to answer it. "
                "Include CPM.cmake before adding the lockstep project.")
    endif ()
    set(_lockstep_forward_call "_@command@(")
    if (ARGC GREATER 0)
        math(EXPR _lockstep_last_index "${ARGC} - 1")
        foreach (_lockstep_index RANGE ${_lockstep_last_index})
            _lockstep_quote_argument("${ARGV${_lockstep_index}}" _lockstep_quoted)
            string(APPEND _lockstep_forward_call " ${_lockstep_quoted}")
        endforeach ()
    endif ()
    _lockstep_forward_to_previous_command(@command@)
endfunction()]=])

foreach (command CPMAddPackage CPMFindPackage CPMDeclarePackage CPMGetPackage CPMUsePackageLock)
    set(in_dependency "")
    if (command MATCHES "^CPM(Add|Find)Package$")
        set(in_dependency "${_lockstep_add_in_dependency}")
    elseif (command STREQUAL "CPMDeclarePackage")
        set(in_dependency [=[set(_lockstep_declared "${ARGN}")
        list(POP_FRONT _lockstep_declared)
        set_property(GLOBAL PROPERTY LOCKSTEP_DECLARED_${ARGV0} "${_lockstep_declared}")]=])
    elseif (command STREQUAL "CPMGetPackage")
        set(in_dependency [=[get_property(_lockstep_declared GLOBAL PROPERTY LOCKSTEP_DECLARED_${ARGV0})
        set(_lockstep_subcommand add)
        set(_lockstep_arguments NAME ${ARGV0} ${_lockstep_declared})
        cmake_language(EVAL CODE "${_lockstep_run}")]=])
    endif ()
    string(REPLACE "@command@" "${command}" code "${_lockstep_dispatcher}")
    string(REPLACE "@in_dependency@" "${in_dependency}" code "${code}")
    cmake_language(EVAL CODE "${code}")
endforeach ()

if (NOT COMMAND lockstep_add_package)
    cmake_language(EVAL CODE "function(lockstep_add_package)
        if (NOT DEFINED _LOCKSTEP_DEPENDENCY_SOURCE_DIR)
            message(FATAL_ERROR \"lockstep_add_package in \${CMAKE_CURRENT_LIST_FILE} is \"
                    \"outside every lockstep project; only a lockstep project's tree can call it.\")
        endif ()
        ${_lockstep_add_in_dependency}
    endfunction()")
endif ()
