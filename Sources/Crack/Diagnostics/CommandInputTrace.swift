import AppKit

/// Opt-in event ordering diagnostics. Never records input text, URLs or titles.
@MainActor
enum CommandInputTrace {
    static let enabled = ProcessInfo.processInfo.environment["CRACK_INPUT_TRACE"] == "1"
    private static var installed = false
    private static var keyMonitor: Any?
    private static var observers: [NSObjectProtocol] = []
    private static var sequence = 0

    static func installIfEnabled() {
        guard enabled, !installed else { return }
        installed = true
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                record("event.keyDown", window: event.window, values: [
                    "keyCode": Int(event.keyCode),
                    "charactersUTF16": (event.characters as NSString?)?.length ?? 0,
                    "charactersIgnoringModifiersUTF16": (event.charactersIgnoringModifiers as NSString?)?.length ?? 0,
                    "modifiers": Int(event.modifierFlags.rawValue),
                    "eventWindowNumber": event.windowNumber,
                    "isRepeat": event.isARepeat ? 1 : 0,
                    "eventTimeMicroseconds": Int(event.timestamp * 1_000_000)
                ])
            }
            return event
        }
        for (name, phase) in [
            (NSWindow.didBecomeKeyNotification, "window.didBecomeKey"),
            (NSWindow.didResignKeyNotification, "window.didResignKey"),
            (NSWindow.didBecomeMainNotification, "window.didBecomeMain"),
            (NSWindow.didResignMainNotification, "window.didResignMain"),
            (NSApplication.didBecomeActiveNotification, "app.didBecomeActive"),
            (NSApplication.didResignActiveNotification, "app.didResignActive"),
            (NSMenu.didBeginTrackingNotification, "menu.didBeginTracking"),
            (NSMenu.didEndTrackingNotification, "menu.didEndTracking")
        ] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    record(phase, window: note.object as? NSWindow)
                }
            })
        }
        record("trace.installed")
    }

    static func record(_ phase: String, window: NSWindow? = nil, field: NSTextField? = nil,
                       controller: CommandBarController? = nil, values: [String: Int] = [:],
                       captureStack: Bool = false) {
        guard enabled else { return }
        sequence += 1
        var entry: [String: Any] = [
            "sequence": sequence,
            "source": "swift",
            "uptimeMicroseconds": Int(ProcessInfo.processInfo.systemUptime * 1_000_000),
            "phase": phase,
            "keyWindow": identity(NSApp?.keyWindow),
            "keyResponder": identity(NSApp?.keyWindow?.firstResponder),
            "mainWindow": identity(NSApp?.mainWindow),
            "window": identity(window),
            "windowResponder": identity(window?.firstResponder)
        ]
        entry["keyWindowNumber"] = NSApp?.keyWindow?.windowNumber ?? -1
        entry["windowNumber"] = window?.windowNumber ?? -1
        entry["windowIsKey"] = window?.isKeyWindow == true ? 1 : 0
        entry["appIsActive"] = NSApp?.isActive == true ? 1 : 0
        entry["currentEventType"] = NSApp?.currentEvent.map { Int($0.type.rawValue) } ?? -1
        if captureStack { entry["stack"] = Array(Thread.callStackSymbols.prefix(14)) }
        if let field {
            entry["field"] = identity(field)
            entry["fieldWindow"] = identity(field.window)
            entry["editor"] = identity(field.currentEditor())
            entry["fieldUTF16"] = (field.stringValue as NSString).length
            if let editor = field.currentEditor() as? NSTextView {
                entry["editorUTF16"] = (editor.string as NSString).length
                entry["selectionLocation"] = editor.selectedRange().location
                entry["selectionLength"] = editor.selectedRange().length
                entry["marked"] = editor.hasMarkedText() ? 1 : 0
            }
        }
        if let controller {
            entry["controller"] = identity(controller)
            entry["isOpen"] = controller.isOpen ? 1 : 0
            entry["queryUTF16"] = (controller.query as NSString).length
            entry["draftUTF16"] = (controller.fieldText as NSString).length
            entry["version"] = controller.fieldTextVersion
            entry["previewVersion"] = controller.previewVersion
            entry["hasPreview"] = controller.previewText == nil ? 0 : 1
            entry["hasNativeInput"] = controller.nativeTextInput == nil ? 0 : 1
        }
        for (key, value) in values { entry[key] = value }
        if let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) {
            NSLog("CRACK_INPUT_TRACE %@", line)
        }
    }

    private static func identity(_ object: AnyObject?) -> String {
        guard let object else { return "nil" }
        return "\(String(describing: type(of: object)))@\(Unmanaged.passUnretained(object).toOpaque())"
    }
}
