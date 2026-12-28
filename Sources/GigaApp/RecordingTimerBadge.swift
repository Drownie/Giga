import AppKit

enum RecordingTimerBadge {
    static func image(time: String, paused: Bool) -> NSImage {
        let title = NSAttributedString(string: time, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
        ])
        let size = NSSize(width: ceil(title.size().width) + 25, height: 18)
        // An opaque background keeps the digits legible even when the wallpaper
        // and the system appearance suggest different menu-bar foregrounds.
        let image = NSImage(size: size, flipped: false) { bounds in
            NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
            NSColor.white.setFill()
            if paused {
                NSBezierPath(rect: NSRect(x: 6, y: 5, width: 2, height: 8)).fill()
                NSBezierPath(rect: NSRect(x: 10, y: 5, width: 2, height: 8)).fill()
            } else {
                NSBezierPath(ovalIn: NSRect(x: 5, y: 5, width: 8, height: 8)).fill()
            }
            title.draw(at: NSPoint(x: 17, y: floor((bounds.height - title.size().height) / 2)))
            return true
        }
        image.isTemplate = false
        return image
    }
}
