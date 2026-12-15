import Foundation
import Testing
@testable import TethersnapKit

@Suite("MKV text subtitles")
struct MKVSubtitleTests {
    @Test
    func `Video time selects multiline captions, including overlaps and backward seeks`() throws {
        let bytes = Data("""
        WEBVTT

        00:01.125 --> 00:04.000
        <i>Hello</i> &amp; &lt;world&gt;
        你好

        00:00:02.000 --> 00:00:03.000 align:start
        <b>Second speaker</b>

        01:00:02.000 --> 01:00:02.050
        Later
        """.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        let captions = try MKVSubtitles(webVTT: bytes)
        #expect(captions.text(at: 1.124) == nil)
        #expect(captions.text(at: 1.125) == "Hello & <world>\n你好")
        #expect(captions.text(at: 2) == "Hello & <world>\n你好\nSecond speaker")
        #expect(captions.text(at: 4) == nil)
        #expect(captions.text(at: 3602) == "Later")
        #expect(captions.text(at: 3) == "Hello & <world>\n你好")
        #expect(captions.text(at: .nan) == nil)
    }

    @Test
    func `Unsupported image tracks and unreadable text do not produce captions`() throws {
        #expect(MKVSubtitleTrack.supports(codec: "subrip"))
        #expect(MKVSubtitleTrack.supports(codec: "ass"))
        #expect(MKVSubtitleTrack.supports(codec: "webvtt"))
        #expect(!MKVSubtitleTrack.supports(codec: "hdmv_pgs_subtitle"))
        #expect(!MKVSubtitleTrack.supports(codec: "dvd_subtitle"))
        #expect(throws: MKVSubtitles.Failure.self) {
            try MKVSubtitles(webVTT: Data("WEBVTT\n\n00:01.400 --> 00:00.000\nInvalid".utf8))
        }
    }

    @Test
    func `Matching sidecars include language suffixes but skip links and unrelated files`() async throws {
        let folder = try VolumeFixtures.makeRoot()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try VolumeFixtures.populate(folder, [
            "Clip One.MKV", "Clip One.srt", "clip ONE.zh-Hans.ass", "Clip One.en.forced.VTT", "Clip One.ssa",
            "Clip One.txt", "Clip One2.en.srt", "Clip One.en.srt/", "Sub/Clip One.it.srt",
        ])
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Clip One.link.srt"), withDestinationURL: files[1])

        let tracks = await MKVSubtitleTrack.sidecars(for: files[0])

        #expect(Set(tracks.compactMap(\.title)) == Set(files[1 ... 4].map(\.lastPathComponent)))
        #expect(Set(tracks.compactMap(\.language)) == ["zh-Hans", "en"])
        let remote = try #require(URL(string: "https://example.com/movie.mkv"))
        #expect(await MKVSubtitleTrack.sidecars(for: remote).isEmpty)
    }

    @Test(.enabled(if: WebMTools.executable("ffmpeg") != nil))
    func `Sidecars and embedded tracks use original media time and the selected stream index`() async throws {
        let folder = try VolumeFixtures.makeRoot()
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = folder.appendingPathComponent("Sample.mkv")
        let first = folder.appendingPathComponent("Sample.en.srt")
        let second = folder.appendingPathComponent("Sample.zh.srt")
        try "1\n00:00:01,250 --> 00:00:02,500\nOne\n".write(to: first, atomically: true, encoding: .utf8)
        try "1\n00:00:00,500 --> 00:00:02,000\n二\n".write(to: second, atomically: true, encoding: .utf8)
        let ffmpeg = try #require(WebMTools.executable("ffmpeg"))
        let arguments = [
            "-nostdin", "-v", "error", "-f", "lavfi", "-i", "color=size=16x16:rate=1:duration=3",
            "-i", first.path, "-i", second.path, "-map", "0:v", "-map", "1:s", "-map", "2:s",
            "-c:v", "ffv1", "-c:s:0", "subrip", "-c:s:1", "ass", movie.path,
        ]
        _ = try WebMTools.run(ffmpeg, arguments: arguments, job: .conversion(movie.lastPathComponent, nil))

        let tracks = await MKVSubtitleTrack.sidecars(for: movie)
        let track = try #require(tracks.first { $0.language == "en" })
        let sidecar = try await track.load(for: movie)
        let embedded = MKVSubtitleTrack(id: .embedded(2), title: nil, language: "zho", isDefault: false)
        let captions = try await embedded.load(for: movie)

        #expect(sidecar.text(at: 1) == nil)
        #expect(sidecar.text(at: 1.25) == "One")
        #expect(captions.text(at: 0.49) == nil)
        #expect(captions.text(at: 0.5) == "二")
        #expect(captions.text(at: 2) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
    }
}
