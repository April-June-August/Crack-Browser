import Foundation
import CoreGraphics

/// Arc's Little window geometry, with distinct compact, modal-page and legacy
/// floating-layout size paths.
enum LittleWindowPresentation {
    static let compactWidth: CGFloat = 490
    static let pageDefaultSize = CGSize(width: 1185, height: 832)
    static let minimumPageSize = CGSize(width: 300, height: 360)
    static let screenMargin: CGFloat = 20

    static func searchHeight(rows: Int, scale: CGFloat) -> CGFloat {
        // Themed CommandBarSuggestions intrinsic size, including its input.
        ceil(64 + 1 / max(1, scale) + 4 + CGFloat(min(5, max(1, rows))) * 50 + 10)
    }

    static func initialFrame(size: CGSize, visibleFrame: CGRect) -> CGRect {
        let area = visibleFrame.insetBy(dx: screenMargin, dy: screenMargin)
        let size = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
        return CGRect(x: area.maxX - size.width, y: area.maxY - size.height,
                      width: size.width, height: size.height)
    }

    static func resizedKeepingTopRight(_ frame: CGRect, size: CGSize, visibleFrame: CGRect) -> CGRect {
        let area = visibleFrame.insetBy(dx: screenMargin, dy: screenMargin)
        let size = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
        return CGRect(x: min(max(area.minX, frame.maxX - size.width), area.maxX - size.width),
                      y: min(max(area.minY, frame.maxY - size.height), area.maxY - size.height),
                      width: size.width, height: size.height)
    }

    static func editorFrame(in window: CGRect, rows: Int, scale: CGFloat) -> CGRect {
        let width = min(500, max(0, window.width - (window.width >= 500 ? 160 : 20)))
        let height = min(searchHeight(rows: rows, scale: scale), max(0, window.height - 48))
        return CGRect(x: window.midX - width / 2, y: window.midY - height / 2,
                      width: width, height: height)
    }
}
