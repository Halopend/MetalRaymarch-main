# Threshold — iOS App Review Notes

Prepared for the iOS submission. Replace the recording placeholder with a
screen recording of the exact submitted build before resubmitting.

## 1. Physical-device demonstration

Attach a recording captured on a physical iPhone running the latest iOS version
available for the review device. Begin at the Home Screen, launch Threshold, and
show the first-launch setup followed by a normal use session. Keep the recording
continuous where practical and make taps and screen content legible.

Suggested flow:

1. Launch Threshold and complete the safety/privacy introduction. Show that
   analytics sharing and microphone input are optional; leave them off unless
   demonstrating those optional features.
2. Choose **On This Device** storage, then finish setup. No account or login is
   required.
3. Open **Explore**, load a bundled scene, and show the rendered fractal.
4. Use touch gestures to move or zoom the scene. Open **Controls** and change a
   visible scene setting, such as color or lighting, to show the live update.
5. Optionally show saving a preset and exporting a scene through the iOS share
   sheet. User-created scene files are shared only when the user invokes export
   or a system sharing control.

Do not show account registration, login, account deletion, paid content, or an
in-app public content feed: the iOS app has no account system, in-app purchase,
or public user-content service. If demonstrating microphone-reactive visuals,
show the permission prompt and explain that audio is analyzed on device and is
not recorded, saved, or uploaded. Apple Music access is optional and should only
be shown if the reviewer needs to evaluate that integration.

**Recording attachment:** [Attach the physical-device recording for the exact
submitted build here.]

## 2. Purpose and intended audience

Threshold is a creative and educational tool for exploring real-time fractals
and mathematical forms on iPhone. It renders three-dimensional fractal scenes
on device and lets people navigate them, adjust their appearance, combine
geometry, and save or export scenes. Its intended audience includes people
interested in generative art, fractal mathematics, and interactive visual
experimentation. It makes iterative mathematical forms tangible and gives
users a way to explore and create scenes without requiring a separate renderer
or programming environment for the built-in content.

## 3. Setup and access to features

No account, login credentials, subscription, or purchase is required.

1. Launch Threshold and follow the first-launch introduction.
2. On the final setup page, choose **On This Device** for local storage, then
   tap **Start** to complete the introduction. **iCloud Drive** is also available
   where supported. Leave **Start microphone at launch** off and skip
   **Connect to Apple Music** to use the core app without either permission.
3. Open **Explore** and select a bundled scene.
4. Use touch gestures in the viewport to navigate: drag with one finger to
   orbit, drag with two fingers to pan, and pinch to zoom.
5. Open **Controls** to adjust the fractal, geometry, color, lighting, and other
   scene settings.
6. Use **Save** to create a named preset in the library, or use the library/share
   controls to export a scene. **Settings → Export → Export Scene
   (.thresh)** exports the current scene through the system share sheet.

Microphone-reactive visuals and Apple Music integration are optional features
for audio-reactive visualization and music playback. The core app can be used
without granting either permission. Microphone access is requested only when
the user enables microphone input, including opting into it during setup;
Apple Music access is requested when the user connects or uses its library or
playback features.

For an import demonstration, use the bundled sample scene
`Accidental Sphere Projection.threshscene` or the standalone formula
`SampleSphereFold.threshfx`, available in the app's example resources. No
external sample file is needed for the typical first session.

## 4. External services, tools, and platforms

The core rendering and scene editing run locally using Apple's Metal framework.
Threshold does not require a Threshold-operated account or server for core
functionality.

- **iCloud Drive / CloudKit (Apple):** iCloud Drive is an optional storage
  location for user scene files. Optional anonymous analytics, disabled by
  default, send aggregate usage and performance information to Apple's
  CloudKit public database only if the user enables sharing. The app does not
  operate a separate analytics server.
- **Microphone (Apple system permission):** Optional audio-reactive controls
  analyze microphone input on device. Audio is not recorded, saved, or
  uploaded by this feature.
- **Apple Music / MediaPlayer:** Optional library browsing and playback use
  Apple's media services and require user authorization. Music library data and
  audio are not uploaded to a Threshold server.
- **iOS share sheet / Files / AirDrop:** Used when the user chooses to export
  or share a scene, formula, preset, or animation. The user chooses the
  destination and recipients.

No third-party authentication provider, payment processor, advertising service,
or AI service is required for the iOS app's core functionality.

## 5. Regional availability

The app's core fractal rendering, editing, and local file features are the same
across regions. Availability of Apple's optional iCloud Drive and Apple Music
services depends on the user's Apple account, device settings, network, and
Apple's regional service availability. These optional services do not prevent
use of the core app with local storage.

## 6. Regulated services and third-party material

Threshold does not provide services in a regulated industry. It does not provide
medical, financial, legal, or other regulated advice or services.

The app includes mathematical formulas and methods with source attribution in
the relevant source files. Some formula files identify Mandelbulber reference
implementations and GPLv3 licensing. The application source is published under
GPL-3.0-or-later, subject to file-specific notices. If App Review requests
documentation for a particular protected third-party work, provide the
applicable license, permission, or provenance record for that specific item.
Do not represent this note as a blanket license for all third-party artwork or
content.

## Privacy policy

https://github.com/Halopend/MetalRaymarch-main/blob/main/PRIVACY_POLICY.md

Confirm that this URL is publicly reachable and reflects the submitted build's
data practices before resubmitting.
