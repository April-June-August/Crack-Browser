import Foundation

extension AppSettings {
    var linkHoverPolicy: LinkHoverPolicy {
        LinkHoverPolicy(optionCommandClickLittleCrackEnabled: optionCommandClickLittleArcEntryPointEnabled,
                        shiftClickPeekEnabled: !disableShiftClickToOpenLinksInModal)
    }
}
