import SwiftUI
import ZaberCore

struct EditorView: View {
    @Bindable var model: EditorModel
    let canvas: CanvasView
    let isDefaultStyle: (FrameStyle) -> Bool
    let setDefaultStyle: (FrameStyle) -> Void
    let saveAs: () -> Void
    let animate: () -> Void
    @State private var defaultChanged = 0

    var body: some View {
        HStack(spacing: 0) {
            tools
            CanvasHost(canvas: canvas)
                .overlay(alignment: .bottom) { zoomControls.padding(.bottom, 14) }
            inspector
        }
        .foregroundStyle(.white)
        .background { Atmosphere(strength: 0.55) }
        .tint(Palette.action)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Undo", systemImage: "arrow.uturn.backward") { canvas.commitText(); model.undo() }
                    .disabled(!model.canUndo).help("Undo the last edit (⌘Z)")
                Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
                    .disabled(!model.canRedo).help("Redo the edit (⇧⌘Z)")
            }
        }
    }

    private var tools: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 4) {
                ForEach(Tool.allCases) { tool in
                    let active = model.tool == tool
                    Button { canvas.commitText(); model.tool = tool; canvas.window?.makeFirstResponder(canvas) } label: {
                        Image(systemName: tool.symbol)
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 36, height: 34)
                            .foregroundStyle(active ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                            .background { if active { Color.clear.glass(9, lit: true) } }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(tool.title) (\(tool.key.uppercased()))")
                    .accessibilityLabel(tool.title)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(8)
        }
        .frame(width: 56)
        .fixedSize(horizontal: true, vertical: false)
        .glass(16)
        .padding([.leading, .bottom], 14).padding(.top, 6)
    }

    private var zoomControls: some View {
        HStack(spacing: 2) {
            zoomButton(L("Zoom Out"), symbol: "minus", help: L("Zoom out (⌘−)")) { canvas.zoomOut() }
            Menu {
                Button("Zoom to Fit") { canvas.zoomToFit() }
                Button("Fit Width") { canvas.zoomToWidth() }
                Button("Actual Size") { canvas.zoomToActualSize() }
            } label: {
                Text("\(Int((model.magnification * 100).rounded()))%").font(.callout).monospacedDigit()
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .frame(width: 58, height: 28)
            .help("Choose zoom level").accessibilityLabel("Zoom")
            zoomButton(L("Zoom In"), symbol: "plus", help: L("Zoom in (⌘+)")) { canvas.zoomIn() }
        }
        .padding(3)
        // There may be a light screenshot under the controls, glass alone wouldn't be readable.
        .background(Mood.color(0x1B0B45).opacity(0.88), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .glass(11)
    }

    private func zoomButton(_ title: String, symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 32, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(title)
    }

    private var inspector: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    InspectorSection(L("Markup")) {
                        HStack(spacing: 8) {
                            ForEach(Palette.inks, id: \.self) { ink in
                                Swatch(name: ink.name, fill: AnyShapeStyle(ink.value.color), selected: currentColor == ink.value, circle: true) {
                                    model.setColor(ink.value)
                                }
                            }
                        }
                        Picker("Thickness", selection: Binding(get: { currentThickness }, set: { model.setThickness($0) })) {
                            Text("Thin").tag(0)
                            Text("Medium").tag(1)
                            Text("Thick").tag(2)
                        }
                        .pickerStyle(.segmented).labelsHidden().accessibilityLabel("Markup thickness")
                    }
                    StyleControls(style: style) { key, body in set(coalescing: key, body) }
                    if model.document.crop != nil {
                        Button("Remove Crop") { model.change { $0.crop = nil } }
                    }
                    Toggle("Use this style for new screenshots", isOn: Binding(
                        get: { _ = defaultChanged; return isDefaultStyle(style) },
                        set: { setDefaultStyle($0 ? style : FrameStyle()); defaultChanged += 1 }
                    ))
                    .font(.callout)
                    .disabled(style.background == .none).help(style.background == .none ? L("Choose a background first") : "")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            VStack(spacing: 8) {
                Text(sizeText).font(.caption).monospacedDigit().foregroundStyle(.white.opacity(0.75))
                Button { canvas.commitText(); Task { await model.copy() } } label: {
                    Text(model.justCopied ? L("Copied") : L("Copy")).frame(maxWidth: .infinity)
                }
                .buttonStyle(GlossyButtonStyle()).help("Copy the finished image (⌘C)")
                Button { canvas.commitText(); saveAs() } label: { Text("Save As…").frame(maxWidth: .infinity) }
                    .buttonStyle(GlassButtonStyle()).help("Save as PNG or JPEG (⌘S)")
                Button { canvas.commitText(); animate() } label: { Text("Animate…").frame(maxWidth: .infinity) }
                    .buttonStyle(GlassButtonStyle()).help("Turn the screenshot into a short video with motion and text")
            }
            .controlSize(.large)
            .padding(16)
        }
        .frame(width: 252)
        .glass(16)
        .padding([.trailing, .bottom], 14).padding(.top, 6)
    }

    private var style: FrameStyle { model.document.style }
    private var currentColor: RGBA { model.selected?.color ?? model.color }
    private var currentThickness: Int { model.selected.flatMap { model.widths.firstIndex(of: $0.width) } ?? model.thickness }

    private var sizeText: String {
        let size = model.layout.canvas
        return "\(Int(size.width)) × \(Int(size.height)) px"
    }

    private func set(coalescing key: String? = nil, _ body: (inout FrameStyle) -> Void) {
        model.change(coalescing: key) { body(&$0.style) }
    }
}
