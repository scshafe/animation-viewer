import AVFoundation
import SwiftUI
import UIKit

/// The video, aspect-fit. Pinch to zoom into the frame (to look at a face),
/// double tap to reset or zoom in, single tap for `onTap`.
struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let onTap: () -> Void

    func makeUIView(context: Context) -> PlayerScrollView {
        PlayerScrollView()
    }

    func updateUIView(_ view: PlayerScrollView, context: Context) {
        view.playerView.playerLayer.player = player
        view.onTap = onTap
    }
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        // layerClass above makes this cast safe.
        layer as! AVPlayerLayer
    }
}

final class PlayerScrollView: UIScrollView, UIScrollViewDelegate {
    let playerView = PlayerLayerView()
    var onTap: (() -> Void)?

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 8
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        bouncesZoom = true
        playerView.playerLayer.videoGravity = .resizeAspect
        addSubview(playerView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Fit the screen unless zoomed in, so a rotation re-fits it.
        if zoomScale == 1 {
            playerView.frame = bounds
            contentSize = bounds.size
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { playerView }

    @objc private func tapped() { onTap?() }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        if zoomScale > 1.01 {
            setZoomScale(1, animated: true)
        } else {
            let point = tap.location(in: playerView)
            let width = bounds.width / 3
            let height = bounds.height / 3
            zoom(to: CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height),
                 animated: true)
        }
    }
}
