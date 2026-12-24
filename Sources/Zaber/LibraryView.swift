import SwiftUI
import UniformTypeIdentifiers
import ZaberCore

struct Thumbnail: View {
    let model: AppModel
    let id: UUID
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 2).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.28), radius: 9, y: 5)
            } else if failed {
                Label("Preview missing", systemImage: "photo.badge.exclamationmark").font(.caption).foregroundStyle(.white.opacity(0.75))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: model.thumbnailVersions[id, default: 0]) {
            let url = model.store.thumbnailURL(id)
            let loaded = await Task.detached { try? LibraryStore.loadImage(at: url) }.value
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}

struct LibraryView: View {
    @Bindable var model: AppModel
    @State private var renaming: ShotItem?
    @State private var newName = ""
    @State private var sharingItem: ShotItem?
    @State private var isDropTarget = false
    @State private var columns = 1
    @State private var copied: UUID?
    @FocusState private var gridFocused: Bool
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visible: [ShotItem] { model.visibleItems }
    private static let cell: CGFloat = 200, gap: CGFloat = 20, margin: CGFloat = 22

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(model: model)
            VStack(spacing: 0) {
                if showsHeader { header }
                if !model.hasPermission { PermissionBanner(sharing: model.sharing) }
                if !model.damaged.isEmpty { damagedBanner }
                if let notice = model.notice { noticeBanner(notice) }
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    undoBar
                    MainButton(model: model)
                }
                .padding(.bottom, MainButton.margin)
            }
            if model.showsDetail, showsGrid {
                DetailView(model: model)
                    .frame(width: 248).frame(maxHeight: .infinity)
                    .glass(14)
                    .padding([.trailing, .bottom], 14).padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .overlay(alignment: .top) {
            // The title belongs in the window bar, as in other apps.
            Text(model.section == .all ? L("Library") : "").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                .frame(height: 28).padding(.leading, SidebarView.width).ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        }
        .background { Atmosphere(mood: model.section.mood).id(model.section).transition(.opacity) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.section)
        .overlay {
            if isDropTarget { Rectangle().strokeBorder(Palette.light, lineWidth: 4).ignoresSafeArea().allowsHitTesting(false) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            Task { await model.importFiles(urls) }
            return !urls.isEmpty
        } isTargeted: { isDropTarget = $0 }
        .background {
            // Shortcuts without a visible button.
            Button("Search") { model.section = .all; Task { searchFocused = true } }.keyboardShortcut("f").hidden()
        }
        .alert("Rename Screenshot", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { item in
            TextField("Name", text: $newName)
            Button("Rename") { Task { await model.rename(item, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $sharingItem) { ShareSheet(model: model, item: $0) }
        .tint(Palette.action)
        .onAppear { gridFocused = true }
    }

    private var showsHeader: Bool { model.section == .all && !model.items.isEmpty }
    private var showsGrid: Bool { model.section == .all && !visible.isEmpty }

    private var header: some View {
        HStack(spacing: 4) {
            ForEach(model.usedFilters) { filter in
                let selected = model.filter == filter
                Button(filter.title) { model.filter = filter }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background { if selected { Color.clear.glass(9) } }
                    .contentShape(Rectangle())
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 8)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.75))
                TextField("Search", text: $model.query, prompt: Text("Search").foregroundStyle(.white.opacity(0.75)))
                    .textFieldStyle(.plain).focused($searchFocused)
                    .onExitCommand { model.query = ""; gridFocused = true }
                if !model.query.isEmpty {
                    Button("Clear Search", systemImage: "xmark.circle.fill") { model.query = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding(.horizontal, 10).frame(minWidth: 90, idealWidth: 180, maxWidth: 180).frame(height: 30).glass(9)
            .help("Search names, tags and text (⌘F)")
            iconButton(L("Import images"), "plus", help: L("Choose images from disk (⌘O)")) { model.importImages() }
            iconButton(L("Details"), "info.circle", help: L("Show or hide details (⌘I)")) { model.showsDetail.toggle() }
                .keyboardShortcut("i")
        }
        .padding(.horizontal, Self.margin).padding(.top, 14).padding(.bottom, 2)
    }

    private func iconButton(_ title: String, _ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action).labelStyle(.iconOnly).buttonStyle(.plain)
            .font(.system(size: 15)).foregroundStyle(.white.opacity(0.85)).frame(width: 32, height: 30).contentShape(Rectangle()).help(help)
    }

    @ViewBuilder private var content: some View {
        switch model.section {
        case .home: HomeView(model: model)
        case .recording: RecordingView(model: model)
        case .web: WebView(model: model)
        case .all:
            if !model.isLoaded {
                Color.clear
            } else if !visible.isEmpty {
                grid
            } else if model.query.isEmpty {
                StageView(art: "all", title: L("Nothing here yet"), detail: L("Everything you capture or record appears here. You can also drag images in."), isBrief: true, hasButton: false) {
                    Button("Import Images…") { model.importImages() }.buttonStyle(GlassButtonStyle())
                }
            } else {
                StageView(art: "all", title: L("No results"), detail: L("“\(model.query)” isn't in any name, tag or text."), isBrief: true, hasButton: false) {
                    Button("Clear Search") { model.query = ""; model.filter = .all }.buttonStyle(GlassButtonStyle())
                }
            }
        }
    }

    private var grid: some View {
        GeometryReader { proxy in
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.cell), spacing: Self.gap)], spacing: 22) {
                        ForEach(visible) { item in cell(item).id(item.id) }
                    }
                    .padding(Self.margin)
                }
                .focusable()
                .focused($gridFocused)
                .focusEffectDisabled()
                .onKeyPress(.leftArrow) { move(-1, scroller) }
                .onKeyPress(.rightArrow) { move(1, scroller) }
                .onKeyPress(.upArrow) { move(-columns, scroller) }
                .onKeyPress(.downArrow) { move(columns, scroller) }
                .onKeyPress(.return) { withSelected { model.openEditor($0) } }
                .onKeyPress(.delete) { withSelected { item in Task { await model.moveToTrash(item) } } }
            }
            .onChange(of: proxy.size.width, initial: true) { _, width in
                columns = max(1, Int((width - 2 * Self.margin + Self.gap) / (Self.cell + Self.gap)))
            }
        }
    }

    private func cell(_ item: ShotItem) -> some View {
        let selected = model.selection == item.id
        return VStack(spacing: 8) {
            Thumbnail(model: model, id: item.id)
                .overlay(alignment: .bottomTrailing) {
                    if let duration = item.duration {
                        Text(Wording.time(duration)).font(.caption.weight(.medium)).monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.65), in: Capsule()).padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if model.sharing.share(for: item.id) != nil {
                        Image(systemName: "link").font(.system(size: 11, weight: .bold)).frame(width: 24, height: 24).background(Mood.color(LibrarySection.all.mood.action), in: Circle()).padding(4).help("Shared with a link")
                    }
                }
                .aspectRatio(3 / 2, contentMode: .fit)
            Text(copied == item.id ? L("Copied") : item.name).font(.callout).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.white.opacity(selected ? 1 : 0.85))
        }
        .padding(10)
        .background { if selected { Color.clear.glass(14, lit: true) } }
        .contentShape(Rectangle())
        .help(item.name)
        .onTapGesture(count: 2) { model.selection = item.id; model.openEditor(item) }
        .simultaneousGesture(TapGesture().onEnded { model.selection = item.id; gridFocused = true })
        .onDrag { model.dragProvider(item) }
        .contextMenu {
            Button("Edit") { model.openEditor(item) }
            if item.duration == nil {
                Button("Copy") { copy(item) }
                Button("Animate…") { model.animate(item) }
            }
            Button(model.sharing.share(for: item.id) == nil ? L("Share…") : L("Edit Sharing…")) { sharingItem = item }
            Button("Rename…") { newName = item.name; renaming = item }
            Button("Show Original in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.duration == nil ? model.store.originalURL(item.id) : model.store.movieURL(item.id)]) }
            Divider()
            Button("Move to Trash", role: .destructive) { Task { await model.moveToTrash(item) } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((item.duration == nil ? L("Screenshot \(item.name)") : L("Recording \(item.name)")) + (model.sharing.share(for: item.id) == nil ? "" : L(", shared")))
        .accessibilityAction(named: "Share") { sharingItem = item }
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.openEditor(item) }
        .accessibilityAction(named: "Copy") { copy(item) }
        .accessibilityAction(named: "Move to Trash") { Task { await model.moveToTrash(item) } }
    }

    private func copy(_ item: ShotItem) {
        Task {
            guard await model.copy(item) else { return }
            copied = item.id
            try? await Task.sleep(for: .seconds(1.5))
            if copied == item.id { copied = nil }
        }
    }

    private func withSelected(_ action: (ShotItem) -> Void) -> KeyPress.Result {
        guard let item = visible.first(where: { $0.id == model.selection }) else { return .ignored }
        action(item)
        return .handled
    }

    private func move(_ offset: Int, _ scroller: ScrollViewProxy) -> KeyPress.Result {
        let items = visible
        guard !items.isEmpty else { return .ignored }
        let target: Int
        if let current = items.firstIndex(where: { $0.id == model.selection }) {
            target = current + offset
            guard items.indices.contains(target) else { return .handled }
        } else {
            target = 0
        }
        model.selection = items[target].id
        scroller.scrollTo(items[target].id)
        return .handled
    }

    @ViewBuilder private var undoBar: some View {
        if let trashed = model.trashed {
            HStack(spacing: 12) {
                Text("“\(trashed.item.name)” is in the Trash.").lineLimit(1).truncationMode(.middle)
                Button("Put Back") { Task { await model.restoreTrashed() } }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Mood.color(model.section.mood.deep), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.edge))
            .task(id: trashed.item.id) {
                try? await Task.sleep(for: .seconds(8))
                if !Task.isCancelled { model.forgetTrashed() }
            }
        }
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack {
            Text(text)
            Spacer()
            Button("Close") { model.notice = nil }.buttonStyle(GlassButtonStyle())
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glass(14)
        .padding(.horizontal, 20).padding(.top, 6)
    }

    private var damagedBanner: some View {
        HStack {
            Label("\(Wording.snapshots(model.damaged.count)) couldn't be read. The rest are fine.", systemImage: "exclamationmark.triangle")
            Spacer()
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(model.damaged.map { model.store.root.appending(path: $0) })
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glass(14)
        .padding(.horizontal, 20).padding(.top, 6)
    }
}

struct PermissionBanner: View {
    let sharing: Sharing

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Záběr can't see the screen yet").fontWeight(.semibold)
                Text("Allow screen recording for Záběr in Settings, then open it again. Screenshots stay on this Mac only.")
                    .font(.callout).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Open Settings") { Permission.openSettings() }.buttonStyle(GlossyButtonStyle())
            Button("Reopen") { Permission.relaunch(sharing) }.buttonStyle(GlassButtonStyle())
        }
        .foregroundStyle(.white)
        .padding(16)
        .glass(14)
        .padding(.horizontal, 20).padding(.top, 6)
    }
}

enum Permission {
    static func openSettings() {
        // The first request adds the app to the list in Settings.
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    static func relaunch(_ sharing: Sharing) {
        // The new instance needs the same port, otherwise earlier links would stop working.
        sharing.stop()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            let opened = error == nil
            Task { @MainActor in if opened { NSApp.terminate(nil) } else { await sharing.resume() } }
        }
    }
}
