import AppKit
import SwiftUI
import ZaberCore

/// Náhledy právě pořízených snímků v rohu obrazovky.
final class QuickPanels {
    private let model: AppModel
    private var panels: [(id: UUID, panel: NSPanel, screen: CGDirectDisplayID, timer: Task<Void, Never>?)] = []
    static let lifetime: Duration = .seconds(8)
    private static let limit = 4

    init(model: AppModel) { self.model = model }

    var windowIDs: Set<CGWindowID> { Set(panels.map { CGWindowID($0.panel.windowNumber) }) }

    func show(_ item: ShotItem, on screen: NSScreen) {
        while panels.count >= Self.limit { close(panels[0].id) }
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 232, height: 196),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        let view = HoverHost(rootView: QuickCard(model: model, id: item.id) { [weak self] in self?.close(item.id) })
        view.onHover = { [weak self] inside in inside ? self?.pause(item.id) : self?.startTimer(item.id) }
        panel.contentView = view
        panels.append((item.id, panel, screen.displayID, nil))
        layout()
        panel.orderFrontRegardless()
        startTimer(item.id)
    }

    func close(_ id: UUID) {
        guard let index = panels.firstIndex(where: { $0.id == id }) else { return }
        let entry = panels.remove(at: index)
        entry.timer?.cancel()
        entry.panel.orderOut(nil)
        layout()
    }

    private func pause(_ id: UUID) {
        guard let index = panels.firstIndex(where: { $0.id == id }) else { return }
        panels[index].timer?.cancel()
        panels[index].timer = nil
    }

    private func startTimer(_ id: UUID) {
        pause(id)
        guard let index = panels.firstIndex(where: { $0.id == id }) else { return }
        panels[index].timer = Task { [weak self] in
            try? await Task.sleep(for: Self.lifetime)
            if !Task.isCancelled { self?.close(id) }
        }
    }

    /// Každý náhled zůstává na obrazovce, kde vznikl; z odpojené se přesune na hlavní.
    private func layout() {
        var counts: [CGDirectDisplayID: Int] = [:]
        for entry in panels.reversed() {
            guard let screen = NSScreen.screens.first(where: { $0.displayID == entry.screen }) ?? NSScreen.main else { continue }
            let area = screen.visibleFrame, index = counts[screen.displayID, default: 0]
            counts[screen.displayID] = index + 1
            entry.panel.setFrameOrigin(CGPoint(x: area.minX + 20, y: area.minY + 20 + CGFloat(index) * (entry.panel.frame.height + 12)))
        }
    }
}

private final class HoverHost<Content: View>: NSHostingView<Content> {
    var onHover: (Bool) -> Void = { _ in }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Panel nebývá aktivní, proto vlastní sledování místo .onHover.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); onHover(true) }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); onHover(false) }
}

struct QuickCard: View {
    let model: AppModel
    let id: UUID
    let close: () -> Void
    /// Vždy aktuální, snímek se mohl mezitím přejmenovat.
    private var item: ShotItem? { model.items.first { $0.id == id } }

    var body: some View {
        VStack(spacing: 0) {
            Thumbnail(model: model, id: id)
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onDrag { item.map(model.dragProvider) ?? NSItemProvider() }
                .help("Přetáhněte do jiné aplikace")
            HStack(spacing: 6) {
                if item?.duration != nil {
                    Button("Upravit") { if let item { model.openEditor(item) }; close() }.buttonStyle(GlossyButtonStyle())
                } else {
                    Button("Kopírovat") { if let item { Task { if await model.copy(item) { close() } } } }
                        .buttonStyle(GlossyButtonStyle())
                    Button("Upravit") { if let item { model.openEditor(item) }; close() }.buttonStyle(GlassButtonStyle())
                }
                Spacer(minLength: 0)
                Button("Zavřít náhled", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Zavřít náhled, snímek zůstane v knihovně")
            }
            .padding(10)
        }
        .foregroundStyle(.white)
        .background { Atmosphere() }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.edge))
        .frame(width: 232, height: 196)
        .environment(\.colorScheme, .dark)
    }
}
