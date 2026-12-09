import Foundation

/// A snapshot of one addressed content, never a cached/background browser.
/// Arc's web-content guard and loading/history/zoom predicates are separate.
/// The live-target check disables commands that would do nothing.
struct BrowserContentCommandState: Equatable {
    var hasWebContent = false
    var hasLiveBrowser = false
    var url: String?
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var zoomFactor = 1.0
    var canFindNext = false
    /// Crack's Peek has no find bar; disabling avoids a no-op.
    var canFindInPage = true
    var canPictureInPicture = false

    var canOperatePage: Bool { hasWebContent && hasLiveBrowser }
    var canCopyURL: Bool { url?.isEmpty == false }
    var canReload: Bool { canOperatePage }

    /// nil means the action belongs to a different (model/window/app) layer.
    func allows(_ action: String) -> Bool? {
        switch action {
        case "reload", "hardReload", "clearCookies", "clearCache", "print",
             "capturePage", "captureFullPage", "capturePrettyScreenshot",
             "devTools", "inspectElement", "jsConsole":
            return canOperatePage
        case "find": return canOperatePage && canFindInPage
        case "stop": return canOperatePage && isLoading
        case "goBack", "goBack_Alternate": return canOperatePage && canGoBack
        case "goForward", "goForward_Alternate": return canOperatePage && canGoForward
        case "viewSource":
            return canOperatePage && canCopyURL && url?.hasPrefix("view-source:") == false
        case "zoomIn": return canOperatePage && BrowserZoom.nextFactor(from: zoomFactor, increasing: true) != nil
        case "zoomOut": return canOperatePage && BrowserZoom.nextFactor(from: zoomFactor, increasing: false) != nil
        case "resetZoom": return canOperatePage && !BrowserZoom.equal(zoomFactor, 1)
        case "findNext", "findPrevious": return canOperatePage && canFindNext
        case "pictureInPicture": return canOperatePage && canPictureInPicture
        default: return nil
        }
    }
}

enum BrowserZoom {
    // Arc's zoom steps.
    static let factors: [Double] = [0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1,
                                    1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5]
    // CEF uses logarithmic levels; this tolerance only absorbs transport roundoff.
    static func equal(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.00001 }
    static func nextFactor(from current: Double, increasing: Bool) -> Double? {
        guard current.isFinite else { return nil }
        return increasing
            ? factors.first { $0 > current && !equal($0, current) }
            : factors.last { $0 < current && !equal($0, current) }
    }
    static func factor(forCEFLevel level: Double) -> Double { pow(1.2, level) }
    /// The step a factor read back from the engine stands for.
    static func step(nearest factor: Double) -> Double { factors.first { equal($0, factor) } ?? factor }
    static func cefLevel(for factor: Double) -> Double { log(factor) / log(1.2) }
}
