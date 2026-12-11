import SwiftUI

struct PickerView: View {
    @ObservedObject var vm: PickerViewModel
    @ObservedObject var model: AppModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        let sections = vm.sections
        let results = sections.flatMap(\.rows)
        let suggested = vm.query.isEmpty
            ? model.suggestion(among: sections.first { $0.id == "add" }?.rows ?? [])
            : nil
        let offsets: [String: Int] = {
            var map: [String: Int] = [:]
            var i = 0
            for section in sections { map[section.id] = i; i += section.rows.count }
            return map
        }()

        VStack(spacing: 0) {
            nowPlayingHeader
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 14)

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search playlists", text: $vm.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .focused($searchFocused)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(.quaternary.opacity(0.5))

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if results.isEmpty {
                            emptyState
                        }
                        ForEach(sections) { section in
                            // Section identity includes its rows so moved rows rebuild.
                            if let title = section.title {
                                SectionHeader(title: title,
                                              detail: section.id == "saved" || model.indexRemaining == 0
                                                ? nil : "Checking \(model.indexRemaining) playlists…")
                            }
                            ForEach(Array(section.rows.enumerated()), id: \.element.id) { local, playlist in
                                let _ = model.savedIn // re-evaluate rows when saved state changes
                                let index = (offsets[section.id] ?? 0) + local
                                PlaylistRow(playlist: playlist,
                                            selected: index == vm.selection,
                                            saved: model.savedIn.contains(playlist.id),
                                            suggested: playlist.id == suggested,
                                            needsReauth: playlist.isLiked && model.needsReauth)
                                    .id(rowID(section.id, playlist.id))
                                    .onTapGesture { vm.toggle(playlist, keepOpen: false) }
                                    .onHover { if $0, vm.mouseHasMoved { vm.selection = index } }
                            }
                        }
                        if sections.count == 1, sections[0].title == nil, model.indexRemaining > 0,
                           vm.query.isEmpty {
                            SectionHeader(title: "", detail: "Checking \(model.indexRemaining) playlists for this song…")
                        }
                    }
                    .padding(8)
                }
                .onChange(of: vm.selection) { _, new in
                    var i = new
                    for section in sections {
                        if i < section.rows.count {
                            proxy.scrollTo(rowID(section.id, section.rows[i].id))
                            return
                        }
                        i -= section.rows.count
                    }
                }
            }

            footer
        }
        .frame(width: 560, height: 440)
        .background(VisualEffect(material: .popover))
        .overlay(alignment: .bottom) { statusBanner }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .ignoresSafeArea()
        .onAppear { searchFocused = true }
        .onChange(of: vm.focusToken) { _, _ in searchFocused = true }
    }

    private func rowID(_ section: String, _ playlist: String) -> String { "\(section)/\(playlist)" }

    @ViewBuilder
    private var nowPlayingHeader: some View {
        HStack(spacing: 12) {
            switch model.nowPlaying {
            case .playing(let track):
                Artwork(url: track.artURL, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Text(track.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !model.genres.isEmpty {
                        GenreChips(genres: model.genres)
                            .padding(.top, 3)
                            .transition(.opacity.combined(with: .offset(y: 3)))
                    }
                }
                .animation(.easeOut(duration: 0.25), value: model.genres)
                Spacer(minLength: 0)
                if !track.isPlaying {
                    Text("Paused")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            case .loading:
                ProgressView().controlSize(.small)
                Text("Checking what's playing…").foregroundStyle(.secondary)
                Spacer()
            case .nothing:
                Image(systemName: "speaker.slash")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
                    .frame(width: 48, height: 48)
                Text("Nothing is playing in Spotify.")
                    .foregroundStyle(.secondary)
                Spacer()
            case .error(let message):
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 20))
                    .foregroundStyle(.orange)
                    .frame(width: 48, height: 48)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
            }
        }
        .frame(height: 48)
    }

    @ViewBuilder
    private var emptyState: some View {
        Text(model.playlists.isEmpty ? "Loading your playlists…" : "No playlist matches \"\(vm.query)\"")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
    }

    private var footer: some View {
        HStack(spacing: 16) {
            hint("return", "Add or remove")
            hint("command return", "Add and keep open")
            hint("esc", "Close")
            Spacer()
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.quaternary.opacity(0.35))
    }

    private func hint(_ keys: String, _ label: String) -> some View {
        let symbol = keys
            .replacingOccurrences(of: "command ", with: "⌘")
            .replacingOccurrences(of: "return", with: "↩")
            .replacingOccurrences(of: "esc", with: "esc")
        return HStack(spacing: 5) {
            Text(symbol)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary.opacity(0.5)))
            Text(label)
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        switch vm.status {
        case .idle:
            EmptyView()
        case .working(let text):
            banner(icon: "ellipsis.circle", text: text, tint: .secondary)
        case .added(let name):
            banner(icon: "checkmark.circle.fill", text: "Added to \(name)", tint: Brand.blue)
        case .removed(let name):
            banner(icon: "minus.circle.fill", text: "Removed from \(name)  ·  ⌘Z to undo", tint: .secondary)
        case .undone(let text):
            banner(icon: "arrow.uturn.backward.circle.fill", text: text, tint: Brand.blue)
        case .failed(let message):
            banner(icon: "exclamationmark.circle.fill", text: message, tint: .orange)
        }
    }

    private func banner(icon: String, text: String, tint: some ShapeStyle) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).lineLimit(2)
        }
        .font(.system(size: 14, weight: .medium))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        .padding(.bottom, 52)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Small genre labels under the artist, e.g. "dream pop · shoegaze".
private struct GenreChips: View {
    let genres: [String]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(genres, id: \.self) { genre in
                Text(genre)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.quaternary))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct SectionHeader: View {
    let title: String
    let detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if !title.isEmpty {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

private struct PlaylistRow: View {
    let playlist: PlaylistInfo
    let selected: Bool
    let saved: Bool
    let suggested: Bool
    let needsReauth: Bool

    var body: some View {
        HStack(spacing: 12) {
            if playlist.isLiked {
                LikedArtwork(size: 36, inverted: selected)
            } else {
                Artwork(url: playlist.imageURL, size: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(selected ? .white.opacity(0.8) : .secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if suggested {
                Label("Suggested", systemImage: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(selected ? Color.white.opacity(0.22) : Brand.blue))
                    .foregroundStyle(Color.white)
            }
            TickCircle(saved: saved, selected: selected)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .foregroundStyle(selected ? .white : .primary)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? Brand.blue : .clear))
        .contentShape(Rectangle())
    }

    private var subtitle: String? {
        if needsReauth { return "Sign in again in Settings to use" }
        if let total = playlist.total { return "\(total.formatted()) songs" }
        return nil
    }
}

/// Spotify-style status circle: filled tick when the song is already in the
/// playlist, an empty ring when it isn't.
private struct TickCircle: View {
    let saved: Bool
    let selected: Bool

    var body: some View {
        ZStack {
            if saved {
                Circle().fill(selected ? Color.white : Brand.blue)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(selected ? Brand.blue : Color.white)
            } else {
                Circle().strokeBorder(selected ? Color.white.opacity(0.9) : Color.secondary.opacity(0.6),
                                      lineWidth: 1.5)
            }
        }
        .frame(width: 22, height: 22)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: saved)
        .accessibilityLabel(saved ? "Already in this playlist" : "Not in this playlist")
    }
}

/// Liked Songs tile in Tunepie's colours (not Spotify's).
struct LikedArtwork: View {
    let size: CGFloat
    var inverted = false

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.16, style: .continuous)
            .fill(inverted ? Brand.cream : Brand.blue)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: "heart.fill")
                    .font(.system(size: size * 0.42))
                    .foregroundStyle(inverted ? Brand.blue : Brand.cream)
            )
    }
}
