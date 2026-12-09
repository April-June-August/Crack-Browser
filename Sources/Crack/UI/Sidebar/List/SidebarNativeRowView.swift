import AppKit
import SwiftUI

/// A view SidebarNativeList hosts for one entry: a SwiftUI row host or an
/// AppKit cell. The coordinator only needs this bookkeeping to pool, rebind
/// and animate either kind.
@MainActor
protocol SidebarNativeRowView: NSView, SidebarRowAnimationHosting {
    /// The entry this view last displayed, and its reuse class.
    var entryID: SidebarNativeListEntry.ID? { get set }
    var reuseKind: Int { get set }
    var retainedForInteraction: Bool { get set }
    var contentRevision: Int { get set }
    var renderedKey: SidebarNativeListEntry.RenderKey? { get set }
    var onWindowAttachmentChanged: (() -> Void)? { get set }
    func drawItemAttention(_ request: SidebarItemAttentionRequest, completion: @escaping (Bool) -> Void)
}

extension SidebarNativeRowView {
    /// Section spacers read store state when their content is built, so they
    /// are rebuilt on every snapshot. Item rows observe their own state.
    func needsRebind(to entry: SidebarNativeListEntry, revision: Int) -> Bool {
        contentRevision != revision || entry.row == nil || renderedKey != entry.renderKey
    }
}

/// Builds and binds AppKit cells for the entries it accepts. Entries it does
/// not accept keep the SwiftUI row host.
@MainActor
protocol SidebarNativeCellProvider: AnyObject {
    /// The cell reuse class for this entry, or nil for the SwiftUI host path.
    /// Classes must not collide with SidebarNativeRowHost.reuseKind values.
    func cellKind(for entry: SidebarNativeListEntry) -> Int?
    func makeCell(kind: Int) -> any SidebarNativeRowView
    /// Binds `cell` to `entry`. `rebinding` is true when the cell last showed
    /// another entry (Arc's prepareForReuse boundary).
    func configure(_ cell: any SidebarNativeRowView, with entry: SidebarNativeListEntry,
                   environment: EnvironmentValues, rebinding: Bool)
    /// Hands a cell the list no longer needs to a shared pool, if any.
    func recycle(_ cell: any SidebarNativeRowView)
}

extension SidebarNativeCellProvider {
    func recycle(_ cell: any SidebarNativeRowView) {}
}

/// The horizontal attention nudge shared by row hosts and cells. Arc's folder
/// and selectable cells both replace velocity with +200 points/s and target
/// zero, keeping the last delivered position.
@MainActor
final class SidebarRowAttentionMotion {
    private var spring = UnderdampedScalarSpring(response: 0.8, damping: 0.2, epsilon: 0.001)
    private var driver: SpaceSwipeFrameDriver?
    private var requestID: UUID?
    private var completion: ((Bool) -> Void)?
    private let layer: () -> CALayer?

    init(layer: @escaping () -> CALayer?) { self.layer = layer }

    var isRunning: Bool { driver != nil }

    func draw(_ request: SidebarItemAttentionRequest, completion: @escaping (Bool) -> Void) {
        guard requestID != request.id, layer() != nil else { return }
        requestID = request.id
        self.completion = completion
        spring.setVelocity(200)
        if driver == nil {
            driver = SpaceSwipeFrameDriver { [weak self] frame in
                self?.advance(by: frame.duration)
            }
        }
        if driver?.setPaused(false) != true { invalidate() }
    }

    private func advance(by duration: Double) {
        guard !spring.isResolved else { return }
        spring.advance(duration)
        setOffset(spring.value)
        if spring.isResolved {
            driver?.setPaused(true)
            complete(finished: true)
        }
    }

    func invalidate() {
        driver?.invalidate()
        driver = nil
        requestID = nil
        spring = UnderdampedScalarSpring(response: 0.8, damping: 0.2, epsilon: 0.001)
        setOffset(0)
        complete(finished: false)
    }

    private func complete(finished: Bool) {
        let completion = self.completion
        self.completion = nil
        completion?(finished)
    }

    private func setOffset(_ offset: Double) {
        guard let layer = layer() else { return }
        // Motion writes the transform every frame without compositor easing.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform.m41 = offset
        CATransaction.commit()
    }

    /// An expanding folder's new rows start in AppKit's animation clip view
    /// and move to the outline in the same turn. That move detaches the view
    /// for a moment; only a view that stays detached gives up its motion.
    func viewDidDetach(_ view: NSView) {
        guard isRunning else { return }
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view, view.window == nil, self.isRunning else { return }
            self.invalidate()
        }
    }
}
