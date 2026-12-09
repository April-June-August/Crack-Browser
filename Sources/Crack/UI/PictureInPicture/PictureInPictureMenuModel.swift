import Foundation

/// Items of Arc's video PiP context menu. The controller keeps one menu, sets
/// itself as its delegate and assigns it as the PiP content view's menu;
/// `menuNeedsUpdate:` rebuilds the items each time the menu opens.
enum PictureInPictureMenuItem: Equatable {
    /// Disabled title (`setEnabled:NO`).
    case sourceHeader(String)
    /// Checked; Arc's callback does nothing.
    case openAutomatically
    /// Turns automatic Picture in Picture off for the site.
    case turnOff
    case separator
    /// declareTypes [URL, string], NSURL writeToPasteboard:, setString(absoluteString, string).
    case copyURL
    /// "Mute" / "Unmute" from the source's muted state.
    case mute(isMuted: Bool)
}

enum PictureInPictureMenuModel {
    /// The "Keep Window on Top" item and its separator never appear for video.
    static func items(sourceURL: URL?, isMuted: Bool) -> [PictureInPictureMenuItem] {
        var items: [PictureInPictureMenuItem] = []
        // A missing source URL or host skips the whole source section.
        if let url = sourceURL, let host = url.host {
            items += [.sourceHeader("Picture-in-picture on \(displayHost(host)):"),
                      .openAutomatically, .turnOff, .separator, .copyURL]
        }
        items.append(.mute(isMuted: isMuted))
        return items
    }

    /// URL.host without a case-sensitive leading "www.". Arc falls back to
    /// absoluteString only when this host is nil, which the section guard above
    /// has already excluded.
    static func displayHost(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst("www.".count)) : host
    }
}
