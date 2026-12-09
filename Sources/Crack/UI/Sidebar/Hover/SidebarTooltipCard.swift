import AppKit
import SwiftUI

enum SidebarTooltipAnchor: Equatable {
    case top, bottom, leading, trailing, topLeading, topTrailing, bottomLeading, bottomTrailing, cursor
}

@MainActor
final class SidebarTooltipCard: NSView {
    // Arc fits the face first, then expands by the largest shadow offset
    // plus three times the largest shadow radius.
    static let shadowOutset: CGFloat = 2.5 + 3 * 10
    private(set) var faceSize: NSSize = .zero

    init(content: SidebarTooltipContent, anchor: SidebarTooltipAnchor = .cursor) {
        super.init(frame: .zero)
        let hosting = NSHostingView(rootView: SidebarTooltipCardView(content: content, anchor: anchor))
        let naturalSize = hosting.fittingSize
        if naturalSize.height > 28 + 2 * Self.shadowOutset {
            // Arc's GeometryReader extends the background 7 pt on either
            // side of the content when it is taller than a single-line card.
            hosting.rootView.verticalInset = 7
        }
        let size = hosting.fittingSize
        faceSize = NSSize(width: size.width - 2 * Self.shadowOutset,
                          height: size.height - 2 * Self.shadowOutset)
        setFrameSize(fittingSize)
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
        setAccessibilityRole(.helpTag)
        setAccessibilityLabel(([content.title, content.subtitle, content.profile].compactMap { $0 } + content.keys)
            .joined(separator: "\n"))
    }

    required init?(coder: NSCoder) { nil }

    override var fittingSize: NSSize {
        NSSize(width: faceSize.width + 2 * Self.shadowOutset, height: faceSize.height + 2 * Self.shadowOutset)
    }
}

private struct SidebarTooltipCardView: View {
    private static let maxContentWidth: CGFloat = 296
    let content: SidebarTooltipContent
    let anchor: SidebarTooltipAnchor
    var verticalInset: CGFloat = 0

    private var foreground: Color { Color(nsColor: content.foreground) }
    private var keyTitle: Color {
        content.keyTitle.map(Color.init(nsColor:)) ?? (content.isDark ? .white : .black)
    }
    private var keyForeground: Color {
        content.keyForeground.map(Color.init(nsColor:)) ?? Color(white: content.isDark ? 0.28 : 0.90)
    }
    private var keyBackground: Color {
        content.keyBackground.map(Color.init(nsColor:)) ?? Color(white: content.isDark ? 0.45 : 0.66)
    }

    private var labelWidth: CGFloat? {
        // The panel asks for its ideal size without a proposed width. Supply
        // the Arc width limit to the text itself when it needs to wrap.
        let title = (content.title as NSString).size(withAttributes: [.font: SidebarTypography.tooltip]).width
        let subtitle = ((content.subtitle ?? "") as NSString)
            .size(withAttributes: [.font: SidebarTypography.tooltipSubtitle]).width
        return max(title, subtitle) > Self.maxContentWidth ? Self.maxContentWidth : nil
    }

    var body: some View {
        Group {
            if content.isSpaceDockItem {
                face
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: Self.maxContentWidth, alignment: .leading)
            } else {
                face
                    .fixedSize()
            }
        }
        .padding(SidebarTooltipCard.shadowOutset)
        .accessibilityHidden(true)
    }

    private var face: some View {
        HStack(spacing: 6) {
            if content.isSpaceDockItem {
                // Arc's Dock supplies custom content: the title takes its ideal
                // size first, and the profile label can yield space to it.
                HStack(spacing: 6) {
                    Text(content.title)
                        .font(Font(SidebarTypography.tooltip))
                        .foregroundStyle(foreground)
                        .fixedSize()
                    if let profile = content.profile, !profile.isEmpty { profileBadge(profile) }
                }
                .frame(minHeight: 28)
            } else {
                HStack(spacing: 6) {
                    VStack(alignment: .leading) {
                        Text(content.title)
                            .font(Font(SidebarTypography.tooltip))
                            .lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                        if let subtitle = content.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(Font(SidebarTypography.tooltipSubtitle))
                                .foregroundStyle(content.secondaryForeground.map(Color.init(nsColor:)) ?? foreground.opacity(0.66))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(width: labelWidth, alignment: .leading)
                    .foregroundStyle(foreground)
                    if let profile = content.profile, !profile.isEmpty { profileBadge(profile) }
                }
                .frame(maxWidth: Self.maxContentWidth, minHeight: 28, alignment: .leading)
            }
            if !content.keys.isEmpty {
                HStack(spacing: 3) {
                    ForEach(content.keys.indices, id: \.self) { keyCap(content.keys[$0]) }
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, verticalInset)
        .background {
            let shape = SidebarTooltipShape(anchor: anchor)
            shape
                .fill(content.background.map(Color.init(nsColor:)) ?? (content.isDark ? Color(white: 0.17) : .white))
                .shadow(color: .black.opacity(0.18), radius: 2.5)
                .shadow(color: .black.opacity(0.15), radius: 10, y: 2.5)
                .overlay {
                    if let border = content.border {
                        shape.stroke(Color(nsColor: border), lineWidth: 1)
                    }
                }
        }
    }

    private func keyCap(_ key: String) -> some View {
        Text(key)
            .font(Font(SidebarTypography.tooltipKeyCap))
            .foregroundStyle(keyTitle)
            .padding(.horizontal, 2)
            .frame(minWidth: 17, minHeight: 15.5, maxHeight: 15.5)
            .background(keyForeground, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            .padding(EdgeInsets(top: 1, leading: 1, bottom: 2.5, trailing: 1))
            .background {
                ZStack {
                    keyBackground
                    LinearGradient(colors: [.clear, .black.opacity(0.10)], startPoint: .top, endPoint: .bottom)
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
    }

    private func profileBadge(_ profile: String) -> some View {
        HStack(spacing: 2) {
            if let icon = content.profileIcon {
                Image(nsImage: icon)
                    .renderingMode(.template)
                    .frame(width: 16)
                    .foregroundStyle(keyTitle)
            }
            Text(profile)
                .font(.system(size: 11, weight: .medium))
                .layoutPriority(1)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.vertical, 4)
        .padding(.leading, 5)
        .padding(.trailing, 6)
        .foregroundStyle(keyTitle)
        .background(keyForeground, in: Capsule())
    }
}

struct SidebarTooltipShape: Shape {
    let anchor: SidebarTooltipAnchor

    func path(in rect: CGRect) -> Path {
        // Arc's RoundedCornersShape takes one radius per corner. It clamps
        // them to half the smaller dimension before adding circular arcs.
        let radius = min(rect.width, rect.height) / 2
        let regular = min(14, radius)
        let sharp = min(3, radius)
        let topLeft = anchor == .cursor || anchor == .bottomTrailing ? sharp : regular
        let topRight = anchor == .bottomLeading ? sharp : regular
        let bottomRight = anchor == .topLeading ? sharp : regular
        let bottomLeft = anchor == .topTrailing ? sharp : regular
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + topLeft))
        path.addArc(center: CGPoint(x: rect.minX + topLeft, y: rect.minY + topLeft),
                    radius: topLeft, startAngle: .degrees(-180), endAngle: .degrees(-90), clockwise: false)
        path.addLine(to: CGPoint(x: rect.maxX - topRight, y: rect.minY))
        path.addArc(center: CGPoint(x: rect.maxX - topRight, y: rect.minY + topRight),
                    radius: topRight, startAngle: .degrees(-90), endAngle: .zero, clockwise: false)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottomRight))
        path.addArc(center: CGPoint(x: rect.maxX - bottomRight, y: rect.maxY - bottomRight),
                    radius: bottomRight, startAngle: .zero, endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: rect.minX + bottomLeft, y: rect.maxY))
        path.addArc(center: CGPoint(x: rect.minX + bottomLeft, y: rect.maxY - bottomLeft),
                    radius: bottomLeft, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.closeSubpath()
        return path
    }
}
