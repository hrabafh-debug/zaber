import AppKit
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case noDisplay, windowGone

    var errorDescription: String? {
        switch self {
        case .noDisplay: "Nepodařilo se získat obraz obrazovky. Zkontrolujte povolení k záznamu obrazovky a zkuste to znovu."
        case .windowGone: "Vybrané okno už není otevřené. Zkuste snímek pořídit znovu."
        }
    }
}

struct DisplayShot {
    let screen: NSScreen
    let image: CGImage
    var scale: CGFloat { CGFloat(image.width) / screen.frame.width }
}

struct WindowInfo {
    let id: CGWindowID
    let title: String
    /// Globální souřadnice, počátek vlevo nahoře na hlavní obrazovce.
    let frame: CGRect
}

enum Capture {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    static func displays(_ screens: [NSScreen], excluding hidden: Set<CGWindowID>) async throws -> [DisplayShot] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var shots: [DisplayShot] = []
        for screen in screens {
            guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { continue }
            let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { hidden.contains($0.windowID) })
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration(for: filter))
            shots.append(DisplayShot(screen: screen, image: image))
        }
        guard !shots.isEmpty else { throw CaptureError.noDisplay }
        return shots
    }

    static func window(_ id: CGWindowID) async throws -> (image: CGImage, scale: Double) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.windowGone }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let settings = configuration(for: filter)
        settings.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: settings)
        return (image, Double(filter.pointPixelScale))
    }

    /// Běžná okna od nejvrchnějšího.
    static func windows() -> [WindowInfo] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return list.compactMap { info in
            guard info[kCGWindowLayer] as? Int == 0, info[kCGWindowAlpha] as? Double ?? 1 > 0,
                  let id = info[kCGWindowNumber] as? CGWindowID,
                  let bounds = info[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 40, frame.height > 40
            else { return nil }
            let owner = info[kCGWindowOwnerName] as? String ?? ""
            let title = info[kCGWindowName] as? String ?? ""
            return WindowInfo(id: id, title: title.isEmpty ? owner : title, frame: frame)
        }
    }

    private static func configuration(for filter: SCContentFilter) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = Int((filter.contentRect.width * scale).rounded())
        configuration.height = Int((filter.contentRect.height * scale).rounded())
        configuration.captureResolution = .best
        configuration.showsCursor = false
        return configuration
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
    }

    static var underMouse: NSScreen? {
        screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? main
    }

    /// Rám v souřadnicích s počátkem vlevo nahoře na hlavní obrazovce.
    var topLeftFrame: CGRect {
        let primary = NSScreen.screens.first?.frame.maxY ?? frame.maxY
        return CGRect(x: frame.minX, y: primary - frame.maxY, width: frame.width, height: frame.height)
    }
}
