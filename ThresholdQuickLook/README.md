# Quick Look

Two app extensions inside the Mac app show Threshold documents in Finder: `ThresholdQLThumbnail` makes the icons, and
`ThresholdQLPreview` is what the space bar opens. Both are sandboxed.

| Document | Shown |
|---|---|
| Scene, `.thresh` and `.threshx` (also the older `.threshscene` and `.threshmp`) | Its picture, drawn by the Verified Engine. In the preview, drag to turn it and scroll to zoom. |
| Animation, `.threshanim` and `.threshanimv` | A card with its name |
| Formula, `.threshfx` | A card with its name |

A scene gets a card as well when the engine cannot draw its whole shape (added objects, Spherical Inversion, a custom
transform), or when it names a formula of the user's own library, which the extensions cannot read. Neon, fold seams, beat
flash and filters with a shader of their own are left out of the picture.

## How it is built

`ThresholdPreviewKit` is a static library that both extensions link. It holds:

- the app's own files for opening and drawing a scene. Which ones is a single list: the files of the `Threshold` folder that
  have ThresholdPreviewKit ticked under Target Membership in Xcode.
- `Threshold/Rendering/QuickLook`: `HeadlessRenderer` draws a still through `EngineTrial`, the same way into the engine as the
  app's viewport, and `ThresholdPreviewRender` picks a picture or a card. The Mac app compiles these too, so that its tests can
  run them.
- `Shared`: the live view, and `RenderKitStubs.swift`, small stand-ins for app types that those files name but a still never uses.

**When a build says that a type is missing in ThresholdPreviewKit**, a file on the list has started to use a file that is not.
Tick ThresholdPreviewKit for that file. If it pulls in much of the app, move the shared part to a file of its own instead.

The sandbox stops an extension from reading the app around it, so each brings what the engine reads: the formulas, and
`Shaders.pack` with the compiled shaders. The library's build makes that file once, for the extensions and the Mac app. A scene
made of the app's own formulas and effects therefore compiles nothing. Another formula takes a second or two the first time.

## The free app for people without Threshold

`Threshold Quick Look.app` (the scheme `ThresholdQuickLook`, sources in `App`) holds the same two extensions, built from the same
sources and the same library under identifiers of their own (`com.puppypower.ThresholdQuickLook`). Its window says what it does.

- The document types are declared as imported, so that Threshold's own declarations win where both are installed. For the extensions
  a build setting turns the word in the shared Info.plist files. The app has its own list, so **a change to the types goes in
  `App/Info.plist` too**.
- **A file that one of Threshold's extensions brings has to be added to the extension of the same kind here**, in its Copy Files phases.
- The window's text and its French are in `App/Localizable.xcstrings`.

```sh
Scripts/build.sh quicklook
```

## Tests

`QuickLookTests` draws every bundled scene, and checks the cards and Post Processing. `EngineShadersTests` checks that no
bundled scene needs a shader that is not in `Shaders.pack`.

To see which engine drew in Finder:

```sh
log show --last 5m --predicate 'subsystem == "com.puppypower.Threshold" AND category == "QuickLook"'
```

## When Finder shows something old

macOS knows every copy of the app that was built or opened on a Mac, and it goes on using an older one after a newer one is
built. An extension that is running also stays the one it was. To switch Finder to the newest signed build:

```sh
Scripts/quicklook_use_build.sh
```

A build made without signing cannot serve: macOS does not start its extensions.

The document types must not conform to `public.text` or `public.json`, or macOS shows the file as text. They are declared in
the app's Info.plist files and in those of the extensions.
