import Foundation

/// Arc's Air Traffic Control editor works on its own copy of the routes and
/// the default destination. Edits stay in the copy; the application settings
/// receive it only when the editor commits, which happens when any window
/// becomes key, when the application resigns active and when the sheet
/// closes. Links that arrive while the sheet is open still use the routes
/// that were committed before.
struct LinkRoutingEditorDraft: Equatable {
    var routes: [LinkRoute]
    var defaultDestination: LinkDestination

    init(routes: [LinkRoute] = [], defaultDestination: LinkDestination = .mostRecentSpace) {
        self.routes = routes
        self.defaultDestination = defaultDestination
    }

    /// The editor loads the committed state each time it appears.
    init(settings: AppSettings) {
        self.init(routes: settings.linkRoutes, defaultDestination: settings.defaultLinkDestination)
    }

    /// New Route appends one empty Contains condition that opens in the most
    /// recent Space. The caller focuses the returned route.
    @discardableResult
    mutating func addRoute() -> UUID {
        let route = LinkRoute(match: .contains, text: "", destination: .mostRecentSpace)
        routes.append(route)
        return route.id
    }

    mutating func setMatch(_ match: LinkMatchStyle, route: UUID, component: Int) {
        guard let r = routes.firstIndex(where: { $0.id == route }),
              routes[r].sourceComponents.indices.contains(component) else { return }
        routes[r].sourceComponents[component].match = match
    }

    /// The text is stored exactly as typed, without trimming or case changes.
    mutating func setText(_ text: String, route: UUID, component: Int) {
        guard let r = routes.firstIndex(where: { $0.id == route }),
              routes[r].sourceComponents.indices.contains(component) else { return }
        routes[r].sourceComponents[component].text = text
    }

    mutating func setDestination(_ destination: LinkDestination, route: UUID) {
        guard let r = routes.firstIndex(where: { $0.id == route }) else { return }
        routes[r].destination = destination
    }

    /// The remove button deletes its condition at once, without confirmation.
    /// A route left without conditions is removed as a whole.
    mutating func deleteComponent(route: UUID, component: Int) {
        guard let r = routes.firstIndex(where: { $0.id == route }),
              routes[r].sourceComponents.indices.contains(component) else { return }
        routes[r].sourceComponents.remove(at: component)
        if routes[r].sourceComponents.isEmpty { routes.remove(at: r) }
    }

    /// The routes the settings receive. Every route with a condition whose text
    /// is empty is dropped; a route without conditions is kept. The draft itself
    /// keeps such rows until the editor is opened again.
    var committedRoutes: [LinkRoute] {
        routes.filter { route in !route.sourceComponents.contains { $0.text.isEmpty } }
    }

    /// Writes the draft into the settings. Returns false when nothing changed.
    @discardableResult
    func commit(to settings: inout AppSettings) -> Bool {
        let routes = committedRoutes
        guard settings.linkRoutes != routes || settings.defaultLinkDestination != defaultDestination else { return false }
        settings.linkRoutes = routes
        settings.defaultLinkDestination = defaultDestination
        return true
    }
}
