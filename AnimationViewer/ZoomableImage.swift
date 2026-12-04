import SwiftUI
import UIKit

/// Pinch to zoom, pan, and double tap to jump between fit and 100 % (one image
/// pixel per screen pixel). It shows the image's own pixels, never an
/// upscaled preview. Tiled decoding for very large sheets is milestone 2.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomScrollView {
        ZoomScrollView(image: image)
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        view.setImage(image)
    }
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    private var laidOutSize: CGSize = .zero

    init(image: UIImage) {
        super.init(frame: .zero)
        backgroundColor = .clear
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        bouncesZoom = true
        delegate = self
        imageView.contentMode = .scaleToFill
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        setImage(image)
    }

    required init?(coder: NSCoder) { nil }

    func setImage(_ image: UIImage) {
        guard imageView.image !== image else { return }
        imageView.image = image
        imageView.frame = CGRect(origin: .zero, size: image.size)
        contentSize = image.size
        laidOutSize = .zero
        setNeedsLayout()
    }

    private var fitScale: CGFloat {
        guard let size = imageView.image?.size, size.width > 0, size.height > 0,
              bounds.width > 0, bounds.height > 0 else { return 1 }
        return min(bounds.width / size.width, bounds.height / size.height)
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
        let size = imageView.frame.size
        contentInset = UIEdgeInsets(
            top: max((bounds.height - size.height) / 2, 0), left: max((bounds.width - size.width) / 2, 0),
            bottom: 0, right: 0)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        if zoomScale > fitScale * 1.01 {
            setZoomScale(fitScale, animated: true)
        } else {
            let target = min(max(actualPixelsScale, fitScale * 1.5), maximumZoomScale)
            let point = tap.location(in: imageView)
            let width = bounds.width / target
            let height = bounds.height / target
            zoom(to: CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height),
                 animated: true)
        }
    }
}
