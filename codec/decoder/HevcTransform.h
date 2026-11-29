#pragma once
#include <mftransform.h>

// The caller owns one reference. No COM or codec registration is performed.
HRESULT CreateHevcTransform(IMFTransform** transform);
bool HevcTransformsAlive() noexcept;
