import ImageIO
import SwiftUI
import UIKit

/// A sheet decoded for viewing: the full image, and a smaller one that shows
/// at once while tiles draw.
struct LoadedSheet: @unchecked Sendable {
    let full: CGImage
    let preview: CGImage

    /// Decodes the file at `url`. Run this off the main thread. A sheet of
    /// more than ~100 megapixels is downsampled to 8192 px on its long edge so
    /// memory stays bounded; smaller ones keep every pixel.
    static func load(url: URL, previewPixels: Int) -> LoadedSheet? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        func thumbnail(_ pixels: Int) -> CGImage? {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              let preview = thumbnail(previewPixels)
        else { return nil }
        let full: CGImage?
        if width * height > 100_000_000 {
            full = thumbnail(8192)
        } else {
            // Decoded once, so drawing tiles does not decode the file again.
            full = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        return full.map { LoadedSheet(full: $0, preview: preview) }
    }
}

/// Pinch to zoom, pan, and double tap to jump between fit and 100 % (one
/// image pixel per screen pixel). The picture is drawn in tiles at the
/// resolution on screen from the image's own pixels, so it stays sharp at any
/// zoom and never needs one huge texture.
struct ZoomableImage: UIViewRepresentable {
    let sheet: LoadedSheet

    func makeUIView(context: Context) -> ZoomScrollView {
        ZoomScrollView(sheet: sheet)
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {}
}

/// Draws a CGImage in tiles. The view is as large as the image in pixels, so
/// a tile's rect is the pixel region to draw.
private final class TiledImageView: UIView {
    private let image: CGImage

    override class var layerClass: AnyClass { CATiledLayer.self }

    init(image: CGImage) {
        self.image = image
        super.init(frame: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        backgroundColor = .clear
        let tiled = layer as! CATiledLayer
        tiled.tileSize = CGSize(width: 512, height: 512)
        tiled.levelsOfDetail = 5  // down to 1/16: the whole sheet on a phone
        tiled.levelsOfDetailBias = 3  // and up to 8x: past 100 %
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let area = rect.integral.intersection(bounds)
        guard !area.isNull, area.width > 0, area.height > 0, let piece = image.cropping(to: area) else { return }
        context.interpolationQuality = .high
        context.translateBy(x: area.minX, y: area.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(piece, in: CGRect(x: 0, y: 0, width: area.width, height: area.height))
    }
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let content = UIView()
    private let imageSize: CGSize
    private var laidOutSize: CGSize = .zero

    init(sheet: LoadedSheet) {
        imageSize = CGSize(width: sheet.full.width, height: sheet.full.height)
        super.init(frame: .zero)
        backgroundColor = .clear
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        bouncesZoom = true
        delegate = self
        content.frame = CGRect(origin: .zero, size: imageSize)
        let preview = UIImageView(image: UIImage(cgImage: sheet.preview))
        preview.frame = content.bounds
        content.addSubview(preview)
        content.addSubview(TiledImageView(image: sheet.full))
        addSubview(content)
        contentSize = imageSize
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { nil }

    private var fitScale: CGFloat {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return 1 }
        return min(bounds.width / imageSize.width, bounds.height / imageSize.height)
    }

    /// One image pixel per screen pixel.
    private var actualPixelsScale: CGFloat { 1 / max(traitCollection.displayScale, 1) }

    override func layoutSubviews() {
        super.layoutSubviews()
        if laidOutSize != bounds.size {
            laidOutSize = bounds.size
            minimumZoomScale = fitScale
            maximumZoomScale = max(actualPixelsScale * 4, fitScale * 4)
            zoomScale = fitScale
        }
        centre()
    }

    private func centre() {
        let size = content.frame.size
        contentInset = UIEdgeInsets(
            top: max((bounds.height - size.height) / 2, 0), left: max((bounds.width - size.width) / 2, 0),
            bottom: 0, right: 0)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        if zoomScale > fitScale * 1.01 {
            setZoomScale(fitScale, animated: true)
        } else {
            let target = min(max(actualPixelsScale, fitScale * 1.5), maximumZoomScale)
            let point = tap.location(in: content)
            let width = bounds.width / target
            let height = bounds.height / target
            zoom(to: CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height),
                 animated: true)
        }
    }
}
