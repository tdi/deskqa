import CoreGraphics
import Foundation

/// Finding an icon by a description of it.
///
/// In a picture of a whole window the local model overlooks small icons or points beside them. So everything that could be an icon is
/// cut out and laid on a sheet, large and apart from the rest; the model points at a cell, and the click goes to the middle of the icon.
enum Icons {
    /// Cells across and down. Each is large enough for the model, and a sheet has the shape it reads best.
    private static let across = 6, down = 4, cell = 160

    /// What stands alone and has the shape of an icon, in pixels of the picture. `scale`: pixels to a point.
    static func candidates(in picture: CGImage, scale: CGFloat) -> [CGRect] {
        let width = Int(CGFloat(picture.width) / scale), height = Int(CGFloat(picture.height) / scale)
        guard width > 8, height > 8, let pixels = draw(picture, width: width, height: height) else { return [] }
        // Where the colour changes, made two points wider, so that the strokes of one icon and the letters of one line hang together.
        var ink = [Bool](repeating: false, count: width * height)
        for y in 0..<height - 1 {
            for x in 0..<width - 1 {
                let at = (y * width + x) * 4
                func differs(_ other: Int) -> Bool { (0..<3).contains { abs(Int(pixels[at + $0]) - Int(pixels[other + $0])) > 18 } }
                guard differs(at + 4) || differs(at + width * 4) else { continue }
                for wideY in max(0, y - 1)...min(height - 1, y + 2) { for wideX in max(0, x - 1)...min(width - 1, x + 2) { ink[wideY * width + wideX] = true } }
            }
        }
        var found: [CGRect] = [], waiting: [Int] = []
        for start in ink.indices where ink[start] {
            var (left, right, top, bottom) = (width, 0, height, 0)
            ink[start] = false
            waiting.append(start)
            while let at = waiting.popLast() {
                let x = at % width, y = at / width
                (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), max(bottom, y))
                for (nextX, nextY) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where (0..<width).contains(nextX) && (0..<height).contains(nextY) {
                    let next = nextY * width + nextX
                    if ink[next] { ink[next] = false; waiting.append(next) }
                }
            }
            let size = CGSize(width: right - left + 1, height: bottom - top + 1)
            // Text is a long line, a frame or a panel is large.
            guard min(size.width, size.height) >= 8, max(size.width, size.height) <= 160, max(size.width, size.height) < 2.2 * min(size.width, size.height) else { continue }
            found.append(CGRect(x: CGFloat(left) * scale, y: CGFloat(top) * scale, width: size.width * scale, height: size.height * scale))
        }
        return found
    }

    /// Whether this is a word, or a button with a word in it. An icon can stand in a line of text too, before its name.
    static func isText(_ box: CGRect, _ lines: [Element]) -> Bool {
        lines.contains { line in
            guard line.label.count(where: \.isLetter) > 1 else { return false }
            if box.contains(CGPoint(x: line.frame.midX, y: line.frame.midY)) { return true }
            return line.frame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: box.midX, y: box.midY)) && box.width > 0.4 * line.frame.width
        }
    }

    private static func draw(_ picture: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes in
            guard let canvas = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            canvas.interpolationQuality = .high
            canvas.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    /// The same with its full contrast: the model overlooks pale icons.
    private static func clear(_ cut: CGImage) -> CGImage? {
        guard var pixels = draw(cut, width: cut.width, height: cut.height) else { return nil }
        let colours = pixels.indices.lazy.filter { $0 % 4 != 3 }
        var low = 255, high = 0
        for at in colours { (low, high) = (min(low, Int(pixels[at])), max(high, Int(pixels[at]))) }
        guard high > low else { return cut }
        for at in colours { pixels[at] = UInt8((Int(pixels[at]) - low) * 255 / (high - low)) }
        return CGDataProvider(data: Data(pixels) as CFData).flatMap {
            CGImage(
                width: cut.width, height: cut.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: cut.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent
            )
        }
    }

    static func sheet(_ icons: [CGRect], of picture: CGImage) -> CGImage? {
        guard let canvas = CGContext(
            data: nil, width: across * cell, height: down * cell, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: across * cell, height: down * cell))
        canvas.interpolationQuality = .high
        for (index, icon) in icons.enumerated() {
            let edge = max(icon.width, icon.height) * 1.2
            let part = CGRect(x: icon.midX - edge / 2, y: icon.midY - edge / 2, width: edge, height: edge).integral
                .intersection(CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
            guard let cut = picture.cropping(to: part).flatMap(clear) else { continue }
            let zoom = 104 / max(part.width, part.height), size = CGSize(width: part.width * zoom, height: part.height * zoom)
            let middle = CGPoint(x: (Double(index % across) + 0.5) * Double(cell), y: Double(down * cell) - (Double(index / across) + 0.5) * Double(cell))
            // The whole cell in the colour around the icon: black squares on white confuse the model.
            if let corner = draw(cut, width: cut.width, height: cut.height) {
                canvas.setFillColor(red: CGFloat(corner[0]) / 255, green: CGFloat(corner[1]) / 255, blue: CGFloat(corner[2]) / 255, alpha: 1)
                canvas.fill(CGRect(x: middle.x - CGFloat(cell) / 2, y: middle.y - CGFloat(cell) / 2, width: CGFloat(cell), height: CGFloat(cell)))
            }
            canvas.draw(cut, in: CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height))
        }
        return canvas.makeImage()
    }

    /// Two of the same: an icon in every row of a list, for example.
    static func alike(_ one: CGRect, _ other: CGRect, in picture: CGImage) -> Bool {
        guard abs(one.width - other.width) < 0.25 * one.width, abs(one.height - other.height) < 0.25 * one.height else { return false }
        func small(_ box: CGRect) -> [UInt8]? { picture.cropping(to: box.integral).flatMap(clear).flatMap { draw($0, width: 12, height: 12) } }
        guard let a = small(one), let b = small(other) else { return false }
        return zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } < a.count * 20
    }

    /// Where the thing that looks like `target` is, in the coordinates of the app.
    static func find(_ target: String, in app: any Driver) throws -> CGPoint {
        for _ in 0..<2 {
            let (image, frame) = try app.view()
            let scale = CGFloat(image.width) / frame.width
            let lines = try ScreenApp.lines(in: image, frame: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let icons = candidates(in: image, scale: scale).filter { !isText($0, lines) }
            guard let icon = try pick(target, from: icons, of: image) else { throw Failure(text: "no icon looks like \"\(target)\" (\(icons.count) seen)") }
            let same = icons.count { alike(icon, $0, in: image) }
            guard same < 2 else { throw Failure(text: "\(same) icons look like \"\(target)\"") }
            // The model takes seconds, and the screen may have changed.
            let (now, place) = try app.view()
            let area = CGRect(x: icon.minX / scale, y: icon.minY / scale, width: icon.width / scale, height: icon.height / scale)
            if place.size == frame.size, ScreenApp.alike(image, now, area, windowWidth: frame.width) { return CGPoint(x: place.minX + area.midX, y: place.minY + area.midY) }
        }
        throw Failure(text: "the window keeps changing where \"\(target)\" is")
    }

    /// The icon the model points at, of any number; nil when it sees none.
    static func pick(_ target: String, from icons: [CGRect], of picture: CGImage) throws -> CGRect? {
        var left = icons
        while !left.isEmpty {
            var winners: [CGRect] = []
            for start in stride(from: 0, to: left.count, by: across * down) {
                let shown = Array(left[start...].prefix(across * down))
                guard let sheet = sheet(shown, of: picture), let point = try model().point(to: target, in: sheet) else { continue }
                let index = min(across - 1, Int(point.x * Double(across))) + across * min(down - 1, Int(point.y * Double(down)))
                if index < shown.count { winners.append(shown[index]) }
            }
            if winners.count < 2 || winners.count == left.count { return winners.count == 1 ? winners[0] : nil }
            left = winners   // of several sheets the winners meet once more
        }
        return nil
    }
}
