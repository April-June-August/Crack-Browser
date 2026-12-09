import SwiftUI

/// Arc's marquee text: a single measured line, two canvas copies, and an
/// asymmetric fading mask. The mini-player uses 4/8/32/3/1 below.
struct SidebarMarqueeText: View {
    let text: Text
    var leftMaskingDistance: CGFloat = 4
    var rightMaskingDistance: CGFloat = 8
    var cycleSpacing: CGFloat = 32
    var scrollDelay: TimeInterval = 3
    var scrollSpeed: Double = 1
    @StateObject private var clock = Clock()

    var body: some View {
        text.lineLimit(1).hidden().overlay {
            TimelineView(.animation(paused: clock.startAt == nil)) { timeline in
                let startAt = clock.startAt
                let generation = clock.generation
                let elapsed = startAt.map { max(0, timeline.date.timeIntervalSince($0)) } ?? 0
                Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: true) { context, size in
                    let resolved = context.resolve(text)
                    let measured = resolved.measure(in: CGSize(width: .infinity, height: size.height))
                    let layout = SidebarMarqueeLayout.resolve(canvas: size, text: measured, elapsed: elapsed,
                        leftMask: leftMaskingDistance, rightMask: rightMaskingDistance,
                        cycleSpacing: cycleSpacing, speed: scrollSpeed)
                    context.draw(resolved, in: layout.first)
                    if let second = layout.second { context.draw(text, in: second) }
                    if !layout.overflows, startAt != nil {
                        // Canvas may render off the main thread. Preserve native
                        // frame-date + delay semantics on the observable actor.
                        clock.postpone(from: timeline.date, delay: scrollDelay, generation: generation)
                    }
                }
            }
            .onAppear { clock.begin(delay: scrollDelay) }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: leftMaskingDistance)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: rightMaskingDistance)
                }
            }
            .padding(EdgeInsets(top: 0, leading: -leftMaskingDistance, bottom: 0, trailing: -rightMaskingDistance))
        }
    }

    @MainActor
    private final class Clock: ObservableObject {
        @Published private(set) var startAt: Date?
        private(set) var generation: UInt64 = 0
        func begin(delay: TimeInterval) {
            generation &+= 1
            startAt = .now.addingTimeInterval(delay)
        }
        nonisolated func postpone(from date: Date, delay: TimeInterval, generation: UInt64) {
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation else { return }
                let next = date.addingTimeInterval(delay)
                if self.startAt.map({ next > $0 }) == true { self.startAt = next }
            }
        }
    }
}

/// Arc's measured-width comparison and time formula, kept pure for boundary
/// checks. Speed scales a 20-second cycle; it is not points per second.
enum SidebarMarqueeLayout {
    struct Drawing: Equatable {
        let first: CGRect
        let second: CGRect?
        var overflows: Bool { second != nil }
    }

    static func resolve(canvas: CGSize, text: CGSize, elapsed: TimeInterval,
                        leftMask: CGFloat, rightMask: CGFloat, cycleSpacing: CGFloat,
                        speed: Double) -> Drawing {
        let y = (canvas.height - text.height) * 0.5
        guard text.width > canvas.width - leftMask - rightMask else {
            return Drawing(first: CGRect(origin: CGPoint(x: leftMask, y: y), size: text), second: nil)
        }
        let cycle = text.width + cycleSpacing
        let phase = (cycle * (max(0, elapsed) / 20) * speed).truncatingRemainder(dividingBy: cycle)
        return Drawing(first: CGRect(origin: CGPoint(x: leftMask - phase, y: y), size: text),
                       second: CGRect(origin: CGPoint(x: leftMask + cycle - phase, y: y), size: text))
    }
}
