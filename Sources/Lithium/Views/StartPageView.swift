import SwiftUI

/// Shown when no tab is selected. Typing goes to the address bar; a click on the page hands the keyboard back.
struct StartPageView: View {
    @Environment(Browser.self) private var browser
    @Environment(BrowserWindow.self) private var window
    @AppStorage(Preference.startBackground) private var kind = StartBackground.lithium
    @AppStorage(Preference.startColor) private var colorHex = StartBackground.defaultColor
    @AppStorage(Preference.startGradientFrom) private var fromHex = StartBackground.defaultGradient.0
    @AppStorage(Preference.startGradientTo) private var toHex = StartBackground.defaultGradient.1
    @AppStorage(Preference.startImage) private var imageName = ""

    var body: some View {
        background
            .contentShape(Rectangle())
            .onTapGesture { window.requestAddressFocus() }
    }

    @ViewBuilder private var background: some View {
        switch kind {
        case .lithium: LithiumGradient()
        case .color: Color(hex: colorHex)
        case .gradient: LinearGradient(colors: [Color(hex: fromHex), Color(hex: toHex)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .image: PictureBackground(url: StartImage.url(named: imageName))
        case .wallpaper: PictureBackground(url: NSScreen.main.flatMap(NSWorkspace.shared.desktopImageURL(for:)))
        }
    }
}

/// The Lithium gradient shows until the picture is decoded, and stays if it can't be.
private struct PictureBackground: View {
    let url: URL?
    @State private var image: CGImage?

    var body: some View {
        let shown = image ?? StartPictures.cached(url)
        LithiumGradient()
            .overlay {
                if let shown {
                    Image(decorative: shown, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                }
            }
            .clipped()
            .animation(.easeOut(duration: 0.2), value: shown != nil)
            .task(id: url) { image = await StartPictures.load(url) }
    }
}

struct LithiumGradient: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        MeshGradient(
            width: 3,
            height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.58, 0.44], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: (scheme == .dark ? Self.dark : Self.light).map(Color.init(hex:))
        )
    }

    private static let light = [
        "#F1F1F1", "#E3E9F7", "#C6D9FB",
        "#E3F3EF", "#FCFAF8", "#E4DCF6",
        "#C6E6E3", "#FAE8DB", "#F6D4D4",
    ]
    private static let dark = [
        "#1B1B1B", "#212534", "#253C5A",
        "#172C2B", "#232325", "#352B46",
        "#28413C", "#362A25", "#482730",
    ]
}
