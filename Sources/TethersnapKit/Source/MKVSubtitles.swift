import Foundation

package struct MKVSubtitleTrack: Hashable, Sendable, Identifiable {
    package enum Source: Hashable, Sendable {
        /// Absolute stream index in the original container, including video and audio.
        case embedded(Int)
        case external(URL)
    }

    package let id: Source
    package let title: String?
    package let language: String?
    package let isDefault: Bool

    package init(id: Source, title: String?, language: String?, isDefault: Bool) {
        self.id = id
        self.title = title
        self.language = language
        self.isDefault = isDefault
    }

    private static let formats = ["srt": "srt", "ass": "ass", "ssa": "ass", "vtt": "webvtt"]
    private static let queue = DispatchQueue(label: "dev.luminoid.Tethersnap.MKVSubtitles", qos: .userInitiated)

    package static func supports(codec: String) -> Bool {
        switch codec.lowercased() {
        case "subrip", "srt", "ass", "ssa", "webvtt", "text", "mov_text": true
        default: false
        }
    }

    /// Only inspect immediate siblings. A matching file can be named like
    /// clip.srt, clip.zh-Hans.ass, or clip.en.forced.vtt.
    @concurrent
    package static func sidecars(for video: URL) async -> [Self] {
        matchingFiles(for: video)
    }

    private static func matchingFiles(for video: URL) -> [Self] {
        guard isLocal(video), !Task.isCancelled,
              let files = FileManager.default.enumerator(at: video.deletingLastPathComponent(),
                                                         includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                                                         options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { return [] }
        let stem = video.deletingPathExtension().lastPathComponent.lowercased()
        var tracks: [Self] = []
        for case let url as URL in files {
            if Task.isCancelled { return [] }
            let name = url.deletingPathExtension().lastPathComponent
            let lower = name.lowercased()
            guard lower == stem || lower.hasPrefix(stem + "."), sidecarFormat(url) != nil else { continue }
            let suffix = name.dropFirst(stem.count + 1).split(separator: ".").first
            let code = suffix?.split(separator: "-").first
            let language = (2 ... 3).contains(code?.count ?? 0) ? suffix.map(String.init) : nil
            tracks.append(Self(id: .external(url), title: url.lastPathComponent, language: language, isDefault: false))
            if tracks.count == 128 { break }
        }
        return tracks.sorted { ($0.title ?? "").localizedStandardCompare($1.title ?? "") == .orderedAscending }
    }

    private static func isLocal(_ url: URL) -> Bool {
        url.isFileURL && (url.host?.isEmpty != false || url.host == "localhost")
    }

    private static func sidecarFormat(_ url: URL) -> String? {
        guard isLocal(url), let format = formats[url.pathExtension.lowercased()],
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize, size <= 8 << 20 else { return nil }
        return format
    }

    /// Decode only the chosen text track. A seek reuses this timeline without
    /// launching FFmpeg again or changing the video's playback position.
    package func load(for video: URL) async throws -> MKVSubtitles {
        try Task.checkCancellation()
        let token = CancelToken()
        let subtitles: MKVSubtitles = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.queue.async {
                    continuation.resume(with: Result { try self.extract(for: video, token: token) })
                }
            }
        } onCancel: {
            token.cancel()
        }
        try Task.checkCancellation()
        return subtitles
    }

    private func extract(for video: URL, token: CancelToken) throws -> MKVSubtitles {
        let job = WebMTools.Job.subtitles(token)
        try job.checkCancellation()
        guard Self.isLocal(video), let ffmpeg = WebMTools.executable("ffmpeg") else { throw MKVSubtitles.Failure.unavailable }
        var arguments = ["-nostdin", "-v", "error"]
        switch id {
        case let .embedded(index):
            guard index >= 0 else { throw MKVSubtitles.Failure.unavailable }
            arguments += WebMTools.inputOptions + ["-i", video.path, "-map", "0:\(index)"]
        case let .external(url):
            guard let format = Self.sidecarFormat(url) else { throw MKVSubtitles.Failure.unavailable }
            arguments += ["-protocol_whitelist", "file", "-f", format, "-i", url.path, "-map", "0:s:0"]
        }
        arguments += ["-vn", "-an", "-c:s", "webvtt", "-f", "webvtt", "pipe:1"]
        let bytes = try WebMTools.run(ffmpeg, arguments: arguments, job: job)
        return try MKVSubtitles(webVTT: bytes, token: token)
    }
}

package struct MKVSubtitles: Sendable {
    enum Failure: Error { case unavailable }

    private struct Cue {
        let start: Double
        let end: Double
        let text: String
    }

    /// Each row is sorted and non-overlapping. Overlapping dialogue goes
    /// into another row so lookup remains logarithmic after arbitrary seeks.
    private let rows: [[Cue]]

    init(webVTT: Data, token: CancelToken = CancelToken()) throws {
        guard let document = String(data: webVTT, encoding: .utf8), document.hasPrefix("WEBVTT") else { throw Failure.unavailable }
        var cues: [Cue] = []
        var timing: (start: Double, end: Double)?
        var lines: [String] = []
        func finishCue() {
            if let timing, !lines.isEmpty {
                let text = Self.plainText(lines.joined(separator: "\n"))
                if !text.isEmpty { cues.append(Cue(start: timing.start, end: timing.end, text: text)) }
            }
            timing = nil
            lines.removeAll(keepingCapacity: true)
        }
        document.enumerateLines { line, stop in
            if token.isCancelled || cues.count >= 100_000 {
                stop = true
            } else if line.isEmpty {
                finishCue()
            } else if timing != nil {
                if lines.count < 8 { lines.append(String(line.prefix(1024))) }
            } else if line.contains("-->") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 3, parts[1] == "-->", let start = Self.seconds(parts[0]), let end = Self.seconds(parts[2]), start < end {
                    timing = (start, end)
                }
            }
        }
        if token.isCancelled { throw CancellationError() }
        finishCue()
        guard !cues.isEmpty else { throw Failure.unavailable }
        var rows: [[Cue]] = []
        for cue in cues.sorted(by: { $0.start < $1.start }) {
            if let row = rows.firstIndex(where: { ($0.last?.end ?? 0) <= cue.start }) {
                rows[row].append(cue)
            } else if rows.count < 8 {
                rows.append([cue])
            }
        }
        self.rows = rows
    }

    package func text(at seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let active = rows.compactMap { row -> Cue? in
            var low = 0
            var high = row.count
            while low < high {
                let mid = (low + high) / 2
                if row[mid].start <= seconds { low = mid + 1 } else { high = mid }
            }
            guard low > 0, row[low - 1].end > seconds else { return nil }
            return row[low - 1]
        }
        guard !active.isEmpty else { return nil }
        if active.count == 1 { return active[0].text }
        return active.sorted { $0.start < $1.start }.map(\.text).joined(separator: "\n")
    }

    /// FFmpeg omits the hours when a WebVTT timestamp is less than an hour.
    private static func seconds(_ value: Substring) -> Double? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, let hours = parts.count == 3 ? Double(parts[0]) : 0,
              hours.isFinite, hours >= 0, let minutes = Double(parts[parts.count - 2]), (0 ..< 60).contains(minutes),
              let seconds = Double(parts[parts.count - 1]), (0 ..< 60).contains(seconds) else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }

    /// Strip formatting before expanding escaped text. Never interpret a cue as HTML.
    private static func plainText(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("<") || text.contains("{") {
            text = text.replacingOccurrences(of: #"(?i)</?(?:i|b|u|c|v|lang|ruby|rt)(?:[. ][^>\n]*)?>|\{\\[^}\n]*\}"#, with: "", options: .regularExpression)
        }
        if text.contains("&") {
            for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
                text = text.replacingOccurrences(of: entity, with: character)
            }
        }
        return text
    }
}
