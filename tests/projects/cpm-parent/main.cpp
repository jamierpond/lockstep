#include <AddFibonacciNumbers.h>
#include <AddThroughLockstepLibrary.h>
#include <fibadder/fibadder.hpp>

#include <array>

int main()
{
    constexpr auto firstAddend = 1;
    constexpr auto secondAddend = 2;
    constexpr auto expectedSum = 3;

    constexpr auto firstFibonacciIndex = 4;
    constexpr auto secondFibonacciIndex = 5;
    constexpr auto expectedFibonacciSum = 8;

    auto results = std::array {
        addThroughLockstepLibrary(firstAddend, secondAddend),
        fibadder::fibadd(firstFibonacciIndex, secondFibonacciIndex),
        addFibonacciNumbers(firstFibonacciIndex, secondFibonacciIndex)};
    auto expectedResults =
        std::array {expectedSum, expectedFibonacciSum, expectedFibonacciSum};

    return results == expectedResults ? 0 : 1;
}
