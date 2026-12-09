import AppKit

/// The About panel's acknowledgements, read from Resources/LICENSES/manifest.json
/// (the repository's LICENSES folder, copied by the build).
enum AboutCredits {
    private struct Manifest: Decodable { let components: [Component] }

    private struct Component: Decodable {
        let name: String
        let url: String?
        let license: String
        let usage: String
        let file: String?
        let optional: Bool?
    }

    static func make(bundle: Bundle = .main) -> NSAttributedString? {
        guard let folder = bundle.resourceURL?.appendingPathComponent("LICENSES", isDirectory: true),
              let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { return nil }

        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 2
        let small = NSFont.smallSystemFontSize
        let heading: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: small), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ]
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: small), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
        ]
        let licenseText: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: small - 2, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor,
        ]

        let result = NSMutableAttributedString()
        for component in manifest.components {
            let fileURL = component.file.map { folder.appendingPathComponent($0).standardizedFileURL }
            let fileExists = fileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            if component.optional == true, !fileExists { continue }

            if result.length > 0 { result.append(NSAttributedString(string: "\n", attributes: body)) }
            var name = heading
            if let url = component.url.flatMap(URL.init(string:)) { name[.link] = url }
            result.append(NSAttributedString(string: component.name + "\n", attributes: name))
            result.append(NSAttributedString(string: "\(component.license) · \(component.usage)\n", attributes: body))

            guard let fileURL, fileExists else { continue }
            if fileURL.pathExtension == "html" {
                var link = body
                link[.link] = fileURL
                result.append(NSAttributedString(string: "Open the full list\n", attributes: link))
            } else if let text = try? String(contentsOf: fileURL, encoding: .utf8) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                result.append(NSAttributedString(string: "\n\(trimmed)\n", attributes: licenseText))
            }
        }
        return result
    }
}
