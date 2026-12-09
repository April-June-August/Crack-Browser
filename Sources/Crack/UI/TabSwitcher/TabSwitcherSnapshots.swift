import AppKit
import CrackCEF
import ImageIO

/// CEF transport for Arc's per-tab snapshot updates. It only reads existing
/// browser runtimes: requesting previews must not load or select tabs.
/// These are viewport pixels, not full-page captures. Visible components request
/// a fresh image; background components read the retained per-browser cache.
/// Capture-on-hide/load-complete seeds that cache as a CEF transport adaptation,
/// not an Arc switcher event. Identity, URL and nonce checks reject stale
/// replies, and session captures are invalidated when the switcher ends.
@MainActor
final class TabSwitcherSnapshots {
    private final class Cached {
        weak var browser: CrackBrowser?
        let url: String
        let image: NSImage
        init(browser: CrackBrowser, url: String, image: NSImage) {
            self.browser = browser
            self.url = url
            self.image = image
        }
    }
    private var cache: [UUID: Cached] = [:]
    private var generation = UUID()
    private var activeIDs = Set<UUID>()
    private var freshIDs = Set<UUID>()
    private struct PendingCapture {
        let nonce: UUID
        let session: UUID?
    }
    private var requests: [UUID: PendingCapture] = [:]

    func cachedImage(for id: UUID, browser: CrackBrowser?) -> NSImage? {
        pruneCache()
        guard let browser, let value = cache[id], value.browser === browser,
              value.url == browser.currentURL else { cache[id] = nil; return nil }
        return value.image
    }

    func request(_ ids: Set<UUID>, freshIDs: Set<UUID>, maximumPixelSize: NSSize,
                 browser: @escaping (UUID) -> CrackBrowser?,
                 update: @escaping (UUID, NSImage) -> Void) {
        cancel()
        activeIDs = ids
        self.freshIDs = freshIDs.intersection(ids)
        pruneCache()
        for id in ids {
            if self.freshIDs.contains(id) {
                capture(id, maximumPixelSize: maximumPixelSize, browser: browser,
                        session: generation, update: update)
            } else if let image = cachedImage(for: id, browser: browser(id)) {
                update(id, image)
            }
        }
    }

    /// Only the current presentation's fresh components request new pixels.
    func refresh(_ id: UUID, maximumPixelSize: NSSize, browser: @escaping (UUID) -> CrackBrowser?,
                 update: @escaping (UUID, NSImage) -> Void) {
        guard activeIDs.contains(id), freshIDs.contains(id) else { return }
        capture(id, maximumPixelSize: maximumPixelSize, browser: browser,
                session: generation, update: update)
    }

    /// The owner calls this only while the page is visible, before hiding it or
    /// after its load completes. Cache seeding remains useful without a switcher.
    /// Its cache reply survives a session cancellation, but its optional UI
    /// update belongs to the session that was active when the request began.
    func storeVisibleSnapshot(_ id: UUID, maximumPixelSize: NSSize,
                              browser: @escaping (UUID) -> CrackBrowser?,
                              update: ((UUID, NSImage) -> Void)? = nil) {
        let token = generation
        capture(id, maximumPixelSize: maximumPixelSize, browser: browser, session: nil) { [weak self] id, image in
            guard let self, self.generation == token, self.activeIDs.contains(id) else { return }
            update?(id, image)
        }
    }

    private func capture(_ id: UUID, maximumPixelSize: NSSize, browser: @escaping (UUID) -> CrackBrowser?,
                         session: UUID?,
                         update: @escaping (UUID, NSImage) -> Void) {
        guard let page = browser(id) else { return }
        pruneCache()
        let request = UUID()
        requests[id] = PendingCapture(nonce: request, session: session)
        let identity = ObjectIdentifier(page), url = page.currentURL
        // Native viewport pixels must not attach a DevTools debugger: Chromium
        // changes first-mouse handling for debugger-attached WebContents.
        page.sendDevToolsMethod("CrackSnapshot.captureViewport",
            params: "{}") { [weak self, weak page] result, _ in
            guard let self, self.requests[id]?.nonce == request else { return }
            guard let result else { self.requests[id] = nil; return }
            // Decoding and scaling a viewport PNG took ~80 ms of main-thread
            // time right after a reload's load completed, stalling every
            // display-link animation then in flight (the toolbar URL bounce).
            Self.decodeQueue.async {
                let pixels = Self.thumbnail(fromDevToolsResult: result, maximumPixelSize: maximumPixelSize)
                DispatchQueue.main.async { [weak self, weak page] in
                    guard let self, self.requests[id]?.nonce == request else { return }
                    self.requests[id] = nil
                    guard session == nil || self.generation == session, let page,
                          browser(id) === page, ObjectIdentifier(page) == identity, page.currentURL == url,
                          let pixels else { return }
                    let image = NSImage(cgImage: pixels, size: NSSize(width: pixels.width, height: pixels.height))
                    self.pruneCache()
                    // A browser adopted under another logical ID still owns one image.
                    self.cache = self.cache.filter { $0.key == id || $0.value.browser !== page }
                    self.cache[id] = Cached(browser: page, url: url, image: image)
                    update(id, image)
                }
            }
        }
    }

    private func pruneCache() {
        cache = cache.filter { _, value in
            guard let browser = value.browser else { return false }
            return browser.currentURL == value.url
        }
    }

    func cancel() {
        generation = UUID()
        activeIDs.removeAll()
        freshIDs.removeAll()
        requests = requests.filter { $0.value.session == nil }
        pruneCache()
    }

    func remove(_ id: UUID) {
        cache[id] = nil
        requests[id] = nil
        activeIDs.remove(id)
        freshIDs.remove(id)
    }

    func invalidate() { cancel(); requests.removeAll(); cache.removeAll() }

    private static let decodeQueue = DispatchQueue(label: "crack.tab-switcher-snapshots", qos: .utility)

    /// One viewport capture outside the switcher cache, for a window content
    /// placeholder. Delivers nil when the page navigated or closed meanwhile.
    static func captureViewport(of page: CrackBrowser, maximumPixelSize: NSSize,
                                completion: @escaping (CGImage?) -> Void) {
        let url = page.currentURL
        page.sendDevToolsMethod("CrackSnapshot.captureViewport", params: "{}") { [weak page] result, _ in
            guard let result else { completion(nil); return }
            Self.decodeQueue.async {
                let pixels = Self.thumbnail(fromDevToolsResult: result, maximumPixelSize: maximumPixelSize)
                DispatchQueue.main.async { [weak page] in
                    guard let page, !page.isClosed, page.currentURL == url else { completion(nil); return }
                    completion(pixels)
                }
            }
        }
    }

    /// Keep only enough pixels for the largest component in this switcher at
    /// the owner's actual display scale. This is a CEF transport/memory bound;
    /// it does not change Arc's card geometry or snapshot ordering.
    /// ImageIO and a bitmap CGContext keep it off the main thread.
    nonisolated private static func thumbnail(fromDevToolsResult result: String, maximumPixelSize: NSSize) -> CGImage? {
        guard maximumPixelSize.width.isFinite, maximumPixelSize.height.isFinite,
              maximumPixelSize.width > 0, maximumPixelSize.height > 0,
              let payload = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any],
              let encoded = payload["data"] as? String, let data = Data(base64Encoded: encoded),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil),
              pixels.width > 0, pixels.height > 0 else { return nil }
        let scale = min(1, maximumPixelSize.width / CGFloat(pixels.width),
                        maximumPixelSize.height / CGFloat(pixels.height))
        let width = max(1, Int(floor(CGFloat(pixels.width) * scale)))
        let height = max(1, Int(floor(CGFloat(pixels.height) * scale)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.setBlendMode(.copy)
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
