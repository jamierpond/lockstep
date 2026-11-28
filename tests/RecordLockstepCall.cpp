// Stands in for the lockstep binary where a test checks which calls reach
// lockstep: appends its arguments, tab-separated, as one line to
// LOCKSTEP_CALL_RECORD_FILE, then runs REAL_LOCKSTEP_EXECUTABLE with them.

#include <eacp/Core/Process/Process.h>

#include <fstream>

int main(int argumentCount, char** arguments)
{
    auto forwarded = eacp::Vector<std::string> {};
    auto record = std::ofstream {LOCKSTEP_CALL_RECORD_FILE, std::ios::app};

    for (auto index = 1; index < argumentCount; ++index)
    {
        forwarded.add(arguments[index]);
        record << arguments[index] << '\t';
    }

    record << '\n';
    record.close();

    auto options = eacp::Processes::ProcessOptions {};
    options.executable = REAL_LOCKSTEP_EXECUTABLE;
    options.arguments = forwarded;
    options.captureOutput = false;
    return eacp::Processes::run(options).exitCode;
}
