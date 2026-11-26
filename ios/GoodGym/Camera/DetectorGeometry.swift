import Foundation

/// Pixel-center resize used by the 416 × 416 YOLOX detector. No axis is mirrored.
struct DetectorLetterbox {
    static let side = 416
    struct Sample {
        let low: Int
        let high: Int
        let lowWeight: Int
        let highWeight: Int
    }

    let sourceWidth: Int
    let sourceHeight: Int
    let ratio: Double
    let width: Int
    let height: Int
    let columns: [Sample]
    let rows: [Sample]

    init?(sourceWidth: Int, sourceHeight: Int) {
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }
        let ratio = min(Double(Self.side) / Double(sourceWidth), Double(Self.side) / Double(sourceHeight))
        let width = Int(Double(sourceWidth) * ratio), height = Int(Double(sourceHeight) * ratio)
        guard width > 0, height > 0 else { return nil }
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.ratio = ratio
        self.width = width
        self.height = height
        columns = Self.axis(source: sourceWidth, count: width)
        rows = Self.axis(source: sourceHeight, count: height)
    }

    private static func axis(source: Int, count: Int) -> [Sample] {
        let factor = Double(source) / Double(count)
        return (0..<count).map { i in
            let coordinate = Float((Double(i) + 0.5) * factor - 0.5)
            let lower = Int(floor(coordinate)), fraction = coordinate - Float(lower)
            return Sample(low: max(0, min(lower, source - 1)), high: max(0, min(lower + 1, source - 1)),
                          lowWeight: Int(((1 - fraction) * 2048).rounded(.toNearestOrEven)),
                          highWeight: Int((fraction * 2048).rounded(.toNearestOrEven)))
        }
    }

    func normalized(_ box: CGRect) -> CGRect {
        let w = CGFloat(ratio * Double(sourceWidth)), h = CGFloat(ratio * Double(sourceHeight))
        return CGRect(x: box.minX / w, y: box.minY / h, width: box.width / w, height: box.height / h)
    }

    /// BGRA input; B, G, R planes of 0...255 floats with gray right and bottom padding.
    func prepare(_ bytes: UnsafePointer<UInt8>, rowBytes: Int, into output: UnsafeMutablePointer<Float>) {
        let plane = Self.side * Self.side
        output.update(repeating: 114, count: 3 * plane)
        for y in 0..<height {
            let row = rows[y], upper = row.low * rowBytes, lower = row.high * rowBytes
            for x in 0..<width {
                let column = columns[x], left = column.low * 4, right = column.high * 4
                let offset = y * Self.side + x
                for channel in 0..<3 {
                    let a = Int(bytes[upper + left + channel]), b = Int(bytes[upper + right + channel])
                    let c = Int(bytes[lower + left + channel]), d = Int(bytes[lower + right + channel])
                    // Mirror OpenCV's 8-bit INTER_LINEAR fixed-point filter, including its vertical rounding.
                    let top = (a * column.lowWeight + b * column.highWeight) >> 4
                    let bottom = (c * column.lowWeight + d * column.highWeight) >> 4
                    let value = ((top * row.lowWeight) >> 16) + ((bottom * row.highWeight) >> 16)
                    output[channel * plane + offset] = Float((value + 2) >> 2)
                }
            }
        }
    }
}

enum DetectorNMS {
    struct Candidate {
        let box: CGRect
        let score: Float
        let label: Int
        let anchor: Int
    }

    /// Global top 100 after class-wise NMS. Its per-class limit of 200 cannot affect these 100.
    static func people(in input: [Candidate]) -> [CGRect] {
        guard input.contains(where: { $0.label == 0 }) else { return [] }
        // When every candidate fits in the global limit, other classes cannot displace a person.
        let candidates = input.count <= 100 ? input.filter { $0.label == 0 } : input
        let ordered = candidates.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.label != $1.label { return $0.label < $1.label }
            return $0.anchor < $1.anchor
        }
        var kept: [Int: [CGRect]] = [:]
        var total = 0
        for candidate in ordered {
            if kept[candidate.label]?.contains(where: { overlap($0, candidate.box) > 0.65 }) == true { continue }
            kept[candidate.label, default: []].append(candidate.box)
            total += 1
            if total == 100 { break }
        }
        return kept[0] ?? []
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull else { return 0 }
        let intersection = i.width * i.height
        let union = a.width * a.height + b.width * b.height - intersection
        return union > 0 ? intersection / union : 0
    }
}
