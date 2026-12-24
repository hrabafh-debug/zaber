import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import ZaberCore

private struct PlayerHost: NSViewRepresentable {
    let player: AVPlayer

    final class View: NSView {
        let content = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            layer = CALayer(); wantsLayer = true
            content.videoGravity = .resizeAspect
            layer?.addSublayer(content)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            content.frame = bounds
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> View {
        let view = View()
        view.content.player = player
        view.setAccessibilityLabel(L("Video preview"))
        return view
    }

    func updateNSView(_ view: View, context: Context) {}
}

struct MovieView: View {
    @Bindable var model: MovieModel
    let export: (MovieExport.Format, CGFloat) -> Void
    @State var tab = Tab.style

    enum Tab: Hashable { case style, motion, recording }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                PlayerHost(player: model.player)
                    .aspectRatio(model.canvas.width / model.canvas.height, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
                    .onTapGesture { model.toggle() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.leading, 20).padding(.vertical, 12)
                inspector
            }
            controls
            TimelineStrip(model: model)
                .padding(.vertical, 8)
                .glass(16)
                .padding(.horizontal, 14).padding(.bottom, 14)
        }
        .foregroundStyle(.white)
        .background { Atmosphere(mood: LibrarySection.recording.mood, strength: 0.45) }
        .tint(Mood.color(LibrarySection.recording.mood.action))
        .overlay { if let progress = model.exportProgress { exportOverlay(progress) } }
    }

    private var controls: some View {
        HStack(spacing: 6) {
            Button(model.isPlaying ? L("Pause") : L("Play"), systemImage: model.isPlaying ? "pause.fill" : "play.fill") { model.toggle() }
                .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 17)).frame(width: 38, height: 34).glass(10, lit: true)
                .help(model.isPlaying ? L("Pause (Space)") : L("Play (Space)"))
            Text("\(Wording.time(model.time)) / \(Wording.time(model.project.duration))").monospacedDigit().foregroundStyle(.white.opacity(0.85)).padding(.horizontal, 8).fixedSize()
            Spacer(minLength: 4)
            action(L("Split"), "scissors", L("Split the segment at the playhead (S)")) { model.split() }
            action(L("Zoom"), "plus.magnifyingglass", L("Add zoom (Z)")) { model.addZoom() }
            action("Text", "textformat", L("Add text (T)")) { model.addTitle() }
            Button("Delete Selected", systemImage: "trash") { model.deleteSelected() }
                .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle()).disabled(!model.canDelete).opacity(model.canDelete ? 1 : 0.45).help("Delete the selected segment, zoom or text (Delete)")
        }
        .padding(.horizontal, 20).padding(.bottom, 10)
    }

    private func action(_ title: String, _ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }.buttonStyle(GlassButtonStyle()).help(help)
    }

    private func exportOverlay(_ progress: Double) -> some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 14) {
                Text("Saving video").font(.title3.weight(.medium))
                ProgressView(value: progress).frame(width: 240)
                Text(progress.formatted(.percent.precision(.fractionLength(0)).locale(Wording.locale))).monospacedDigit().foregroundStyle(.white.opacity(0.8))
                Button("Cancel") { model.cancelExport() }.buttonStyle(GlassButtonStyle()).keyboardShortcut(.cancelAction)
            }
            .padding(28).background(Mood.color(0x2A0A14), in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Palette.edge))
        }
        .accessibilityAddTraits(.isModal)
    }

    // MARK: Inspector

    private var inspector: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let zoom = model.selectedZoom {
                        zoomPanel(zoom)
                    } else if let title = model.selectedTitle {
                        titlePanel(title)
                    } else {
                        Picker("Video settings", selection: $tab) {
                            Text("Style").tag(Tab.style)
                            Text("Motion").tag(Tab.motion)
                            if !model.isStill { Text("Footage").tag(Tab.recording) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        switch tab {
                        case .style: StyleControls(style: model.project.style) { key, body in model.change(coalescing: key) { body(&$0.style) } }
                        case .motion: motionPanel
                        case .recording: recordingPanel
                        }
                    }
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            VStack(spacing: 8) {
                Text("\(Int(model.canvas.width)) × \(Int(model.canvas.height)) px").font(.caption).monospacedDigit().foregroundStyle(.white.opacity(0.75))
                Button { export(.mp4, 3840) } label: { Text("Save Video…").frame(maxWidth: .infinity) }
                    .buttonStyle(GlossyButtonStyle()).help("Save as MP4 at full size (⌘S)")
                HStack(spacing: 8) {
                    Button { export(.mp4, 1920) } label: { Text("Smaller…").frame(maxWidth: .infinity) }.help("MP4 with the longer side at 1920 px")
                    Button { export(.gif, 960) } label: { Text("GIF…").frame(maxWidth: .infinity) }.help("Animated GIF without sound, longer side 960 px")
                }
                .buttonStyle(GlassButtonStyle())
            }
            .padding(16)
        }
        .frame(width: 252)
        .glass(16)
        .padding([.trailing, .bottom], 14).padding(.top, 6)
    }

    private func back(_ title: String) -> some View {
        HStack {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Done") { model.selection = nil }.buttonStyle(GlassButtonStyle())
        }
    }

    @ViewBuilder private func zoomPanel(_ zoom: Zoom) -> some View {
        back(L("Zoom"))
        LabeledSlider(title: L("Size"), value: zoom.scale, range: 1.2...4, text: String(format: "%.1f×", locale: Wording.locale, zoom.scale)) { value in
            model.updateZoom(zoom.id, coalescing: "size") { $0.scale = value }
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("Position in the picture")
            FocusPad(image: frame(at: zoom.span.start + zoom.span.length / 2), ratio: model.source.size.width / model.source.size.height, zoom: zoom) { point in
                model.updateZoom(zoom.id, coalescing: "place") { $0.center = point }
            }
            Text("Drag the frame to where the video should zoom in.").font(.callout).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func frame(at time: Double) -> CGImage? {
        guard !model.frames.isEmpty else { return nil }
        return model.frames[min(model.frames.count - 1, max(0, Int(time / model.source.duration * Double(model.frames.count))))]
    }

    @ViewBuilder private func titlePanel(_ title: Title) -> some View {
        back("Text")
        TextField("Text in the video", text: Binding(get: { title.text }, set: { value in model.updateTitle(title.id, coalescing: "text") { $0.text = String(value.prefix(200)) } }), axis: .vertical)
            .textFieldStyle(.plain).lineLimit(2...5).padding(10)
            .background(Palette.well, in: RoundedRectangle(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.edge))
        Picker("Position", selection: Binding(get: { title.position }, set: { value in model.updateTitle(title.id, coalescing: "position") { $0.position = value } })) {
            Text("Top").tag(Title.Position.top)
            Text("Middle").tag(Title.Position.center)
            Text("Bottom").tag(Title.Position.bottom)
        }
        Picker("Entrance", selection: Binding(get: { title.animation }, set: { value in model.updateTitle(title.id, coalescing: "entrance") { $0.animation = value } })) {
            Text("Fade").tag(Title.Animation.fade)
            Text("Slide").tag(Title.Animation.slide)
            Text("Typing").tag(Title.Animation.typing)
        }
    }

    @ViewBuilder private var motionPanel: some View {
        InspectorSection("Pohyb obrazu") {
            Picker("Motion", selection: Binding(get: { model.project.motion }, set: { value in model.change { $0.motion = value } })) {
                Text("None").tag(Motion.none)
                Text("Float").tag(Motion.float)
                Text("Turn").tag(Motion.swing)
                Text("Rise").tag(Motion.rise)
            }
        }
        InspectorSection(L("Tilt")) {
            LabeledSlider(title: L("Sideways"), value: model.project.yaw, range: -35...35, text: "\(Int(model.project.yaw.rounded()))°") { value in model.change(coalescing: "yaw") { $0.yaw = value } }
            LabeledSlider(title: L("Forward"), value: model.project.pitch, range: -35...35, text: "\(Int(model.project.pitch.rounded()))°") { value in model.change(coalescing: "pitch") { $0.pitch = value } }
            if model.project.yaw != 0 || model.project.pitch != 0 { Button("Straighten") { model.change { $0.yaw = 0; $0.pitch = 0 } }.buttonStyle(GlassButtonStyle()) }
        }
        if model.project.style.background == .none {
            Text("Tilt and motion stand out with a background, which you can choose under Style.").font(.callout).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var recordingPanel: some View {
        InspectorSection(L("Mouse")) {
            Toggle("Show cursor", isOn: toggle(\.showsCursor))
            if model.project.showsCursor {
                Toggle("Highlight clicks", isOn: toggle(\.highlightsClicks))
                LabeledSlider(title: L("Size"), value: model.project.cursorSize, range: 0.6...3) { value in model.change(coalescing: "cursor") { $0.cursorSize = value } }
            }
            if !model.source.cursor.clicks.isEmpty {
                let volume = model.project.clickVolume ?? 0
                Toggle("Click sound", isOn: Binding(get: { volume > 0 }, set: { on in model.change { $0.clickVolume = on ? MovieProject.defaultClickVolume : 0 } }))
                if volume > 0 {
                    LabeledSlider(title: L("Volume"), value: volume, range: 0.05...1) { value in model.change(coalescing: "click") { $0.clickVolume = value } }
                }
                Button("Suggest Zooms from Clicks") { model.suggestZooms() }.buttonStyle(GlassButtonStyle()).help("Replaces the current zooms")
            }
        }
        if model.source.camera != nil {
            InspectorSection(L("Camera")) {
                Toggle("Show camera", isOn: toggle(\.camera.visible))
                if model.project.camera.visible {
                    LabeledSlider(title: L("Size"), value: model.project.camera.size, range: 0.12...0.5) { value in model.change(coalescing: "camera") { $0.camera.size = value } }
                    Picker("Corner", selection: Binding(get: { model.project.camera.corner }, set: { value in model.change { $0.camera.corner = value } })) {
                        Text("Top left").tag(CameraStyle.Corner.topLeft)
                        Text("Top right").tag(CameraStyle.Corner.topRight)
                        Text("Bottom left").tag(CameraStyle.Corner.bottomLeft)
                        Text("Bottom right").tag(CameraStyle.Corner.bottomRight)
                    }
                }
            }
        }
        if model.project.hasSystemAudio || model.project.hasMicrophone {
            InspectorSection(L("Volume")) {
                if model.project.hasSystemAudio { LabeledSlider(title: L("Mac audio"), value: model.project.systemVolume, range: 0...1) { value in model.change(coalescing: "sound") { $0.systemVolume = value } } }
                if model.project.hasMicrophone { LabeledSlider(title: L("Microphone"), value: model.project.microphoneVolume, range: 0...1) { value in model.change(coalescing: "microphone") { $0.microphoneVolume = value } } }
            }
        }
    }

    private func toggle(_ path: WritableKeyPath<MovieProject, Bool>) -> Binding<Bool> {
        Binding(get: { model.project[keyPath: path] }, set: { value in model.change { $0[keyPath: path] = value } })
    }
}

/// A reduced picture with a frame showing the zoomed area.
private struct FocusPad: View {
    let image: CGImage?
    let ratio: CGFloat
    let zoom: Zoom
    let move: (CGPoint) -> Void

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size, half = 0.5 / zoom.scale
            let center = CGPoint(x: min(max(zoom.center.x, half), 1 - half), y: min(max(zoom.center.y, half), 1 - half))
            ZStack {
                if let image { Image(decorative: image, scale: 1).resizable() } else { Color.black.opacity(0.4) }
                Color.black.opacity(0.35)
                RoundedRectangle(cornerRadius: 4).strokeBorder(.white, lineWidth: 2).background(.white.opacity(0.15))
                    .frame(width: size.width / zoom.scale, height: size.height / zoom.scale)
                    .position(x: center.x * size.width, y: center.y * size.height)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                move(CGPoint(x: min(max(value.location.x / size.width, half), 1 - half), y: min(max(value.location.y / size.height, half), 1 - half)))
            })
        }
        .aspectRatio(ratio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityElement()
        .accessibilityLabel("Zoom position")
        .accessibilityValue("\(Int(zoom.center.x * 100))% from the left, \(Int(zoom.center.y * 100))% from the top")
        .accessibilityAdjustableAction { move(CGPoint(x: min(max(zoom.center.x + ($0 == .increment ? 0.05 : -0.05), 0), 1), y: zoom.center.y)) }
    }
}

final class MovieWindow: NSWindow {
    let model: MovieModel
    private let app: AppModel

    init(model: MovieModel, app: AppModel) {
        self.model = model; self.app = app
        super.init(contentRect: CGRect(x: 0, y: 0, width: 1160, height: 780),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        title = model.item.name
        immerse()
        isReleasedWhenClosed = false
        contentMinSize = CGSize(width: 760, height: 560)
        contentViewController = Self.hosting(MovieView(model: model) { [weak self] format, side in self?.save(format, side) })
        setContentSize(CGSize(width: 1160, height: 780))
        center()
    }

    func renamed(_ item: ShotItem) { model.renamed(item); title = item.name }

    private var textEditor: NSTextView? { firstResponder as? NSTextView }

    /// Shortcuts work everywhere except when typing in a field.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, textEditor == nil, attachedSheet == nil, event.modifierFlags.isDisjoint(with: [.command, .control, .option]), !belongsToControl(event), handle(event) { return }
        super.sendEvent(event)
    }

    /// With keyboard control, the selected button or slider gets Space and the arrow keys first; unused ones come back here.
    private func belongsToControl(_ event: NSEvent) -> Bool {
        [49, 123, 124].contains(event.keyCode) && NSApp.isFullKeyboardAccessEnabled && firstResponder !== self
    }

    override func keyDown(with event: NSEvent) {
        if textEditor != nil || !event.modifierFlags.isDisjoint(with: [.command, .control, .option]) || !handle(event) { super.keyDown(with: event) }
    }

    func handle(_ event: NSEvent) -> Bool {
        guard model.exportProgress == nil else { return false }
        switch event.keyCode {
        case 49: model.toggle()
        case 51, 117: if model.canDelete { model.deleteSelected() }
        case 123: model.pause(); model.seek(model.time - (event.modifierFlags.contains(.shift) ? 1 : 1.0 / 30))
        case 124: model.pause(); model.seek(model.time + (event.modifierFlags.contains(.shift) ? 1 : 1.0 / 30))
        case 53: guard model.selection != nil else { return false }; model.selection = nil
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "s": model.split()
            case "z": model.addZoom()
            case "t": model.addTitle()
            default: return false
            }
        }
        return true
    }

    @objc func undo(_ sender: Any?) { if let textEditor { textEditor.undoManager?.undo() } else { model.undo() } }
    @objc func redo(_ sender: Any?) { if let textEditor { textEditor.undoManager?.redo() } else { model.redo() } }
    @objc func delete(_ sender: Any?) { model.deleteSelected() }
    @objc func saveDocumentAs(_ sender: Any?) { save(.mp4, 3840) }

    private func save(_ format: MovieExport.Format, _ side: CGFloat) {
        model.pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .gif ? .gif : .mpeg4Movie]
        panel.nameFieldStringValue = app.exportName(model.item, document: try? app.store.savedDocument(model.item.id))
        panel.beginSheetModal(for: self) { [model] response in
            guard response == .OK, let url = panel.url else { return }
            model.export(format, maxSide: side, to: url)
        }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): textEditor?.undoManager?.canUndo ?? model.canUndo
        case #selector(redo(_:)): textEditor?.undoManager?.canRedo ?? model.canRedo
        case #selector(delete(_:)): model.canDelete
        case #selector(saveDocumentAs(_:)): model.exportProgress == nil
        default: super.validateMenuItem(item)
        }
    }
}
