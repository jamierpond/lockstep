# A build whose top level uses the real CPM.cmake adds two lockstep projects:
# lockstep-library directly, and second-lockstep-library through
# plain-cpm-library, a project that only uses CPM. Proves that lockstep locks
# the package calls in those two trees, each with its own lock, and that the
# real CPM answers every other call.
# Expects PROJECT_DIR, WORK_DIR, LOCKSTEP_EXECUTABLE, LOCKSTEP_SHIM and
# LOCKSTEP_CALL_RECORDER, which logs each call to lockstep-calls.txt in
# WORK_DIR and then runs LOCKSTEP_EXECUTABLE.
# Lockstep at the top level taking every CPM call is the Consumer/cpm-stub test.

function(run_step)
    execute_process(COMMAND ${ARGN} RESULT_VARIABLE exit_code
            OUTPUT_VARIABLE output ERROR_VARIABLE output)
    message("${output}")
    if (NOT exit_code EQUAL 0)
        message(FATAL_ERROR "step failed: ${ARGN}")
    endif ()
    set(step_output "${output}" PARENT_SCOPE)
endfunction()

function(expect_failure expected_text)
    execute_process(COMMAND ${ARGN} RESULT_VARIABLE exit_code
            OUTPUT_VARIABLE output ERROR_VARIABLE output)
    if (exit_code EQUAL 0)
        message(FATAL_ERROR "expected a failure, but it passed: ${ARGN}")
    endif ()
    string(REGEX REPLACE "[ \n]+" " " flattened "${output}")
    if (NOT flattened MATCHES "${expected_text}")
        message(FATAL_ERROR "expected '${expected_text}' in:\n${output}")
    endif ()
endfunction()

function(lock_lockstep_project_on_its_own project_directory)
    get_filename_component(project_name "${project_directory}" NAME)
    run_step("${CMAKE_COMMAND}" -S "${project_directory}" -B "${WORK_DIR}/control-build/${project_name}"
            "-DLOCKSTEP_SHIM=${LOCKSTEP_SHIM}"
            "-DLOCKSTEP_EXECUTABLE=${LOCKSTEP_EXECUTABLE}"
            "-DLOCKSTEP_CACHE=${cache}")
    if (NOT EXISTS "${project_directory}/lockstep.lock")
        message(FATAL_ERROR "${project_directory} configured as the top level wrote no lockstep.lock, so it is not a lockstep project")
    endif ()
    if (NOT step_output MATCHES "lockstep: root ")
        message(FATAL_ERROR "${project_directory} configured as the top level did not print 'lockstep: root'")
    endif ()
endfunction()

function(configure_cpm_parent source build)
    set(configure_command "${CMAKE_COMMAND}" -E env --unset=CPM_SOURCE_CACHE
            "LOCKSTEP_EXECUTABLE=${LOCKSTEP_CALL_RECORDER}"
            "${CMAKE_COMMAND}" -S "${source}" -B "${build}"
            "-DLOCKSTEP_SHIM=${LOCKSTEP_SHIM}"
            "-DLOCKSTEP_EXECUTABLE=${LOCKSTEP_CALL_RECORDER}"
            "-DLOCKSTEP_CACHE=${cache}"
            -DCMAKE_BUILD_TYPE=Release ${ARGN})
    set(configure_command ${configure_command} PARENT_SCOPE)
endfunction()

# Each call to lockstep's add, as "<asking directory>: <package arguments>",
# with the directory relative to the source, or <lockstep cache> for a package
# lockstep fetched.
function(read_lockstep_add_calls output)
    file(STRINGS "${call_record}" lines)
    set(calls)
    foreach (line IN LISTS lines)
        if (NOT line MATCHES "\tadd\t")
            continue()
        endif ()
        string(REGEX MATCH "--requested-by=([^\t]*)" _ "${line}")
        set(requested_by "${CMAKE_MATCH_1}")
        string(REPLACE "${source}/" "" requested_by "${requested_by}")
        if (requested_by MATCHES "^${cache}/")
            set(requested_by "<lockstep cache>")
        endif ()
        string(REGEX MATCH "\t--\t(.*)$" _ "${line}")
        string(STRIP "${CMAKE_MATCH_1}" package_arguments)
        string(REPLACE "\t" " " package_arguments "${package_arguments}")
        list(APPEND calls "${requested_by}: ${package_arguments}")
    endforeach ()
    set(${output} "${calls}" PARENT_SCOPE)
endfunction()

function(assert_lockstep_answered_only_the_lockstep_trees)
    read_lockstep_add_calls(calls)
    set(expected_calls
            "lockstep-library: NAME testpack-adder GITHUB cpm-cmake/testpack-adder GIT_TAG v1.0.1"
            "lockstep-library: gh:cpm-cmake/testpack-fibadder@1.1.0"
            "<lockstep cache>: gh:cpm-cmake/testpack-adder@1.0.1"
            "<lockstep cache>: gh:cpm-cmake/testpack-fibonacci@2.0"
            "second-lockstep-library: NAME fibonacci_headers GITHUB_REPOSITORY cpm-cmake/testpack-fibonacci GIT_TAG v1.0 DOWNLOAD_ONLY YES"
            "second-lockstep-library: NAME testpack-adder GITHUB cpm-cmake/testpack-adder GIT_TAG v1.0.1")
    if (NOT calls STREQUAL "${expected_calls}")
        string(REPLACE ";" "\n  " calls_text "${calls}")
        string(REPLACE ";" "\n  " expected_text "${expected_calls}")
        message(FATAL_ERROR "lockstep was asked for other packages than the two lockstep trees ask for.\nIt was asked:\n  ${calls_text}\nIt should have been asked:\n  ${expected_text}")
    endif ()
    file(STRINGS "${call_record}" begin_lines REGEX "\tbegin\t")
    list(LENGTH begin_lines begin_count)
    if (NOT begin_count EQUAL 2 OR NOT begin_lines MATCHES "--dependency")
        message(FATAL_ERROR "lockstep began ${begin_count} times, not once for each lockstep project as a dependency:\n${begin_lines}")
    endif ()
endfunction()

function(get_locked_hash project_directory package output)
    file(READ "${project_directory}/lockstep.lock" lock)
    string(JSON package_count LENGTH "${lock}" packages)
    math(EXPR last_package "${package_count} - 1")
    foreach (index RANGE ${last_package})
        string(JSON name GET "${lock}" packages ${index} name)
        if (name STREQUAL package)
            string(JSON hash GET "${lock}" packages ${index} hash)
            set(${output} "${hash}" PARENT_SCOPE)
            return()
        endif ()
    endforeach ()
    message(FATAL_ERROR "${project_directory}/lockstep.lock has no ${package}")
endfunction()

function(assert_target_comes_from target expected_directory)
    if (NOT step_output MATCHES "cpm-parent: target ${target} from ([^\n]*)")
        message(FATAL_ERROR "the CPM parent did not print where target ${target} comes from")
    endif ()
    if (NOT CMAKE_MATCH_1 STREQUAL expected_directory)
        message(FATAL_ERROR "target ${target} comes from ${CMAKE_MATCH_1}, not ${expected_directory}")
    endif ()
endfunction()

function(assert_packages_come_from_the_right_place build)
    get_locked_hash("${source}/lockstep-library" testpack-adder adder_hash)
    get_locked_hash("${source}/lockstep-library" testpack-fibadder fibadder_hash)
    assert_target_comes_from(adder "${cache}/src/${adder_hash}")
    assert_target_comes_from(fibadder "${cache}/src/${fibadder_hash}")
    assert_target_comes_from(fibonacci "${build}/_deps/testpack-fibonacci-src")
endfunction()

function(assert_reuse_warnings_were_printed)
    if (NOT step_output MATCHES "asks for testpack-fibonacci, which this build already added outside [^;]*lockstep-library; that copy is used")
        message(FATAL_ERROR "lockstep did not warn that lockstep-library reuses CPM's testpack-fibonacci")
    endif ()
    if (NOT step_output MATCHES "asks for testpack-adder, which this build already added outside [^;]*second-lockstep-library; that copy is used")
        message(FATAL_ERROR "lockstep did not warn that second-lockstep-library reuses lockstep-library's testpack-adder")
    endif ()
    string(REGEX REPLACE "[ \n]+" " " flattened "${step_output}")
    if (NOT flattened MATCHES "CPMAddPackage in [^ ]*CMakeLists.txt asks for testpack-adder, which the lockstep project [^ ]*lockstep-library already added at 'v1.0.1'")
        message(FATAL_ERROR "the CPM call for testpack-adder did not warn that it reuses lockstep-library's copy")
    endif ()
endfunction()

file(REMOVE_RECURSE "${WORK_DIR}")
set(source "${WORK_DIR}/source")
set(cache "${WORK_DIR}/lockstep-cache")
set(call_record "${WORK_DIR}/lockstep-calls.txt")
file(COPY "${PROJECT_DIR}/" DESTINATION "${source}")

foreach (project_name lockstep-library second-lockstep-library)
    lock_lockstep_project_on_its_own("${source}/${project_name}")
endforeach ()
file(READ "${source}/lockstep-library/lockstep.lock" lock_before)
file(REMOVE "${call_record}")

set(build "${WORK_DIR}/parent-build")
configure_cpm_parent("${source}" "${build}")
run_step(${configure_command})
assert_lockstep_answered_only_the_lockstep_trees()
assert_packages_come_from_the_right_place("${build}")
assert_reuse_warnings_were_printed()
file(READ "${source}/lockstep-library/lockstep.lock" lock_after)
if (NOT lock_before STREQUAL lock_after OR EXISTS "${source}/lockstep.lock")
    message(FATAL_ERROR "the CPM parent's configure wrote a lock")
endif ()

run_step("${CMAKE_COMMAND}" --build "${build}" --config Release)
find_program(sample NAMES sample PATHS "${build}" "${build}/Release" NO_DEFAULT_PATH REQUIRED)
run_step("${sample}")

# A changed version on a CPM call outside the lockstep projects is CPM's business.
configure_cpm_parent("${source}" "${build}" -DCPM_PARENT_FIBADDER_SOURCES_VERSION=1.1.0)
run_step(${configure_command})

set(mismatched_source "${WORK_DIR}/mismatched-source")
file(COPY "${PROJECT_DIR}/" DESTINATION "${mismatched_source}")
file(COPY "${source}/lockstep-library/lockstep.lock" DESTINATION "${mismatched_source}/lockstep-library")
file(READ "${mismatched_source}/lockstep-library/CMakeLists.txt" library_cmake)
string(REPLACE "GIT_TAG v1.0.1" "GIT_TAG v1.0.0" library_cmake "${library_cmake}")
file(WRITE "${mismatched_source}/lockstep-library/CMakeLists.txt" "${library_cmake}")
configure_cpm_parent("${mismatched_source}" "${WORK_DIR}/mismatched-build")
expect_failure("asks for testpack-adder at 'v1.0.0', but [^ ]*lockstep-library/lockstep.lock pins it at 'v1.0.1'. [^ ]*lockstep-library is a lockstep project added as a dependency, so this build does not write its lock"
        ${configure_command})

set(unlocked_source "${WORK_DIR}/unlocked-source")
file(COPY "${PROJECT_DIR}/" DESTINATION "${unlocked_source}")
configure_cpm_parent("${unlocked_source}" "${WORK_DIR}/unlocked-build")
expect_failure("asks for testpack-adder, and there is no [^ ]*lockstep-library/lockstep.lock. [^ ]*lockstep-library is a lockstep project added as a dependency"
        ${configure_command})
