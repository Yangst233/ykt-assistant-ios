import SwiftUI

enum InkMode: String, CaseIterable {
    case system = "跟随系统"
    case smart = "智能适应"
    case custom = "自定义"
}

struct WallpaperSample {
    private let side = 64
    private var pixels = [UInt8]()
    private var size = CGSize.zero

    init(_ image: UIImage?) {
        guard let image, let cg = image.cgImage else { return }
        size = image.size
        let count = side
        pixels = Array(repeating: 0, count: count * count)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: count, height: count, bitsPerComponent: 8,
                                    bytesPerRow: count, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            context?.draw(cg, in: CGRect(x: 0, y: 0, width: CGFloat(count), height: CGFloat(count)))
        }
    }

    func brightness(_ frame: CGRect, screen: CGSize) -> (mean: Double, mixed: Bool)? {
        guard size.width > 0, size.height > 0, screen.width > 0, screen.height > 0, frame.midY.isFinite else { return nil }
        let scale = max(screen.width / size.width, screen.height / size.height)
        var samples: [Double] = []
        for row in -1...1 {
            for col in -3...3 {
                let dx = frame.midX + CGFloat(col) * frame.width / 8 - screen.width / 2
                let dy = frame.midY + CGFloat(row) * min(12, frame.height / 3) - screen.height / 2
                let x = min(side - 1, max(0, Int((0.5 + dx / (scale * size.width)) * CGFloat(side))))
                let y = min(side - 1, max(0, Int((0.5 + dy / (scale * size.height)) * CGFloat(side))))
                samples.append(Double(pixels[y * side + x]) / 255)
            }
        }
        return (samples.reduce(0, +) / Double(samples.count), (samples.max() ?? 0) - (samples.min() ?? 0) > 0.42)
    }
}

struct LocalInk: ViewModifier {
    let header: Bool
    @EnvironmentObject private var appearance: AppAppearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frame = CGRect.zero
    @State private var white = false
    @State private var mixed = false

    func body(content: Content) -> some View {
        if appearance.inkMode == .smart, appearance.wallpaper != nil {
            content
                .foregroundStyle(white ? Color.white : Color.black)
                .environment(\.colorScheme, white ? .dark : .light)
                .shadow(color: mixed ? (white ? Color.black : Color.white).opacity(0.7) : .clear, radius: 1.5)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: white)
                .onGeometryChange(for: CGRect.self) { proxy in
                    let box = proxy.frame(in: .global)
                    return CGRect(x: box.minX, y: (box.minY / 8).rounded() * 8, width: box.width, height: box.height)
                } action: { box in frame = box; update(box) }
                .onChange(of: appearance.wallpaperOverlayOpacity) { _, _ in update(frame) }
                .onChange(of: appearance.glassDensity) { _, _ in update(frame) }
                .onChange(of: appearance.containerMaterial) { _, _ in update(frame) }
                .onChange(of: appearance.wallpaper) { _, _ in update(frame) }
                .onChange(of: scheme) { _, _ in update(frame) }
        } else { content }
    }

    private func update(_ box: CGRect) {
        guard let sample = appearance.sample.brightness(box, screen: UIScreen.main.bounds.size) else { return }
        let shade: Double
        switch appearance.containerMaterial {
        case .standard: shade = 1
        case .regularGlass: shade = 0.72
        case .clearGlass: shade = 0.82
        case .frosted: shade = 0.76
        }
        let transmission = (1 - appearance.wallpaperOverlayOpacity) * (header ? 1 : 1 - appearance.glassDensity * shade)
        let level = sample.mean * transmission + (scheme == .dark ? 0 : 1 - transmission)
        if level < 0.44 { white = true }
        if level > 0.52 { white = false }
        mixed = sample.mixed && transmission > 0.4
    }
}
