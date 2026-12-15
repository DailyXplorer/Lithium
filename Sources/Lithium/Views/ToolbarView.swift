import SwiftUI

struct SidebarNavRow: View {
    let tab: Tab?
    @Environment(Browser.self) private var browser

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: Layout.trafficLightsWidth)
            SidebarToggle()
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                IconButton(icon: .back, help: "Back (⌘[)", isEnabled: tab?.canGoBack == true) {
                    browser.navigate(tab, .back)
                }
                IconButton(icon: .forward, help: "Forward (⌘])", isEnabled: tab?.canGoForward == true) {
                    browser.navigate(tab, .forward)
                }
                IconButton(
                    icon: tab?.isLoading == true ? .close : .reload,
                    help: tab?.isLoading == true ? "Stop" : "Reload (⌘R)",
                    isEnabled: tab?.url != nil
                ) {
                    browser.navigate(tab, tab?.isLoading == true ? .stop : .reload)
                }
            }
        }
        .padding(.trailing, 10)
        .frame(height: Layout.headerHeight)
        .background(WindowDragArea())
    }
}

struct SidebarToolBar: View {
    enum Item: Hashable {
        case downloads, extensions, summary, capture, agent, pageMenu
    }

    let tab: Tab?
    @Environment(Browser.self) private var browser

    static func items(hasExtensions: Bool, showsSummary: Bool, hasConnectedAgent: Bool) -> [Item] {
        var result: [Item] = [.downloads]
        if hasExtensions { result.append(.extensions) }
        if showsSummary { result.append(.summary) }
        result.append(.capture)
        if hasConnectedAgent { result.append(.agent) }
        result.append(.pageMenu)
        return result
    }

    var body: some View {
        let shown = Self.items(
            hasExtensions: !browser.extensions.contexts.isEmpty,
            showsSummary: browser.summaries.isEnabled,
            hasConnectedAgent: browser.agent?.isConnected == true
        )
        HStack(spacing: 2) {
            ForEach(shown, id: \.self) { item in
                switch item {
                case .downloads: DownloadsButton()
                case .extensions: ExtensionsButton(tab: tab)
                case .summary: SummaryButton(tab: tab)
                case .capture: CaptureButton()
                // Only while an agent is connected, for its Stop; otherwise in the ⋯ menu.
                case .agent: if let agent = browser.agent { AgentButton(agent: agent) }
                case .pageMenu:
                    Spacer(minLength: 0)
                    PageMenu(tab: tab)
                }
            }
        }
    }
}

struct AddressBar: View {
    let tab: Tab?
    @Environment(Browser.self) private var browser
    @Environment(BrowserWindow.self) private var window
    @Environment(\.sidebarPalette) private var palette
    @State private var isEditing = false
    @State private var showsZoom = false

    /// What leads the field. A secure page shows nothing, its information being in the ⋯ menu: only
    /// a page that isn't secure keeps a mark, since that is what is worth seeing at a glance.
    enum LeadingMark: Equatable {
        case search, notSecure, nothing

        init(url: URL?, connection: SiteInfo.Connection?, isEditing: Bool) {
            guard !isEditing, let scheme = url?.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
                self = .search
                return
            }
            self = connection == .secure ? .nothing : .notSecure
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.elementRadius, style: .continuous)
        let mark = LeadingMark(url: tab?.url, connection: tab?.connection, isEditing: isEditing)
        HStack(spacing: 4) {
            switch mark {
            case .search:
                Icon(.search, size: 15)
                    .opacity(0.5)
                    .frame(width: 22, height: 22)
            case .notSecure:
                if let tab { NotSecureButton(tab: tab) }
            case .nothing:
                EmptyView()
            }
            AddressField(
                url: tab?.url,
                focusToken: window.addressFocusToken,
                pickToken: window.tabPickToken,
                isEditing: $isEditing,
                onDarkBackground: palette.isDark,
                window: window
            )
            if !isEditing, let tab, TranslateButton.isShown(for: tab) {
                TranslateButton(tab: tab)
            }
            if !isEditing, let tab, ReaderButtons.isShown(for: tab) {
                ReaderButtons(tab: tab)
            }
            if !isEditing, let tab, ZoomPill.isShown(for: tab, isPresented: showsZoom) {
                ZoomPill(tab: tab, isPresented: $showsZoom)
            }
        }
        // Without a mark, the text keeps the inset the icon's own margin gave it.
        .padding(.leading, mark == .nothing ? 10 : 7)
        .padding(.trailing, 8)
        .frame(height: 38)
        .anchorPreference(key: AddressBarBounds.self, value: .bounds) { $0 }
        // At rest the field is the sidebar's gray, like the favorites and the current tab; it only
        // stands out, white and outlined, while typing.
        .background(
            shape
                .fill(isEditing ? Color(nsColor: .textBackgroundColor) : palette.field)
                .overlay(shape.strokeBorder(isEditing ? Color.accentColor : .clear, lineWidth: 1.5))
                .shadow(color: .black.opacity(isEditing ? 0.1 : 0), radius: 2, y: 1)
        )
        .overlay {
            if let tab, !isEditing {
                LoadingBar(tab: tab)
                    .id(tab.id)
                    .clipShape(shape)
            }
        }
    }
}

/// The open lock of a page that isn't secure, which opens the site's information.
private struct NotSecureButton: View {
    let tab: Tab
    @Environment(\.sidebarPalette) private var palette
    @State private var isHovered = false
    @State private var isPresented = false

    var body: some View {
        Button { isPresented.toggle() } label: {
            Icon(.lockOpen, size: 15)
                .foregroundStyle(Color.orange)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(isHovered ? palette.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Not secure")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            SiteInfoPanel(tab: tab)
        }
    }
}

/// What an item of the ⋯ menu opens: a menu can't hold a popover, so it opens from the ⋯ button.
enum PageMenuPanel: Hashable, Identifiable {
    case qrCode(URL)
    case siteInfo
    case agents
    var id: Self { self }
}

struct PageMenu: View {
    let tab: Tab?
    @Environment(Browser.self) private var browser
    @State private var panel: PageMenuPanel?

    var body: some View {
        Menu {
            PageMenuItems(tab: tab, panel: $panel)
        } label: {
            Icon(.more, size: 18)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Page menu")
        .fixedSize()
        .opacity(0.85)
        .popover(item: $panel, arrowEdge: .top) { panel in
            switch panel {
            case .qrCode(let url): QRCodeView(url: url)
            case .siteInfo: if let tab { SiteInfoPanel(tab: tab) }
            case .agents: if let agent = browser.agent { AgentPanel(agent: agent) }
            }
        }
    }
}

/// The ⋯ menu's items, apart so a test can draw them.
struct PageMenuItems: View {
    let tab: Tab?
    @Binding var panel: PageMenuPanel?
    @Environment(Browser.self) private var browser
    @Environment(BrowserWindow.self) private var window

    var body: some View {
        Button("Copy Link") {
            guard let url = tab?.url else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
        .disabled(tab?.url == nil)
        Button("QR Code for This Page") { panel = tab?.url.map(PageMenuPanel.qrCode) }
            .disabled(tab?.url?.scheme?.hasPrefix("http") != true)
        // What the address bar's lock used to open: protections, permissions, cookies, certificate.
        Button("Site Information…") { panel = .siteInfo }
            .disabled(tab?.url?.scheme?.hasPrefix("http") != true)
        if let tab, let siteFont = browser.siteFontBinding(for: tab) {
            Toggle("Use This Site’s Font", isOn: siteFont)
                .disabled(PageStyle.isLoopback(tab.url?.host()?.lowercased() ?? ""))
        }
        Button(tab?.pinID == nil ? "Pin Tab" : "Unpin Tab") {
            window.togglePinForSelectedTab()
        }
        .disabled(tab?.url == nil || tab?.isEphemeral == true)
        // The address bar shows the reader's button only if Settings asks for it.
        Button(tab?.isReading == true ? "Hide Reader" : "Show Reader") { browser.toggleReader(tab) }
            .disabled(tab?.canRead != true)
        Button(tab?.pageTranslation?.isActive == true ? "Show Original" : "Translate Page") { browser.toggleTranslation(tab) }
            .disabled(tab?.canTranslate != true)
        Button("Pop Out Video") { window.videoPopout.showSelected() }
            .disabled(!window.videoPopout.canShowSelected)
        // Checked while it is on, whatever the setting: the sidebar shows no indicator for it.
        Toggle("Energy Saving", isOn: Binding(get: { browser.energy.isOn }, set: { browser.turnEnergySaving(on: $0) }))
        Divider()
        Button("Show All History") { browser.openHistory(in: window) }
        Button("Extensions") { browser.openSettings(section: "extensions", in: window) }
        Button("Agents") {
            if browser.agent == nil { browser.openSettings(section: "agents", in: window) } else { panel = .agents }
        }
        Divider()
        if let updater = browser.updater, case .ready(let version) = updater.state {
            Button("Relaunch to Update to \(version)") { updater.relaunch() }
        }
        Button("Settings…") { browser.openSettings(in: window) }
    }
}

/// AppKit text field so a click selects the whole URL, Escape restores it, and ⌘L/⌘T can focus it.
private struct AddressField: NSViewRepresentable {
    let url: URL?
    let focusToken: Int
    let pickToken: Int
    @Binding var isEditing: Bool
    let onDarkBackground: Bool
    let window: BrowserWindow

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> URLTextField {
        let field = URLTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Theme.nsFont(13)
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.onFocusChange = { editing in
            let coordinator = context.coordinator
            let window = coordinator.parent.window
            if editing {
                window.suggestions.editedTabID = window.selectedTabID
                window.suggestions.editingBegan()
            }
            coordinator.parent.isEditing = editing
            window.isEditingAddress = editing
        }
        context.coordinator.focusToken = focusToken
        context.coordinator.pickToken = pickToken
        return field
    }

    func updateNSView(_ field: URLTextField, context: Context) {
        context.coordinator.parent = self
        // Another tab was picked: the edit ends so Return can't send it to the old tab. Queued
        // before a focus request of the same change (⌘T), which wins.
        if context.coordinator.pickToken != pickToken {
            context.coordinator.pickToken = pickToken
            DispatchQueue.main.async { [window] in
                guard field.isEditing else { return }
                field.window?.makeFirstResponder(nil)
                window.returnKeyboardToPage(fieldHadKeyboard: true)
            }
        }
        // Match the sidebar's ink and placeholder contrast at rest, and the window's appearance while editing.
        let targetAppearance = isEditing ? nil : NSAppearance(named: onDarkBackground ? .darkAqua : .aqua)
        if field.appearance?.name != targetAppearance?.name { field.appearance = targetAppearance }
        let targetColor: NSColor = isEditing ? .labelColor : (onDarkBackground ? .white : NSColor(white: 0.1, alpha: 1))
        if field.textColor != targetColor { field.textColor = targetColor }
        let font = Theme.nsFont(13) ?? NSFont.systemFont(ofSize: 13)
        if field.font != font { field.font = font }
        if !field.isEditing {
            let placeholderColor = (onDarkBackground ? NSColor.white : NSColor(white: 0.1, alpha: 1)).withAlphaComponent(0.64)
            let placeholder = NSAttributedString(
                string: URLTextField.placeholder,
                attributes: [.font: font, .foregroundColor: placeholderColor]
            )
            if field.placeholderAttributedString != placeholder { field.placeholderAttributedString = placeholder }
        }
        if field.url != url || !field.isEditing {
            field.url = url
            if !field.isEditing { field.showSummary() }
        }
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AddressField
        var focusToken = 0
        var pickToken = 0

        init(_ parent: AddressField) { self.parent = parent }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let field = control as? URLTextField else { return false }
            let suggestions = parent.window.suggestions
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                // Submit before resigning: ending the edit clears the suggestions being read.
                parent.window.submitAddress(field.stringValue, editing: suggestions.editedTabID)
                field.window?.makeFirstResponder(nil)
                // Left on the window, keys beep and the page can't scroll until clicked.
                parent.window.returnKeyboardToPage(fieldHadKeyboard: true)
                return true
            case #selector(NSResponder.moveDown(_:)) where !suggestions.items.isEmpty:
                suggestions.move(by: 1)
                return true
            case #selector(NSResponder.moveUp(_:)) where !suggestions.items.isEmpty:
                suggestions.move(by: -1)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                field.window?.makeFirstResponder(nil)
                parent.window.returnKeyboardToPage(fieldHadKeyboard: true)
                return true
            default:
                return false
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? URLTextField else { return }
            parent.window.addressTextChanged(field.stringValue)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? URLTextField else { return }
            field.showSummary()
            field.onFocusChange?(false)
            // A click on a suggestion ends editing first; keep the list until that click lands.
            let suggestions = parent.window.suggestions
            if NSEvent.pressedMouseButtons == 0 {
                suggestions.clear()
            } else {
                suggestions.clearAfterMouseUp()
                DispatchQueue.main.async { [weak field] in suggestions.focusSettled(on: field?.window?.firstResponder) }
            }
        }
    }
}

final class URLTextField: NSTextField {
    static let placeholder = "Search or type a URL"
    var url: URL?
    var onFocusChange: ((Bool) -> Void)?

    var isEditing: Bool { currentEditor() != nil }

    override func becomeFirstResponder() -> Bool {
        stringValue = url?.absoluteString ?? ""
        alignment = .left
        let accepted = super.becomeFirstResponder()
        if accepted {
            // Deferred so it lands after the click's own caret placement.
            perform(#selector(selectEverything), with: nil, afterDelay: 0)
            onFocusChange?(true)
        }
        return accepted
    }

    @objc private func selectEverything() {
        currentEditor()?.selectAll(nil)
    }

    func showSummary() {
        alignment = .left
        guard let url else {
            stringValue = ""
            return
        }
        if let host = url.host(), ["http", "https"].contains(url.scheme) {
            stringValue = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        } else {
            stringValue = url.absoluteString
        }
    }
}
