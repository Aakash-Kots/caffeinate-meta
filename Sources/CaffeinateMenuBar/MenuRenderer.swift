import AppKit

/// Draws images for the self-test report. See `SelfTest.snapshot` for why the
/// menu is drawn from its items rather than captured from the screen.
@MainActor
enum MenuRenderer {
    private static let background = NSColor(calibratedWhite: 0.16, alpha: 1)
    private static let scale: CGFloat = 2

    /// The status item's own image (the template SF Symbol it's showing), tinted
    /// white on a dark menu-bar background the way macOS draws a template image.
    static func statusItemPNG(image: NSImage, size: NSSize) -> Data? {
        let padded = NSSize(width: size.width + 16, height: size.height + 8)
        let glyph = tinted(image, color: .white)
        return png(size: padded) {
            background.setFill()
            NSBezierPath(roundedRect: NSRect(origin: .zero, size: padded), xRadius: 6, yRadius: 6).fill()
            let origin = NSPoint(x: 8 + (size.width - glyph.size.width) / 2, y: 4 + (size.height - glyph.size.height) / 2)
            glyph.draw(in: NSRect(origin: origin, size: glyph.size))
        }
    }

    private static func tinted(_ image: NSImage, color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    /// Every item of `menu`, top to bottom, the way macOS lays out a dark menu.
    static func menuPNG(_ menu: NSMenu, caption: String) -> Data? {
        let font = NSFont.menuFont(ofSize: 13)
        let small = NSFont.systemFont(ofSize: 11)
        let rowHeight: CGFloat = 22
        let separatorHeight: CGFloat = 11
        let width: CGFloat = max(320, menu.items.map { measure($0, font: font) }.max() ?? 0) + 60

        var height: CGFloat = 12 + 22  // padding + caption
        for item in menu.items {
            height += item.isSeparatorItem ? separatorHeight : rowHeight + (subtitle(of: item) == nil ? 0 : 14)
        }
        let size = NSSize(width: width, height: height)

        return png(size: size) {
            background.setFill()
            NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 10, yRadius: 10).fill()

            var y = size.height - 6
            for item in menu.items {
                if item.isSeparatorItem {
                    y -= separatorHeight
                    NSColor(white: 1, alpha: 0.15).setFill()
                    NSRect(x: 14, y: y + separatorHeight / 2, width: width - 28, height: 1).fill()
                    continue
                }
                let extra: CGFloat = subtitle(of: item) == nil ? 0 : 14
                y -= rowHeight + extra
                let isHeader = item.isSectionHeader
                let color: NSColor = isHeader ? NSColor(white: 1, alpha: 0.5) : (item.isEnabled ? .white : NSColor(white: 1, alpha: 0.45))
                let itemFont = isHeader ? NSFont.systemFont(ofSize: 11, weight: .semibold) : (item.attributedTitle != nil ? NSFont.systemFont(ofSize: 13, weight: .semibold) : font)
                if item.state == .on {
                    ("✓" as NSString).draw(at: NSPoint(x: 12, y: y + 3 + extra), withAttributes: [.font: font, .foregroundColor: color])
                }
                (item.title as NSString).draw(at: NSPoint(x: 28, y: y + 3 + extra), withAttributes: [.font: itemFont, .foregroundColor: color])
                if let subtitle = subtitle(of: item) {
                    (subtitle as NSString).draw(at: NSPoint(x: 28, y: y + 2), withAttributes: [.font: small, .foregroundColor: NSColor(white: 1, alpha: 0.45)])
                }
                if item.hasSubmenu {
                    ("›" as NSString).draw(at: NSPoint(x: width - 22, y: y + 3 + extra), withAttributes: [.font: font, .foregroundColor: color])
                }
                if !item.keyEquivalent.isEmpty {
                    ("⌘" + item.keyEquivalent.uppercased() as NSString).draw(at: NSPoint(x: width - 40, y: y + 3 + extra), withAttributes: [.font: font, .foregroundColor: NSColor(white: 1, alpha: 0.45)])
                }
            }
            (caption as NSString).draw(at: NSPoint(x: 14, y: 8), withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor(white: 1, alpha: 0.35)])
        }
    }

    private static func subtitle(of item: NSMenuItem) -> String? {
        if #available(macOS 14.4, *) { return item.subtitle }
        return nil
    }

    private static func measure(_ item: NSMenuItem, font: NSFont) -> CGFloat {
        let title = (item.title as NSString).size(withAttributes: [.font: font]).width
        let sub = subtitle(of: item).map { ($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width } ?? 0
        return max(title, sub)
    }

    private static func png(size: NSSize, draw: () -> Void) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
