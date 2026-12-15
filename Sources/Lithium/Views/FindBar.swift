import SwiftUI

/// Over `tab`'s page, driving `find`: its window's, or the links' one.
struct FindBar: View {
    let find: FindInPage
    let tab: Tab
    @Environment(Browser.self) private var browser
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Icon(.search, size: 15).opacity(0.5)
            TextField("Find in page", text: $text)
                .textFieldStyle(.plain)
                .frame(maxWidth: .infinity)
                .focused($isFocused)
                .onKeyPress(.return, phases: .down) { press in
                    step(forward: !press.modifiers.contains(.shift))
                    return .handled
                }
            Text(status(find))
                .font(Theme.font(12))
                .foregroundStyle(find.query.isEmpty || find.matchCount > 0 || find.foundUncounted ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.red.opacity(0.8)))
                .monospacedDigit()
                .fixedSize()
                .padding(.trailing, 4)
            FindButton(icon: .caretUp, help: "Previous (⇧⌘G)") { step(forward: false) }
            FindButton(icon: .caretDown, help: "Next (⌘G)") { step(forward: true) }
            FindButton(icon: .close, help: "Done (Esc)") {
                let hadKeyboard = isFocused
                find.hide()
                browser.returnKeyboardToPage(to: tab, fieldHadKeyboard: hadKeyboard)
            }
        }
        .font(Theme.font(13))
        // On the page's background, not the sidebar color the window's ink is chosen for.
        .foregroundStyle(Color.primary)
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(maxWidth: 360)
        .frame(height: 40)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: Theme.containerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.containerRadius, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.07), radius: 8, y: 3)
        .onAppear {
            text = find.query
            if find.focusesField { claimFocus($isFocused) }
            // Closing the bar cleared the last search's matches; reopened, it shows them again.
            if !find.query.isEmpty { searchAgain() }
        }
        .onChange(of: find.focusToken) { claimFocus($isFocused) }
        .onChange(of: isFocused) { find.isFieldFocused = isFocused }
        .onDisappear { find.isFieldFocused = false }
        .onChange(of: find.query) { text = find.query }
        .onChange(of: text) {
            guard text != find.query else { return }
            Task { await find.type(query: text, in: tab.findTarget) }
        }
        // A new page to search (another tab, a PDF whose pages just arrived) is searched again.
        .onChange(of: ObjectIdentifier(tab.findTarget)) { searchAgain() }
        .onChange(of: tab.pdf?.pageCount) { searchAgain() }
    }

    private func status(_ find: FindInPage) -> String {
        if find.query.isEmpty { return "" }
        if find.foundUncounted { return "Found" }
        if find.matchCount == 0 { return "No matches" }
        return "\(find.currentMatch)/\(find.matchCount)"
    }

    private func searchAgain() {
        Task { await find.update(query: text, in: tab.findTarget) }
    }

    private func step(forward: Bool) {
        // Text typed just now isn't searched yet: it is, rather than stepping through the last search.
        if text != find.query {
            Task { await find.update(query: text, in: tab.findTarget, forward: forward) }
            return
        }
        Task { await find.step(forward: forward, in: tab.findTarget) }
    }
}

private struct FindButton: View {
    let icon: Phosphor
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Icon(icon, size: 14)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
