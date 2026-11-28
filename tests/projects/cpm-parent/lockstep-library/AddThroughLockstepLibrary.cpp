#include "AddThroughLockstepLibrary.h"

#include <adder/adder.hpp>

int addThroughLockstepLibrary(int first, int second)
{
    return adder::add(first, second);
}
