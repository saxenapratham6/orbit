// Renders Orbit's icons from the logo code in Sources/Orbit/UI/OrbitLogo.swift.
// Run through ./Scripts/make-icons.sh, which compiles this together with that file.
import AppKit
import ImageIO
import UniformTypeIdentifiers

func write(_ image: CGImage, _ path: String) {
    let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, image, nil)
    CGImageDestinationFinalize(dst)
}

let out = CommandLine.arguments[1]
let iconset = out + "/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: iconset, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    write(OrbitBrand.renderIcon(pixels: points * scale, style: .macApp),
          "\(iconset)/icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png")
}
for px in [16, 32, 48, 128] { write(OrbitBrand.renderIcon(pixels: px, style: .fullBleed), "\(out)/ext-\(px).png") }
write(OrbitBrand.renderIcon(pixels: 512, style: .macApp), "\(out)/preview.png")
