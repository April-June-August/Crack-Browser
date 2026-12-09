import SwiftUI

struct DownloadProgressBadge: View {
    let progress: Double?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ringOpacity = 1.0
    @State private var badgeOpacity = 1.0
    @State private var badgeScale = 1.0
    @State private var completionScale = 1.0
    @State private var completionOpacity = 1.0
    @State private var finished = false

    private var fraction: Double { min(max(progress ?? 0, 0), 1) }
    // The native download badge uses Arc's brand blue independently of the
    // Space's theme. The fill and ring here match the captured live badge.
    private let ink = Color(.sRGB, red: 33 / 255, green: 42 / 255, blue: 251 / 255)
    private let face = Color(.sRGB, red: 236 / 255, green: 237 / 255, blue: 254 / 255)

    var body: some View {
        ZStack {
            Circle().fill(face)
            Circle().stroke(ink.opacity(0.5), lineWidth: 1)
            ZStack {
                Circle().stroke(ink.opacity(0.2), lineWidth: 2.5)
                Circle().trim(from: 0, to: fraction)
                    .stroke(ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeOut, value: fraction)
            }
            .frame(width: 21.5, height: 21.5)
            .opacity(ringOpacity)
            if finished {
                Circle().stroke(ink, lineWidth: 1)
                    .scaleEffect(completionScale)
                    .opacity(completionOpacity)
            }
            Image(systemName: finished ? "checkmark" : "arrow.down")
                .font(.system(size: finished ? 9 : 10, weight: .semibold))
                .foregroundStyle(ink)
        }
        .frame(width: 24, height: 24)
        .scaleEffect(badgeScale)
        .opacity(badgeOpacity)
        .accessibilityLabel("Download progress")
        .accessibilityValue(progress.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Downloading")
        .onChange(of: fraction, initial: true) { _, fraction in
            if fraction >= 1, !finished {
                complete()
            } else if fraction < 1, finished {
                ringOpacity = 1
                badgeOpacity = 1
                badgeScale = 1
                completionScale = 1
                completionOpacity = 1
                finished = false
            }
        }
    }

    private func complete() {
        finished = true
        ringOpacity = 0.5
        guard !reduceMotion else { return }

        // Arc's download progress badge.
        withAnimation(.default) { badgeScale = 0.9 }
        withAnimation(.easeOut(duration: 0.8).delay(0.15)) {
            completionScale = 1.5
            completionOpacity = 0
        }
        withAnimation(.spring(response: 0.5, dampingFraction: 1).delay(0.15)) { badgeScale = 1 }
        withAnimation(.easeOut(duration: 0.15).delay(1.15)) { badgeScale = 1.03 }
        withAnimation(.easeIn(duration: 0.15).delay(1.3)) {
            badgeScale = 0.97
            badgeOpacity = 0
        }
    }
}
