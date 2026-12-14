#pragma once

#include "CrackChromiumPrivacy.h"

namespace crack_behavior {

// Arc's feature setup disables BackForwardCache after its field-trial
// defaults; Dia skips this default. CEF's feature switch supplies the same
// browser-wide FeatureList state; Back recreates the Document while retaining
// the ordinary navigation history.
inline constexpr std::string_view kArcBrowserDefaults[] = {"BackForwardCache"};

// Arc's history page lists visits by date only, without the "By date" and
// "By group" tabs. Chromium shows the tabs while its Journeys feature is on,
// so Crack turns that feature off. This reproduces what Arc's page shows,
// not the way Arc's engine arrives at it.
inline constexpr std::string_view kHistoryPageDefaults[] = {"Journeys"};

inline std::string WithArcBrowserDefaults(std::string_view enabled,
                                          std::string disabled) {
    return crack_privacy::WithDisabledFeatureDefaults(
        enabled,
        crack_privacy::WithDisabledFeatureDefaults(enabled, std::move(disabled), kArcBrowserDefaults),
        kHistoryPageDefaults);
}

}  // namespace crack_behavior
