# Adding explanations to Threshold

The Shape encyclopedia and the explanations beside controls share `Threshold/App/Learning`. Opening an example copies the values it needs. Trying a mirror or changing shapes in the reader leaves the scene untouched.

| Folder | Responsibility |
| --- | --- |
| `Reader` | Topic order, related links, navigation, example selection and sheet presentation |
| `Lessons` | One SwiftUI article per topic and controls shared by articles |
| `Guides` | Short explanations embedded in the main controls |
| `Geometry` | Mathematical definitions, counts, coordinates and operations on examples |
| `Diagrams` | Reusable illustrations and their interaction controls |
| `Resources` | Shared vocabulary, explanations for model values and the Learning string catalog |

## Link from a control

Use `EncyclopediaLink(topic: .chambers, solid: solid)` to open a lesson in a sheet. Pass `reading: SchlafliReading(live)` when the example should reflect the current mirror orders.

Use `GroupNotationLink(solid: solid)` or `GroupNotationLink(simplex: simplex)` to explain a group symbol. The same control navigates in place inside the encyclopedia and opens a sheet elsewhere. It carries the selected example into the lesson.

## Add a topic

1. Give the topic a stable case in `Reader/SymmetryTopic.swift`. Declaration order determines the reading loop. Supply its localized title and two related topics. Control Finder includes the titles automatically.
2. Add a view in `Lessons` and select it in `SymmetryEncyclopedia.article`. Use local state for an illustration. Put selections that should follow the reader between topics in `SymmetryStudy` and handle transitions in `open(_:)`.
3. Keep the math testable without SwiftUI. Add cases under `ThresholdTests/Learning` for the model and navigation. Check narrow widths, larger text, VoiceOver labels and Reduce Motion for interactive diagrams.

## Translate the learning content

Use complete phrases with Swift interpolation. Keep mathematical symbols and labels such as A₃ and M₁ intact. Give a symbol-only button a localized accessibility label. Share names across views through the extensions in `Resources`.

```swift
Text("Mirror angles", tableName: "Learning")
String(localized: "Segment", table: "Learning", comment: "A line segment with two ends.")
```

Build in Xcode to extract strings into `Resources/Learning.xcstrings`. Add languages in the catalog and use its plural variations where counts require them. Keep format placeholders and Markdown emphasis with the words they describe. Run the app in the target language to check wrapping and reading order. Keep route IDs, saved values and mathematical operations independent of translated text.
