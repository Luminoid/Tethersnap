import AVFoundation
import Foundation
import Testing
@testable import TethersnapApp
@testable import TethersnapKit

@MainActor
@Suite("MKV player")
struct MKVPlayerTests {
    @Test
    func `Nonaligned video rows and stereo PCM use independent timestamps on the same clock`() throws {
        let description = #"{"streams":[{"index":0,"codec_type":"video","width":162,"height":90,"avg_frame_rate":"24/1"}]}"#
        var samples = try MKVSampleBuffers(info: MKVInfo(probe: Data(description.utf8)))
        let bytes = Data(repeating: 32, count: 162 * 90) + Data(repeating: 128, count: 162 * 45)
        let first = try samples.video(bytes)
        let second = try samples.video(bytes)
        let audio = try samples.audio(Data(repeating: 0, count: 2000 * 4))

        #expect(first.presentationTimeStamp == .zero)
        #expect(second.presentationTimeStamp.seconds == 1.0 / 24)
        #expect(audio.presentationTimeStamp == .zero)
        #expect(audio.numSamples == 2000)
        #expect(samples.audioEnd == second.presentationTimeStamp.seconds)
        let image = try #require(first.imageBuffer)
        try #require(CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        for plane in 0 ... 1 {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(image, plane))
            let lastRow = CVPixelBufferGetHeightOfPlane(image, plane) - 1
            let offset = lastRow * CVPixelBufferGetBytesPerRowOfPlane(image, plane) + 161
            #expect(base.load(fromByteOffset: offset, as: UInt8.self) == (plane == 0 ? 32 : 128))
        }
        #expect(throws: MKVDecoder.Failure.failed) { try samples.video(bytes.dropLast()) }
        #expect(throws: MKVDecoder.Failure.failed) { try samples.audio(Data(count: 3)) }
    }

    @Test(.enabled(if: WebMTools.executable("ffmpeg") != nil && WebMTools.executable("ffprobe") != nil))
    func `Pausing and seeking retain the track and replay accepts new selections`() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await Self.makeClip(in: folder)
        let player = MKVPlayer(url: url)
        player.isMuted = true
        let task = Task { await player.play() }
        defer { task.cancel() }

        try await wait { player.phase == .ready && player.position > 0 && player.subtitleText == "First" && player.subtitleTracks.count == 2 }
        player.togglePlayback()
        #expect(!player.isPlaying)
        try #require(player.subtitleTracks.count == 2)
        player.seek(to: 2.5)
        #expect(!player.hasQueuedVideo)
        #expect(player.subtitleText == "Last")
        let external = try #require(player.subtitleTracks.last)
        player.selectSubtitle(external.id)
        try await wait { player.hasQueuedVideo && player.subtitleText == "第二句" }
        #expect(player.position == 2.5)
        player.selectSubtitle(nil)
        #expect(player.subtitleText == nil)
        player.seek(to: 0.25)
        player.seek(to: 3.5)
        #expect(!player.hasQueuedVideo)
        try await wait { player.hasQueuedVideo }
        #expect(!player.isPlaying)
        #expect(player.position == 3.5)
        player.togglePlayback()
        try await wait { player.phase == .ended }
        #expect(!player.isPlaying)
        player.togglePlayback()
        try await wait { player.phase == .ready && player.position > 0 && player.position < 2 }
        player.togglePlayback()
        task.cancel()
        await task.value
        #expect(!player.isPlaying)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Clip.mkv", "Clip.zh.srt", "embedded.srt"])
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0 ..< 400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition(), "Playback did not reach the expected state")
    }

    @concurrent
    private static func makeClip(in folder: URL) async throws -> URL {
        let embedded = folder.appendingPathComponent("embedded.srt")
        let external = folder.appendingPathComponent("Clip.zh.srt")
        let url = folder.appendingPathComponent("Clip.mkv")
        try "1\n00:00:00,000 --> 00:00:02,000\nFirst\n\n2\n00:00:02,000 --> 00:00:04,000\nLast\n".write(to: embedded, atomically: true, encoding: .utf8)
        try "1\n00:00:02,000 --> 00:00:04,000\n第二句\n".write(to: external, atomically: true, encoding: .utf8)
        let ffmpeg = try #require(WebMTools.executable("ffmpeg"))
        let arguments = [
            "-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=162x90:rate=12:duration=4",
            "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo:d=4", "-i", embedded.path, "-c:v", "ffv1", "-c:a", "pcm_s16le",
            "-c:s", "srt", "-disposition:s:0", "default", url.path,
        ]
        _ = try WebMTools.run(ffmpeg, arguments: arguments, job: .conversion(url.lastPathComponent, nil))
        return url
    }
}
