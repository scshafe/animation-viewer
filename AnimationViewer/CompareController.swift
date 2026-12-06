import AVFoundation
import AnimationViewerKit
import Observation

/// Two renders of one shot played together from their saved copies: one
/// transport drives both, so they start together, scrub together, step
/// together and loop together (design 7.2).
@MainActor
@Observable
final class CompareController: PlaybackControlling {
    let olderPlayer = AVPlayer()
    let newerPlayer = AVPlayer()

    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double
    private(set) var speed: Double = PlaybackSpeed.standard
    private(set) var failed = false
    private(set) var failureDetail = ""
    var loop = true
    let fps: Double
    /// Both are saved files by the time this exists, so stepping always works.
    var isLocal: Bool { true }

    @ObservationIgnored private var ready = 0
    @ObservationIgnored private var playWhenReady = false
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var resumeAfterScrub = false
    @ObservationIgnored private var generation = 0

    init(fps: Double, duration: Double) {
        self.fps = fps
        self.duration = duration
    }

    private var players: [AVPlayer] { [olderPlayer, newerPlayer] }

    func load(older: URL, newer: URL) {
        stop()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let olderItem = AVPlayerItem(url: older)
        let newerItem = AVPlayerItem(url: newer)
        for player in players { player.automaticallyWaitsToMinimizeStalling = false }
        olderPlayer.replaceCurrentItem(with: olderItem)
        newerPlayer.replaceCurrentItem(with: newerItem)
        for item in [olderItem, newerItem] {
            observations.append(item.observe(\.status, options: [.new]) { [weak self] observed, _ in
                let status = observed.status
                let detail = PlayerController.describe(observed.error as NSError?)
                Task { @MainActor in self?.statusChanged(status, detail: detail) }
            })
        }
        timeObserver = newerPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: newerItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        }
        play()
    }

    func stop() {
        generation += 1
        for player in players { player.pause() }
        isPlaying = false
        if let timeObserver { newerPlayer.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        observations = []
        for player in players { player.replaceCurrentItem(with: nil) }
        ready = 0
        playWhenReady = false
    }

    // MARK: Transport

    func play() {
        guard ready == 2 else {
            playWhenReady = true
            return
        }
        playWhenReady = false
        isPlaying = true
        generation += 1
        let mine = generation
        let start = currentTime >= duration - 0.05 ? CMTime.zero : newerPlayer.currentTime()
        Task {
            await seekBoth(to: start)
            guard mine == generation else { return }
            // Both start at the same instant of the host clock.
            let host = CMTimeAdd(CMClockGetTime(CMClockGetHostTimeClock()),
                                 CMTime(seconds: 0.15, preferredTimescale: 600))
            for player in players {
                player.setRate(Float(speed), time: start, atHostTime: host)
            }
        }
    }

    func pause() {
        generation += 1
        playWhenReady = false
        for player in players { player.pause() }
        isPlaying = false
        let at = newerPlayer.currentTime()
        Task { await seekBoth(to: at) }
    }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func setSpeed(_ value: Double) {
        speed = value
        if isPlaying { play() }
    }

    func step(_ frames: Int) {
        if isPlaying { pause() }
        for player in players { player.currentItem?.step(byCount: frames) }
        currentTime = newerPlayer.currentTime().seconds
    }

    func beginScrub() {
        resumeAfterScrub = isPlaying
        pause()
    }

    func scrub(to seconds: Double) {
        currentTime = seconds
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        for player in players {
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func endScrub() {
        if resumeAfterScrub { play() }
        resumeAfterScrub = false
    }

    // MARK: Internals

    private func seekBoth(to time: CMTime) async {
        async let older: Bool = olderPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        async let newer: Bool = newerPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        _ = await (older, newer)
    }

    private func tick(_ time: CMTime) {
        if time.seconds.isFinite { currentTime = time.seconds }
        if duration <= 0, let total = newerPlayer.currentItem?.duration.seconds, total.isFinite {
            duration = total
        }
    }

    private func statusChanged(_ status: AVPlayerItem.Status, detail: String) {
        switch status {
        case .readyToPlay:
            ready += 1
            if ready == 2, playWhenReady { play() }
        case .failed:
            failed = true
            failureDetail = detail
        default:
            break
        }
    }

    private func reachedEnd() {
        if loop {
            currentTime = 0
            play()
        } else {
            pause()
        }
    }
}
