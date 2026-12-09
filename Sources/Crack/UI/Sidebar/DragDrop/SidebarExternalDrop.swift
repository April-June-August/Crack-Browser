import AppKit
import CoreTransferable
import UniformTypeIdentifiers

extension UTType {
    static let crackSidebarItem = UTType(exportedAs: "com.mayjunejuly.crack.sidebar-item")
}

struct SidebarDragItem: Codable, Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .crackSidebarItem)
    }
}

/// An existing model identity or an external string awaiting the destination's
/// URL/search action. Parsing does not create tabs, navigate, or select items.
enum SidebarDropPayload: Equatable {
    case item(UUID)
    case external(String)
}

/// Arc applies the same insertion strategy to every external source item.
/// Keep the relative anchor: reducing it once to an index changes batch order.
enum SidebarExternalInsertionStrategy: Equatable {
    case absolute(parent: UUID, index: Int)
    case relative(anchor: UUID, before: Bool)
}

/// Crack destination lifecycle key. Native sequence + board revision survive a
/// SwiftUI view replacement and prevent one mouse-up from creating tabs twice.
struct SidebarExternalDropSessionID: Equatable {
    let sequence: Int
    let pasteboardName: String
    let changeCount: Int

    init(_ info: NSDraggingInfo) {
        sequence = info.draggingSequenceNumber
        pasteboardName = info.draggingPasteboard.name.rawValue
        changeCount = info.draggingPasteboard.changeCount
    }

    func isSameDrag(as other: Self) -> Bool {
        sequence == other.sequence && pasteboardName == other.pasteboardName
    }
}

@MainActor
enum SidebarExternalDrop {
    static let internalType = NSPasteboard.PasteboardType(UTType.crackSidebarItem.identifier)
    static let registeredTypes: [NSPasteboard.PasteboardType] = [internalType, .URL, .string]

    /// Classify each native item independently, preferring its internal identity;
    /// a failed identity conversion falls through to the original external item.
    /// Crack's Codable UUID is its own wire adaptation for Arc's property-list
    /// String identity.
    static func read(_ pasteboard: NSPasteboard) -> [SidebarDropPayload] {
        (pasteboard.pasteboardItems ?? []).compactMap(read)
    }

    static func read(_ item: NSPasteboardItem) -> SidebarDropPayload? {
        if let data = item.data(forType: internalType),
           let value = try? JSONDecoder().decode(SidebarDragItem.self, from: data) {
            // Keep stale identities internal. Destination validation owns
            // model existence; a stale tab must not become URL navigation.
            return .item(value.id)
        }
        // Request .URL first, then .string only when the URL representation is
        // absent. Empty URL is not a fallback.
        guard let raw = item.string(forType: .URL) ?? item.string(forType: .string) else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : .external(value)
    }
}
