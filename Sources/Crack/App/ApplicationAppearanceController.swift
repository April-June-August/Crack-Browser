import AppKit
import Observation

/// SwiftUI cannot observe a read of NSApp.effectiveAppearance. Views that
/// resolve colors against it track this token, which changes after an app
/// override is applied and when the system switches between light and dark
/// while the application follows it.
@Observable
final class ApplicationAppearanceInvalidation {
    static let shared = ApplicationAppearanceInvalidation()
    private(set) var revision = 0
    private init() {}

    @MainActor func didApplyAppearance() { revision &+= 1 }
}

/// Arc reads a nullable appearance name, constructs NSAppearance when present,
/// and assigns NSApp.appearance. Observe the shared persisted setting so an
/// import applies to existing windows as well as the next launch.
@MainActor
final class ApplicationAppearanceController {
    private let application: NSApplication
    private let readName: () -> String?
    private let didApply: () -> Void
    private var hasApplied = false
    private var appliedName: String?
    private var effectiveAppearance: NSKeyValueObservation?
    private var notifiedDark: Bool?
    private var isApplying = false

    init(application: NSApplication? = nil, readName: @escaping () -> String?, didApply: @escaping () -> Void) {
        self.application = application ?? .shared
        self.readName = readName
        self.didApply = didApply
        observe()
        notifiedDark = isDark
        // With no override the application follows the system. Its windows
        // then have to be told when the system switches.
        effectiveAppearance = self.application.observe(\.effectiveAppearance) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.effectiveAppearanceChanged() }
            } else {
                Task { @MainActor [weak self] in self?.effectiveAppearanceChanged() }
            }
        }
    }

    private var isDark: Bool {
        application.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private func effectiveAppearanceChanged() {
        let dark = isDark
        guard !isApplying, notifiedDark != dark else { return }
        notifiedDark = dark
        ApplicationAppearanceInvalidation.shared.didApplyAppearance()
        didApply()
    }

    private func observe() {
        let name = withObservationTracking {
            readName()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        guard !hasApplied || appliedName != name else { return }
        hasApplied = true
        appliedName = name
        isApplying = true
        application.appearance = name.flatMap { NSAppearance(named: NSAppearance.Name($0)) }
        isApplying = false
        notifiedDark = isDark
        ApplicationAppearanceInvalidation.shared.didApplyAppearance()
        didApply()
    }
}
