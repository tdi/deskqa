import CoreGraphics
import Foundation

/// Working in an app that stays behind the others: the user keeps the front, the keyboard and the pointer.
enum Background {
    /// For the scenario that runs now, or for the whole MCP server.
    nonisolated(unsafe) static var isOn = false

    /// Makes a mouse event one for this window, whatever lies over it. An app looks for the place in the window, which only a function without documentation can set.
    static func aim(_ event: CGEvent, at window: ScreenApp.Window) throws {
        guard let function = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else {   // -2: in all that is loaded
            throw Failure(text: "this macOS does not let deskqa click in the background; leave \"background\" out")
        }
        // The number of the window: the one the event is for, the one under the pointer, and the one there that can take it.
        for field in [51, 91, 92] as [UInt32] { event.setIntegerValueField(CGEventField(rawValue: field)!, value: Int64(window.id)) }
        unsafeBitCast(function, to: (@convention(c) (CGEvent, CGPoint) -> Void).self)(event, CGPoint(x: event.location.x - window.frame.minX, y: event.location.y - window.frame.minY))
    }

    /// Whether at least a hundredth of the window shows between those in front of it.
    static func shows(_ window: CGRect, behind others: [CGRect]) -> Bool {
        var parts = [window]
        for other in others {
            parts = parts.flatMap { part -> [CGRect] in
                let cut = part.intersection(other)
                guard !cut.isEmpty else { return [part] }
                return [
                    CGRect(x: part.minX, y: part.minY, width: part.width, height: cut.minY - part.minY), CGRect(x: part.minX, y: cut.maxY, width: part.width, height: part.maxY - cut.maxY),
                    CGRect(x: part.minX, y: cut.minY, width: cut.minX - part.minX, height: cut.height), CGRect(x: cut.maxX, y: cut.minY, width: part.maxX - cut.maxX, height: cut.height),
                ].filter { $0.width > 0 && $0.height > 0 }
            }
        }
        return parts.reduce(0) { $0 + $1.width * $1.height } * 100 >= window.width * window.height
    }
}
