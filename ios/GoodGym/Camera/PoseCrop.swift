import Foundation

/// Top-left, upright source pixels. The padded ROI may extend outside the camera frame.
struct PoseCrop {
    let pixels: CGRect
    let sourceWidth: Int
    let sourceHeight: Int

    init?(bounds: CGRect, sourceWidth: Int, sourceHeight: Int) {
        guard sourceWidth > 0, sourceHeight > 0, !bounds.isInfinite, !bounds.isNull,
              bounds.width > 0, bounds.height > 0,
              bounds.intersects(CGRect(x: 0, y: 0, width: 1, height: 1)) else { return nil }
        let w = CGFloat(sourceWidth), h = CGFloat(sourceHeight)
        let width = max(bounds.width * w, bounds.height * h * 192 / 256) * 1.25
        let height = width * 256 / 192
        let left = bounds.midX * w - width / 2, top = bounds.midY * h - height / 2
        guard width.isFinite, height.isFinite, left.isFinite, top.isFinite,
              width >= 1, height >= 1, width < 1e8 else { return nil }
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        pixels = CGRect(x: left, y: top, width: width, height: height)
    }

    func fullImagePoint(x: Double, y: Double) -> CGPoint {
        CGPoint(x: (pixels.minX + CGFloat(x) * pixels.width) / CGFloat(sourceWidth),
                y: (pixels.minY + CGFloat(y) * pixels.height) / CGFloat(sourceHeight))
    }

    private struct Axis {
        let first: Int?
        let second: Int?
        let fraction: Float
    }

    private func axis(start: CGFloat, span: CGFloat, sourceLength: Int, count: Int) -> [Axis] {
        // The training extractor passes a Float32 forward affine to cv2.warpAffine.
        let scale = Double(Float(CGFloat(count) / span)), shift = Double(Float(-start * CGFloat(count) / span))
        return (0..<count).map { i in
            let value = (Double(i) - shift) / scale
            let floorValue = Int(floor(value))
            return Axis(first: (0..<sourceLength).contains(floorValue) ? floorValue : nil,
                        second: (0..<sourceLength).contains(floorValue + 1) ? floorValue + 1 : nil,
                        fraction: Float(value - Double(floorValue)))
        }
    }

    /// Warp the original BGRA frame directly to RGB CHW. The detector tensor is never used as a pose image.
    func prepare(_ bytes: UnsafePointer<UInt8>, rowBytes: Int, into output: UnsafeMutablePointer<Float>) {
        let cols = axis(start: pixels.minX, span: pixels.width, sourceLength: sourceWidth, count: 192)
        let rows = axis(start: pixels.minY, span: pixels.height, sourceLength: sourceHeight, count: 256)
        let means: [Float] = [123.675, 116.28, 103.53], std: [Float] = [58.395, 57.12, 57.375]
        for y in 0..<256 {
            let row = rows[y]
            let upper = row.first.map { bytes.advanced(by: $0 * rowBytes) }
            let lower = row.second.map { bytes.advanced(by: $0 * rowBytes) }
            for x in 0..<192 {
                let col = cols[x]
                let left = col.first.map { $0 * 4 }, right = col.second.map { $0 * 4 }
                for rgb in 0..<3 {
                    let component = 2 - rgb
                    let a = Float(left.flatMap { upper?[$0 + component] } ?? 0)
                    let b = Float(right.flatMap { upper?[$0 + component] } ?? 0)
                    let c = Float(left.flatMap { lower?[$0 + component] } ?? 0)
                    let d = Float(right.flatMap { lower?[$0 + component] } ?? 0)
                    let top = a + (b - a) * col.fraction, bottom = c + (d - c) * col.fraction
                    let value = (top + (bottom - top) * row.fraction).rounded(.toNearestOrEven)
                    output[rgb * 256 * 192 + y * 192 + x] = (value - means[rgb]) / std[rgb]
                }
            }
        }
    }
}
