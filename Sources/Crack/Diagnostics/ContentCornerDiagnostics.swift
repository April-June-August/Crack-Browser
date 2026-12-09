import AppKit
import ObjectiveC

/// Bounded, read-only inspection of the isolated test app's visible content windows.
/// This never changes window styles, layers, corner values, or focus.
@MainActor
enum ContentCornerDiagnostics {
    static func isEnabled(bundleIdentifier: String?, environment: [String: String]) -> Bool {
        bundleIdentifier == "local.crack.test"
            && (environment["CRACK_CORNER_TRACE"] == "1"
                || !(environment["CRACK_COMMAND_FILE"] ?? "").isEmpty)
    }

    static func capture(mainWindow: NSWindow?, pageWindows: [NSWindow], devToolsWindow: NSWindow?) {
        guard isEnabled(bundleIdentifier: Bundle.main.bundleIdentifier,
                        environment: ProcessInfo.processInfo.environment) else { return }
        var rows: [[String: Any]] = []
        if let mainWindow, mainWindow.isVisible { rows.append(windowState(mainWindow, role: "main")) }
        var visited = Set<ObjectIdentifier>()
        for window in pageWindows where window.isVisible && visited.insert(ObjectIdentifier(window)).inserted {
            rows.append(windowState(window, role: "page"))
        }
        if let devToolsWindow, devToolsWindow.isVisible,
           visited.insert(ObjectIdentifier(devToolsWindow)).inserted {
            rows.append(windowState(devToolsWindow, role: "devTools"))
        }
        let result: [String: Any] = ["kind": "content-corner-state", "version": 1,
            "readOnly": true, "windows": rows]
        guard let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return }
        NSLog("Crack content-corners: %@", text)
    }

    private static func windowState(_ window: NSWindow, role: String) -> [String: Any] {
        var row: [String: Any] = ["role": role, "windowNumber": window.windowNumber,
            "class": NSStringFromClass(type(of: window)), "frame": rect(window.frame),
            "styleMask": window.styleMask.rawValue, "visible": window.isVisible,
            "opaque": window.isOpaque, "hasShadow": window.hasShadow,
            "registeredSquare": ChromiumWindowCorners.isSquared(window),
            "windowCornerQueries": cornerQueries(window)]
        guard let content = window.contentView else { row["contentView"] = NSNull(); return row }
        row["contentView"] = viewState(content)
        row["frameView"] = content.superview.map(viewState) ?? [:]
        row["frameViewCornerQueries"] = content.superview.map(cornerQueries) ?? []
        var ancestors: [[String: Any]] = []
        var view = content.superview
        for _ in 0..<4 {
            guard let current = view else { break }
            ancestors.append(viewState(current))
            view = current.superview
        }
        row["viewAncestors"] = ancestors
        if let layer = content.layer {
            var layers: [[String: Any]] = []
            var ancestor: CALayer? = layer
            for _ in 0..<4 {
                guard let current = ancestor else { break }
                layers.append(layerState(current))
                ancestor = current.superlayer
            }
            row["layerAncestors"] = layers
            var remaining = 24
            row["contentLayerTree"] = layerTree(layer, depth: 3, remaining: &remaining)
        }
        return row
    }

    private static func viewState(_ view: NSView) -> [String: Any] {
        var row: [String: Any] = ["class": NSStringFromClass(type(of: view)),
            "frame": rect(view.frame), "bounds": rect(view.bounds), "isFlipped": view.isFlipped,
            "wantsLayer": view.wantsLayer, "hidden": view.isHidden]
        if let layer = view.layer { row["layer"] = layerState(layer) }
        return row
    }

    private static func layerState(_ layer: CALayer) -> [String: Any] {
        var row: [String: Any] = ["class": NSStringFromClass(type(of: layer)),
            "frame": rect(layer.frame), "bounds": rect(layer.bounds),
            "cornerRadius": finite(layer.cornerRadius), "maskedCorners": layer.maskedCorners.rawValue,
            "cornerCurve": layer.cornerCurve.rawValue, "masksToBounds": layer.masksToBounds,
            "geometryFlipped": layer.isGeometryFlipped, "opaque": layer.isOpaque,
            "sublayerCount": layer.sublayers?.count ?? 0]
        if let mask = layer.mask {
            row["mask"] = ["class": NSStringFromClass(type(of: mask)), "frame": rect(mask.frame),
                "bounds": rect(mask.bounds), "cornerRadius": finite(mask.cornerRadius)]
        } else { row["mask"] = NSNull() }
        if let color = layer.backgroundColor {
            row["backgroundColor"] = ["componentCount": color.numberOfComponents,
                "components": (color.components ?? []).map { finite($0) }]
        }
        return row
    }

    private static func layerTree(_ layer: CALayer, depth: Int, remaining: inout Int) -> [String: Any] {
        remaining -= 1
        var row = layerState(layer)
        if depth > 0, remaining > 0 {
            var children: [[String: Any]] = []
            for child in (layer.sublayers ?? []).prefix(6) where remaining > 0 {
                children.append(layerTree(child, depth: depth - 1, remaining: &remaining))
            }
            row["children"] = children
        }
        return row
    }

    private static func cornerQueries(_ object: NSObject) -> [[String: Any]] {
        let names = ["_shouldRoundCornersForSurface", "topCornerRounded", "bottomCornerRounded",
                     "_cornerRadius", "_getCachedWindowCornerRadius"]
        return names.map { name in
            let selector = NSSelectorFromString(name)
            var row: [String: Any] = ["selector": name, "responds": object.responds(to: selector)]
            guard object.responds(to: selector),
                  let method = class_getInstanceMethod(type(of: object), selector),
                  method_getNumberOfArguments(method) == 2 else { return row }
            let encoding = method_copyReturnType(method)
            defer { free(encoding) }
            let resultType = String(cString: encoding)
            row["returnType"] = resultType
            let implementation = object.method(for: selector)!
            switch resultType {
            case "B", "c", "C":
                typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
                row["value"] = unsafeBitCast(implementation, to: Getter.self)(object, selector)
            case "d":
                typealias Getter = @convention(c) (AnyObject, Selector) -> Double
                let value = unsafeBitCast(implementation, to: Getter.self)(object, selector)
                row["value"] = value.isFinite ? value as Any : "nonfinite"
            case "f":
                typealias Getter = @convention(c) (AnyObject, Selector) -> Float
                let value = unsafeBitCast(implementation, to: Getter.self)(object, selector)
                row["value"] = value.isFinite ? value as Any : "nonfinite"
            default:
                row["valueNotRead"] = "unsupportedReturnType"
            }
            return row
        }
    }

    private static func finite(_ value: CGFloat) -> Any { value.isFinite ? Double(value) as Any : "nonfinite" }
    private static func rect(_ value: CGRect) -> [String: Any] {
        ["x": finite(value.origin.x), "y": finite(value.origin.y),
         "width": finite(value.width), "height": finite(value.height)]
    }
}
