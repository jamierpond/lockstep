# ctest: `<tool> docs` exits 0, prints docs/AgentDocs.md exactly, and starts with "## <tool>:".
#   cmake -DTESTED_EXECUTABLE=<program> -DTOOL_NAME=<tool> -DAGENT_DOCS=<file> -P CheckAgentDocs.cmake

execute_process(
        COMMAND "${TESTED_EXECUTABLE}" docs
        OUTPUT_VARIABLE printedDocs
        RESULT_VARIABLE exitCode)
file(READ "${AGENT_DOCS}" expectedDocs)

# Windows writes standard output in text mode and may check the file out with CRLF line endings.
string(REPLACE "\r\n" "\n" printedDocs "${printedDocs}")
string(REPLACE "\r\n" "\n" expectedDocs "${expectedDocs}")

if (NOT exitCode EQUAL 0)
    message(FATAL_ERROR "`${TOOL_NAME} docs` exited ${exitCode}")
endif ()

if (NOT printedDocs STREQUAL expectedDocs)
    message(FATAL_ERROR "`${TOOL_NAME} docs` printed something other than ${AGENT_DOCS}:\n${printedDocs}")
endif ()

if (NOT printedDocs MATCHES "^## ${TOOL_NAME}: ")
    message(FATAL_ERROR "${AGENT_DOCS} does not start with '## ${TOOL_NAME}: '")
endif ()
