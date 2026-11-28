import AppKit

let outputDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
let fm = FileManager.default
try? fm.removeItem(atPath: outputDir)
try fm.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

let sizes: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

func renderIcon(px: Int) -> Data? {
    let size = CGFloat(px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high

    // Standard macOS icon squircle inset (~10% margin)
    let inset = size * 0.095
    let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = rect.width * 0.225
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    // Swiss International Signal Red gradient
    let topColor = NSColor(srgbRed: 0.93, green: 0.19, blue: 0.14, alpha: 1.0)
    let bottomColor = NSColor(srgbRed: 0.78, green: 0.11, blue: 0.08, alpha: 1.0)
    if let gradient = NSGradient(starting: topColor, ending: bottomColor) {
        gradient.draw(in: path, angle: -90)
    }

    // Subtle crisp inner highlight
    NSColor.white.withAlphaComponent(0.18).setStroke()
    path.lineWidth = max(1.0, size * 0.012)
    path.stroke()

    // Bold white SF Symbol centered in the squircle
    let symbolConfig = NSImage.SymbolConfiguration(pointSize: rect.width * 0.46, weight: .bold)
        .applying(.init(paletteColors: [.white]))
    if let symbol = NSImage(systemSymbolName: "chart.line.uptrend.xyaxis", accessibilityDescription: "SM Analysis")?
        .withSymbolConfiguration(symbolConfig) {
        let symSize = symbol.size
        let maxDim = rect.width * 0.60
        let scale = min(maxDim / max(symSize.width, 1), maxDim / max(symSize.height, 1))
        let drawW = symSize.width * scale
        let drawH = symSize.height * scale
        let drawRect = NSRect(
            x: (size - drawW) / 2,
            y: (size - drawH) / 2,
            width: drawW,
            height: drawH
        )
        symbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for entry in sizes {
    guard let data = renderIcon(px: entry.px) else {
        fputs("Failed to render \(entry.name)\n", stderr)
        exit(1)
    }
    try data.write(to: URL(fileURLWithPath: "\(outputDir)/\(entry.name)"))
}
