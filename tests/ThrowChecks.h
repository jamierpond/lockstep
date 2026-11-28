#pragma once

#include <stdexcept>

template <typename Action>
bool throwsInvalidArgument(Action&& action)
{
    try
    {
        action();
        return false;
    }
    catch (const std::invalid_argument&)
    {
        return true;
    }
}
