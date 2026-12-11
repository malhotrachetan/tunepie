import AppKit
import SwiftUI

/// Floating Spotlight-style panel. Non-activating, so the app you were in
/// keeps focus underneath, but the panel still takes typing.
final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PickerViewModel: ObservableObject {
    enum Status: Equatable {
        case idle
        case working(String)
        case added(String)
        case removed(String)
        case undone(String)
        case failed(String)
    }

    struct Section: Identifiable {
        let id: String
        let title: String?
        let rows: [PlaylistInfo]
    }

    @Published var query = "" {
        didSet { if query.isEmpty { defaultSelection() } else { selection = 0 } }
    }
    @Published var selection = 0
    @Published var status: Status = .idle
    @Published var focusToken = UUID()
    /// The panel opens under the pointer; only follow hover once it moves.
    private var mouseAtOpen = NSEvent.mouseLocation
    var mouseHasMoved: Bool {
        let now = NSEvent.mouseLocation
        return abs(now.x - mouseAtOpen.x) + abs(now.y - mouseAtOpen.y) > 2
    }

    let model: AppModel
    var close: () -> Void = {}

    init(model: AppModel) { self.model = model }

    /// With no search: "Saved in" (already has the song) then "Add to".
    /// While searching: one list, with checks on the saved ones.
    var sections: [Section] {
        let ranked = model.ranked(matching: query)
        guard query.trimmingCharacters(in: .whitespaces).isEmpty else {
            return [Section(id: "results", title: nil, rows: ranked)]
        }
        let saved = ranked.filter { model.savedIn.contains($0.id) }
        let rest = ranked.filter { !model.savedIn.contains($0.id) }
        var result: [Section] = []
        if !saved.isEmpty { result.append(Section(id: "saved", title: "Saved in", rows: saved)) }
        result.append(Section(id: "add", title: saved.isEmpty ? nil : "Add to", rows: rest))
        return result
    }

    /// Flat order used for keyboard selection.
    var results: [PlaylistInfo] { sections.flatMap(\.rows) }

    /// Start on the first playlist that doesn't have the song yet.
    func defaultSelection() {
        let list = results
        selection = list.firstIndex { !model.savedIn.contains($0.id) } ?? 0
    }

    func reset() {
        query = ""
        mouseAtOpen = NSEvent.mouseLocation
        defaultSelection()
        status = .idle
        focusToken = UUID()
    }

    func move(_ delta: Int) {
        let count = results.count
        guard count > 0 else { return }
        selection = min(max(selection + delta, 0), count - 1)
    }

    func commit(keepOpen: Bool) {
        let list = results
        guard list.indices.contains(selection) else { return }
        toggle(list[selection], keepOpen: keepOpen)
    }

    /// Like Spotify: adds the song if it isn't there, removes it if it is.
    func toggle(_ playlist: PlaylistInfo, keepOpen: Bool) {
        if model.savedIn.contains(playlist.id) {
            remove(from: playlist)
        } else {
            add(to: playlist, keepOpen: keepOpen)
        }
    }

    private struct Change {
        let track: NowPlaying
        let playlist: PlaylistInfo
        let wasAdd: Bool
    }
    private var lastChange: Change?

    func add(to playlist: PlaylistInfo, keepOpen: Bool) {
        if case .working = status { return }
        guard case .playing(let track) = model.nowPlaying else {
            status = .failed("Nothing is playing in Spotify right now.")
            return
        }
        status = .working("Adding to \(playlist.name)…")
        Task {
            do {
                try await model.add(track, to: playlist)
                lastChange = Change(track: track, playlist: playlist, wasAdd: true)
                keepSelection(on: playlist)
                status = .added(playlist.name)
                try? await Task.sleep(for: .milliseconds(keepOpen ? 1200 : 650))
                if keepOpen {
                    if status == .added(playlist.name) { status = .idle }
                } else {
                    close()
                }
            } catch {
                status = .failed(error.localizedDescription)
            }
        }
    }

    /// Removing keeps the panel open, so the undo hint stays visible.
    func remove(from playlist: PlaylistInfo) {
        if case .working = status { return }
        guard case .playing(let track) = model.nowPlaying else { return }
        status = .working("Removing from \(playlist.name)…")
        Task {
            do {
                try await model.remove(track, from: playlist)
                lastChange = Change(track: track, playlist: playlist, wasAdd: false)
                keepSelection(on: playlist)
                status = .removed(playlist.name)
                try? await Task.sleep(for: .seconds(4))
                if status == .removed(playlist.name) { status = .idle }
            } catch {
                status = .failed(error.localizedDescription)
            }
        }
    }

    /// ⌘Z reverses the last add or remove made in this panel.
    func undo() {
        guard let change = lastChange else { return }
        if case .working = status { return }
        lastChange = nil
        status = .working(change.wasAdd ? "Undoing…" : "Putting it back…")
        Task {
            do {
                if change.wasAdd {
                    try await model.remove(change.track, from: change.playlist)
                    status = .undone("Removed from \(change.playlist.name) again")
                } else {
                    try await model.add(change.track, to: change.playlist)
                    status = .undone("Back in \(change.playlist.name)")
                }
                keepSelection(on: change.playlist)
                try? await Task.sleep(for: .milliseconds(1500))
                if case .undone = status { status = .idle }
            } catch {
                status = .failed(error.localizedDescription)
            }
        }
    }

    /// The row jumps between sections after a toggle; keep it highlighted.
    private func keepSelection(on playlist: PlaylistInfo) {
        if let i = results.firstIndex(where: { $0.id == playlist.id }) { selection = i }
    }
}

@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    private let panel: PickerPanel
    private let viewModel: PickerViewModel
    private let model: AppModel
    private var keyMonitor: Any?

    init(model: AppModel) {
        self.model = model
        viewModel = PickerViewModel(model: model)
        panel = PickerPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 440),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        super.init()
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.delegate = self
        let host = NSHostingView(rootView: PickerView(vm: viewModel, model: model))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 560, height: 440)
        panel.contentView = host
        viewModel.close = { [weak self] in self?.hide() }
    }

    var isVisible: Bool { panel.isVisible }

    func toggle() { isVisible ? hide() : show() }

    func show() {
        viewModel.reset()
        if let until = SpotifyAPI.blockedUntil {
            viewModel.status = .failed(SpotifyError.rateLimited(until: until).localizedDescription)
        }
        position()
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        installKeyMonitor()
        // `--demo --demo-remove` removes from the first saved playlist, to preview that state.
        if model.isDemo, ProcessInfo.processInfo.arguments.contains("--demo-remove") {
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                if let first = viewModel.results.first { viewModel.toggle(first, keepOpen: true) }
            }
        }
        Task {
            let before = viewModel.selection
            async let playing: Void = model.refreshNowPlaying()
            async let lists: Void = model.refreshPlaylists()
            _ = await (playing, lists)
            // Re-pick the first "Add to" row once we know where the song is saved,
            // unless the user already moved or typed.
            if viewModel.query.isEmpty, viewModel.selection == before { viewModel.defaultSelection() }
        }
    }

    func hide() {
        removeKeyMonitor()
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        if !model.isDemo { hide() } // demo stays up for screenshots
    }

    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        let x = visible.midX - size.width / 2
        let y = visible.maxY - visible.height * 0.22 - size.height
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: max(visible.minY, y).rounded()))
    }

    /// Arrow keys, Return and Escape are handled here so the search field
    /// never swallows them.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            switch Int(event.keyCode) {
            case 125: self.viewModel.move(1); return nil          // down
            case 126: self.viewModel.move(-1); return nil         // up
            case 53: self.hide(); return nil                       // escape
            case 6 where event.modifierFlags.contains(.command):  // ⌘Z
                self.viewModel.undo()
                return nil
            case 36, 76:                                           // return, enter
                self.viewModel.commit(keepOpen: event.modifierFlags.contains(.command))
                return nil
            default: return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}
