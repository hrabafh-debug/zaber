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
                Button("Zpět", systemImage: "arrow.uturn.backward") { canvas.commitText(); model.undo() }
                    .disabled(!model.canUndo).help("Vrátit poslední úpravu (⌘Z)")
                Button("Znovu", systemImage: "arrow.uturn.forward") { model.redo() }
                    .disabled(!model.canRedo).help("Zopakovat úpravu (⇧⌘Z)")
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
            zoomButton("Oddálit", symbol: "minus", help: "Oddálit (⌘−)") { canvas.zoomOut() }
            Menu {
                Button("Celý snímek") { canvas.zoomToFit() }
                Button("Na šířku") { canvas.zoomToWidth() }
                Button("Skutečná velikost") { canvas.zoomToActualSize() }
            } label: {
                Text("\(Int((model.magnification * 100).rounded())) %").font(.callout).monospacedDigit()
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .frame(width: 58, height: 28)
            .help("Zvolit přiblížení").accessibilityLabel("Přiblížení")
            zoomButton("Přiblížit", symbol: "plus", help: "Přiblížit (⌘+)") { canvas.zoomIn() }
        }
        .padding(3)
        // Pod ovládáním může být světlý snímek, samotné sklo by nebylo čitelné.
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
                    InspectorSection("Značky") {
                        HStack(spacing: 8) {
                            ForEach(Palette.inks, id: \.self) { ink in
                                Swatch(name: ink.name, fill: AnyShapeStyle(ink.value.color), selected: currentColor == ink.value, circle: true) {
                                    model.setColor(ink.value)
                                }
                            }
                        }
                        Picker("Tloušťka", selection: Binding(get: { currentThickness }, set: { model.setThickness($0) })) {
                            Text("Tenká").tag(0)
                            Text("Střední").tag(1)
                            Text("Silná").tag(2)
                        }
                        .pickerStyle(.segmented).labelsHidden().accessibilityLabel("Tloušťka značek")
                    }
                    StyleControls(style: style) { key, body in set(coalescing: key, body) }
                    if model.document.crop != nil {
                        Button("Zrušit ořez") { model.change { $0.crop = nil } }
                    }
                    Toggle("Používat vzhled pro nové snímky", isOn: Binding(
                        get: { _ = defaultChanged; return isDefaultStyle(style) },
                        set: { setDefaultStyle($0 ? style : FrameStyle()); defaultChanged += 1 }
                    ))
                    .font(.callout)
                    .disabled(style.background == .none).help(style.background == .none ? "Nejdřív zvolte pozadí" : "")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            VStack(spacing: 8) {
                Text(sizeText).font(.caption).monospacedDigit().foregroundStyle(.white.opacity(0.75))
                Button { canvas.commitText(); Task { await model.copy() } } label: {
                    Text(model.justCopied ? "Zkopírováno" : "Kopírovat").frame(maxWidth: .infinity)
                }
                .buttonStyle(GlossyButtonStyle()).help("Zkopírovat hotový obrázek (⌘C)")
                Button { canvas.commitText(); saveAs() } label: { Text("Uložit jako…").frame(maxWidth: .infinity) }
                    .buttonStyle(GlassButtonStyle()).help("Uložit jako PNG nebo JPEG (⌘S)")
                Button { canvas.commitText(); animate() } label: { Text("Rozpohybovat…").frame(maxWidth: .infinity) }
                    .buttonStyle(GlassButtonStyle()).help("Udělat ze snímku krátké video s\u{A0}pohybem a\u{A0}texty")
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
