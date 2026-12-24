# Threshold

## Localization is part of every feature

The app ships in English and Canadian French (`fr-CA`), with `en-CA` for spelling differences. A change that adds or rewords text a person can see or hear is not finished until that text is translated, in the same change. Do not leave translation for a later pass.

This covers labels, tooltips, accessibility labels and values, alerts, warnings shown in the editors, and the names in effect source: `@param`, `@section` and `@group`, in Swift and in bundled `.threshfx` files.

For each change:

1. Write text so it can be translated. Use `Text("…")`, `String(localized:)`, or `.localizedDisplay` for a name held in a `String`. Use whole sentences with interpolation, never sentences joined from pieces.
2. Run `python3 Scripts/collect_display_keys.py`. It adds the names Xcode cannot extract, such as slider titles and effect control names.
3. Add the `fr-CA` text in the catalog: `Threshold/Resources/Localizable.xcstrings`, or `Threshold/App/Learning/Resources/Learning.xcstrings` for learning content. Follow the terms already in the catalog (Fold is « Pli », Iterations is « Itérations »). Add `en-CA` only where the spelling differs (color, center, gray).
4. Run `python3 Scripts/collect_display_keys.py --check`. CI runs the same check and fails on a missing key or a missing `fr-CA` translation.

Catalog keys for interpolated text use plain placeholders, `%@` and `%lld`, in source order. Numbered placeholders such as `%1$@` belong only in the translated values. A key written with numbers never matches at run time, and the text stays in English.

Keep saved values, identifiers and source keywords such as `pad` and `color` out of translation.
