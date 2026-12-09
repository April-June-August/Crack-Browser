#pragma once

#include "CrackChromiumPrivacy.h"

namespace crack_behavior {

// Arc's feature setup disables BackForwardCache after its field-trial
// defaults; Dia skips this default. CEF's feature switch supplies the same
// browser-wide FeatureList state; Back recreates the Document while retaining
// the ordinary navigation history.
inline constexpr std::string_view kArcBrowserDefaults[] = {"BackForwardCache"};

inline std::string WithArcBrowserDefaults(std::string_view enabled,
                                          std::string disabled) {
    return crack_privacy::WithDisabledFeatureDefaults(enabled, std::move(disabled), kArcBrowserDefaults);
}

}  // namespace crack_behavior
