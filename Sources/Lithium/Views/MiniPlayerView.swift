import SwiftUI

/// The bottom of the sidebar: what the last tab heard plays, with its controls.
struct MiniPlayer: View {
    let nowPlaying: NowPlaying
    let tab: Tab
    let media: NowPlaying.Media
    @Environment(\.sidebarPalette) private var palette
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Artwork(image: media.artwork, tab: tab)
                VStack(alignment: .leading, spacing: 1) {
                    Text(media.title ?? tab.displayTitle)
                        .font(Theme.heading(13))
                    if let artist = media.artist {
                        Text(artist)
                            .font(Theme.font(11))
                            .opacity(0.6)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isHovered ? palette.hover : .clear))
            .contentShape(Rectangle())
            .onTapGesture { nowPlaying.showTab() }
            .onHover { isHovered = $0 }
            .help("Show \(tab.displayTitle)")
            // Counted on between the page's reports, and only while it plays and has a length.
            TimelineView(.animation(minimumInterval: 0.5, paused: !media.showsMovingTime)) { context in
                Progress(media: media, time: media.elapsed(at: context.date))
            }
            .padding(.horizontal, 4)
            HStack(spacing: 4) {
                PlayerButton(icon: .previous, size: 15, help: "Previous") { nowPlaying.previous() }
                    .disabled(!media.hasPrevious)
                PlayerButton(icon: media.isPaused ? .play : .pause, size: 18, help: media.isPaused ? "Play" : "Pause") {
                    nowPlaying.togglePlay()
                }
                PlayerButton(icon: .next, size: 15, help: "Next") { nowPlaying.next() }
                    .disabled(!media.hasNext)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(6)
        .background {
            let card = RoundedRectangle(cornerRadius: Theme.containerRadius, style: .continuous)
            card.fill(palette.surface).overlay(card.strokeBorder(palette.edge))
        }
    }
}

private struct Artwork: View {
    let image: CGImage?
    let tab: Tab
    @Environment(\.sidebarPalette) private var palette

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(palette.field)
            .frame(width: 36, height: 36)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Favicon(image: tab.favicon, fallback: tab.url?.host() ?? "", size: 18)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct Progress: View {
    let media: NowPlaying.Media
    let time: Double
    @Environment(\.sidebarPalette) private var palette

    var body: some View {
        if let duration = media.duration {
            HStack(spacing: 6) {
                Text(PlaybackTime.format(time))
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(palette.ink.opacity(0.15))
                        Capsule().fill(palette.ink.opacity(0.7))
                            .frame(width: proxy.size.width * min(max(time / duration, 0), 1))
                    }
                    .frame(height: 3)
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 10)
                Text(PlaybackTime.format(duration))
            }
            .font(Theme.font(10, .medium))
            .monospacedDigit()
            .opacity(0.7)
        } else {
            Text("Live")
                .font(Theme.font(10, .semibold))
                .opacity(0.6)
        }
    }
}

private struct PlayerButton: View {
    let icon: Phosphor
    let size: CGFloat
    let help: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.sidebarPalette) private var palette
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Icon(icon, size: size)
                .frame(width: 40, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous)
                        .fill(isHovered && isEnabled ? palette.hover : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 0.85 : 0.3)
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
