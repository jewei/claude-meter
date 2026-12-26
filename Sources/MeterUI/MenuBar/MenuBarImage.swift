import AppKit
import MeterApp
import SwiftUI

/// Draws ``MenuBarLabel`` for the status button: the ink as the button's template image, and
/// the red "0" pill as a colored image on top.
///
/// The system dims a button's template image on the menu bar of an inactive display as much as
/// every other item. It dims a colored image only a little, and never dims views added to the
/// button. So everything is a template except the pill, the one alert that keeps its color.
/// Both images have the same size, so the pill lines up with the bolt.
struct MenuBarImage {
    /// The icon, the numbers, and the stale dot, as a template. Paused and not set up draw it
    /// in the secondary color, which a template keeps as a lower opacity.
    let ink: NSImage
    /// The red "0" pill. Nil unless no energy is left.
    let badge: NSImage?

    private struct Render: Sendable {
        let scale: CGFloat
        let image: CGImage
    }

    private struct LoadingKey: Hashable {
        let isDimmed: Bool
        let padding: CGFloat
        let height: CGFloat
        let scales: [CGFloat]
    }

    private struct LoadingBase {
        let size: CGSize
        let frames: [Render]
    }

    /// Cached 0-degree template bitmaps for the spinning loading arrow, keyed by geometry and
    /// dimness. Rotating the cached CGImage in a CGContext avoids rebuilding SwiftUI
    /// `ImageRenderer` graphs at 30 fps.
    @MainActor private static var loadingCache: [LoadingKey: LoadingBase] = [:]
    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// The label with `padding` on each side, centered in `height`. Nil when nothing renders.
    @MainActor static func make(
        _ label: MenuBarLabel, padding: CGFloat, height: CGFloat, scales: Set<CGFloat>
    ) -> MenuBarImage? {
        let sortedScales = scales.sorted()
        guard !sortedScales.isEmpty else { return nil }
        if label.model.icon == .loading, label.model.text == nil {
            return loadingImage(
                label, padding: padding, height: height, sortedScales: sortedScales)
        }
        var inkLabel = label
        inkLabel.layer = .ink
        guard
            let (ink, size) = template(
                inkLabel, padding: padding, height: height, sortedScales: sortedScales)
        else { return nil }
        let badge: NSImage?
        if label.model.icon == .bolt(.exhausted) {
            var badgeLabel = label
            badgeLabel.layer = .badge
            badge = colored(badgeLabel, size: size, sortedScales: sortedScales)
        } else {
            badge = nil
        }
        return MenuBarImage(ink: ink, badge: badge)
    }

    /// Draws the loading arrow by rotating its cached 0-degree template bitmap around the center.
    @MainActor private static func loadingImage(
        _ label: MenuBarLabel, padding: CGFloat, height: CGFloat, sortedScales: [CGFloat]
    ) -> MenuBarImage? {
        let key = LoadingKey(
            isDimmed: label.model.isDimmed, padding: padding, height: height, scales: sortedScales)
        let base: LoadingBase
        if let cached = loadingCache[key] {
            base = cached
        } else {
            var staticLabel = label
            staticLabel.layer = .ink
            staticLabel.animatesLoading = false
            guard
                let built = renderTemplateFrames(
                    staticLabel, padding: padding, height: height, sortedScales: sortedScales)
            else { return nil }
            if loadingCache.count >= 8 { loadingCache.removeAll(keepingCapacity: true) }
            loadingCache[key] = built
            base = built
        }

        let angle =
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? 0 : MenuBarLabel.loadingAngle(at: Date())
        let image = NSImage(size: base.size)
        for frame in base.frames {
            let cgImage = angle == 0 ? frame.image : rotated(frame.image, degrees: angle)
            guard let cgImage else { continue }
            let bitmap = NSBitmapImageRep(cgImage: cgImage)
            bitmap.size = base.size
            image.addRepresentation(bitmap)
        }
        guard !image.representations.isEmpty else { return nil }
        image.isTemplate = true
        return MenuBarImage(ink: image, badge: nil)
    }

    /// One bitmap for each scale. The template uses only the alpha of the dark ink.
    @MainActor private static func template(
        _ content: some View, padding: CGFloat, height: CGFloat, sortedScales: [CGFloat]
    ) -> (NSImage, CGSize)? {
        guard
            let rendered = renderTemplateFrames(
                content, padding: padding, height: height, sortedScales: sortedScales)
        else { return nil }
        let image = NSImage(size: rendered.size)
        for frame in rendered.frames {
            let bitmap = NSBitmapImageRep(cgImage: frame.image)
            bitmap.size = rendered.size
            image.addRepresentation(bitmap)
        }
        guard !image.representations.isEmpty else { return nil }
        image.isTemplate = true
        return (image, rendered.size)
    }

    /// Measures and rasterizes `content` at each scale using a single `ImageRenderer`.
    @MainActor private static func renderTemplateFrames(
        _ content: some View, padding: CGFloat, height: CGFloat, sortedScales: [CGFloat]
    ) -> LoadingBase? {
        let renderer = ImageRenderer(content: content.environment(\.colorScheme, .light))
        var targetSize: CGSize?
        var frames: [Render] = []
        frames.reserveCapacity(sortedScales.count)
        for scale in sortedScales {
            renderer.scale = scale
            var cgImage: CGImage?
            renderer.render { naturalSize, draw in
                guard naturalSize.width > 0, naturalSize.height > 0 else { return }
                // A whole number of points keeps every scale the same size and the text on the
                // pixel grid.
                let size =
                    targetSize
                    ?? CGSize(width: ceil(naturalSize.width) + 2 * padding, height: height)
                targetSize = size
                cgImage = renderCentered(
                    naturalSize: naturalSize, targetSize: size, scale: scale, draw: draw)
            }
            if let cgImage { frames.append(Render(scale: scale, image: cgImage)) }
        }
        guard let size = targetSize, !frames.isEmpty else { return nil }
        return LoadingBase(size: size, frames: frames)
    }

    /// Drawn ahead of time for both appearances and each scale, because AppKit can draw the
    /// image on any thread and in the appearance of each menu bar. The drawing handler only
    /// picks one.
    @MainActor private static func colored(
        _ content: some View, size: CGSize, sortedScales: [CGFloat]
    ) -> NSImage? {
        let lightRenders = renderScheme(
            content, scheme: .light, size: size, sortedScales: sortedScales)
        let darkRenders = renderScheme(
            content, scheme: .dark, size: size, sortedScales: sortedScales)
        guard !lightRenders.isEmpty || !darkRenders.isEmpty else { return nil }
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let isDark =
                NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let matching = isDark ? darkRenders : lightRenders
            let deviceScale = abs(context.userSpaceToDeviceSpaceTransform.a)
            guard let render = matching.first(where: { $0.scale >= deviceScale }) ?? matching.last
            else { return false }
            context.draw(render.image, in: rect)
            return true
        }
        // A cached drawing would keep the first appearance on every menu bar.
        image.cacheMode = .never
        return image
    }

    @MainActor private static func renderScheme(
        _ content: some View, scheme: ColorScheme, size: CGSize, sortedScales: [CGFloat]
    ) -> [Render] {
        let renderer = ImageRenderer(content: content.environment(\.colorScheme, scheme))
        var renders: [Render] = []
        renders.reserveCapacity(sortedScales.count)
        for scale in sortedScales {
            renderer.scale = scale
            var cgImage: CGImage?
            renderer.render { naturalSize, draw in
                guard naturalSize.width > 0, naturalSize.height > 0 else { return }
                cgImage = renderCentered(
                    naturalSize: naturalSize, targetSize: size, scale: scale, draw: draw)
            }
            if let cgImage { renders.append(Render(scale: scale, image: cgImage)) }
        }
        return renders
    }

    private static func renderCentered(
        naturalSize: CGSize, targetSize: CGSize, scale: CGFloat, draw: (CGContext) -> Void
    ) -> CGImage? {
        let pixelWidth = max(1, Int((targetSize.width * scale).rounded()))
        let pixelHeight = max(1, Int((targetSize.height * scale).rounded()))
        guard
            let context = CGContext(
                data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
                bytesPerRow: 0, space: rgbColorSpace, bitmapInfo: bitmapInfo)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(
            x: (targetSize.width - naturalSize.width) / 2,
            y: (targetSize.height - naturalSize.height) / 2)
        draw(context)
        return context.makeImage()
    }

    private static func rotated(_ image: CGImage, degrees: Double) -> CGImage? {
        let width = image.width
        let height = image.height
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: rgbColorSpace, bitmapInfo: bitmapInfo)
        else { return nil }
        context.interpolationQuality = .high
        let halfW = CGFloat(width) / 2
        let halfH = CGFloat(height) / 2
        context.translateBy(x: halfW, y: halfH)
        // CoreGraphics is y-up, so clockwise SwiftUI rotation is negative radians.
        context.rotate(by: -degrees * .pi / 180)
        context.translateBy(x: -halfW, y: -halfH)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
