# Threshold Privacy Policy

**Effective date: December 29, 2026**

Threshold is a real-time fractal art application for macOS,
iOS, iPadOS, and visionOS. This policy explains what Threshold processes and when
it is shared. It describes the current app implementation and is not legal
advice.

## Information Threshold processes

### Scenes, presets, formulas, and animations

Threshold stores the scenes, custom formulas, presets, animations, and related
settings that you create or import. You can keep this data on the device or
choose iCloud Drive storage. If you choose iCloud Drive, Apple synchronizes the
files through your iCloud account and makes them available on your devices and
in the Threshold folder in Files where supported. Threshold does not operate a
separate server for these files.

Exported or shared files are sent only when you use the platform share or file
export controls. Treat any custom formula, scene, preset, or animation you
share as public to the recipients you choose.

### Anonymous analytics and performance information

Threshold includes an optional anonymous analytics setting. It is disabled by
default and can be enabled or disabled during setup or in Settings. When it is
enabled, Threshold may send aggregate usage and performance information to the
Apple CloudKit public database, including session duration, feature-use flags,
render and quality settings, built-in fractal categories, frame-rate
statistics, app version, operating-system version, and device model. The app
does not create a separate Threshold account.

The app does not upload saved-preset contents or names, scene position, or the
source, name, or hash of a user-created distance estimator. An optional
performance report is submitted only when you explicitly press the report
submission control while anonymous analytics are enabled. That report can
include render metrics, app and device information, and bounded
operating-system MetricKit performance or diagnostic payloads. Reports may
contain information supplied by Apple in diagnostic payloads.

Anonymous analytics include your ratings of built-in scenes. While the setting is
on, future rating changes for shipped scenes send the built-in scene ID, star rating (0 for a cleared rating), and submission date to CloudKit's public
database. Personal scene ratings and scene contents are excluded. Rating changes
are events, so the same person may submit more than one change; these are not
unique-user votes. Up to 100 pending events are kept locally for retry. Turning
analytics off clears pending rating events; an upload already in progress may
finish. If you turned analytics on in a version where ratings had their own
switch and that switch was off, your ratings are not sent until you turn
analytics off and on again.

Apple operates CloudKit and may process information under Apple's terms and
privacy policy. Threshold does not control Apple's retention, security, or
regional processing of CloudKit data. Turning sharing off stops new analytics
uploads and prevents pending uploads from being sent; it does not delete
records already submitted to CloudKit. To request deletion of previously
submitted records, contact the developer with the approximate submission date,
device, and app/build information. Do not send private files or credentials in
that request.

### Audio and Apple Music

If you enable audio-reactive features, Threshold processes live microphone
input locally to drive visual parameters. The app does not record or save the
audio as part of this feature. Microphone access is requested only where the
selected feature requires it.

On the Mac, you can choose System Audio as the source instead. Threshold then
listens to the sound your Mac is playing, analyzes it in memory on your Mac to
drive visual parameters, and does not record, save, or send it. macOS asks for
your permission first. Threshold does not capture your screen.

If you use Apple Music integration, Threshold requests access to the media
library so you can browse and play selected songs, playlists, and related
metadata. Threshold uses that information to provide the selected audio
experience; it does not upload your music library or audio to its servers.

### Hand and room tracking on Apple Vision Pro

On Apple Vision Pro, Threshold uses hand tracking so you can control scenes
with your hands. It uses your head position to draw the scene from where you
are, and some features use the shape of your room. visionOS asks for your
permission before sharing hand or room data. Threshold uses this data on the
device while the app runs, and does not save it or send it anywhere. If
anonymous analytics are on, they include whether hand gestures were used, but
no hand or room data.

### Information Threshold does not request

Threshold does not request contacts, location, camera, or health data. It does
not use advertising identifiers or sell personal information.

## Local storage and security

Preferences and pending analytics snapshots are stored in the app's local
storage. iCloud files are protected by Apple's iCloud and device-account
controls. No method of storage or transmission is completely secure, so keep
backups of important creative work and do not put secrets in custom formulas or
shared scene files.

## Children

Threshold is not directed to children under 13, and we do not knowingly
collect personal information from children under 13.

## Changes to this policy

This policy may be updated when Threshold's data practices change. The
effective date above will be updated with substantive revisions.

## Contact

Questions or privacy requests may be sent to
[jean.fradet@me.com](mailto:jean.fradet@me.com).
