import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers
import ZaberCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = AppModel(root: AppModel.defaultRoot)
    private lazy var quickPanels = QuickPanels(model: model)
    private lazy var libraryWindow: LibraryWindow = {
        let window = LibraryWindow(model: model)
        window.delegate = self
        return window
    }()
    private lazy var settingsWindow = SettingsWindow(model: model)
    private var editors: [UUID: EditorWindow] = [:]
    private var movies: [UUID: MovieWindow] = [:]
    private var opening: Set<UUID> = []
    /// Closed editors that are still saving.
    private var closing: [EditorModel] = []
    private var closingMovies: [MovieModel] = []
    private var statusItem: NSStatusItem?
    private var isCapturing = false
    private lazy var recording = RecordingController(model: model)

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.openEditor = { [weak self] item in self?.openEditor(item) }
        model.closeEditor = { [weak self] id in
            self?.quickPanels.close(id)
            if let window = self?.movies[id] { window.model.discard(); window.close() }
            guard let window = self?.editors[id] else { return }
            window.model.discard()
            window.close()
        }
        model.animate = { [weak self] item in self?.openMovie(item) }
        model.renamed = { [weak self] item in self?.editors[item.id]?.renamed(item); self?.movies[item.id]?.renamed(item) }
        model.capture = { [weak self] kind in self?.capture(kind, fromLibrary: true) }
        model.reportError = { [weak self] title, error in self?.report(title, error) }
        model.asksToDiscard = { [weak self] error in
            self?.ask(L("The unfinished recording couldn't be recovered"), L("\(error.localizedDescription) If you keep it, Záběr will try again the next time it opens."),
                      keep: L("Keep"), discard: L("Move to Trash")) ?? false
        }
        model.hasPermission = Capture.hasPermission
        model.section = .home
        model.openSettings = { [weak self] in self?.showSettings(nil) }
        model.importImages = { [weak self] in self?.importImages(nil) }
        model.registerHotKey = { [weak self] kind, shortcut in self?.register(kind, shortcut) ?? false }
        model.suspendHotKeys = { [weak self] suspended in
            guard let self else { return }
            for kind in CaptureKind.allCases {
                if suspended { HotKeys.unregister(id: Self.hotKeyID(kind)) } else { _ = register(kind, model.shortcut(kind)) }
            }
        }
        model.shortcutsChanged = { [weak self] in self?.rebuildMenus() }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        rebuildMenus()
        registerHotKeys()
        showLibrary(nil)
        recording.hiddenWindows = { [weak self] in self?.quickPanels.windowIDs ?? [] }
        recording.onStateChange = { [weak self] in
            guard let self else { return }
            rebuildMenus()
            // The window has to come back even after an error.
            if !recording.isActive { restoreLibrary() }
        }
        recording.onFinished = { [weak self] item, screen in
            guard let self else { return }
            restoreLibrary()
            if let screen = screen ?? NSScreen.main { quickPanels.show(item, on: screen) }
        }
        Task {
            await model.sharing.resume()
            await model.recoverRecordings()
            await model.reload()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showLibrary(nil) }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if movies.values.contains(where: { $0.model.exportProgress != nil }), !discardsExport() { return .terminateCancel }
        guard !editors.isEmpty || !closing.isEmpty || !movies.isEmpty || !closingMovies.isEmpty || recording.isActive else { return .terminateNow }
        Task {
            await recording.finish()
            for window in editors.values {
                window.canvas.commitText()
                await window.model.flush()
            }
            for editor in closing { await editor.flush() }
            for movie in movies.values.map(\.model) + closingMovies { await movie.flush() }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        (sender as? MovieWindow)?.model.exportProgress == nil || discardsExport()
    }

    private func discardsExport() -> Bool {
        ask(L("The video is still being saved"), L("If you quit now, the file won't be created."), keep: L("Keep Saving"), discard: L("Discard Video"))
    }

    // MARK: Windows

    @objc private func showLibrary(_ sender: Any?) {
        NSApp.setActivationPolicy(.regular)
        libraryWindow.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard notification.object as? NSWindow === libraryWindow else { return }
        model.hasPermission = Capture.hasPermission
        // The screenshot may have been added or put back from the Trash in the meantime.
        if model.isLoaded { Task { await model.reload() } }
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? EditorWindow {
            window.canvas.commitText()
            editors[window.model.item.id] = nil
            closing.append(window.model)
            Task {
                await window.model.flush()
                closing.removeAll { $0 === window.model }
            }
        }
        if let window = notification.object as? MovieWindow {
            movies[window.model.item.id] = nil
            closingMovies.append(window.model)
            window.model.close()
            Task {
                await window.model.flush()
                closingMovies.removeAll { $0 === window.model }
            }
        }
        // With no windows open, the menu bar icon is enough.
        let closing = notification.object as? NSWindow
        let remaining: [NSWindow] = [libraryWindow, settingsWindow] + Array(editors.values) + Array(movies.values)
        if !remaining.contains(where: { $0 !== closing && ($0.isVisible || $0.isMiniaturized) }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func openMovie(_ item: ShotItem) {
        if let window = movies[item.id] {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        guard opening.insert(item.id).inserted else { return }
        Task { [model] in
            defer { opening.remove(item.id) }
            do {
                let source = try await model.store.movieSource(item)
                var project = try await model.store.movie(item.id)
                if project == nil {
                    // An animated screenshot starts with its own style and a short motion.
                    project = MovieProject(duration: item.duration ?? 6, style: try await model.store.document(item.id).style)
                    if item.duration == nil { project?.motion = .float }
                }
                let item = model.items.first { $0.id == item.id } ?? item
                let movie = MovieModel(item: item, source: source, project: project!, store: model.store)
                movie.reportError = model.reportError
                movie.onSaved = { model.thumbnailChanged(item.id) }
                let window = MovieWindow(model: movie, app: model)
                window.delegate = self
                movies[item.id] = window
                NSApp.setActivationPolicy(.regular)
                window.makeKeyAndOrderFront(nil)
                NSApp.activate()
            } catch {
                report(L("The recording couldn't be opened"), error)
            }
        }
    }

    /// An open video editor has to pick up screenshot edits, new blurs above all.
    private func refreshMovie(_ item: ShotItem) {
        guard let movie = movies[item.id]?.model else { return }
        Task {
            do { movie.replace(try await model.store.movieSource(item)) } catch { report(L("The screenshot edits couldn't be carried over to the video"), error) }
        }
    }

    private func openEditor(_ item: ShotItem) {
        guard item.duration == nil else { return openMovie(item) }
        if let window = editors[item.id] {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        guard opening.insert(item.id).inserted else { return }
        Task { [self, model] in
            defer { opening.remove(item.id) }
            do {
                let image = try await model.store.image(item.id)
                let document = try await model.store.document(item.id)
                // The name may have changed in the meantime.
                let item = model.items.first { $0.id == item.id } ?? item
                let editor = EditorModel(item: item, image: image, document: document, store: model.store)
                editor.reportError = model.reportError
                editor.onSaved = { [weak self] in
                    model.thumbnailChanged(item.id)
                    self?.refreshMovie(item)
                }
                let window = EditorWindow(model: editor, app: model)
                window.delegate = self
                editors[item.id] = window
                NSApp.setActivationPolicy(.regular)
                window.makeKeyAndOrderFront(nil)
                NSApp.activate()
            } catch {
                report(L("The screenshot couldn't be opened"), error)
            }
        }
    }

    private func report(_ title: String, _ error: any Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: L("Close"))
        NSApp.activate()
        alert.runModal()
    }

    /// - Returns: `true` when the user chose to discard.
    private func ask(_ title: String, _ text: String, keep: String, discard: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: keep)
        alert.addButton(withTitle: discard).hasDestructiveAction = true
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    // MARK: Capturing

    @objc private func captureArea(_ sender: Any?) { capture(.area) }
    @objc private func captureWindow(_ sender: Any?) { capture(.window) }
    @objc private func captureScreen(_ sender: Any?) { capture(.screen) }
    @objc private func captureScroll(_ sender: Any?) { capture(.scroll) }
    @objc private func toggleRecording(_ sender: Any?) { capture(.recording) }

    /// Otherwise the library the capture was started from would be in the picture.
    private var libraryWasOpen = false

    private func hideLibrary() async {
        guard libraryWindow.isVisible else { return }
        libraryWasOpen = true
        libraryWindow.orderOut(nil)
        try? await Task.sleep(for: .milliseconds(250))
    }

    private func restoreLibrary() {
        guard libraryWasOpen else { return }
        libraryWasOpen = false
        libraryWindow.orderFront(nil)
    }

    private func capture(_ kind: CaptureKind, fromLibrary: Bool = false) {
        if kind == .recording, recording.isActive { Task { await recording.toggle() }; return }
        guard !isCapturing, !recording.isActive else { return }
        guard Capture.hasPermission else {
            CGRequestScreenCaptureAccess()
            model.hasPermission = false
            showLibrary(nil)
            return
        }
        isCapturing = true
        Task {
            defer { isCapturing = false; if !recording.isActive { restoreLibrary() } }
            if fromLibrary { await hideLibrary() }
            if kind == .recording { return await recording.toggle() }
            do {
                let screen = NSScreen.underMouse ?? NSScreen.screens.first
                guard let screen else { throw CaptureError.noDisplay }
                let hidden = quickPanels.windowIDs
                var item: ShotItem?
                if kind == .scroll {
                    let shots = try await Capture.displays(NSScreen.screens, excluding: hidden)
                    guard case .area(_, _, let rect, let id) = await SelectionOverlay(shots: shots, windows: [], mode: .area).run(),
                          let target = NSScreen.screens.first(where: { $0.displayID == id }),
                          let result = try await ScrollCapture().run(area: rect, screen: target, hidden: hidden) else { return }
                    if let item = await model.add(result.image, source: .scroll, scale: result.scale) { quickPanels.show(item, on: target) }
                    if result.isLost { model.notice = L("The end of the long page couldn't be joined reliably, so it's missing from the screenshot. Try scrolling more slowly.") }
                    return
                }
                if kind == .screen {
                    guard let shot = try await Capture.displays([screen], excluding: hidden).first else { return }
                    item = await model.add(shot.image, source: .screen, scale: shot.scale)
                } else {
                    let windows = Capture.windows()
                    let shots = try await Capture.displays(NSScreen.screens, excluding: hidden)
                    let overlay = SelectionOverlay(shots: shots, windows: windows, mode: kind == .area ? .area : .window)
                    switch await overlay.run() {
                    case .cancelled:
                        return
                    case .area(let image, let scale, _, _):
                        item = await model.add(image, source: .area, scale: scale)
                    case .window(let target):
                        let result = try await Capture.window(target.id)
                        item = await model.add(result.image, name: target.title.isEmpty ? nil : target.title, source: .window, scale: result.scale)
                    }
                }
                if let item { quickPanels.show(item, on: screen) }
            } catch {
                report(L("The screenshot couldn't be taken"), error)
            }
        }
    }

    private static func hotKeyID(_ kind: CaptureKind) -> UInt32 {
        switch kind {
        case .area: 1
        case .window: 2
        case .screen: 3
        case .scroll: 4
        case .recording: 5
        }
    }

    private func register(_ kind: CaptureKind, _ shortcut: Shortcut) -> Bool {
        HotKeys.register(id: Self.hotKeyID(kind), shortcut: shortcut) { [weak self] in self?.capture(kind) }
    }

    private func registerHotKeys() {
        let taken = CaptureKind.allCases.filter { !register($0, model.shortcut($0)) }
        guard !taken.isEmpty else { return }
        struct Taken: LocalizedError {
            let labels: String
            var errorDescription: String? { L("macOS or another app is using it: \(labels). You can choose a different shortcut in Settings, or capture from the menu bar icon.") }
        }
        let labels = taken.map { model.shortcut($0).label }.joined(separator: ", ")
        Task { report(L("A shortcut isn't available"), Taken(labels: labels)) }
    }

    // MARK: Menus

    @objc private func importImages(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.prompt = L("Import")
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        showLibrary(nil)
        Task { await model.importFiles(panel.urls) }
    }

    private func captureItems() -> [NSMenuItem] {
        CaptureKind.allCases.map { kind in
            let action = switch kind {
            case .area: #selector(captureArea)
            case .window: #selector(captureWindow)
            case .screen: #selector(captureScreen)
            case .scroll: #selector(captureScroll)
            case .recording: #selector(toggleRecording)
            }
            let shortcut = model.shortcut(kind)
            let item = NSMenuItem(title: kind == .recording ? (recording.isActive ? L("Stop Recording") : L("Start Recording")) : kind.title, action: action, keyEquivalent: shortcut.key.lowercased())
            item.keyEquivalentModifierMask = shortcut.flags
            item.target = self
            return item
        }
    }

    @objc private func showSettings(_ sender: Any?) {
        NSApp.setActivationPolicy(.regular)
        settingsWindow.delegate = self
        settingsWindow.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func rebuildMenus() {
        NSApp.mainMenu = makeMainMenu()
        updateStatusItem()
    }

    private func updateStatusItem() {
        guard let status = statusItem else { return }
        let image = recording.isActive ? NSImage(systemSymbolName: "record.circle", accessibilityDescription: L("Záběr is recording"))
            : NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "Záběr")
        image?.isTemplate = true
        status.button?.image = image
        let menu = NSMenu()
        captureItems().forEach(menu.addItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Open Library"), action: #selector(showLibrary), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("Import Images…"), action: #selector(importImages), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("Settings…"), action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Quit Záběr"), action: #selector(NSApplication.terminate), keyEquivalent: "q")
        status.menu = menu
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ build: (NSMenu) -> Void) {
            let menu = NSMenu(title: title)
            build(menu)
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        add("Záběr") {
            $0.addItem(withTitle: L("About Záběr"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
            $0.addItem(.separator())
            $0.addItem(withTitle: L("Settings…"), action: #selector(showSettings), keyEquivalent: ",").target = self
            $0.addItem(.separator())
            $0.addItem(withTitle: L("Hide Záběr"), action: #selector(NSApplication.hide), keyEquivalent: "h")
            $0.addItem(withTitle: L("Quit Záběr"), action: #selector(NSApplication.terminate), keyEquivalent: "q")
        }
        add(L("File")) { menu in
            captureItems().forEach(menu.addItem)
            menu.addItem(.separator())
            menu.addItem(withTitle: L("Import Images…"), action: #selector(importImages), keyEquivalent: "o").target = self
            menu.addItem(withTitle: L("Save As…"), action: #selector(EditorWindow.saveDocumentAs), keyEquivalent: "s")
            menu.addItem(.separator())
            menu.addItem(withTitle: L("Close Window"), action: #selector(NSWindow.performClose), keyEquivalent: "w")
        }
        add(String(localized: "menu.edit", defaultValue: "Edit")) {
            $0.addItem(withTitle: L("Undo"), action: #selector(EditorWindow.undo), keyEquivalent: "z")
            $0.addItem(withTitle: L("Redo"), action: #selector(EditorWindow.redo), keyEquivalent: "Z")
            $0.addItem(.separator())
            $0.addItem(withTitle: L("Cut"), action: #selector(NSText.cut), keyEquivalent: "x")
            $0.addItem(withTitle: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
            $0.addItem(withTitle: L("Paste"), action: #selector(NSText.paste), keyEquivalent: "v")
            $0.addItem(withTitle: L("Delete"), action: #selector(NSText.delete), keyEquivalent: "")
            $0.addItem(withTitle: L("Select All"), action: #selector(NSText.selectAll), keyEquivalent: "a")
        }
        add(L("View")) { menu in
            menu.addItem(withTitle: L("Zoom In"), action: #selector(EditorWindow.zoomIn), keyEquivalent: "+")
            // On an English keyboard plus needs Shift, so ⌘= does the same thing.
            let plain = menu.addItem(withTitle: L("Zoom In"), action: #selector(EditorWindow.zoomIn), keyEquivalent: "=")
            plain.isHidden = true
            plain.allowsKeyEquivalentWhenHidden = true
            menu.addItem(withTitle: L("Zoom Out"), action: #selector(EditorWindow.zoomOut), keyEquivalent: "-")
            menu.addItem(.separator())
            menu.addItem(withTitle: L("Zoom to Fit"), action: #selector(EditorWindow.zoomToFit), keyEquivalent: "9")
            menu.addItem(withTitle: L("Fit Width"), action: #selector(EditorWindow.zoomToWidth), keyEquivalent: "")
            menu.addItem(withTitle: L("Actual Size"), action: #selector(EditorWindow.zoomToActualSize), keyEquivalent: "")
        }
        add(L("Window")) { menu in
            menu.addItem(withTitle: L("Library"), action: #selector(showLibrary), keyEquivalent: "0").target = self
            menu.addItem(withTitle: L("Minimize"), action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m")
            NSApp.windowsMenu = menu
        }
        return main
    }
}
