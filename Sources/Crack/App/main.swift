import AppKit
import CrackCEF

// Chromium's in-process browser reads fd 3/4. Reserve them before AppKit,
// AppDelegate, credential-file reads, or the CEF loader can allocate those slots.
// Failure leaves existing descriptors intact and is reported by the bridge.
_ = CrackCEFRuntime.prepareBrowserDevToolsPipe()

MainActor.assumeIsolated {
    // Order matters: the CefAppProtocol NSApplication must exist before Chromium
    // initializes, and Chromium must be initialized before any browser is made.
    let app = CrackScriptApplication.shared
    #if CRACK_SIDEBAR_LAB
    if ProcessInfo.processInfo.environment["CRACK_SIDEBAR_LAB"] != nil {
        SidebarPerformanceLab.run()
        exit(0)
    }
    #endif
    let delegate = AppDelegate()
    app.delegate = delegate

    // Passwords and cookies staged by the import go into the profile while no
    // Chromium has it open: before initializing, and only when no other Crack runs.
    let isolated = ProcessInfo.processInfo.environment["CRACK_DATA_DIR"] != nil
        || Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") != nil
    let keychainIdentity = CredentialProtection.identity(root: AppPaths.supportDir, isolated: isolated)
    let credentialStartupLease: CredentialProtection.StartupLease
    let sameProfileRunning: Bool
    do {
        credentialStartupLease = try CredentialProtection.acquireStartupLease(root: AppPaths.supportDir)
        try CredentialProtection.prepare(root: AppPaths.supportDir, identity: keychainIdentity, startupLease: credentialStartupLease)
        sameProfileRunning = try CredentialProtection.chromiumIsRunning(root: AppPaths.supportDir)
    } catch {
        let alert = NSAlert()
        alert.messageText = "Crack could not unlock protected browser data"
        alert.informativeText = error.localizedDescription
        alert.runModal()
        exit(1)
    }
    if !sameProfileRunning {
        // A self-contained test profile may supply its own native host manifests.
        let fixtureOwnsHosts = isolated && Bundle.main.object(forInfoDictionaryKey: "CRACKFixtureOwnsNativeMessagingHosts") as? Bool == true
        for profile in delegate.rootStore.orderedProfiles {
            let directory = AppPaths.chromiumProfileDirectory(for: profile.id)
            CredentialImport.applyPending(profileDir: directory, profileID: profile.id)
            CredentialImport.repairImportedCookies(profileDir: directory)
            if !fixtureOwnsHosts {
                NativeMessagingHosts.link(into: AppPaths.chromiumCache(for: profile.id))
            }
        }
    }
    CrackCEFRuntime.configureKeychainService(keychainIdentity.service, account: keychainIdentity.account)

    let useChromeStyle = ProcessInfo.processInfo.environment["CRACK_CHROME_STYLE"] == "1"
    let started = CrackCEFRuntime.initialize(withCachePath: AppPaths.chromiumCache.path,
                                           userAgentProduct: "",
                                           logPath: AppPaths.log.path,
                                           useChromeStyle: useChromeStyle)
    credentialStartupLease.release()
    if !started && CrackCEFRuntime.anotherInstanceWasNotified() {
        // The running Crack got our command line; just activate it.
        NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.mayjunejuly.crack")
            .first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }?
            .activate()
        exit(0)
    }
    if !started {
        let alert = NSAlert()
        alert.messageText = "Crack could not start Chromium"
        alert.informativeText = "Chromium Embedded Framework failed to initialize. Use Crack with its matching combined CEF engine, including the required pane-host transport. See \(AppPaths.log.path)."
        alert.runModal()
        exit(1)
    }
    // The engine holds no Boosts of its own; hand it the enabled ones now.
    BoostRegistrar.shared.send = { CrackSiteEffects.setPlan(json: $1, forHost: $0) }
    BoostRegistrar.shared.isEnabled = delegate.rootStore.settings.boostsEnabled
    BoostRegistrar.shared.start()
    BoostStore.installReloadSignalIfRequested()
    // Extension popups go to BrowserExtensionWindow instead of Chrome's bubble.
    ExtensionActions.shared.ownerWindow = { [unowned delegate] browser in delegate.extensionPopupOwner(for: browser) }
    ExtensionActions.shared.unhandledKey = { [unowned delegate] in delegate.handleUnhandledKey($0) }
    ExtensionActions.shared.install()

    // Belt and braces: Chromium's run loop drives NSApplication and should call
    // applicationDidFinishLaunching, but bootstrapping is idempotent either way.
    DispatchQueue.main.async { delegate.bootstrapIfNeeded() }
    CrackCEFRuntime.runMessageLoop()
    delegate.applicationWillShutdown()
    CrackCEFRuntime.shutdown()
}
