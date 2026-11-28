#include "AddFibonacciNumbers.h"

#include <adder/adder.hpp>
#include <fibonacci.h>

int addFibonacciNumbers(int firstIndex, int secondIndex)
{
    return adder::add(fastFibonacci(firstIndex), fastFibonacci(secondIndex));
}
