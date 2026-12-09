import AppKit
import CrackCEF

/// The CEF boundary uses named transport cases and native NSEvent flags. It
/// never casts Chromium numbers to Arc's architecture-specific enum tags.
enum LinkNavigationAdapter {
    static func modifiers(_ value: UInt) -> CrackLinkNavigationModifiers {
        let flags = NSEvent.ModifierFlags(rawValue: value)
        var result: CrackLinkNavigationModifiers = []
        for (native, semantic) in [
            (NSEvent.ModifierFlags.shift, CrackLinkNavigationModifiers.shift),
            (.control, .control), (.option, .option), (.command, .command),
            (.numericPad, .numericPad), (.capsLock, .capsLock), (.help, .help), (.function, .function),
        ] where flags.contains(native) { result.insert(semantic) }
        return result
    }

    static func disposition(_ value: CrackCEFLinkDisposition) -> CrackLinkNavigationDisposition {
        switch value {
        case .currentTab: return .currentTab
        case .newForegroundTab: return .newForegroundTab
        case .newBackgroundTab: return .newBackgroundTab
        case .newWindow: return .newWindow
        case .newPopup: return .newPopup
        case .download: return .download
        case .splitView: return .splitView
        case .littleWindow: return .littleWindow
        case .other: return .other
        // Handled before policy by IncognitoLinkOpening.
        case .incognito: return .other
        @unknown default: return .other
        }
    }

    @MainActor
    static func sourceContext(_ id: UUID, store: SidebarStore) -> CrackLinkNavigationPolicy.SourceContext {
        switch store.rootContainer(of: id) {
        case .favorites: return .favorite
        case .pinned: return .pinned
        case .today: return .today
        default: return .unassociated
        }
    }

    static func input(_ navigation: CrackLinkNavigation, sourceContext: CrackLinkNavigationPolicy.SourceContext,
                      currentURL: String?, savedURL: String?, sourceInSplit: Bool,
                      authenticationUnlocked: Bool, hasActivePeek: Bool,
                      windowKind: CrackLinkNavigationPolicy.WindowKind = .regular,
                      settings: AppSettings) -> CrackLinkNavigationPolicy.Input? {
        guard let target = URL(string: navigation.url) else { return nil }
        return .init(phase: .navigationAction, disposition: disposition(navigation.disposition),
            targetURL: target, modifiers: modifiers(navigation.modifierFlags),
            sourceContext: sourceContext, windowKind: windowKind,
            currentURL: currentURL.flatMap(URL.init(string:)), savedPinnedURL: savedURL.flatMap(URL.init(string:)),
            sourceIsInSplitView: sourceInSplit, authenticationFlowIsUnlocked: authenticationUnlocked,
            hasActivePeek: hasActivePeek, targetIsNativeURL: target.scheme?.lowercased() == "crack",
            preferences: .init(modalEnabled: settings.modalEnabled,
                disableShiftClickToOpenLinksInModal: settings.disableShiftClickToOpenLinksInModal,
                optionCommandClickLittleArcEntryPointEnabled: settings.optionCommandClickLittleArcEntryPointEnabled))
    }

    /// Arc asks navigation policy and later reports the created web content.
    /// CEF can require Crack to create that host directly, so compose both
    /// phases while preserving a native popup's existing contents.
    static func resolve(_ input: CrackLinkNavigationPolicy.Input) -> CrackLinkNavigationPolicy.Outcome {
        let action = CrackLinkNavigationPolicy.resolve(input)
        if case .open(let disposition) = action,
           disposition == .newForegroundTab || disposition == .newBackgroundTab {
            return CrackLinkNavigationPolicy.resolveCreatedContent(input, disposition: disposition)
        }
        return action
    }
}

/// Bounded verification logs are available only in an explicitly isolated lab
/// bundle. Ordinary builds never record page URLs or create this file.
@MainActor
enum LinkNavigationDiagnostics {
    private static var count = 0
    private static var admissionCount = 0
    static func recordAdmission(_ navigation: CrackLinkNavigation, sourceKind: String,
                                sourceID: UUID?, modalSourceID: UUID? = nil,
                                logicalProfileID: UUID?, engineProfileID: UUID?) {
        guard Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") != nil,
              Bundle.main.object(forInfoDictionaryKey: "CRACKLinkNavigationDiagnostics") as? Bool == true,
              admissionCount < 4096 else { return }
        admissionCount += 1
        let object: [String: Any] = ["sequence": admissionCount, "at": Date().timeIntervalSince1970,
            "sourceKind": sourceKind, "sourceID": sourceID?.uuidString ?? "",
            "modalSourceID": modalSourceID?.uuidString ?? "",
            "logicalProfileID": logicalProfileID?.uuidString ?? "", "engineProfileID": engineProfileID?.uuidString ?? "",
            "url": navigation.url, "requestID": navigation.requestIdentifier,
            "browserID": navigation.engineBrowserIdentifier,
            "newContent": navigation.newContent, "mainFrame": navigation.mainFrame,
            "userGesture": navigation.userGesture, "redirect": navigation.redirect,
            "historyTraversal": navigation.historyTraversal, "ownerInitiated": navigation.ownerInitiated,
            "nativeFlags": navigation.modifierFlags,
            "proposed": String(describing: LinkNavigationAdapter.disposition(navigation.disposition))]
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(10)
        let url = AppPaths.file("link-admissions.jsonl")
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd(); try? handle.write(contentsOf: data)
        } else { try? data.write(to: url) }
    }
    private static var visibleURLCount = 0
    static func recordVisibleURL(sourceID: UUID?, sourceKind: String, previous: URL?,
                                 visible: URL?, committed: String, authenticationUnlocked: Bool) {
        guard Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") != nil,
              Bundle.main.object(forInfoDictionaryKey: "CRACKLinkNavigationDiagnostics") as? Bool == true,
              visibleURLCount < 4096 else { return }
        visibleURLCount += 1
        let object: [String: Any] = ["sequence": visibleURLCount, "sourceKind": sourceKind,
            "sourceID": sourceID?.uuidString ?? "", "previousVisibleURL": previous.map { $0.absoluteString as Any } ?? NSNull(),
            "visibleURL": visible.map { $0.absoluteString as Any } ?? NSNull(), "ownerCurrentURL": committed,
            "authenticationUnlocked": authenticationUnlocked]
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(10)
        let url = AppPaths.file("visible-url.jsonl")
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd(); try? handle.write(contentsOf: data)
        } else { try? data.write(to: url) }
    }
    static func record(_ navigation: CrackLinkNavigation, sourceID: UUID?,
                       input: CrackLinkNavigationPolicy.Input, outcome: CrackLinkNavigationPolicy.Outcome) {
        guard Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") != nil,
              Bundle.main.object(forInfoDictionaryKey: "CRACKLinkNavigationDiagnostics") as? Bool == true,
              count < 4096 else { return }
        count += 1
        let object: [String: Any] = ["sequence": count, "url": navigation.url,
            "sourceID": sourceID?.uuidString ?? "", "newContent": navigation.newContent,
            "mainFrame": navigation.mainFrame, "userGesture": navigation.userGesture,
            "redirect": navigation.redirect, "linkTransition": navigation.linkTransition,
            "historyTraversal": navigation.historyTraversal, "ownerInitiated": navigation.ownerInitiated,
            "nativeFlags": navigation.modifierFlags, "sourceContext": String(describing: input.sourceContext),
            "proposed": String(describing: input.disposition), "outcome": String(describing: outcome),
            "modalEnabled": input.preferences.modalEnabled,
            "shiftEnabled": !input.preferences.disableShiftClickToOpenLinksInModal,
            "authenticationUnlocked": input.authenticationFlowIsUnlocked]
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(10)
        let url = AppPaths.file("link-navigation.jsonl")
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            try? handle.seekToEnd(); try? handle.write(contentsOf: data)
        } else { try? data.write(to: url) }
    }
}
