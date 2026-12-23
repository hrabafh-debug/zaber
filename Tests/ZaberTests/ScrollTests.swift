import AppKit
import ScreenCaptureKit
import Testing
import ZaberCore
@testable import Zaber

/// Skutečné rolování: pomocné okno se posouvá samo, proud ho snímá a skládá. Vyžaduje povolený záznam obrazovky.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ZABER_ROLOVANI"] != nil)) struct ScrollScreens {
    private final class Page: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill(); dirtyRect.fill()
            for row in Int(dirtyRect.minY / 40)...Int(dirtyRect.maxY / 40) {
                NSColor(hue: Double(row * 37 % 100) / 100, saturation: 0.5, brightness: 0.8, alpha: 1).setFill()
                CGRect(x: 20, y: Double(row) * 40 + 8, width: Double(60 + row * 53 % 200), height: 22).fill()
                ("Řádek \(row)" as NSString).draw(at: CGPoint(x: 300, y: Double(row) * 40 + 8), withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black])
            }
        }
    }

    @Test func realScrollingIsStitched() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let screen = try #require(NSScreen.main), size = CGSize(width: 420, height: 500), pageHeight = 2400.0
        let window = NSWindow(contentRect: CGRect(x: screen.frame.minX + 80, y: screen.frame.minY + 200, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: CGRect(origin: .zero, size: size)), page = Page(frame: CGRect(x: 0, y: 0, width: size.width, height: pageHeight))
        scroll.documentView = page
        window.contentView = scroll
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(500))

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display = try #require(content.displays.first { $0.displayID == screen.displayID }), own = try #require(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        // Jen pomocné okno, nic z plochy uživatele.
        nonisolated(unsafe) let filter = SCContentFilter(display: display, including: [own])
        let scale = Double(filter.pointPixelScale)
        let area = CGRect(x: window.frame.minX - screen.frame.minX, y: screen.frame.maxY - window.frame.maxY, width: size.width, height: size.height)
        let frames = ScrollFrames(onProgress: { _ in }, onFailure: { Issue.record($0) })
        try await frames.start(filter: filter, area: area)
        try await Task.sleep(for: .milliseconds(500))
        for y in stride(from: 0.0, through: pageHeight - size.height, by: 9) {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(16))
        }
        scroll.contentView.scroll(to: CGPoint(x: 0, y: pageHeight - size.height))
        try await Task.sleep(for: .milliseconds(600))
        let result = try #require(await frames.finish())
        print("ROLOVÁNÍ", result.image.width, result.image.height, "čekáno", Int(pageHeight * scale), "ztráta", result.isLost)
        #expect(!result.isLost && abs(result.image.height - Int(pageHeight * scale)) <= 2)
        if let folder = ProcessInfo.processInfo.environment["ZABER_VYSTUP"] {
            try NSBitmapImageRep(cgImage: result.image).representation(using: .png, properties: [:])!.write(to: URL(filePath: folder).appending(path: "rolovani.png"))
        }
    }
}
