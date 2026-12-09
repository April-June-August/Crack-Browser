import AppKit

/// The Favorite tile has its own Command-down path, distinct from the pinned
/// row's reset icon.
enum FavoriteSelectionAction: Equatable {
    case select
    case resetAndSeparate

    init(modifiers: NSEvent.ModifierFlags, clickCount: Int, isMouseDown: Bool,
         isMultiSelected: Bool, isSpacesPresentation: Bool) {
        // ARCUI converts exactly these eight NSEvent flags. Hardware-specific
        // low bits are ignored; every other converted modifier excludes this
        // special branch, including Caps Lock and Function.
        let convertedFlags = modifiers.intersection([.shift, .control, .option, .command,
                                                     .numericPad, .capsLock, .help, .function])
        self = isMouseDown && clickCount == 1 && convertedFlags == .command
            && !isMultiSelected && isSpacesPresentation ? .resetAndSeparate : .select
    }
}
