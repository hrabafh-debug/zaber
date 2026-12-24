import SwiftUI
import ZaberCore

/// Panel with the text and tags of the selected screenshot.
struct DetailView: View {
    let model: AppModel
    @State private var visibleText = ""
    @State private var newTag = ""
    @State private var sharingItem: ShotItem?
    @State private var justCopied = false

    var body: some View {
        if let item = model.visibleItems.first(where: { $0.id == model.selection }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.headline).textSelection(.enabled)
                        Text("\(item.pixelWidth) × \(item.pixelHeight) px").monospacedDigit()
                        Text(item.createdAt.formatted(.dateTime.day().month().year().hour().minute().locale(Wording.locale))).monospacedDigit()
                    }
                    .font(.callout)
                    Button(model.sharing.share(for: item.id) == nil ? L("Share…") : L("Edit Sharing…")) { sharingItem = item }.buttonStyle(GlassButtonStyle())
                    if let insight = model.insights[item.id] {
                        tags(item, insight)
                        if let summary = insight.summary {
                            section(L("Summary")) { Text(summary).textSelection(.enabled) }
                        }
                        text(item, insight)
                    } else {
                        pending(item)
                    }
                }
                .foregroundStyle(.white)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task(id: TextKey(id: item.id, version: model.thumbnailVersions[item.id, default: 0], insight: model.insights[item.id])) {
                let text = await model.visibleText(item)
                if !Task.isCancelled { visibleText = text }
            }
            .onChange(of: item.id) { newTag = "" }
            .sheet(item: $sharingItem) { ShareSheet(model: model, item: $0) }
        } else {
            Text("Select a screenshot").foregroundStyle(.white.opacity(0.75)).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private struct TextKey: Equatable { let id: UUID, version: Int, insight: Insight? }

    @ViewBuilder private func pending(_ item: ShotItem) -> some View {
        if !model.readsText {
            Text("Text reading is turned off in Settings.").foregroundStyle(.white.opacity(0.75))
        } else if model.failedAnalyses.contains(item.id) {
            Text("The text couldn't be read.")
            Button("Try Again") { model.analyzeAgain(item) }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading text… The first time can take up to half a minute.").foregroundStyle(.white.opacity(0.75))
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func tags(_ item: ShotItem, _ insight: Insight) -> some View {
        section(L("Tags")) {
            if !insight.tags.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(insight.tags, id: \.self) { tag in
                        HStack(spacing: 2) {
                            Button(tag) { model.query = tag }.help("Find screenshots tagged \(tag)")
                            Button("Remove tag \(tag)", systemImage: "xmark") { setTags(item, insight.tags.filter { $0 != tag }) }
                                .labelStyle(.iconOnly).font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                                .frame(width: 24, height: 24).contentShape(Rectangle())
                                .help("Remove tag")
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 9)
                        .glass(8)
                    }
                }
            }
            TextField("Add tag", text: $newTag)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10).frame(height: 30)
                .background(Palette.well, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.edge))
                .onSubmit {
                    let tag = newTag.trimmingCharacters(in: .whitespacesAndNewlines)
                    newTag = ""
                    if !tag.isEmpty, !insight.tags.contains(where: { $0.folded == tag.folded }) { setTags(item, insight.tags + [tag]) }
                }
        }
    }

    private func setTags(_ item: ShotItem, _ tags: [String]) { Task { await model.setTags(tags, for: item) } }

    @ViewBuilder private func text(_ item: ShotItem, _ insight: Insight) -> some View {
        section("Text") {
            if insight.lines.isEmpty {
                Text("There's no text in the screenshot.").foregroundStyle(.white.opacity(0.75))
            } else if visibleText.isEmpty {
                Text("All the text is blurred or cropped out.").foregroundStyle(.white.opacity(0.75))
            } else {
                Button(justCopied ? L("Copied") : L("Copy Text")) {
                    let text = visibleText
                    Task {
                        Exporter.copy(text: text)
                        justCopied = true
                        try? await Task.sleep(for: .seconds(1.5))
                        justCopied = false
                    }
                }
                .buttonStyle(GlassButtonStyle())
                Text(visibleText).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// Tags side by side, wrapping to the next line.
struct FlowLayout: SwiftUI.Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(width: proposal.width ?? .infinity, subviews)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(width: bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var origin = CGPoint.zero, rowHeight: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
                rowHeight = 0
            }
            defer { origin.x += size.width + spacing; rowHeight = max(rowHeight, size.height) }
            return CGRect(origin: origin, size: size)
        }
    }
}
