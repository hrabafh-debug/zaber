import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Assembles an animated GIF frame by frame straight to disk. ImageIO would keep all frames in memory until the end.
struct GIFWriter {
    private let file: FileHandle

    init(url: URL, width: Int, height: Int) throws {
        guard let width = UInt16(exactly: width), let height = UInt16(exactly: height),
              FileManager.default.createFile(atPath: url.path, contents: nil) else { throw LibraryError.cannotEncode }
        file = try FileHandle(forWritingTo: url)
        // No shared palette, each frame has its own. Infinite looping follows the header.
        try file.write(contentsOf: Data("GIF89a".utf8) + Self.bytes(width) + Self.bytes(height) + [0x70, 0, 0]
            + [0x21, 0xFF, 0x0B] + Data("NETSCAPE2.0".utf8) + [3, 1, 0, 0, 0])
    }

    /// - Parameter delay: in hundredths of a second.
    func add(_ image: CGImage, delay: UInt16) throws {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 1, nil) else { throw LibraryError.cannotEncode }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), let frame = Self.frame(in: [UInt8](data as Data), delay: delay) else { throw LibraryError.cannotEncode }
        try file.write(contentsOf: frame)
    }

    func finish() throws {
        try file.write(contentsOf: [0x3B])
        try file.close()
    }

    private static func bytes(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8)] }

    /// Extracts the image from a single-frame GIF and attaches its palette as a local one.
    private static func frame(in gif: [UInt8], delay: UInt16) -> Data? {
        func tableSize(_ packed: UInt8) -> Int { packed & 0x80 == 0 ? 0 : 3 << (Int(packed & 7) + 1) }
        /// The end of a run of blocks that start with their length and end with zero.
        func blocksEnd(_ start: Int) -> Int? {
            var index = start
            while index < gif.count {
                if gif[index] == 0 { return index + 1 }
                index += Int(gif[index]) + 1
            }
            return nil
        }
        guard gif.count > 13 else { return nil }
        let shared = 13..<13 + tableSize(gif[10])
        var index = shared.upperBound, transparent: UInt8?
        while index + 10 < gif.count {
            if gif[index] == 0x21 {
                if gif[index + 1] == 0xF9, gif[index + 3] & 1 == 1 { transparent = gif[index + 6] }
                guard let next = blocksEnd(index + 2) else { return nil }
                index = next
                continue
            }
            guard gif[index] == 0x2C else { return nil }
            let packed = gif[index + 9], own = index + 10..<index + 10 + tableSize(packed)
            let table = own.isEmpty ? shared : own, size = (own.isEmpty ? gif[10] : packed) & 7
            guard !table.isEmpty, let end = blocksEnd(own.upperBound + 1) else { return nil }
            return Data([0x21, 0xF9, 4, 4 | (transparent == nil ? 0 : 1)] + bytes(delay) + [transparent ?? 0, 0])
                + gif[index..<index + 9] + [packed & 0x40 | 0x80 | size] + gif[table] + gif[own.upperBound..<end]
        }
        return nil
    }
}
