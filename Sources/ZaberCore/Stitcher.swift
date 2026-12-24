import CoreGraphics
import Foundation

/// Assembles a long page from frames of the same area taken while scrolling.
/// Adds only rows whose position is certain; a fixed header and footer stay in the picture once.
public struct Stitcher {
    public enum Outcome: Sendable, Equatable {
        case first, unchanged, added(Int)
        /// The position is known but there is nothing new below the end.
        case moved
        /// The frame couldn't be joined unambiguously.
        case lost
        case full
    }

    public static let maximumHeight = 40_000
    private static let buckets = 48

    private struct Frame {
        let pixels: [UInt8]
        let hashes: [UInt64]
        /// Coarse fingerprints of a row. Screen color conversion adds fine noise to the pixels that an exact fingerprint fails on;
        /// several shifted scales guarantee that at least one fingerprint falls away from a boundary.
        let marks: [[UInt64]]
        /// Average brightness in columns, for a comparison that tolerates small changes.
        let rows: [UInt8]
    }

    public private(set) var width = 0
    private var height = 0
    private var last: Frame?
    private var offset = 0
    private var canvas: [UInt8] = []
    private var canvasRows = 0
    private var footerHeight = Int.max
    private var footer: [UInt8] = []
    /// The last frame couldn't be joined.
    public private(set) var isLost = false

    public init() {}

    public var pixelHeight: Int { canvasRows == 0 ? height : canvasRows + (footerHeight == .max ? 0 : footerHeight) }
    public var isEmpty: Bool { last == nil }

    public mutating func add(_ image: CGImage) -> Outcome {
        if last == nil {
            width = image.width; height = image.height
        } else if image.width != width || image.height != height {
            isLost = true
            return .lost
        }
        guard let frame = Self.frame(image) else { isLost = true; return .lost }
        guard let previous = last else { last = frame; return .first }
        if frame.hashes == previous.hashes { isLost = false; return .unchanged }

        let head = (0..<height).first { !Self.same(previous, $0, frame, $0) } ?? height
        guard head < height else { last = frame; isLost = false; return .unchanged }
        let foot = (0..<height).first { !Self.same(previous, height - 1 - $0, frame, height - 1 - $0) } ?? 0
        guard let shift = Self.shift(previous, frame, height: height, head: head, foot: foot) else { isLost = true; return .lost }
        isLost = false
        if shift == 0 { last = frame; return .unchanged }

        // Empty margins look fixed, so the real footer is the smallest of the estimates.
        footerHeight = min(footerHeight, foot)
        if canvasRows == 0 {
            canvasRows = height - foot
            canvas = Array(previous.pixels[0..<canvasRows * width * 4])
            footer = Array(previous.pixels[(height - footerHeight) * width * 4..<height * width * 4])
        }
        offset += shift
        last = frame
        let end = offset + height - footerHeight, added = end - canvasRows
        guard added > 0 else { return .moved }
        guard canvasRows + added <= Self.maximumHeight else { return .full }
        let from = canvasRows - offset
        guard from >= 0 else { isLost = true; return .lost }
        canvas += frame.pixels[from * width * 4..<(from + added) * width * 4]
        canvasRows += added
        footer = Array(frame.pixels[(height - footerHeight) * width * 4..<height * width * 4])
        return .added(added)
    }

    public func image() -> CGImage? {
        guard let last else { return nil }
        let pixels = canvasRows == 0 ? last.pixels : canvas + footer
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: pixels.count / (width * 4), bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: Comparison

    private static func frame(_ image: CGImage) -> Frame? {
        let width = image.width, height = image.height
        guard width >= buckets, height > 40 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes in
            guard let ctx = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // A scroll bar appears on the right while scrolling, it doesn't belong in the comparison.
        let used = width - min(width / 8, 36), size = used / buckets
        var hashes = [UInt64](repeating: 0, count: height), rows = [UInt8](repeating: 0, count: height * buckets)
        pixels.withUnsafeBytes { bytes in
            for y in 0..<height {
                let line = y * width * 4
                var hash: UInt64 = 14_695_981_039_346_656_037
                for x in 0..<used { hash = (hash ^ UInt64(bytes.loadUnaligned(fromByteOffset: line + x * 4, as: UInt32.self) & 0x00FF_FFFF)) &* 1_099_511_628_211 }
                hashes[y] = hash
                for bucket in 0..<buckets {
                    var sum = 0
                    for x in bucket * size..<(bucket + 1) * size {
                        let p = line + x * 4
                        sum += Int(bytes[p]) * 3 + Int(bytes[p + 1]) * 6 + Int(bytes[p + 2])
                    }
                    rows[y * buckets + bucket] = UInt8(sum / (size * 10))
                }
            }
        }
        let marks = [0, 5, 10].map { phase in
            (0..<height).map { y in
                var hash = UInt64(14_695_981_039_346_656_037)
                for bucket in 0..<buckets { hash = (hash ^ UInt64((Int(rows[y * buckets + bucket]) + phase) / 16)) &* 1_099_511_628_211 }
                return hash
            }
        }
        return Frame(pixels: pixels, hashes: hashes, marks: marks, rows: rows)
    }

    private static func same(_ a: Frame, _ y: Int, _ b: Frame, _ z: Int) -> Bool {
        if a.hashes[y] == b.hashes[z] { return true }
        var difference = 0
        for bucket in 0..<buckets {
            let one = abs(Int(a.rows[y * buckets + bucket]) - Int(b.rows[z * buckets + bucket]))
            if one > 10 { return false }
            difference += one
        }
        return difference <= buckets
    }

    /// The row differs visibly from the row above it.
    private static func changes(_ frame: Frame, _ y: Int) -> Bool {
        (0..<buckets).contains { abs(Int(frame.rows[y * buckets + $0]) - Int(frame.rows[(y - 1) * buckets + $0])) > 4 }
    }

    /// How far the content moved up; `nil` when it can't be determined unambiguously.
    private static func shift(_ a: Frame, _ b: Frame, height: Int, head: Int, foot: Int) -> Int? {
        let range = head..<max(head, height - foot)
        guard range.count > 24 else { return nil }
        // Identical rows vote for an offset. The more common the row, the smaller its vote, otherwise in tables and lists
        // the correct offset would be outvoted by rows that repeat in every item.
        var votes: [Int: Double] = [:]
        for (old, new) in zip([a.hashes] + a.marks, [b.hashes] + b.marks) {
            var places: [UInt64: [Int]] = [:]
            for y in range { places[old[y], default: []].append(y) }
            for z in range { if let found = places[new[z]], found.count <= 24 { for y in found { votes[y - z, default: 0] += 1 / Double(found.count) } } }
        }
        let candidates = votes.sorted { $0.value != $1.value ? $0.value > $1.value : abs($0.key) < abs($1.key) }.prefix(16).map(\.key)

        var scores: [(shift: Int, score: Double)] = []
        for shift in candidates {
            let overlap = max(range.lowerBound, range.lowerBound - shift)..<min(range.upperBound, range.upperBound - shift)
            guard overlap.count >= 24 else { continue }
            var informative = 0, matched = 0
            for z in overlap {
                // Only rows where something changes decide.
                guard z > overlap.lowerBound, changes(b, z) || changes(a, z + shift) else { continue }
                informative += 1
                if same(a, z + shift, b, z) { matched += 1 }
            }
            guard informative >= 8 else { continue }
            scores.append((shift, Double(matched) / Double(informative)))
        }
        guard let best = scores.max(by: { $0.score < $1.score }), best.score >= 0.9 else { return nil }
        // Repeating content fits equally well in several places.
        if scores.contains(where: { $0.shift != best.shift && $0.score > best.score - 0.05 }) { return nil }
        return best.shift
    }
}
