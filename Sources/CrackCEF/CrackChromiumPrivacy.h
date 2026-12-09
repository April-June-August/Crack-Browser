#pragma once

#include <cstddef>
#include <string>
#include <string_view>
#include <utility>

namespace crack_privacy {

// Every disabled feature of Arc's default field-trial configuration, in table
// order: Mac-only studies with no parameters, form-factor, OS-version or
// forcing-flag conditions.
// CEF does not expose Arc's field-trial configuration API, so use its feature
// switches. Two names have no feature in Chromium 156 and stay inert until the
// engine provides them: ArcDisableBluetoothForTests (Arc-private test switch)
// and MacActivateWidgetOnFocusRequest (added in Chromium 157).
// Arc's two enabled features are not applied here.
// LocationProviderManager is already enabled by default on macOS in Chromium
// 156 with the same default mode; AnnotatedPageContentExtraction remains open
// for Crack.
inline constexpr std::string_view kArcDefaultDisabledFeatures[] = {
    "AutofillServerCommunication",             // autofill_features
    "MacAppCodeSignClone",                     // code_sign_clone_manager
    "MacAppCodeSignCloneRenameAsBundle",       // code_sign_clone_manager
    "FedCm",                                   // content_features
    "ServiceWorkerAutoPreload",                // content_features
    "ContextualCueingV2",                      // contextual_cueing_features
    "ContextualTasks",                         // contextual_tasks_features
    "Glic",                                    // glic_features
    "HttpsFirstBalancedModeAutoEnable",        // https_first_mode_features
    "Indigo",                                  // indigo_features
    "LensOverlay",                             // lens_features
    "LiveCaption",                             // media_switches
    "PreloadMediaEngagementData",              // media_switches
    "BrowsingTopics",                          // network_features
    "NetworkTimeServiceQuerying",              // network_time_tracker
    "PageContentCache",                        // page_content_annotations_features
    "MerchantTrust",                           // page_info_features
    "PageInfoAboutThisSite",                   // page_info_features
    "PageInfoAboutThisSiteMoreLangs",          // page_info_features
    "EnforcePrivacySandboxAttestations",       // privacy_sandbox_features
    "TailoredSecurityIntegration",             // safe_browsing_features
    "MacActivateWidgetOnFocusRequest",         // views_features
    "ArcDisableBluetoothForTests",             // web_bluetooth_service_impl
};

inline bool ContainsFeature(std::string_view list, std::string_view feature) {
    while (!list.empty()) {
        const auto comma = list.find(',');
        auto token = list.substr(0, comma);
        const auto start = token.find_first_not_of(" \t\r\n\v\f");
        if (start != std::string_view::npos) {
            token.remove_prefix(start);
            token = token.substr(0, token.find_first_of("<: \t\r\n\v\f"));
            // Chromium uses *Feature<Trial to associate a trial while retaining
            // the feature's built-in state (OVERRIDE_USE_DEFAULT).
            if (token.starts_with('*')) token.remove_prefix(1);
            if (token == feature) return true;
        }
        if (comma == std::string_view::npos) break;
        list.remove_prefix(comma + 1);
    }
    return false;
}

template <std::size_t Count>
inline std::string WithDisabledFeatureDefaults(std::string_view enabled,
                                               std::string disabled,
                                               const std::string_view (&defaults)[Count]) {
    for (const auto feature : defaults) {
        // Arc registers field-trial defaults after Chromium has parsed explicit
        // command-line overrides. Preserve that precedence in the CEF transport.
        if (ContainsFeature(enabled, feature) || ContainsFeature(disabled, feature))
            continue;
        if (!disabled.empty() && disabled.back() != ',') disabled += ',';
        disabled += feature;
    }
    return disabled;
}

inline std::string WithArcFieldTrialDefaults(std::string_view enabled,
                                             std::string disabled) {
    return WithDisabledFeatureDefaults(enabled, std::move(disabled), kArcDefaultDisabledFeatures);
}

}  // namespace crack_privacy
