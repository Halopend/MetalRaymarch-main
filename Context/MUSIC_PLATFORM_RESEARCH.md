# Music platforms, audio capture and music reactivity: research note

Researched 2026-12-22. Sources were developer terms pages, Apple documentation, Apple Developer Forums, App Store listings and developer sites, each pass followed by an independent fact-check. **Nothing here was tested on a device.** Policies in this area changed several times in 2024-2026; re-check the cited terms before acting.

## 1. Bottom line

- No mainstream streaming service (Spotify, YouTube Music, Amazon Music, TIDAL, Deezer) can be integrated as a catalogue in a paid visualizer under its public developer terms.
- The route that works within the rules is service-agnostic: react to whatever is playing through audio capture, plus audio the app decodes itself (files, DRM-free library, open catalogues).
- Maintained competitor apps converge on three inputs: microphone, local/DRM-free files, and system-audio capture where the OS allows it. Threshold currently ships only the microphone (plus a synthetic tempo-based signal for Apple Music).

## 2. Techniques by platform

| Technique | iPhone / iPad | Mac | Vision Pro | Apple TV | Web export |
|---|---|---|---|---|---|
| Microphone | Yes (shipping). Fails on headphones. | Yes (shipping) | Yes. Weak for music playing on the headset itself. | n/a | `getUserMedia` over https. Inside a WebXR session on the headset: untested. |
| App plays the file itself (Files import, DRM-free library via `MPMediaItem.assetURL`) | Yes, real PCM. Not built natively. | Yes via file picker (`assetURL` is not on native macOS) | Yes | Yes | Local file works today (not in the WebXR panel) |
| Audio-only system capture | **Does not exist** | **Core Audio process tap** (macOS 14.2+), audio-only permission | Does not exist | Does not exist | No |
| Screen capture with audio kept, video discarded | iOS 26: ReplayKit broadcast extension (now deprecated, "No longer supported"). iOS 27: ScreenCaptureKit, whole display only, user-started each session. | ScreenCaptureKit works but needs the broader Screen Recording permission; taps are the better fit | API listed for visionOS 27; no evidence it works, including in an immersive space | One developer reports tvOS 27 captures only the app's own audio | Tab audio via `getDisplayMedia`: desktop Chrome and Edge only |
| Service metadata + playback position (no audio) | Possible where a service permits it | Same | Same | Same | Same |
| Licensed in-app streaming (decodable audio) | Partner deal only | Partner deal only | Partner deal only | Partner deal only | Partner deal only |
| Other inputs | USB/line-in interfaces, MIDI clock, OSC, Ableton Link (LinkKit) | Any input device incl. BlackHole/Loopback, MIDI, OSC | MIDI/OSC | n/a | n/a |

Related facts:

- MusicKit / `MPMusicPlayerController` expose no PCM, waveform or beat data.
- `MTAudioProcessingTap` works on local/progressive files the app plays itself; developers report it unavailable on HLS, so not for DRM catalogues or most radio streams.
- ShazamKit can identify a playing track from audio the app supplies (use `SHSession` with our own buffers; `SHManagedSession` only works with its own mic recording). It gives identity and offset, not audio features.
- Reading other apps' Now Playing info has no public API on iOS (MediaRemote is private).
- Apple's own Shazam / Music Recognition hears on-device audio on headphones; that tap is not available to third parties.
- **Music Understanding framework (all 27 OSes):** on-device beats, bars, BPM, key, structure for audio the app can decode. It is not a live beat tracker: rhythm and structure are returned after the stream ends; only loudness is incremental. Fits files and DRM-free tracks, not mic or capture input.

## 3. Service providers

| Service | Verdict | Deciding facts |
|---|---|---|
| Spotify | No SDK/API integration in a paid app | Playback or remote control makes the app a "Streaming SDA": cannot be sold, carry IAP or ads; streaming is Premium-only. No PCM anywhere (iOS SDK remote-controls the Spotify app; Web Playback SDK is encrypted). Audio Features / Audio Analysis closed to new apps since 2024-11-27. Policy III.6 bars synchronising recordings with visual media; III.13 bars analysing Spotify content; artwork may not be animated, blurred or overlaid (extracting a colour is allowed). New III.3 wording bars control by "eyes ... or any other gesture" (Vision Pro problem). Tiers since 2026-12-08: Personal (non-commercial, owner + 5 users), Business (registered business, KYB, approval), Partner. New developers are bound by the new terms from sign-up. |
| Spotify, remaining options | Narrow | Read-only "now playing" label as a Non-Streaming SDA under Business tier. Spotify Soloist (headless Connect player for Apple silicon Mac, local WebSocket with position, no audio): Personal tier, no redistribution, 90-day expiry; prototype only. |
| YouTube Music | No | No official API. A YouTube embed must stay visible (min 200x200), uncovered, not backgrounded, not audio-only; audio may not be separated. Selling an API client is permitted, so price is not the blocker. Many label videos refuse embedding. |
| Amazon Music | No | Closed beta. Program Requirements forbid synchronising content with visual media, charging users for access, and combining with another music service. Widevine-only DASH on certified devices. |
| TIDAL | No without a separate signed agreement | SDK with Player module exists (iOS 15+, macOS 12+, no visionOS declared), DRM, no samples. Terms: non-commercial only, no use with visual media, no analysis, no multi-service integration. |
| Deezer | No | New developer access stopped (staff-confirmed Oct 2025). Terms: non-commercial, widget-only playback, no combining with visuals. |
| SoundCloud | Only with written approval | Open API with AAC HLS streams, but a paid app is outside the listed commercial uses, multi-service playback is barred, and sync with audiovisual works needs licences. Needs a backend for tokens. |
| Audius | Yes, with conditions | Open REST API, plain MP3 with byte ranges and open CORS (verified by live request), so real PCM on every target including web. No Swift SDK. Read each track's licence field (default All Rights Reserved; NC/ND options), skip gated tracks, show attribution, session-only caching, no ML on audio. User-uploaded content: App Review 1.2 tools needed (filter, report, block, contact) and infringement risk sits with us (Audius liability capped at $50). |
| Jamendo | Possible | Commercial use needs a paid quote. |
| Qobuz, Pandora | Partner-only | No self-service route. |
| Mixcloud, Bandcamp, Napster | No route | Widget only / no playback API / no longer a streaming service. |
| Apple Music "DJ with Apple Music", Spotify-in-DJ-apps | Partner-only | Named DJ partners get decodable streams inside their own player (no recording, no stems on Apple Music/Spotify). No published application route. |

Using a service's own app while Threshold listens through mic or system capture does not use that service's developer platform, so its developer terms are not engaged by the app. That is our reading; no service states it. Do not use their names or logos to market it without checking (see section 4).

## 4. Rules

### App Store Review Guidelines (page dated 2026-10-16)

- **5.2.2:** third-party service content only where "specifically permitted" by that service's terms; Apple can ask for proof.
- **5.2.3:** no saving, converting or downloading media from third-party sources. Captured audio must be analysed in real time and never recorded or exported.
- **5.2.1:** no third-party names/logos implying an integration that is not authorised. Precedent: Phosphor, Nyquist and Afterglow name Apple Music and Spotify on the Mac App Store; tolerated, not guaranteed.
- **2.5.14:** explicit consent and a clear visual and/or audible indication whenever recording mic or screen.
- **2.5.4:** background modes only for their intended purpose (relevant to `screen-capture`).
- **2.5.1:** public APIs only.
- **4.5.2(i) / 4.10:** never charge for, or indirectly monetise, access to Apple Music. Paid tiers gate visuals only.
- **4.5.2(ii):** MusicKit does not replace sync licences; no shareable audio/video files containing service music without rights-holder permission. No video export with service-sourced music.
- **4.2.3(i):** the app must work without requiring another app installed.
- **4.8 / 5.1.1(v):** a third-party service login that is not the app's primary account does not need Sign in with Apple; offer a disconnect control.
- **1.2:** user-generated content (Audius) needs filtering, reporting, blocking and contact details.
- **5.1.1(ii):** purpose strings for every capture permission.

### Apple Developer Program License Agreement, 3.3.6(D)

MusicKit content "cannot be synchronized with any other content" and may be played "only as rendered by the MusicKit APIs". Apple has not said whether live visuals count as synchronisation. Open question to put to Apple; the relevant fact is that Threshold's Apple Music source drives visuals from tempo metadata with no audio access.

## 5. Implementation notes

### Mac: Core Audio process tap (build first)

- `AudioHardwareCreateProcessTap` + `CATapDescription`, wrapped in an aggregate device. macOS 14.2+ (Threshold targets 26).
- Add `NSAudioCaptureUsageDescription` by hand. No API to pre-check or pre-request the permission; the prompt appears when capture first starts.
- Can target specific processes or a global mixdown and exclude our own output; fits the existing `SystemOutputCapturePolicy` bundle-ID allowlist.
- Silent failures: denied permission returns `noErr` with zero buffers, and one report describes taps stalling to zeros until both tap and aggregate device are rebuilt. Detect sustained zeros; do not show a single "check permission" message.
- **Unconfirmed, needs a sandboxed App Store-signed spike:** that taps work under our sandbox entitlements, and that Apple Music and Spotify deliver non-zero PCM (including lossless and Atmos). History: our May-July 2026 ScreenCaptureKit capture was removed after App Store entitlement rejections (commit f7133044).
- Keep an input-device picker for BlackHole/Loopback/interface users.
- Apple staff pointed an audio-only developer at taps but did not say they are preferred over ScreenCaptureKit; choosing taps is our call. Nyquist moved to taps to drop the screen-recording prompt.

### iPhone / iPad: ScreenCaptureKit on iOS 27

- `SCContentSharingPicker.present()` (whole display; there is no per-app picker on iOS), `SCStreamConfiguration.capturesAudio = true`, `SCStreamOutputType.audio`. Gate with `if #available(iOS 27, *)`.
- Needs `NSScreenCaptureUsageDescription` and the `screen-capture` background mode; without it the stream reportedly dies on backgrounding (error -3824). An early App Store Connect rejection of that value was reportedly resolved; App Review's view for a visualizer is unknown.
- `excludesCurrentProcessAudio` had no effect on iOS 27.0; reported fixed in 27.2 beta 2 (developer report, FB24170972).
- Apple's iOS sample only demonstrates screen and microphone outputs, not other apps' audio.
- Do not start a new ReplayKit broadcast extension: it is deprecated and would serve iOS 26 only.
- UX: user-started every session, system recording indicator, framed as sharing the entire screen (notifications included). Reassure that only sound is used and nothing is saved; add an audio status indicator and troubleshooting entry; detect silence and point to the microphone.
- **Device test still needed:** Spotify, YouTube Music and Apple Music (streamed and downloaded) as non-zero PCM; Threshold staying foreground while another app plays; audio-only stream cost next to the renderer; a real archive upload.
- **Apple Music on this route:** LIQUIDWAVE says it "arrives as silence" and Visualinst says its audio is protected. Undocumented by Apple; one forum report and one Ferromagnetic review suggest otherwise.

### All native targets: files and DRM-free library

- Not built natively yet. Decode with AVAudioEngine and feed `AudioAnalysisCore.ingest(AVAudioPCMBuffer)`, which is already source-agnostic.
- On OS 27, add Music Understanding for beats/bars/structure on these sources; cache per track. Keep the existing analyzer as the live engine everywhere.

### Microphone (shipping)

- Session is `playAndRecord` with `mixWithOthers` so other apps keep playing. Competitor reviews complain when opening a visualizer stops Spotify.
- Label it as room audio and say plainly it does not work with headphones.

### Web export

- Local file: works today. Add tab-audio capture on desktop Chrome/Edge; microphone elsewhere.

### Where it plugs in

- New PCM source: conform to `AudioCaptureSource`, add an `AudioSourceID` case, append in `AudioHub.init` and `sourceDescriptors`. A live PCM source already outranks metadata sources.
- New catalogue (Audius): conform to `MusicServiceProvider` and register with `MusicService`. The protocol deliberately excludes audio analysis.
- The Spotify integration deleted 2026-03-03 (commit 78e76cab) relied on the analysis endpoints that are now closed; do not restore it. `spotifyVisualSyncApproved` stays false.

## 6. Products and how they get audio

Mechanisms are as stated by each developer unless marked.

### iPhone / iPad

| App | Mechanism | Notes |
|---|---|---|
| Ferromagnetic | User-started "System Broadcast" (ReplayKit inferred), microphone, files and DRM-free library | Names Spotify, SoundCloud, YouTube. Apple Music on the broadcast unconfirmed. Has a "Troubleshoot audio" entry. Free + IAP. |
| LIQUIDWAVE | User-started screen broadcast (iOS 17+), microphone | Clearest write-up of the flow. Says Apple Music arrives as silence. Mac build uses system audio (14.2+). |
| Visualinst | iOS 27 system sheet (ScreenCaptureKit inferred), microphone, Files | Says Apple Music is protected and cannot be used. |
| TripWave | "Listen to Device Audio" on iOS 27+, library files, microphone, internet radio, iPad "Spotify receiver" | Receiver mechanism and licensing not stated. |
| Spectra, Phazr | Own playback of files / DRM-free library | Both shipped Spotify support and removed it. |
| STAELLA | Files, microphone, AUv3 plug-in | States DRM tracks cannot be played. |
| Vythm | Files, iTunes library, microphone | "Apple Music is not currently supported". |
| WizzJ, MuVis, Beatsy, Yr Xtals, Chromophone | Files and/or microphone | Several state the headphone limitation outright. |
| Caplo (live captions) | System audio through iOS screen recording | Non-recording App Review precedent for capture audio. |
| AudioViz | Files via share sheet, microphone | Not system capture. |
| Spatial Music Visualizer | Undisclosed (guess: Shazam + metadata) | Names Apple Music and Spotify; reviews say visuals do not react. |

### Mac

| App | Mechanism | Notes |
|---|---|---|
| Phosphor | Core Audio process tap | Mac App Store, paid, names Apple Music and Spotify. |
| Nyquist | Core Audio process tap (moved off ScreenCaptureKit) | Mac App Store. |
| Afterglow | Audio-only system capture (API unnamed) | Mac App Store, free, macOS 14.2+. |
| VDMX 6.2 | Per-app capture without virtual drivers (API unnamed) | Direct download. |
| Vibralizer | Native system audio (API unnamed), mic, BlackHole | Steam/direct, not on the App Store. Filed FB26040184 asking Apple for audio-only taps on iOS/tvOS. |
| Equavibe, Hue Sync desktop, Nanoleaf Orchestrator, Govee Desktop | System or per-app audio capture | Screen-capture-style permission where stated. |
| Synesthesia, Magic Music Visuals, Resolume, TouchDesigner | Audio input device only | Users route through BlackHole/Loopback. Inferred, not re-sourced. |
| Boring Notch, NotchNook, Sleeve | Now-playing metadata | No confirmed audio. |

### Vision Pro and Apple TV

| App | Mechanism |
|---|---|
| Sense | Microphone + ShazamKit; states streaming apps are unsupported due to DRM and that headset speakers are a limitation |
| 3D Music Visualizer, Effex | Local files |
| Neon Trip | Own internet radio |
| Synth Riders | Own licensed catalogue |
| djay | Licensed in-app streaming (Apple Music only on visionOS) |
| Caldera, Playris (tvOS) | Plex library played in-app, MilkDrop port |
| Theatrium (tvOS) | Service connections; visual driver for Apple Music/Spotify not stated |

### Adjacent

| Product | Mechanism |
|---|---|
| Philips Hue + Spotify | Account link; Spotify track metadata/analysis, no audio (partner integration) |
| iLightShow | Follows Spotify Premium / Apple Music playback plus whole-song analysis; source of the analysis not stated |
| Hue Disco, Soundstorm, Govee mobile, Light DJ | Microphone |
| djay, Serato, rekordbox, Engine DJ | Partner streams decoded in their own player |
| Musixmatch | Account link for lyric timing, microphone for identification |

Lessons from products: overclaiming draws bad reviews (Spatial Music Visualizer); stating the limit plainly does not (Sense). Capture inputs fail silently, so the apps that ship them add status and troubleshooting UI.

## 7. Recommended order

1. Mac system-audio capture via process taps, after the sandboxed spike.
2. Audio file and DRM-free library import on all native targets (+ Music Understanding on OS 27).
3. Web tab-audio capture on desktop Chrome/Edge.
4. iOS 27 ScreenCaptureKit "System Audio" mode, after the device test.
5. Audius as an optional catalogue.

## 8. Open questions

- Do process taps work in our sandboxed Mac App Store build, and do Apple Music/Spotify deliver real PCM?
- Does iOS 27 ScreenCaptureKit deliver Spotify, YouTube Music and Apple Music audio, and will App Review accept `screen-capture` for a visualizer?
- Does ScreenCaptureKit audio work on visionOS 27, including in an immersive space?
- Does Apple treat live visuals as "synchronized" content under 3.3.6(D)?
- How do iLightShow (analysis source) and TripWave (Spotify receiver) work, and under what terms?
- Does Ferromagnetic's broadcast handle Apple Music?

## 9. Key sources

- App Store Review Guidelines: https://developer.apple.com/app-store/review/guidelines/
- ScreenCaptureKit on iOS: https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios
- ReplayKit deprecation: https://developer.apple.com/documentation/replaykit/rpbroadcastsamplehandler , https://developer.apple.com/forums/thread/831465
- Apple forum threads: 832345 (taps pointer), 825780 (tap zero buffers), 848245 (iOS 27 audio report), 842854 (own-audio exclusion), 840821 (`screen-capture` upload), 865530 (audio-only tap request)
- Spotify: https://developer.spotify.com/terms , https://developer.spotify.com/blog/2026-12-08-updates-to-spotify-for-developers
- YouTube: https://developers.google.com/youtube/terms/developer-policies , https://developers.google.com/youtube/terms/required-minimum-functionality
- Amazon Music: https://developer.amazon.com/docs/music/requ_AM-Program-Requirements.html
- Audius: https://audius.co/documents/ApiTerms.pdf , https://openaudiofoundation.org/open-music-license.pdf
- Products: https://apps.apple.com/us/app/ferromagnetic/id1546537151 , https://liquidwave.app/youtube-music-visualizer , https://visualinst.com/ , https://apps.apple.com/us/app/tripwave-music-visualizer/id6807892925 , https://apps.apple.com/us/app/id6826041257 (Afterglow)
