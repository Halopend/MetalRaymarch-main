fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

### listing_ios

```sh
[bundle exec] fastlane listing_ios
```

Upload the iPhone and iPad listing

### listing_mac

```sh
[bundle exec] fastlane listing_mac
```

Upload the Mac listing

### listing_visionos

```sh
[bundle exec] fastlane listing_visionos
```

Upload the Apple Vision Pro listing

### previews

```sh
[bundle exec] fastlane previews
```

Upload the App Store preview videos (iPhone, iPad, Mac) to every language of the version being prepared

Only lists what it would do unless you pass upload:true. Never replaces or deletes an existing preview.

Options: only:IPHONE_67|IPAD_PRO_3GEN_129|DESKTOP  languages:en-US,en-CA

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
