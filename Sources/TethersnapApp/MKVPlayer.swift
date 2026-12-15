import AVFoundation
import Observation
import Synchronization
import TethersnapKit

/// Owns the lifetime of a single preview. A seek replaces the decoder and
/// both bounded input queues, while the display layer and selected track stay put.
@MainActor
@Observable
final class MKVPlayer {
    enum Phase {
        case loading
        case ready
        case ended
        case missingTools
        case failed
    }

    let url: URL
    let layer = AVSampleBufferDisplayLayer()
    private(set) var phase: Phase = .loading
    private(set) var isPlaying = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var hasAudio = false
    var isMuted = false {
        didSet { audio.isMuted = isMuted }
    }

    var volume: Double = 1 {
        didSet { audio.volume = Float(volume) }
    }

    private(set) var subtitleTracks: [MKVSubtitleTrack] = []
    private(set) var selectedSubtitle: MKVSubtitleTrack.ID?
    private(set) var subtitleText: String?
    private(set) var subtitleFailed = false

    private let audio = AVSampleBufferAudioRenderer()
    private let clock = AVSampleBufferRenderSynchronizer()
    @ObservationIgnored private var info: MKVInfo?
    @ObservationIgnored private var samples: MKVSampleBuffers?
    @ObservationIgnored private var input: MKVInput?
    @ObservationIgnored private var start: Double = 0
    @ObservationIgnored private var decoderTask: Task<Void, Never>?
    @ObservationIgnored private var sidecarTask: Task<Void, Never>?
    @ObservationIgnored private var subtitleTask: Task<Void, Never>?
    @ObservationIgnored private var timeline: MKVSubtitles?
    @ObservationIgnored private var decoded = false

    /// Only frames submitted for the current seek count. The layer may
    /// still show the last frame from the previous position during a flush.
    var hasQueuedVideo: Bool { (samples?.videoEnd ?? 0) > 0 }

    init(url: URL) {
        self.url = url
    }

    deinit {
        decoderTask?.cancel()
        input?.close()
        sidecarTask?.cancel()
        subtitleTask?.cancel()
    }

    /// The hosting view owns this task. Removing it from the window interrupts
    /// discovery, the active decode (including a paused one), and subtitle I/O.
    func play() async {
        defer {
            isPlaying = false
            stopDecoder()
            sidecarTask?.cancel()
            subtitleTask?.cancel()
        }
        do {
            let info = try await MKVInfo.read(url)
            try Task.checkCancellation()
            self.info = info
            duration = info.duration
            hasAudio = info.hasAudio
            clock.addRenderer(layer.sampleBufferRenderer)
            if info.hasAudio { clock.addRenderer(audio) }
            clock.delaysRateChangeUntilHasSufficientMediaData = false
            isPlaying = true
            try restart(at: 0, info: info)
            discoverSubtitles(info.subtitles)

            while !Task.isCancelled {
                if phase == .failed || phase == .missingTools { return }
                if phase != .ended { try present() }
                // Renderers pace the samples, so no UI work is needed per
                // video frame while a paused preview has a picture.
                let resting = !isPlaying && hasQueuedVideo
                try await Task.sleep(for: .milliseconds(resting ? 100 : 16))
            }
        } catch is CancellationError {
            return
        } catch MKVDecoder.Failure.missingTools {
            phase = .missingTools
        } catch {
            phase = .failed
        }
    }

    func togglePlayback() {
        if phase == .ended {
            isPlaying = true
            seek(to: 0)
        } else if phase == .ready {
            isPlaying.toggle()
            if !isPlaying { clock.rate = 0 }
        }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite, let info, phase == .ready || phase == .ended else { return }
        let end = duration > 0 ? max(0, duration - 1 / info.frameRate) : seconds
        do {
            try restart(at: max(0, min(seconds, end)), info: info)
        } catch {
            phase = .failed
        }
    }

    private func discoverSubtitles(_ embedded: [MKVSubtitleTrack]) {
        subtitleTracks = embedded
        selectSubtitle(embedded.first(where: \.isDefault)?.id ?? embedded.first?.id)
        // Listing a large folder on a mounted drive must not delay the first
        // frame or override an explicit track choice while it was being read.
        sidecarTask = Task { [weak self, url] in
            let external = await MKVSubtitleTrack.sidecars(for: url)
            guard !Task.isCancelled, let self, !external.isEmpty else { return }
            self.subtitleTracks += external
            if embedded.isEmpty { self.selectSubtitle(external.first?.id) }
        }
    }

    func selectSubtitle(_ id: MKVSubtitleTrack.ID?) {
        subtitleTask?.cancel()
        timeline = nil
        subtitleFailed = false
        subtitleText = nil
        selectedSubtitle = id
        guard let track = subtitleTracks.first(where: { $0.id == id }) else { return }
        subtitleTask = Task { [weak self, url] in
            do {
                let cues = try await track.load(for: url)
                guard !Task.isCancelled, let self, self.selectedSubtitle == id else { return }
                self.timeline = cues
                self.subtitleText = cues.text(at: self.position)
            } catch {
                guard !Task.isCancelled, self?.selectedSubtitle == id else { return }
                self?.subtitleFailed = true
            }
        }
    }

    private func stopDecoder() {
        decoderTask?.cancel()
        input?.close()
        input = nil
        clock.rate = 0
        layer.sampleBufferRenderer.flush()
        if hasAudio { audio.flush() }
    }

    private func restart(at seconds: Double, info: MKVInfo) throws {
        let buffers = try MKVSampleBuffers(info: info)
        let stream = MKVInput { [weak self] stream in
            // A seek can land during the paused player's longer sleep. Submit
            // the first picture immediately unless the regular loop got there.
            guard let self, self.input === stream, !self.hasQueuedVideo else { return }
            do {
                try self.present()
            } catch {
                self.phase = .failed
            }
        }
        // Stopping the audio clock and flushing it can block for several
        // display frames. Decode into fresh queues while that happens.
        let task = Task.detached(priority: .userInitiated) { [weak self, url] in
            do {
                try await MKVDecoder().decode(url, info: info, from: seconds, video: stream.putVideo, audio: stream.audio.put)
                await self?.decoderFinished(stream, success: true)
            } catch {
                guard !Task.isCancelled else { return }
                await self?.decoderFinished(stream, success: false)
            }
        }
        stopDecoder()
        decoderTask = task
        input = stream
        clock.setRate(0, time: .zero)
        start = seconds
        position = seconds
        subtitleText = timeline?.text(at: seconds)
        decoded = false
        samples = buffers
        if phase == .ended { phase = .ready }
    }

    private func decoderFinished(_ stream: MKVInput, success: Bool) {
        guard input === stream else { return }
        if success {
            decoded = true
        } else {
            phase = .failed
        }
    }

    private func present() throws {
        guard let input, var samples else { return }
        let video = layer.sampleBufferRenderer
        guard video.status != .failed, !hasAudio || audio.status != .failed else { throw MKVDecoder.Failure.failed }

        // Keep the renderer queues short, even if the system accepts much
        // more data. Only the decoder's worker queues wait for free slots.
        let elapsed = max(0, clock.currentTime().seconds)
        while samples.videoEnd < elapsed + 0.2, video.isReadyForMoreMediaData, let data = input.video.take() {
            try video.enqueue(samples.video(data))
        }
        while hasAudio, samples.audioEnd < elapsed + 0.3, audio.isReadyForMoreMediaData, let data = input.audio.take() {
            try audio.enqueue(samples.audio(data))
        }
        self.samples = samples
        let finished = decoded && input.video.isEmpty && input.audio.isEmpty
        let last = max(samples.audioEnd, samples.videoEnd)
        if finished, samples.videoEnd == 0 { throw MKVDecoder.Failure.failed }
        if finished, elapsed >= last {
            clock.rate = 0
            isPlaying = false
            phase = .ended
            position = duration > 0 ? duration : start + last
            subtitleText = nil
            return
        }
        if samples.videoEnd > 0, phase == .loading { phase = .ready }
        // One output can be ahead of the other. Let either start the clock
        // so a late audio or video track cannot block both pipes.
        let rate: Float = isPlaying && last > elapsed ? 1 : 0
        if clock.rate != rate { clock.rate = rate }
        let time = start + elapsed
        if time - position >= 0.04 {
            position = duration > 0 ? min(duration, time) : time
            let text = timeline?.text(at: position)
            if subtitleText != text { subtitleText = text }
        }
    }
}

/// Single producer per channel. Closing releases a blocked producer even
/// when the preview is paused and will never request another sample.
private final class MKVInput: Sendable {
    let video = Channel(capacity: 4)
    let audio = Channel(capacity: 32)
    private let firstVideo = Atomic(true)
    private let onFirstFrame: @MainActor @Sendable (MKVInput) -> Void

    init(onFirstFrame: @escaping @MainActor @Sendable (MKVInput) -> Void) {
        self.onFirstFrame = onFirstFrame
    }

    func putVideo(_ bytes: Data) -> Bool {
        guard video.put(bytes) else { return false }
        if firstVideo.exchange(false, ordering: .relaxed) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onFirstFrame(self)
            }
        }
        return true
    }

    func close() {
        video.close()
        audio.close()
    }

    final class Channel: Sendable {
        private let slots: DispatchSemaphore
        private let pending = Mutex<[Data]?>([])

        init(capacity: Int) {
            slots = DispatchSemaphore(value: capacity)
        }

        var isEmpty: Bool { pending.withLock { $0?.isEmpty ?? true } }

        func put(_ bytes: Data) -> Bool {
            slots.wait()
            return pending.withLock { queue in
                guard queue != nil else {
                    slots.signal()
                    return false
                }
                queue?.append(bytes)
                return true
            }
        }

        func take() -> Data? {
            let bytes = pending.withLock { queue -> Data? in
                guard queue?.isEmpty == false else { return nil }
                return queue?.removeFirst()
            }
            if bytes != nil { slots.signal() }
            return bytes
        }

        func close() {
            // Every buffered chunk holds one permit. Discarding it on seek
            // or close must balance the wait just as consuming it would.
            let discarded = pending.withLock { queue in
                defer { queue = nil }
                return queue?.count ?? 0
            }
            for _ in 0 ..< discarded {
                slots.signal()
            }
        }
    }
}
