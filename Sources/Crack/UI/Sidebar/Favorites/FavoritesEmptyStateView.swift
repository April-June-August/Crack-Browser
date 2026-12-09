import AppKit
import SwiftUI

/// The Favorites empty state. Its height comes from the wrapping AppKit
/// labels and Arc's padding, rather than a fixed expanded-tray height.
struct FavoritesEmptyStateView: View {
    let maxContrast: Color
    let minContrast: Color
    let backgroundExtra: Color
    let textPrimary: Color
    let innerUsesBackgroundExtra: Bool
    var isDraggingOver = false
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "star.circle.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(maxContrast.opacity(isDraggingOver ? 0.5 : 1))
                .shadow(color: minContrast.opacity(isDraggingOver ? 0.3 : 0.5), radius: 4)
            FavoritesEmptyStateLabel(text: "Drag to add Favorites", size: 13, weight: .medium,
                color: NSColor(textPrimary).withAlphaComponent(isDraggingOver ? 0.5 : 1))
            FavoritesEmptyStateLabel(text: "Favorites keep your most used sites and apps close",
                size: 12, weight: .regular,
                color: NSColor(textPrimary).withAlphaComponent(isDraggingOver ? 0.3 : 0.7), kern: -0.2)
                .frame(maxWidth: 150)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(backgroundExtra.opacity(isDraggingOver ? 0.3 : 0.15))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [innerColor.opacity(0.2), innerColor.opacity(0.8)],
                            startPoint: .top, endPoint: .bottom), lineWidth: 1)
                        .opacity(0.3)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(maxContrast.opacity(0.3),
                            style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: isDraggingOver ? [] : [5]))
                        .padding(-1)
                }
                .animation(.easeOut(duration: 0.18), value: isDraggingOver)
        }
        .allowsHitTesting(false)
        .overlay(alignment: .topTrailing) {
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9))
                        .foregroundStyle(maxContrast)
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(8)
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("sidebarFavoritesEmptyStateDismissButton")
            }
        }
        .padding(EdgeInsets(top: 8, leading: 8, bottom: 4, trailing: 8))
        .frame(minHeight: 63)
    }

    private var innerColor: Color { innerUsesBackgroundExtra ? backgroundExtra : minContrast }
}

/// A wrapping label (wrappingLabelWithString:) with unlimited lines and a
/// nonselectable attributed string. The explicit measurement preserves that
/// wrapping contract when this representable is hosted by Crack's custom Layout.
private struct FavoritesEmptyStateLabel: NSViewRepresentable {
    let text: String
    let size: CGFloat
    let weight: NSFont.Weight
    let color: NSColor
    var kern: CGFloat = 0

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: "")
        field.maximumNumberOfLines = 0
        field.isSelectable = false
        configure(field)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) { configure(field) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTextField, context: Context) -> CGSize? {
        guard let cell = field.cell else { return field.intrinsicContentSize }
        let intrinsic = cell.cellSize(forBounds: NSRect(x: 0, y: 0,
            width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        guard let width = proposal.width, width.isFinite else { return intrinsic }
        let available = max(0, min(width, intrinsic.width))
        return cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: available, height: .greatestFiniteMagnitude))
    }

    private func configure(_ field: NSTextField) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        field.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color,
            .paragraphStyle: paragraph, .kern: kern
        ])
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
    }
}
