/// Canonical tags of Arc's MediaControlsDataStore.PIPSessionState.
///
/// This adapter keeps the phase only. Arc's pendingActive case additionally
/// carries an optional source rectangle; geometry belongs to the PiP transport.
enum PictureInPictureSessionPhase: Int, CaseIterable {
    case pendingActive = 0
    case active
    case pendingHidden
    case hidden
    case pendingRemoved
    case removed
    case userRequestedClose
    case userRequestedMinimize
    case userClosed
    case closeFailed
    case requestFailed

    var permitsMediaControls: Bool {
        self == .hidden || self == .requestFailed
    }
}

/// History is ephemeral and belongs to a media source, rather than a PiP window.
struct PictureInPictureSessionHistory {
    private(set) var phases: [PictureInPictureSessionPhase] = []

    var latest: PictureInPictureSessionPhase? { phases.last }
    var permitsMediaControls: Bool { latest?.permitsMediaControls ?? true }

    mutating func append(_ phase: PictureInPictureSessionPhase) {
        phases.append(phase)
        // Append, then retain the ten most recent entries.
        if phases.count > 10 { phases.removeFirst(phases.count - 10) }
    }

    /// Shared callback policy for the engine's hide-PiP / close-PiP callbacks.
    /// The current event's Option flag is sampled at this point; this is separate
    /// from the Close action's unconditional pause effect.
    static func terminalPhase(
        after previous: PictureInPictureSessionPhase?,
        optionKeyHeld: Bool
    ) -> PictureInPictureSessionPhase {
        switch previous {
        case .pendingRemoved: return .removed
        case .userRequestedClose: return optionKeyHeld ? .hidden : .userClosed
        default: return .hidden
        }
    }
}
