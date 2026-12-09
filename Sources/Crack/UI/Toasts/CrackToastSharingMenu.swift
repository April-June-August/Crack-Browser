import AppKit

/// Arc ToastShareButton uses URL items, NSSharingService's current service list,
/// and a native NSMenu at NSEvent.mouseLocation. Opening it sends nothing.
@MainActor
enum CrackToastSharingMenu {
    private final class Selection: NSObject {
        let service: NSSharingService
        let urls: [URL]
        init(service: NSSharingService, urls: [URL]) {
            self.service = service
            self.urls = urls
        }
        @objc func perform(_ sender: Any?) { service.perform(withItems: urls) }
    }

    static func makeMenu(urls: [URL]) -> NSMenu {
        let menu = NSMenu()
        for service in NSSharingService.sharingServices(forItems: urls) {
            let selection = Selection(service: service, urls: urls)
            let item = NSMenuItem(title: service.title, action: #selector(Selection.perform(_:)), keyEquivalent: "")
            item.image = service.image
            item.target = selection
            item.representedObject = selection
            menu.addItem(item)
        }
        return menu
    }

    static func present(urls: [URL]) {
        let menu = makeMenu(urls: urls)
        #if CRACK_SIDEBAR_LAB
        let snapshot: [String: Any] = ["count": menu.items.count, "services": menu.items.map(\.title),
                                       "urlCount": urls.count, "urls": urls.map(\.absoluteString)]
        if let data = try? JSONSerialization.data(withJSONObject: snapshot, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: AppPaths.file("toast-sharing-checks.json"), options: .atomic)
        }
        #endif
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}
