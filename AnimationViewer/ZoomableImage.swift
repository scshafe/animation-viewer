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

/// A sheet as a view of its own pixel size: the preview underneath at once,
/// the sharp tiles on top as they draw.
final class SheetContentView: UIView {
    init(sheet: LoadedSheet) {
        super.init(frame: CGRect(x: 0, y: 0, width: sheet.full.width, height: sheet.full.height))
        let preview = UIImageView(image: UIImage(cgImage: sheet.preview))
        preview.frame = bounds
        addSubview(preview)
        addSubview(TiledImageView(image: sheet.full))
    }

    required init?(coder: NSCoder) { nil }
}

/// Zooming and panning of one content view: fit on first layout, double tap
/// between fit and 100 % (one content pixel per screen pixel), pinch beyond.
class ContentZoomScrollView: UIScrollView, UIScrollViewDelegate {
    let content = UIView()
    private let contentPixels: CGSize
    private var laidOutSize: CGSize = .zero

    init(contentPixels: CGSize) {
        self.contentPixels = contentPixels
        super.init(frame: .zero)
        backgroundColor = .clear
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        bouncesZoom = true
        delegate = self
        content.frame = CGRect(origin: .zero, size: contentPixels)
        addSubview(content)
        contentSize = contentPixels
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { nil }

    /// Called whenever what is on screen moves: scrolling, zooming, resizing.
    func viewportChanged() {}

    private var fitScale: CGFloat {
        guard contentPixels.width > 0, contentPixels.height > 0, bounds.width > 0, bounds.height > 0 else { return 1 }
        return min(bounds.width / contentPixels.width, bounds.height / contentPixels.height)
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
        viewportChanged()
    }

    private func centre() {
        let size = content.frame.size
        contentInset = UIEdgeInsets(
            top: max((bounds.height - size.height) / 2, 0), left: max((bounds.width - size.width) / 2, 0),
            bottom: 0, right: 0)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centre()
        viewportChanged()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { viewportChanged() }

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

final class ZoomScrollView: ContentZoomScrollView {
    init(sheet: LoadedSheet) {
        super.init(contentPixels: CGSize(width: sheet.full.width, height: sheet.full.height))
        content.addSubview(SheetContentView(sheet: sheet))
    }

    required init?(coder: NSCoder) { nil }
}

/// Two sheets in the same place, so the same pan and zoom shows both: the
/// older one is cut off at the wipe line, or shown whole in flip mode.
final class CompareScrollView: ContentZoomScrollView {
    enum Mode { case wipe, flip }

    private let olderClip = UIView()
    private let wipeMask = CALayer()
    private let before: LoadedSheet
    private let after: LoadedSheet

    var mode: Mode = .wipe { didSet { viewportChanged() } }
    /// Where the wipe line is, as a fraction of the screen's width.
    var wipe: CGFloat = 0.5 { didSet { viewportChanged() } }
    var showingBefore = true { didSet { viewportChanged() } }

    init(before: LoadedSheet, after: LoadedSheet) {
        self.before = before
        self.after = after
        super.init(contentPixels: CGSize(width: after.full.width, height: after.full.height))
        content.addSubview(SheetContentView(sheet: after))
        olderClip.frame = content.bounds
        olderClip.clipsToBounds = true
        let older = SheetContentView(sheet: before)
        // Drawn at the newer one's size, even if the two differ in pixels.
        let scale = CGFloat(after.full.width) / max(CGFloat(before.full.width), 1)
        older.transform = CGAffineTransform(scaleX: scale, y: scale)
        older.frame.origin = .zero
        olderClip.addSubview(older)
        wipeMask.backgroundColor = UIColor.black.cgColor
        olderClip.layer.mask = wipeMask
        content.addSubview(olderClip)
    }

    required init?(coder: NSCoder) { nil }

    func shows(before: LoadedSheet, after: LoadedSheet) -> Bool {
        self.before.full === before.full && self.after.full === after.full
    }

    override func viewportChanged() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        switch mode {
        case .wipe:
            olderClip.isHidden = false
            let visible = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width * wipe, height: bounds.height)
            wipeMask.frame = convert(visible, to: olderClip)
        case .flip:
            olderClip.isHidden = !showingBefore
            wipeMask.frame = olderClip.bounds
        }
    }
}

/// Two sheets compared: shared pan and zoom, wipe or flip.
struct CompareImages: UIViewRepresentable {
    let before: LoadedSheet
    let after: LoadedSheet
    let mode: CompareScrollView.Mode
    let wipe: CGFloat
    let showingBefore: Bool

    func makeUIView(context: Context) -> UIView {
        let holder = UIView()
        holder.backgroundColor = .clear
        return holder
    }

    func updateUIView(_ holder: UIView, context: Context) {
        var view = holder.subviews.first as? CompareScrollView
        if let current = view, !current.shows(before: before, after: after) {
            current.removeFromSuperview()
            view = nil
        }
        if view == nil {
            let made = CompareScrollView(before: before, after: after)
            made.frame = holder.bounds
            made.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            holder.addSubview(made)
            view = made
        }
        view?.mode = mode
        view?.wipe = wipe
        view?.showingBefore = showingBefore
    }
}
