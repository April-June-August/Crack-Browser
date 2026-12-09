import AppKit

enum DeveloperSplitOperation: Int, Equatable {
    case movePrevious = 0, moveNext = 1
    case addLeft = 2, addRight = 3, addTop = 4, addBottom = 5
    case separate = 6, flipOrientation = 8
}

struct DeveloperSplitMenuState {
    enum Entry: Equatable { case operation(DeveloperSplitOperation), separator }
    var paneIDs: [UUID]
    var targetID: UUID
    var orientation: SplitOrientation

    var entries: [Entry] {
        guard paneIDs.count > 1 else {
            return [.operation(.addRight), .operation(.addLeft), .separator,
                    .operation(.addTop), .operation(.addBottom)]
        }
        return [.operation(.movePrevious), .operation(.moveNext), .separator]
            + (orientation == .horizontal
                ? [.operation(.addRight), .operation(.addLeft)]
                : [.operation(.addTop), .operation(.addBottom)])
            + [.separator, .operation(.separate), .operation(.flipOrientation)]
        // Arc appends Share Split View… here. Its share-payload behavior is not
        // known; a plain Copy URL action would be a different operation.
    }

    func isEnabled(_ operation: DeveloperSplitOperation) -> Bool {
        guard let index = paneIDs.firstIndex(of: targetID),
              entries.contains(.operation(operation)) else { return false }
        switch operation {
        case .movePrevious: return index > 0
        case .moveNext: return index + 1 < paneIDs.count
        case .addLeft, .addRight, .addTop, .addBottom: return paneIDs.count < 4
        case .separate, .flipOrientation: return paneIDs.count > 1
        }
    }

    func title(for operation: DeveloperSplitOperation) -> String {
        switch operation {
        case .movePrevious: return orientation == .horizontal ? "Move Left" : "Move Up"
        case .moveNext: return orientation == .horizontal ? "Move Right" : "Move Down"
        case .addLeft: return "Add Left Split"
        case .addRight: return "Add Right Split"
        case .addTop: return "Add Top Split"
        case .addBottom: return "Add Bottom Split"
        case .separate: return "Separate Tab from Split"
        case .flipOrientation:
            return orientation == .horizontal ? "Convert to Vertical Split View" : "Convert to Horizontal Split View"
        }
    }

    func imageName(for operation: DeveloperSplitOperation) -> String {
        switch operation {
        case .movePrevious: return orientation == .horizontal ? "icon-split-move-left" : "icon-split-move-top"
        case .moveNext: return orientation == .horizontal ? "icon-split-move-right" : "icon-split-move-bottom"
        case .addLeft: return "icon-split-add-left"
        case .addRight: return "icon-split-add-right"
        case .addTop: return "icon-split-add-top"
        case .addBottom: return "icon-split-add-bottom"
        case .separate: return orientation == .horizontal ? "icon-separate-from-split" : "icon-separate-from-split-menu-bottom"
        case .flipOrientation: return orientation == .horizontal ? "icon-split-vertical" : "icon-split-horizontal"
        }
    }
}

@MainActor enum DeveloperSplitMenuModel {
    enum Result: Equatable { case rejected, changed, created(UUID) }

    static func state(for targetID: UUID, in store: SidebarStore) -> DeveloperSplitMenuState? {
        guard store.item(targetID)?.isTab == true else { return nil }
        return .init(paneIDs: store.paneTabIDs(for: targetID), targetID: targetID,
                     orientation: store.splitContaining(targetID)?.split?.orientation ?? .horizontal)
    }

    static func perform(_ operation: DeveloperSplitOperation, targetID: UUID, in store: SidebarStore) -> Result {
        guard let state = state(for: targetID, in: store), state.isEnabled(operation) else { return .rejected }
        switch operation {
        case .addLeft, .addRight, .addTop, .addBottom:
            return store.withSplitCreationUndo {
                let after = operation == .addRight || operation == .addBottom
                guard let pane = store.addEmptyPane(nextTo: targetID, after: after) else { return .rejected }
                if operation == .addTop || operation == .addBottom,
                   let split = store.splitContaining(pane.id), split.split?.orientation != .vertical {
                    store.flipSplitOrientation(split.id)
                }
                return .created(pane.id)
            }
        case .movePrevious, .moveNext:
            guard let split = store.splitContaining(targetID),
                  let index = split.children.firstIndex(of: targetID) else { return .rejected }
            // moveWithinSplit's index is an insertion boundary before removal.
            store.moveWithinSplit(split.id, tabID: targetID,
                                  to: operation == .movePrevious ? index - 1 : index + 2)
        case .separate:
            store.separateFromSplit(targetID)
            store.selectTab(targetID)
        case .flipOrientation:
            guard let split = store.splitContaining(targetID) else { return .rejected }
            store.flipSplitOrientation(split.id)
        }
        return .changed
    }
}

@MainActor final class DeveloperSplitMenuController: NSObject {
    var performAction: (DeveloperSplitOperation) -> Void = { _ in }

    func makeMenu(state: DeveloperSplitMenuState) -> NSMenu {
        let menu = NSMenu(title: "Split View Controls Menu")
        menu.autoenablesItems = false
        for entry in state.entries {
            switch entry {
            case .separator: menu.addItem(.separator())
            case .operation(let operation):
                let item = NSMenuItem(title: state.title(for: operation), action: #selector(invoke(_:)), keyEquivalent: "")
                item.target = self
                item.tag = operation.rawValue
                item.isEnabled = state.isEnabled(operation)
                item.image = CrackIconResources.asset(state.imageName(for: operation), bundle: "ARC_ContextMenus")
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc private func invoke(_ item: NSMenuItem) {
        guard item.isEnabled, let operation = DeveloperSplitOperation(rawValue: item.tag) else { return }
        performAction(operation)
    }
}

extension MainWindowController {
    func showDeveloperSplitMenu() {
        guard let targetID = store.selectedTabID,
              let state = DeveloperSplitMenuModel.state(for: targetID, in: store),
              let host = shell.card(for: targetID)?.toolbarHost, let window = host.window else { return }
        let presenter = DeveloperSplitMenuController()
        presenter.performAction = { [weak self] operation in
            guard let self else { return }
            CommandInputTrace.record("splitMenu.action.begin", controller: self.commandBar)
            defer { CommandInputTrace.record("splitMenu.action.end", controller: self.commandBar) }
            if state.paneIDs.count == 1 {
                let sourceIndex: Int
                let orientation: SplitOrientation
                switch operation {
                case .addLeft: sourceIndex = 1; orientation = .horizontal
                case .addRight: sourceIndex = 0; orientation = .horizontal
                case .addTop: sourceIndex = 1; orientation = .vertical
                case .addBottom: sourceIndex = 0; orientation = .vertical
                default: sourceIndex = -1; orientation = state.orientation
                }
                if sourceIndex >= 0, self.beginPendingContentSplit(sourceID: targetID, sourceIndex: sourceIndex, orientation: orientation) {
                    return
                }
            }
            switch DeveloperSplitMenuModel.perform(operation, targetID: targetID, in: self.store) {
            case .rejected: return
            case .changed: self.refresh()
            case .created:
                self.refresh()
                self.openCommandBar(.editURL)
            }
        }
        let menu = presenter.makeMenu(state: state)
        // Convert the current screen pointer through the window into its content
        // view, then use popUpMenuPositioningItem.
        let location = host.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        CommandInputTrace.record("splitMenu.popUp.before", window: window, controller: commandBar)
        _ = withExtendedLifetime(presenter) { menu.popUp(positioning: nil, at: location, in: host) }
        CommandInputTrace.record("splitMenu.popUp.after", window: window, controller: commandBar)
        // The action runs inside NSMenu's tracking loop. Its dismissal can
        // restore the page's key window after openCommandBar has focused the
        // panel, so finish the handoff before returning to the next key event.
        if commandBar.isOpen { focusCommandBarInput() }
    }
}
