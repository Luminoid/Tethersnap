# Tethersnap

[![Release](https://img.shields.io/github/v/release/Luminoid/Tethersnap)](https://github.com/Luminoid/Tethersnap/releases/latest)
[![Platform](https://img.shields.io/badge/macOS-15%2B-blue.svg)](#download)
[![License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

> Export photos and videos from game consoles, cameras, and drives to a Mac. Free, open-source Mac app and CLI.

Browse a Nintendo Switch or camera over USB, open a memory card or drive, or choose a folder on your Mac. Export originals to Finder, make MP4 copies of WebM and MKV clips for Photos, or restore capture dates from filenames and Sony clip records.

Tethersnap started as a way to copy Switch 2 captures to a Mac. The console speaks plain PTP 1.00 without Android's MTP extensions. Tethersnap uses the baseline protocol over `IOUSBHost` and has been tested on both generations of Switch, from connecting and listing the album to retrieving thumbnails and exporting the original bytes.

<p align="center">
  <img src="Docs/app-grid.png" alt="An earlier version of Tethersnap showing a grid of screenshots from a Nintendo Switch 2" width="720">
</p>

## Download

- **DMG**: get `Tethersnap-<version>.dmg` from the [latest release](https://github.com/Luminoid/Tethersnap/releases/latest), open it, and drag Tethersnap into Applications. The app is Developer ID signed and notarized, so it opens without a Gatekeeper warning.
- **Homebrew**: `brew install --cask luminoid/tap/tethersnap` (from [Luminoid/homebrew-tap](https://github.com/Luminoid/homebrew-tap)).

Tethersnap requires macOS 15 (Sequoia) or later. USB sources need a data cable. No additional drivers are required.

See the [0.4.0 changelog](CHANGELOG.md#040---2026-12-15) for what's new since 0.3.0. The DMG and Homebrew cask install the app. To run the app from source, use `make run-app`. The [CLI examples](#cli) use Swift Package Manager from the checkout.

[How Tethersnap talks to the Switch 2 over plain PTP](https://blog.luminoid.dev/Tethersnap-Switch-2-PTP-on-a-Mac/).

Scaffolded with [Monolith](https://github.com/Luminoid/Monolith).

## Sources

| Source | How it connects | Notes |
|--------|-----------------|-------|
| Nintendo Switch 2 | USB, in Copy to PC mode | Tested on firmware 22.5.0 and 23.0.1; captures group by game |
| Nintendo Switch | USB, in Copy to PC mode (system software 11.0 or later) | Tested on firmware 23.0.1. Captures group by game |
| Cameras (DSLR, mirrorless) | USB, in the camera's PTP or MTP mode | Any still-image-class device. RAW files export untouched. Preview availability depends on the camera and macOS. In Image Capture, set the camera's "Connecting this camera opens" to "No application" so macOS does not hold it |
| DJI cameras and drones | USB file transfer when the storage mounts in Finder, or a memory card in a reader | Reads folders such as `DCIM/DJI_001` and `DCIM/100MEDIA`. Exports JPEG, DNG, MP4, MOV, and panoramic OSV originals. Skips `.LRF` proxies and the `MISC` folder outside `DCIM` |
| PS5, PS4 | A USB drive the console wrote to (`PS5/CREATE/…`, `PS4/SHARE/…`) | These consoles have no USB mode for a Mac. Captures group by game. Local WebM clips can play in the app. Regular exports keep the original format. The PS5 saves a 1920×1080 poster frame beside every clip (`<Game>_<stamp>.jpg` next to the video); Tethersnap lists and exports it as a photo of its own |
| Switch SD card | The card in a reader (`Nintendo/Album/…`) | Groups by date |
| Camera cards | The card in a reader (`DCIM/…`, plus Sony's `PRIVATE/M4ROOT/CLIP` and AVCHD `STREAM` clip folders) | Groups by folder (`100CANON`, `CLIP`) |
| Steam Deck, anything else | Any mounted drive, or **File › Open Folder…** (⌘O) | Screenshots copied off the Deck over SSH (see Usage), a phone backup, a folder of old exports |

iPhones and iPads expose a PTP interface too and appear in the sidebar; they are untested and never opened automatically.

## Usage

On a Switch: **System Settings → Data Management → Manage Screenshots and Videos → Copy to PC via USB**, connected from the console's **bottom** USB-C port (not the dock) with a full-data cable. On a camera: choose its PTP or MTP USB mode.

If Tethersnap reports a busy USB device, quit Photos, Image Capture or any other app using the device with ⌘Q, then click **Retry** or rerun the CLI command. If the device stays busy, reconnect it and re-enter transfer mode. An already open Photos window can take the connection even when automatic launch is disabled.

### App

The sidebar lists USB devices, external drives and remembered folders. The first available console or camera opens automatically when nothing is open. A newly mounted drive can also open when the app is idle. Use **File › Open Folder…** (⌘O) to browse a folder and ⌘R to refresh. Unplugging the active source closes it. Closing the window quits the app and releases the USB device.

The center filter switches between all items, photos and videos. Open **View and Sort** beside the diagonal arrows to group by folder or change the sort order. Refresh sits by the source name.

By default, the grid shows each entire photo or video thumbnail in a transparent 16:9 frame. Click the diagonal arrows in the toolbar or choose **View › Scale Thumbnails to Fill** to crop the edges and fill the frame. Click again to fit the whole image. Tethersnap remembers your choice across launches. Scaling affects only the grid. Local JPEG thumbnails come from the original photo, so black padding in a camera's embedded preview stays out of the grid.

Select a capture and click **Info** (⌘I), or right-click it and choose **Get Info**. The side inspector follows your selection. It shows the filename, size, date and source, plus dimensions, camera settings and video duration when available. USB details come from the device listing without downloading the capture. Select several items to see photo and video counts and their combined size.

A film icon means the app has no frame to display. The clip can still be exported.

| Source | Grid thumbnail | Double-click, Space, Return or ⌘Y |
|--------|----------------|----------------------------------|
| USB console or camera | Device thumbnail when supplied, including for videos. Only photos can fall back to reading the original. | Photos open in the preview window with Retry. Export videos to play them. |
| Local WebM | A frame from macOS when available, otherwise the first frame via optional `ffmpeg` | Plays in the app using WebKit, independently of FFmpeg |
| Local MKV | A frame from macOS when available, otherwise the first frame via optional `ffmpeg` | Plays the original with `ffmpeg` and `ffprobe`, with selectable text subtitles |
| Other files on drives or in folders | ImageIO for photos and AVFoundation for supported video, including MP4 and MOV | Uses Quick Look in the preview window |

Click **Full Screen** in a photo or video preview to fill the display. Click the arrows at the top right or press Escape to return to the window. Press Escape again to close it.

Click to select, ⌘-click to toggle or Shift-click for a range. Drag from a thumbnail or empty space to select a rectangle. Hold Shift or ⌘ while dragging to add to the selection. Use the arrow keys to move, ⌘A to select all and Escape to clear. **Show in Finder** is available for local items.

**Export** (⌘⇧E) saves the selection, or all visible items when nothing is selected. **All Items** writes to one folder and numbers duplicate filenames. **Group by Folder** creates a subfolder per game or source folder. When two captures would land at the same path, the app numbers them using the full source listing. With the same listing, you get the same names whether you export them together or separately. Use the Export menu to pick a different destination or Settings to change or clear the remembered folder.

The app and CLI check the size of each original against the source when the size is known. If the transfer is short or the file grew, any previous copy stays in place. Exports also leave folders and symbolic links at the destination filename untouched.

The app keeps the Mac awake during export, uses the capture date for the file modification time when available, and reports saved and skipped files separately. Press ⌘. to cancel and keep completed files. The app reconnects after an interrupted USB transfer.

### MKV playback and subtitles

[Install FFmpeg](#convert-webm-or-mkv-to-mp4) to play MKV files from folders and drives. Tethersnap decodes the first video and audio tracks directly in memory. Playback creates no temporary MP4. Preview resolution is limited to 1080p at up to 60 fps, including portrait video. Browsing, exporting originals and fixing Finder dates work without FFmpeg.

Click the video or press Space to pause or resume. Move the pointer over the video to show the playback controls. Use **Subtitles** in the player to choose an embedded text track, select a matching subtitle file or turn subtitles **Off**. The same controls work in full screen.

Place UTF-8 SRT, WebVTT, ASS or SSA files next to the video with the same base name. For example, `Trip.mkv` can use `Trip.srt` or `Trip.zh-Hans.srt`. Tethersnap displays plain text. Image subtitles and custom styling are unsupported. Embedded subtitles may take a moment to load on long clips.

### DJI cameras and drones

For Osmo Action, Pocket, Nano, and 360 cameras and DJI camera drones, connect with a USB data cable and accept the file-transfer prompt if it appears, or insert the device's memory card in a reader. For the Osmo Nano, attach the camera to the Vision Dock with the lens facing forward, connect the dock to the Mac, and select the storage to transfer from. The DJI drone guide also covers footage stored on DJI goggles. [DJI Osmo export guide](https://support.dji.com/help/content?customId=01700006849&lang=en&paperDocType=ARTICLE&re=HK&spaceId=17) · [DJI drone and goggles export guide](https://support.dji.com/help/content?customId=01700006743&spaceId=17)

Select the mounted storage under **Drives** or run `tethersnap sources` to find its `--source` index. If you already copied the footage to your Mac, choose **File › Open Folder…** or pass the folder to `--folder`. Tethersnap copies OSV originals as recorded. For stitched playback and editing, open them in DJI Studio. [DJI Studio download](https://www.dji.com/downloads/softwares/dji-studio)

Listing and byte-exact JPEG and MP4 exports were verified on Osmo Nano hardware. Automated tests cover the `DJI_001` and `100MEDIA` layouts and OSV export. Set the clock on your device before shooting so filenames with timestamps carry the correct capture time.

### Steam Deck

On a Steam Deck: the Deck has no USB mode for a Mac, and its microSD card is ext4, which macOS cannot read, so copy over Wi-Fi. Screenshots live in `~/.local/share/Steam/userdata/<account>/760/remote/<app id>/screenshots/`, one numeric app-ID folder per game with a `thumbnails` folder beside the files. The [Shotty](https://github.com/safijari/Shotty) plugin for [Decky Loader](https://github.com/SteamDeckHomebrew/decky-loader) (both independent projects; Decky is installed in Desktop mode, see its [installation guide](https://wiki.deckbrew.xyz/en/user-guide/install), and Shotty comes from Decky's [plugin store](https://wiki.deckbrew.xyz/en/user-guide/plugin-store)) hardlinks every screenshot into `~/Pictures/Screenshots/<Game>/`, named by game, which is the layout Tethersnap groups best. Two things to know about it: it starts with the screenshots taken after it was installed, so press its **Aggregate** button once to bring in the older ones (Quick Access menu, the **…** button, then the Decky plug icon at the bottom of the tab strip, then Shotty); and a hardlink survives deletion in Steam's Media view, so a screenshot deleted there stays in Shotty's folder until it is deleted there too (in Desktop mode, with Dolphin). Then: on the Deck, press the Steam button, choose **Power → Switch to Desktop**, and open **Konsole** from the application launcher (under System). Turn SSH on there, copy from the Mac, and turn it off again when done:

```bash
# 1. on the Deck, in Konsole
passwd                                    # set a password if there is none yet (SteamOS ships without one)
sudo systemctl start sshd                 # SSH on until the Deck sleeps or restarts
ip -4 addr show wlan0 | grep inet         # the Deck's IP address, in case steamdeck.local does not resolve

# 2. on the Mac, with the Deck awake; enter the Deck's password when asked (--delete mirrors removals, so the copy matches the Deck)
rsync -a --delete --exclude most_recent.jpg deck@steamdeck.local:Pictures/Screenshots/ ~/Pictures/Tethersnap/Steam\ Deck/   # most_recent.jpg is Shotty's copy of the newest shot

# without Shotty: Steam's own folders, grouped by app ID
rsync -a --delete --exclude thumbnails "deck@steamdeck.local:.local/share/Steam/userdata/*/760/remote/" ~/Pictures/Tethersnap/Steam\ Deck/

# 3. on the Deck, when done
sudo systemctl stop sshd                  # SSH off; `sudo systemctl enable --now sshd` instead of start keeps it on across restarts, `disable --now` undoes that
```

Finally pick **Return to Gaming Mode** on the desktop, and on the Mac choose **File › Open Folder…** on the copy.

Group by Folder then shows one group per game (with Steam's own folders, every file sits in a `screenshots` folder, so they all group together), and Fix Dates reads the `YYYYMMDDhhmmss_1` stamps. Game Recording clips are exported in Desktop mode (Library › View › Recordings & Screenshots › Share › Export Video File, into Videos by default) and copy the same way.

### CLI

Run these commands from the repository root. `probe`, `list` and `pull` default to the first attached console or camera. Use `--source` for a specific device or drive, or `--folder` for a directory.

```bash
swift run tethersnap sources                   # attached USB devices and mounted drives
swift run tethersnap probe                     # device / interface / storage diagnostics
swift run tethersnap list                      # list photos and videos
swift run tethersnap pull --all --out ~/Pictures/Tethersnap
swift run tethersnap pull --all --videos-only --skip-existing  # --photos-only also works with list and pull
swift run tethersnap pull --folder "/Volumes/PS5" --all --for-photos --out ~/Movies/PS5
swift run tethersnap pull "Game/Game_20260830123456.jpg"   # names as 'list' prints them
swift run tethersnap list --source 2           # a source by index or id from 'sources'
swift run tethersnap list --folder ~/Deck      # any folder
swift run tethersnap list --folder "/Volumes/DJI"  # substitute your mounted volume's name
swift run tethersnap fixdates ~/Pictures/Tethersnap --dry-run
```

`pull` writes a flat folder, by default `~/Pictures/Tethersnap`. Use `--all` or pass names as printed by `list`. A bare filename can match more than one item. The app skips existing originals of the same size. Add `--skip-existing` for that behavior in the CLI. A USB item with an unknown size can be skipped on existence alone.

USB and folder scans stop at a limit of 20,000 items. Generic folders are scanned up to six levels deep. On large drives, open smaller folders individually. Ctrl-C during a `pull` or `fixdates` run requests cancellation and keeps completed work. A cancelled run exits with status 130.

### Convert WebM or MKV to MP4

Install [FFmpeg](https://formulae.brew.sh/formula/ffmpeg) with `brew install ffmpeg`. Grid thumbnails can use `ffmpeg` alone. MKV playback and MP4 conversion require both `ffmpeg` and `ffprobe`. Tethersnap looks in the process's `PATH`, `/opt/homebrew/bin` and `/usr/local/bin`.

Choose **File › Convert WebM or MKV to MP4…**, use the Export menu or right-click a local WebM or MKV. With no selection, the command converts all visible WebM and MKV clips. Other file types are left out. In the CLI, use `pull --folder <path> --all --for-photos`.

WebM copies end in `-photos.mp4` and MKV copies in `-photos-mkv.mp4`, so clips with the same base name can share a folder. Standard clips use H.264, while PQ, HLG and 10-bit YUV 4:2:0 clips use 10-bit HEVC. Audio is encoded as AAC when present. The copy carries the capture date when available. Conversion skips existing nonempty copies in the app or with `--skip-existing` in the CLI. Otherwise the CLI reports an existing output as an error.

In Photos, choose **File › Import** and select the MP4 copies. Regular export preserves the original WebM and MKV files.

### Fix Dates from Filenames

Choose **File › Fix Dates from Filenames…** (⌘⇧D) or **Fix Dates…** at the bottom of the sidebar. Tethersnap recognizes timestamps such as `Game_20260830123456.jpg`, `DJI_20260830123456_0001_D.MP4` and `Screenshot 2026-08-30 at 12.34.56.png`. This edits files in place. Work on copies and use `swift run tethersnap fixdates <folder> --dry-run` to see what would change.

| Format | What changes |
|--------|--------------|
| JPEG, PNG, TIFF, HEIC and HEIF | Finder creation and modification dates, plus embedded capture metadata where supported |
| MP4, M4V and MOV | Finder dates, movie header times and QuickTime metadata without re-encoding |
| RAW, WebP, GIF, BMP, WebM, MKV, AVI, MTS, M2TS and OSV | Finder dates only |

If the movie structure prevents a safe metadata update, Fix Dates reports the file as unsupported and leaves it unchanged. A dry run leaves files and folders untouched.

Files with an embedded capture date are normally skipped, including their Finder dates. Choose **Overwrite existing dates** (`--overwrite`) to replace those dates. A modification time alone, as on original Switch JPEGs, does not count as a capture date. Subfolders are included by default (`--no-recursive` disables this). Press ⌘⌥. to cancel a date fix.

For Sony clips, **Use the camera's clip record** reads the embedded record first, then a sidecar such as `C0001M01.XML` beside `C0001.MP4`. The recorded start time and time zone take precedence over the filename. Tethersnap can also add missing camera information and location even when the clip already has a header date. Turn the option off or pass `--no-clip-metadata` to ignore the record.

The UI and error messages are localized in English and Simplified Chinese (following the system language). Strings live in classic `.lproj/Localizable.strings` files because `swift build` copies `.xcstrings` catalogs without compiling them.

## Debugging

The app writes a complete debug trace of every run to `~/Library/Logs/Tethersnap/Tethersnap.log` (the run before it is kept as `Tethersnap.previous.log`), with no setup: just reproduce the problem and grab the file, or use **Help → Reveal Log File in Finder**. Each line carries an ISO-8601 timestamp, the level, and the category, and the first line of a run names the app version, build, and macOS version. If the file cannot be created, the status bar says so and logging continues in the unified log.

Everything also lands in the unified log under subsystem `dev.luminoid.Tethersnap` (categories `usb`, `mtp`, `library`, `volume`, `dates`, `app`). Levels follow `os.Logger`: `notice` and above (sessions, connects, export outcomes, warnings, errors) are saved on disk and can be read after the fact, `info` is kept in memory for a while, and `debug` (hex previews, per-transaction traces) is written only while the CLI's `--verbose` or the app's log file is on. Errors are logged with their domain and code. Review logs before sharing. The local log file includes full paths and error details. Tethersnap places drive labels, folder names, filenames, paths and USB data previews in private fields in the unified log. The CLI's `probe` output can also include a device serial number.

Read the last hour after the fact:

```bash
/usr/bin/log show --last 1h --info --debug --predicate 'subsystem == "dev.luminoid.Tethersnap"'
```

Or watch live:

```bash
/usr/bin/log stream --level debug --predicate 'subsystem == "dev.luminoid.Tethersnap"'
```

Use the full `/usr/bin/log` path in zsh, whose `log` builtin shadows the command.

The CLI's `--verbose` flag mirrors every line to stderr with a local timestamp and the category (`12:23:12.285 [debug] usb: bulk-in …`), covering USB transfer hex previews and PTP transactions with response codes. It is the fastest way to see where a conversation with a device stops:

```bash
swift run tethersnap probe --verbose
```

The CLI writes `error:` and `warning:` lines to stderr and exits non-zero on failure (including a `pull` whose named files are all missing or that could not save every file, or a `fixdates` with a failed file), so stdout stays clean for scripts; progress lines are printed only on a terminal.

## Targets

| Target | Kind | Notes |
|--------|------|-------|
| TethersnapKit | library | PTP containers/datasets, transaction engine, `IOUSBHost` transport, capture sources, local thumbnails, MKV playback and text subtitles, MP4 conversion and date repair |
| `tethersnap` | executable | CLI: `sources` / `probe` / `list` / `pull` / `fixdates` |
| TethersnapApp | executable | SwiftUI Mac app; bundled via `make app` |

## Development

Build on macOS with a Swift 6.2 or newer toolchain.

```bash
brew bundle             # install swiftlint + swiftformat
make setup-hooks        # wire pre-commit lint + format
make build
make test               # protocol-layer tests against a scripted mock transport, volume and date-fixer tests on temp files
make check              # strict lint + format gate
make app                # assemble .build/Tethersnap.app (release, ad-hoc signed)
make dist               # Developer ID signed + notarized DMG into dist/
```

The protocol layer is hardware-independent: `MTPSession` runs against any `MTPTransport`, and the tests script exchanges (split headers, coalesced containers, zero-length packets) through a mock. The app tests render the grid at different image proportions and exercise source changes during refresh, preview and export. Volume, thumbnail and date tests use temporary directories and generated media. The WebM and MKV integration tests run when FFmpeg is available.

### Releasing

`make dist` runs the whole distribution pipeline: hardened-runtime Developer ID signature, notarize the app, staple, wrap in a DMG, notarize and staple the DMG, verify with Gatekeeper. Two one-time setups, and the target prints these instructions itself when either is missing:

1. A **Developer ID Application** certificate in the keychain (create at [developer.apple.com](https://developer.apple.com/account/resources/certificates/list) or via Xcode → Settings → Accounts → Manage Certificates; requires the Account Holder role).
2. A Keychain profile for notarization. If you need to create one, run `xcrun notarytool store-credentials luminoid-notary` and enter your Apple ID, team ID and app-specific password at the prompts.

Run `make dist-prereqs` to check the signing identity and verify the profile with Apple before building. To use a different Keychain profile, run `make dist NOTARY_PROFILE=my-profile`. Only the profile name belongs in the Makefile.

The result, `dist/Tethersnap-<version>.dmg`, is what a GitHub release attaches.

## License

MIT. © Luminoid. See [LICENSE](LICENSE) and [CHANGELOG](CHANGELOG.md).

Tethersnap is an independent open-source project. It is not affiliated with, endorsed, or sponsored by Nintendo, Sony Interactive Entertainment, or Valve. Nintendo Switch, Nintendo Switch 2, PlayStation, PS5, PS4, and Steam Deck are trademarks of their respective owners, used here only to describe compatibility.

## Acknowledgements

The CLI is built on Apple's [swift-argument-parser](https://github.com/apple/swift-argument-parser) (Apache License 2.0); its license text ships in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and inside the DMG next to the app.

## Related projects

- [Monolith](https://github.com/Luminoid/Monolith): the CLI that scaffolded this project (iOS apps, Swift Packages, Swift CLIs)
- Everything else at [luminoid.dev](https://luminoid.dev)
