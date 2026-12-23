import AppKit
import ScreenCaptureKit
import SwiftUI
import Synchronization
import ZaberCore

/// Sbírá snímky vybrané oblasti, zatímco uživatel roluje, a skládá z nich dlouhou stránku.
nonisolated final class ScrollFrames: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Progress: Sendable { let height: Int, isLost: Bool, isFull: Bool }

    // Skládání patří jen této frontě.
    private let queue = DispatchQueue(label: "cz.local.zaber.rolovani", qos: .userInitiated)
    private var stitcher = Stitcher()
    // Příjem nesmí čekat na skládání: zahozený poslední snímek by systém znovu neposlal, dokud se obraz nezmění.
    private let input = DispatchQueue(label: "cz.local.zaber.rolovani.prijem", qos: .userInitiated)
    private let newest = Mutex<CGImage?>(nil)
    private var stream: SCStream?
    private let onProgress: @Sendable (Progress) -> Void
    private let onFailure: @Sendable (any Error) -> Void

    init(onProgress: @escaping @Sendable (Progress) -> Void, onFailure: @escaping @Sendable (any Error) -> Void) {
        self.onProgress = onProgress; self.onFailure = onFailure
    }

    func start(filter: SCContentFilter, area: CGRect?) async throws {
        let settings = SCStreamConfiguration(), scale = CGFloat(filter.pointPixelScale), size = area?.size ?? filter.contentRect.size
        settings.width = Int((size.width * scale).rounded()); settings.height = Int((size.height * scale).rounded())
        if let area { settings.sourceRect = area }
        settings.minimumFrameInterval = CMTime(value: 1, timescale: 20)
        settings.queueDepth = 4
        settings.pixelFormat = kCVPixelFormatType_32BGRA
        settings.colorSpaceName = CGColorSpace.sRGB
        settings.showsCursor = false
        settings.ignoreShadowsSingleWindow = true
        let stream = SCStream(filter: filter, configuration: settings, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: input)
        try await stream.startCapture()
        self.stream = stream
    }

    /// - Returns: složený obraz a jestli konec chybí, protože se poslední snímek nepodařilo napojit.
    func finish() async -> (image: CGImage, isLost: Bool)? {
        try? await stream?.stopCapture()
        stream = nil
        return await withCheckedContinuation { done in
            // Nejdřív doběhne příjem a pak skládání.
            input.async { [self] in queue.async { [self] in done.resume(returning: stitcher.image().map { ($0, stitcher.isLost) }) } }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { onFailure(error) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete, let buffer = sample.imageBuffer else { return }
        autoreleasepool {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer), bitsPerComponent: 8,
                                          bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                  let image = context.makeImage() else { return }
            let isWaiting = newest.withLock { stored in defer { stored = image }; return stored != nil }
            // Čekající snímek nahradil novější, úloha pro něj už běží.
            if !isWaiting { queue.async { [self] in stitch() } }
        }
    }

    private func stitch() {
        autoreleasepool {
            guard let image = newest.withLock({ stored in defer { stored = nil }; return stored }) else { return }
            let outcome = stitcher.add(image)
            onProgress(Progress(height: stitcher.pixelHeight, isLost: stitcher.isLost, isFull: outcome == .full))
        }
    }
}

/// Panel u vybrané oblasti s pokynem a tlačítkem Hotovo.
@Observable
final class ScrollCapture {
    private(set) var height = 0
    private(set) var isLost = false
    private(set) var isFull = false
    @ObservationIgnored private var panels: [NSPanel] = []
    @ObservationIgnored private var frames: ScrollFrames?
    @ObservationIgnored private var done: CheckedContinuation<Bool, Never>?

    /// Vrátí složený snímek, `nil` po zrušení.
    func run(area: CGRect, screen: NSScreen, hidden: Set<CGWindowID>) async throws -> (image: CGImage, scale: Double, isLost: Bool)? {
        let origin = CGPoint(x: screen.frame.minX + area.minX, y: screen.frame.maxY - area.maxY)
        showBorder(CGRect(origin: origin, size: area.size))
        showControls(near: CGRect(origin: origin, size: area.size), on: screen)
        defer { panels.forEach { $0.orderOut(nil) }; panels = [] }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { throw CaptureError.noDisplay }
        let own = hidden.union(panels.map { CGWindowID($0.windowNumber) })
        // Dál už se nemění, jen se předá proudu.
        nonisolated(unsafe) let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { own.contains($0.windowID) })
        let scale = Double(filter.pointPixelScale)
        let frames = ScrollFrames { [weak self] progress in
            Task { @MainActor in self?.update(progress) }
        } onFailure: { [weak self] _ in
            // Co je složené, zůstane.
            Task { @MainActor in self?.end(true) }
        }
        self.frames = frames
        try await frames.start(filter: filter, area: area)
        let confirmed = await withCheckedContinuation { done = $0 }
        guard let result = await frames.finish(), confirmed else { return nil }
        return (result.image, scale, result.isLost)
    }

    private func update(_ progress: ScrollFrames.Progress) { height = progress.height; isLost = progress.isLost; isFull = progress.isFull }

    func end(_ confirmed: Bool) {
        done?.resume(returning: confirmed)
        done = nil
    }

    private func panel(_ frame: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false; panel.backgroundColor = .clear
        panels.append(panel)
        return panel
    }

    private func showBorder(_ area: CGRect) {
        let border = panel(area.insetBy(dx: -3, dy: -3))
        // Rolování i kliknutí musí projít do okna pod ním.
        border.ignoresMouseEvents = true
        border.contentView = NSHostingView(rootView: Rectangle().strokeBorder(Palette.light, lineWidth: 3))
        border.orderFrontRegardless()
    }

    private func showControls(near area: CGRect, on screen: NSScreen) {
        let size = CGSize(width: 400, height: 76), visible = screen.visibleFrame
        // Pod oblast, když se nevejde, tak nad ni, jinak dovnitř ke spodnímu okraji.
        let y = area.minY - size.height - 12 >= visible.minY ? area.minY - size.height - 12
            : area.maxY + size.height + 12 <= visible.maxY ? area.maxY + 12 : visible.minY + 12
        let x = min(max(area.midX - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        let controls = panel(CGRect(origin: CGPoint(x: x, y: y), size: size))
        controls.hasShadow = true
        controls.contentView = ClickHost(rootView: ScrollBar(model: self))
        controls.orderFrontRegardless()
    }
}

private struct ScrollBar: View {
    let model: ScrollCapture

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Text(detail).font(.callout).monospacedDigit().foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Zrušit") { model.end(false) }.buttonStyle(GlassButtonStyle())
            Button("Hotovo") { model.end(true) }.buttonStyle(GlossyButtonStyle())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(width: 400, height: 76)
        .background(Mood.color(model.isLost ? 0x5A2408 : 0x1B0A4D), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.edge))
        .environment(\.colorScheme, .dark)
    }

    private var title: String {
        if model.isFull { return "Víc už se nevejde" }
        return model.isLost ? "Vraťte se kousek zpět" : "Pomalu rolujte dolů"
    }

    private var detail: String {
        if model.isLost, !model.isFull { return "Tuhle část nejde bezpečně napojit." }
        return model.height == 0 ? "Snímek se skládá sám." : "Zatím \(model.height) px"
    }
}
