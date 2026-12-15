import Foundation
import Synchronization
import Testing
@testable import TethersnapKit

@Suite("Direct MKV playback")
struct MKVDecoderTests {
    @Test
    func `Preview dimensions respect aspect ratio and rotation and skip cover art`() throws {
        let probe = #"""
        {"streams":[
            {"index":0,"codec_type":"video","width":300,"height":300,"disposition":{"attached_pic":1}},
            {"index":1,"codec_type":"video","width":2880,"height":2160,"sample_aspect_ratio":"4:3",
             "avg_frame_rate":"0/0","r_frame_rate":"120/1","side_data_list":[{"rotation":90}]},
            {"index":2,"codec_type":"subtitle","codec_name":"hdmv_pgs_subtitle"}
        ],"format":{"duration":"N/A"}}
        """#
        let info = try MKVInfo(probe: Data(probe.utf8))

        #expect(info.width == 1080)
        #expect(info.height == 1920)
        #expect(info.frameRate == 60)
        #expect(info.duration == 0)
        #expect(!info.hasAudio)
        #expect(info.subtitles.isEmpty)
    }

    @Test
    func `The probe rejects nonlocal input and missing video streams`() async throws {
        let remote = try #require(URL(string: "https://example.org/a.mkv"))
        await #expect(throws: MKVDecoder.Failure.failed) { try await MKVInfo.read(remote) }
        #expect(throws: MKVDecoder.Failure.failed) { try MKVInfo(probe: Data(#"{"streams":[]}"#.utf8)) }
    }

    @Test(.enabled(if: WebMTools.executable("ffmpeg") != nil && WebMTools.executable("ffprobe") != nil), arguments: [true, false])
    func `Decoding produces synchronized NV12 and stereo samples after seeking without touching the clip`(hasAudio: Bool) async throws {
        let folder = try VolumeFixtures.makeRoot()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try Self.makeClip(in: folder, hasAudio: hasAudio)
        let original = try Data(contentsOf: url)
        let info = try await MKVInfo.read(url)
        #expect(info.width == 160 && info.height == 90)
        #expect(info.frameRate == 12)
        #expect(info.duration == 2)
        #expect(info.hasAudio == hasAudio)
        let track = try #require(info.subtitles.first)
        #expect(track.id == .embedded(hasAudio ? 2 : 1))
        #expect(track.title == "English" && track.language == "eng" && track.isDefault)

        let frames = Mutex<[Int]>([])
        let samples = Mutex<[Int]>([])
        try await MKVDecoder().decode(url, info: info, from: 1) { frame in
            frames.withLock { $0.append(frame.count) }
            return true
        } audio: { audio in
            samples.withLock { $0.append(audio.count) }
            return true
        }

        #expect(frames.withLock { $0 } == Array(repeating: 160 * 90 * 3 / 2, count: 12))
        let chunks = samples.withLock { $0 }
        #expect(chunks.allSatisfy { $0.isMultiple(of: 4) && $0 <= 4096 })
        let count = chunks.reduce(0, +) / 4
        if hasAudio {
            #expect(abs(count - 48000) <= 48)
        } else {
            #expect(count == 0)
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [url.lastPathComponent])
    }

    @Test(.enabled(if: WebMTools.executable("ffmpeg") != nil && WebMTools.executable("ffprobe") != nil), arguments: [true, false])
    func `Task cancellation and a closed consumer both interrupt a running decoder`(cancelTask: Bool) async throws {
        let folder = try VolumeFixtures.makeRoot()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try Self.makeClip(in: folder, hasAudio: true)
        let info = try await MKVInfo.read(url)
        let launched = AsyncStream.makeStream(of: Void.self)
        let gate = DispatchSemaphore(value: 0)
        let task = Task {
            defer { launched.continuation.finish() }
            try await MKVDecoder().decode(url, info: info, from: 0) { _ in
                launched.continuation.yield()
                if cancelTask { _ = gate.wait(timeout: .now() + 5) }
                return cancelTask
            } audio: { _ in true }
        }
        defer { task.cancel() }
        var iterator = launched.stream.makeAsyncIterator()
        try #require(await iterator.next() != nil)
        if cancelTask { task.cancel() }
        gate.signal()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private static func makeClip(in folder: URL, hasAudio: Bool) throws -> URL {
        let subtitle = folder.appendingPathComponent("subtitle.srt")
        try "1\n00:00:00,200 --> 00:00:00,900\nHello\n\n".write(to: subtitle, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: subtitle) }
        let url = folder.appendingPathComponent("Sample clip.MKV")
        let ffmpeg = try #require(WebMTools.executable("ffmpeg"))
        let audio = hasAudio ? ["-f", "lavfi", "-i", "sine=sample_rate=48000:duration=2"] : []
        let input = ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=12:duration=2"] + audio + ["-i", subtitle.path]
        let output = ["-c:v", "libx264", "-c:a", "pcm_s16le", "-c:s", "srt", "-metadata:s:s:0", "language=eng", "-metadata:s:s:0", "title=English", "-disposition:s:0", "default", url.path]
        _ = try WebMTools.run(ffmpeg, arguments: input + output, job: .conversion(url.lastPathComponent, nil))
        return url
    }
}
