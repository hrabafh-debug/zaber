import SwiftUI
import ZaberCore

/// Timeline: recording segments with zooms and texts below them. The horizontal axis is the time of the resulting video.
struct TimelineStrip: View {
    let model: MovieModel
    @State private var magnification = 1.0
    @State private var dragged: TimeSpan?

    private static let inset: CGFloat = 14, segmentHeight: CGFloat = 46, laneHeight: CGFloat = 24, gap: CGFloat = 5, ruler: CGFloat = 20

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { proxy in
                let width = max(1, (proxy.size.width - 2 * Self.inset) * magnification)
                let scale = width / max(model.project.duration, 0.1)
                ScrollView(.horizontal, showsIndicators: magnification > 1) {
                    ZStack(alignment: .topLeading) {
                        rulerView(scale: scale, width: width)
                        ForEach(model.project.segments.indices, id: \.self) { segment($0, scale) }
                        ForEach(model.project.zooms) { zoom in
                            lane(zoom.span, row: 0, selection: .zoom(zoom.id), scale, title: String(format: "%.1f×", locale: Wording.locale, zoom.scale), symbol: "plus.magnifyingglass", color: 0x7C5CFF,
                                 name: L("Zoom")) { model.moveZoom(zoom.id, to: $0) }
                        }
                        ForEach(model.project.titles) { title in
                            lane(title.span, row: 1, selection: .title(title.id), scale, title: title.text.replacingOccurrences(of: "\n", with: " "), symbol: "textformat", color: 0x0F8B8D,
                                 name: "Text \(title.text)") { span in model.updateTitle(title.id, coalescing: "move") { $0.span = span } }
                        }
                        playhead.offset(x: Self.inset + model.time * scale - 6)
                    }
                    .frame(width: width + 2 * Self.inset, height: Self.height, alignment: .topLeading)
                    .coordinateSpace(.named("axis"))
                }
            }
            .frame(height: Self.height)
        }
        .overlay(alignment: .bottomTrailing) {
            if model.project.duration > 20 || magnification > 1 {
                HStack(spacing: 0) {
                    zoomButton(L("Zoom out timeline"), "minus") { magnification = max(1, magnification / 2) }.disabled(magnification <= 1)
                    zoomButton(L("Zoom in timeline"), "plus") { magnification = min(32, magnification * 2) }.disabled(magnification >= 32)
                }
                .padding(.trailing, 4)
            }
        }
    }

    static let height = ruler + segmentHeight + 2 * (laneHeight + gap) + 8

    private func zoomButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action).labelStyle(.iconOnly).buttonStyle(.plain)
            .font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 20).background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 5)).help(title)
    }

    private func rulerView(scale: CGFloat, width: CGFloat) -> some View {
        let step = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600].first { $0 * scale >= 64 } ?? 1200
        return ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle())
            // A label right at the end wouldn't fit.
            ForEach(0...Int(max(0, model.project.duration - 30 / scale) / step), id: \.self) { index in
                Text(step < 1 ? String(format: "%.1f", locale: Wording.locale, Double(index) * step) : Wording.time(Double(index) * step))
                    .font(.system(size: 10)).monospacedDigit().foregroundStyle(.white.opacity(0.7)).fixedSize()
                    .offset(x: Self.inset + Double(index) * step * scale + 3, y: 3)
                Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: 8).offset(x: Self.inset + Double(index) * step * scale, y: 7)
            }
        }
        .frame(width: width + 2 * Self.inset, height: Self.ruler)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("axis")).onChanged { value in
            model.pause()
            model.seek((value.location.x - Self.inset) / scale)
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue(Wording.time(model.time))
        .accessibilityAdjustableAction { model.pause(); model.seek(model.time + ($0 == .increment ? 1 : -1)) }
    }

    private var playhead: some View {
        VStack(spacing: 0) {
            Circle().fill(.white).frame(width: 12, height: 12)
            Rectangle().fill(.white).frame(width: 2)
        }
        .frame(width: 12, height: Self.height - 4)
        .shadow(color: .black.opacity(0.5), radius: 2)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func segment(_ index: Int, _ scale: CGFloat) -> some View {
        let span = model.project.segments[index], selected = model.selection == .segment(index)
        let width = max(4, span.length * scale - (model.project.segments.count > 1 ? 2 : 0))
        return FilmStrip(frames: model.frames, span: span, duration: model.isStill ? 1 : model.source.duration)
            .frame(width: width, height: Self.segmentHeight)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(selected ? Palette.light : .white.opacity(0.3), lineWidth: selected ? 2.5 : 1))
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture(coordinateSpace: .named("axis")).onEnded { value in
                model.selection = .segment(index)
                model.pause(); model.seek((value.location.x - Self.inset) / scale)
            })
            .overlay(alignment: .leading) { if selected, !model.isStill { handle { start, delta in model.trim(index, start: start.start + delta / scale) } start: { span } } }
            .overlay(alignment: .trailing) { if selected { handle { start, delta in model.trim(index, end: start.end + delta / scale) } start: { span } } }
            .offset(x: Self.inset + model.project.outputStart(index) * scale, y: Self.ruler)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Segment \(index + 1), length \(Wording.time(span.length))")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.selection = .segment(index); model.seek(model.project.outputStart(index)) }
    }

    private func handle(_ move: @escaping (TimeSpan, CGFloat) -> Void, start: @escaping () -> TimeSpan) -> some View {
        RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 5, height: 20).shadow(color: .black.opacity(0.5), radius: 1)
            .frame(width: 14).frame(maxHeight: .infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { value in
                // The segment changes while dragging, so everything is computed from the initial state.
                if dragged == nil { dragged = start(); model.beginDrag() }
                if let dragged { move(dragged, value.translation.width) }
            }.onEnded { _ in dragged = nil; model.endDrag() })
            .pointerStyle(.frameResize(position: .trailing))
            .accessibilityHidden(true)
    }

    /// An element lives in recording time; it is shown in every segment it reaches into.
    private func lane(_ span: TimeSpan, row: Int, selection: MovieModel.Selection, _ scale: CGFloat, title: String, symbol: String, color: UInt32, name: String,
                      move: @escaping (TimeSpan) -> Void) -> some View {
        let selected = model.selection == selection
        return ForEach(model.project.segments.indices, id: \.self) { index in
            let segment = model.project.segments[index]
            let start = max(span.start, segment.start), end = min(span.end, segment.end)
            if end > start {
                HStack(spacing: 4) {
                    Image(systemName: symbol).font(.system(size: 9, weight: .bold))
                    Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(width: max(8, (end - start) * scale - 1), height: Self.laneHeight, alignment: .leading)
                .background(Mood.color(color), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(selected ? .white : .white.opacity(0.25), lineWidth: selected ? 2 : 1))
                .clipped().contentShape(Rectangle())
                .onTapGesture { model.selection = selection }
                .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { value in
                    if dragged == nil { dragged = span; model.selection = selection; model.beginDrag() }
                    guard let dragged else { return }
                    let delta = min(max(value.translation.width / scale, -dragged.start), model.source.duration - dragged.end)
                    move(TimeSpan(dragged.start + delta, dragged.end + delta))
                }.onEnded { _ in dragged = nil; model.endDrag() })
                .overlay(alignment: .leading) { if selected, start == span.start { handle { from, delta in move(TimeSpan(min(from.start + delta / scale, from.end - 0.4), from.end)) } start: { span } } }
                .overlay(alignment: .trailing) { if selected, end == span.end { handle { from, delta in move(TimeSpan(from.start, max(from.end + delta / scale, from.start + 0.4))) } start: { span } } }
                .offset(x: Self.inset + (model.project.outputStart(index) + start - segment.start) * scale,
                        y: Self.ruler + Self.segmentHeight + Self.gap + CGFloat(row) * (Self.laneHeight + Self.gap))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(name), from \(Wording.time(span.start)) to \(Wording.time(span.end))")
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { model.selection = selection }
            }
        }
    }
}

private struct FilmStrip: View {
    let frames: [CGImage]
    let span: TimeSpan
    let duration: Double

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.4)))
            guard let first = frames.first else { return }
            let width = max(20, size.height * CGFloat(first.width) / CGFloat(first.height))
            for x in stride(from: 0, to: size.width, by: width) {
                let time = span.start + span.length * Double((x + width / 2) / size.width)
                let index = min(frames.count - 1, max(0, Int(time / duration * Double(frames.count))))
                context.draw(Image(decorative: frames[index], scale: 1), in: CGRect(x: x, y: 0, width: width, height: size.height))
            }
        }
    }
}
