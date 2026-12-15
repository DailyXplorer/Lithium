import AppKit

/// Observable so that views drawn with `Theme.font` redraw when the interface font changes.
@MainActor @Observable
final class FontChoice {
    static let shared = FontChoice()
    static let dmSans = "DM Sans"

    static let body = "Hubot Sans"
    static let heading = "Libre Franklin"

    /// Nil uses Lithium's pair of variable fonts. A manual choice overrides both.
    private(set) var interface: String?
    /// Nil follows an explicit interface choice. Web content still defaults to DM Sans.
    private(set) var website: String?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        interface = defaults.string(forKey: Preference.interfaceFont)
        website = defaults.string(forKey: Preference.websiteFamily)
    }

    /// DM Sans for a font no longer on this Mac, which pages would otherwise replace with the system's.
    var websiteFamily: String {
        let family = website ?? interface ?? Self.dmSans
        return Self.isInstalled(family) ? family : Self.dmSans
    }

    func setInterface(_ family: String?) {
        interface = family == Self.body || family?.isEmpty == true ? nil : family
        defaults.set(interface, forKey: Preference.interfaceFont)
    }

    func setWebsite(_ family: String?) {
        website = family?.isEmpty == true ? nil : family
        defaults.set(website, forKey: Preference.websiteFamily)
    }

    /// WebKit cannot use process-local fonts by name. Settings offers the UI pair separately,
    /// and DM Sans is available to websites because the page script embeds it.
    static func families() -> [String] {
        let installed = NSFontManager.shared.availableFontFamilies
            .filter { !$0.hasPrefix(".") && ![dmSans, body, heading].contains($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return [dmSans] + installed
    }

    static func isInstalled(_ family: String) -> Bool {
        family == dmSans || NSFontManager.shared.availableMembers(ofFontFamily: family) != nil
    }
}
