import AVFoundation
import SwiftUI
import TethersnapKit

/// The player and its display layer live for the whole preview, including
/// transitions into and out of native full screen.
struct MKVPlayerView: View {
    let url: URL
    @State private var player: MKVPlayer?

    var body: some View {
        Layout.previewBackdrop
            .overlay {
                if let player {
                    MKVSurface(layer: player.layer)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    switch player.phase {
                    case .loading:
                        ProgressView(L10n.loadingVideo)
                    case .ready, .ended:
                        MKVControls(player: player)
                    case .missingTools:
                        failure(L10n.previewMKVMissingTools)
                    case .failed:
                        failure(L10n.previewMKVFailed)
                    }
                }
            }
            .environment(\.colorScheme, .dark)
            .task(id: url) {
                let playback = MKVPlayer(url: url)
                player = playback
                await playback.play()
            }
    }

    private func failure(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .frame(maxWidth: Layout.textColumnWidth)
            .padding(Layout.spacingLarge)
    }
}

private struct MKVSurface: NSViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        layer.videoGravity = .resizeAspect
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if view.layer !== layer { view.layer = layer }
    }
}

private struct MKVControls: View {
    let player: MKVPlayer

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @FocusState private var controlsFocused: Bool
    @State private var hoveringBar = false
    @State private var idle = false
    @State private var lastMovement = ContinuousClock.now
    @State private var scrubbing = false
    @State private var scrubTime: Double?

    private var controlsVisible: Bool {
        !idle || !player.isPlaying || hoveringBar || scrubbing || controlsFocused || voiceOverEnabled
    }

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { player.togglePlayback() }
            .overlay(alignment: .bottom) {
                VStack(spacing: Layout.spacingSmall) {
                    if let text = player.subtitleFailed ? L10n.subtitleFailed : player.subtitleText {
                        Text(verbatim: text)
                            .font(Layout.subtitleFont)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, Layout.spacingSmall)
                            .padding(.vertical, Layout.spacingXS)
                            .background(Layout.previewBackdrop.opacity(Layout.badgeOpacity), in: RoundedRectangle(cornerRadius: Layout.cornerRadius))
                            .allowsHitTesting(false)
                    }
                    bar
                        .opacity(controlsVisible ? 1 : 0)
                        .allowsHitTesting(controlsVisible)
                        .frame(height: controlsVisible ? Layout.previewControlSize : 0)
                }
                .foregroundStyle(Layout.overlayGlyphColor)
                .padding(Layout.spacingLarge)
            }
            .onContinuousHover { phase in
                if case .active = phase {
                    lastMovement = .now
                    idle = false
                }
            }
            .task(id: idle) {
                // One sleeper per visible interval, even during continuous motion.
                guard !idle else { return }
                while !Task.isCancelled {
                    let movement = lastMovement
                    do {
                        try await Task.sleep(until: movement.advanced(by: .seconds(3)), clock: .continuous)
                    } catch { return }
                    if movement == lastMovement {
                        idle = true
                        return
                    }
                }
            }
    }

    private var bar: some View {
        HStack(spacing: Layout.spacingSmall) {
            let replay = player.phase == .ended
            let label = replay ? L10n.replay : (player.isPlaying ? L10n.pause : L10n.play)
            Button(action: player.togglePlayback) {
                icon(label, symbol: replay ? "arrow.counterclockwise" : (player.isPlaying ? "pause.fill" : "play.fill"))
            }
            .keyboardShortcut(.space, modifiers: [])
            .help(label)

            timeline
            if player.hasAudio { audio }
            subtitles
        }
        .buttonStyle(.plain)
        .tint(Layout.overlayGlyphColor)
        .padding(.horizontal, Layout.spacingXS)
        .frame(maxWidth: Layout.playerBarMaxWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Layout.cornerRadius))
        .onHover { hoveringBar = $0 }
        .focused($controlsFocused)
    }

    private func icon(_ label: String, symbol: String) -> some View {
        Label(label, systemImage: symbol)
            .labelStyle(.iconOnly)
            .font(.system(size: Layout.iconSmall))
            .frame(width: Layout.previewControlSize, height: Layout.previewControlSize)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var timeline: some View {
        let elapsed = scrubTime ?? player.position
        let elapsedLabel = timestamp(elapsed)
        Text(elapsedLabel).font(Layout.playerTimeFont).fixedSize()
        if player.duration > 0 {
            // Drag freely without restarting the decoder on every pointer move.
            let position = Binding<Double>(get: { min(player.duration, max(0, scrubTime ?? player.position)) }, set: { value in
                if scrubbing {
                    scrubTime = value
                } else {
                    player.seek(to: value)
                }
            })
            Slider(value: position, in: 0 ... player.duration) { editing in
                scrubbing = editing
                if !editing, let target = scrubTime {
                    scrubTime = nil
                    player.seek(to: target)
                }
            }
            .accessibilityLabel(L10n.playbackPosition)
            .accessibilityValue(elapsedLabel)
            Text(timestamp(player.duration)).font(Layout.playerTimeFont).fixedSize()
        } else {
            Spacer()
        }
    }

    private func timestamp(_ seconds: Double) -> String {
        let pattern: Duration.TimeFormatStyle.Pattern = max(player.duration, seconds) >= 3600 ? .hourMinuteSecond : .minuteSecond
        return Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: pattern))
    }

    @ViewBuilder
    private var audio: some View {
        let muted = player.isMuted || player.volume == 0
        let label = muted ? L10n.unmute : L10n.mute
        Button {
            if player.volume == 0 { player.volume = 1 }
            player.isMuted = !muted
        } label: {
            icon(label, symbol: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        }
        .help(label)
        Slider(value: Binding(get: { player.isMuted ? 0 : player.volume }, set: { value in
            player.volume = value
            player.isMuted = false
        }))
        .frame(width: Layout.playerVolumeWidth)
        .accessibilityLabel(L10n.volume)
    }

    private var subtitles: some View {
        let tracks = player.subtitleTracks
        let selection = Binding(get: { player.selectedSubtitle }, set: player.selectSubtitle)
        return Menu {
            Picker(L10n.subtitles, selection: selection) {
                Text(L10n.subtitlesOff).tag(MKVSubtitleTrack.ID?.none)
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    Text(trackLabel(track, index: index + 1)).tag(Optional(track.id))
                }
            }
            .pickerStyle(.inline)
        } label: {
            icon(L10n.subtitles, symbol: player.selectedSubtitle == nil ? "captions.bubble" : "captions.bubble.fill")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(tracks.isEmpty)
        .help(tracks.isEmpty ? L10n.subtitlesUnavailable : L10n.subtitles)
    }

    private func trackLabel(_ track: MKVSubtitleTrack, index: Int) -> String {
        if case let .external(file) = track.id { return file.lastPathComponent }
        // Keep identically named tracks distinguishable, including two
        // versions of the same language without metadata.
        var parts = [L10n.subtitleTrack(index)]
        if let name = track.title?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            parts.append(name)
        }
        if let code = track.language, code != "und", let language = Locale.current.localizedString(forLanguageCode: code),
           parts.last?.caseInsensitiveCompare(language) != .orderedSame {
            parts.append(language)
        }
        return parts.joined(separator: " · ")
    }
}
