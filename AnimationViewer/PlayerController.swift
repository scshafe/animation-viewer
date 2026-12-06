import AVFoundation
import AnimationViewerKit
import Observation

/// One clip's playback. It starts from the feed at once (a fast-start MP4
/// plays from range requests), downloads the file in the background and, when
/// that is done, carries on from the saved copy at the same moment: looping,
/// scrubbing and frame stepping are exact there (design 5.3 and 6).
/// What the transport controls need from a player (one clip, or two compared).
@MainActor
protocol PlaybackControlling: AnyObject {
    var isPlaying: Bool { get }
    var currentTime: Double { get }
    var duration: Double { get }
    var fps: Double { get }
    var isLocal: Bool { get }
    var speed: Double { get }
    var loop: Bool { get set }
    func togglePlay()
    func step(_ frames: Int)
    func beginScrub()
    func scrub(to seconds: Double)
    func endScrub()
    func setSpeed(_ value: Double)
}

@MainActor
@Observable
final class PlayerController: PlaybackControlling {
    let page: FeedPage
    let player = AVPlayer()

    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double
    /// True once playback is from the copy saved on the phone.
    private(set) var isLocal = false
    private(set) var failed = false
    /// What failed, in plain words, and the technical line behind it.
    private(set) var failureMessage = "Couldn't open the file."
    private(set) var failureDetail = ""
    private(set) var speed: Double = PlaybackSpeed.standard
    var loop = true

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var resumeAfterScrub = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var remoteURL: URL?
    @ObservationIgnored private weak var appModel: AppModel?

    init(page: FeedPage) {
        self.page = page
        duration = page.clip?.duration ?? 0
    }

    var fps: Double { page.clip?.fps ?? 24 }

    func start(model: AppModel) async {
        guard !started, let base = model.base else { return }
        started = true
        appModel = model
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        remoteURL = FeedPath.url(base: base, path: page.file.path)
        if model.hasFile(page), let saved = await model.fullFile(for: page) {
            load(saved, local: true, resumeAt: nil, playing: true)
        } else if model.onMeteredConnection, let low = page.preview,
                  let lowURL = FeedPath.url(base: base, path: low.file.path) {
            // Metered and not saved: the low-data clip, and no big download.
            load(lowURL, local: false, resumeAt: nil, playing: true)
        } else if let remote = FeedPath.url(base: base, path: page.file.path) {
            load(remote, local: false, resumeAt: nil, playing: true)
            let wanted = page
            downloadTask = Task { [weak self] in
                guard let saved = await model.fullFile(for: wanted) else { return }
                self?.switchToSaved(saved)
            }
        } else {
            report("Couldn't find this shot in the feed.", "no URL for \(page.file.path)")
        }
    }

    func stop() {
        downloadTask?.cancel()
        player.pause()
        isPlaying = false
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        statusObservation = nil
        player.replaceCurrentItem(with: nil)
        started = false
    }

    // MARK: Transport

    func play() {
        if currentTime >= duration - 0.05 { seekToStart() }
        player.defaultRate = Float(speed)
        player.play()
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func setSpeed(_ value: Double) {
        speed = value
        player.defaultRate = Float(value)
        if isPlaying { player.rate = Float(value) }
    }

    /// One frame at a time, from the saved copy only.
    func step(_ frames: Int) {
        guard isLocal else { return }
        pause()
        player.currentItem?.step(byCount: frames)
        currentTime = player.currentTime().seconds
    }

    func beginScrub() {
        resumeAfterScrub = isPlaying
        pause()
    }

    func scrub(to seconds: Double) {
        currentTime = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func endScrub() {
        if resumeAfterScrub { play() }
        resumeAfterScrub = false
    }

    // MARK: Internals

    private func seekToStart() {
        currentTime = 0
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func tick(_ time: CMTime) {
        let seconds = time.seconds
        if seconds.isFinite { currentTime = seconds }
        if duration <= 0, let total = player.currentItem?.duration.seconds, total.isFinite {
            duration = total
        }
    }

    private func load(_ url: URL, local: Bool, resumeAt: CMTime?, playing: Bool) {
        let playerItem = AVPlayerItem(url: url)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        }
        statusObservation = playerItem.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let status = observed.status
            let error = observed.error as NSError?
            Task { @MainActor in self?.statusChanged(status, error: error, local: local) }
        }
        isLocal = local
        player.replaceCurrentItem(with: playerItem)
        if let resumeAt {
            player.seek(to: resumeAt, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in if playing { self?.play() } }
            }
        } else if playing {
            play()
        }
    }

    private func switchToSaved(_ url: URL) {
        guard started, !isLocal else { return }
        load(url, local: true, resumeAt: player.currentTime(), playing: isPlaying)
    }

    private func statusChanged(_ status: AVPlayerItem.Status, error: NSError?, local: Bool) {
        if status == .readyToPlay { failed = false }
        guard status == .failed else { return }
        let detail = Self.describe(error)
        if local, let remoteURL {
            // The saved copy would not open: carry on from the feed.
            appModel?.notePlaybackProblem("Saved copy failed, using the feed: \(detail)")
            load(remoteURL, local: false, resumeAt: player.currentTime(), playing: isPlaying)
            return
        }
        if error?.domain == NSURLErrorDomain {
            report("Couldn't reach the feed.", detail)
        } else {
            report("Couldn't open the file.", detail)
        }
    }

    private func report(_ message: String, _ detail: String) {
        failureMessage = message
        failureDetail = detail
        failed = true
        appModel?.notePlaybackProblem("\(page.file.path): \(message) \(detail)")
    }

    /// Error domain and code, with the underlying error's.
    static func describe(_ error: NSError?) -> String {
        guard let error else { return "unknown error" }
        var text = "\(error.domain) \(error.code)"
        if let under = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += " (\(under.domain) \(under.code))"
        }
        return text
    }

    private func reachedEnd() {
        if loop {
            seekToStart()
            play()
        } else {
            isPlaying = false
        }
    }
}
