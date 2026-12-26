// Turns square artwork into Resources/AppIcon.icns.
// Usage: swift scripts/make-icon.swift artwork.png
import AppKit

let source = NSImage(contentsOfFile: CommandLine.arguments[1])!
let folder = FileManager.default.temporaryDirectory.appending(path: "AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func render(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current!.imageInterpolation = .high
    // Apple's icon grid: an 824-point rounded square on a 1024-point canvas.
    let side = Double(pixels) * 824 / 1024, inset = (Double(pixels) - side) / 2
    let frame = NSRect(x: inset, y: inset, width: side, height: side)
    let radius = side * 0.2257
    NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).addClip()
    source.draw(in: frame)
    return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    try render(points).write(to: folder.appending(path: "icon_\(points)x\(points).png"))
    try render(points * 2).write(to: folder.appending(path: "icon_\(points)x\(points)@2x.png"))
}

let tool = Process()
tool.executableURL = URL(filePath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", folder.path, "-o", "Resources/AppIcon.icns"]
try tool.run()
tool.waitUntilExit()
exit(tool.terminationStatus)
