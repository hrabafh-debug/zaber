import AppKit
import Testing
@testable import Zaber
@testable import ZaberCore

/// Clicks with real mouse events: neither a screenshot nor accessibility can tell that something invisible lies over the menu.
@Suite(.serialized) struct SidebarClicks {
    @Test(arguments: [CGSize(width: 780, height: 520), CGSize(width: 1080, height: 680), CGSize(width: 1600, height: 1000)])
    func everySectionOpensFromEveryOther(size: CGSize) async throws {
        _ = NSApplication.shared
        let fixture = Fixture(); defer { fixture.clean() }
        let app = fixture.app, window = LibraryWindow(model: app)
        app.hasPermission = true
        await app.reload()
        window.setContentSize(size)
        window.orderFrontRegardless(); defer { window.close() }
        let sections = Array(LibrarySection.allCases), top = window.contentLayoutRect.maxY
        for from in sections {
            for (index, to) in sections.enumerated() where to != from {
                for x in [24.0, 90, 165] {
                    app.section = from
                    try await Task.sleep(for: .milliseconds(60))
                    window.contentView?.layoutSubtreeIfNeeded()
                    let point = CGPoint(x: x, y: top - 14 - 19 - Double(index) * 44)
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
                    }
                    try await Task.sleep(for: .milliseconds(20))
                    #expect(app.section == to, "\(from) → \(to), x \(x), window \(Int(size.width))")
                }
            }
        }
    }

    @Test(arguments: [CGSize(width: 780, height: 520), CGSize(width: 1080, height: 680), CGSize(width: 1600, height: 1000)])
    func mainButtonSitsWholeInsideTheWindow(size: CGSize) async throws {
        _ = NSApplication.shared
        let fixture = Fixture(); defer { fixture.clean() }
        let app = fixture.app, window = LibraryWindow(model: app)
        app.hasPermission = true
        await app.reload()
        var captured: [CaptureKind] = []
        app.capture = { captured.append($0) }
        window.setContentSize(size)
        window.orderFrontRegardless(); defer { window.close() }
        #expect((window.childWindows ?? []).isEmpty)
        let middle = CGPoint(x: (SidebarView.width + size.width) / 2, y: MainButton.margin + RoundButton.size / 2)
        func click(_ dx: CGFloat, _ dy: CGFloat) async throws {
            captured = []
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: middle.x + dx, y: middle.y + dy), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        for (section, kind) in [(LibrarySection.home, app.homeKind), (.recording, .recording)] {
            app.section = section
            try await Task.sleep(for: .milliseconds(80))
            // The whole face of the disc responds, just outside it doesn't. That also verifies its center.
            for (dx, dy) in [(0.0, 0.0), (-38, 0), (38, 0), (0, -38), (0, 38)] { try await click(dx, dy); #expect(captured == [kind], "\(section) \(dx) \(dy)") }
            for (dx, dy) in [(-46.0, 0.0), (46, 0), (0, -46), (0, 46)] { try await click(dx, dy); #expect(captured.isEmpty, "\(section) \(dx) \(dy)") }
        }
        app.section = .all
        // The button fades out for 0.2 s.
        try await Task.sleep(for: .milliseconds(400))
        try await click(0, 0); #expect(captured.isEmpty)
    }
}
