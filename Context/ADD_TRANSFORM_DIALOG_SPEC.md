# Add Transform dialog: grid with family chips

Status: implemented 2026-12-23. Not yet checked by eye in the running app.

## Problem

The Transforms tab of the Add Transform sheet is one scrolling list of 30 rows: 28 transforms in six families, plus two global space systems. Each row is about 64 points tall, so the list is roughly four screens long in the 460 × 540 macOS sheet. Finding a transform means scrolling or already knowing its name.

## Goal

Show the whole catalog in about one and a half screens, let a person narrow it to one family in one click, and keep the 2D grid preview as the main way to understand a transform.

## Scope

In scope: the Transforms tab of `TransformLibraryView`, which is `TransformCatalogView`.

Also in scope: the thumbnail on each transform already in the scene, in the reorderable stack and on the two global system cards. See "Transforms already in the scene".

Out of scope: the Saved Groups tab, the Save Group and Rename Group editors, and the rest of the transformation stack.

## Layout

```
┌──────────────────────────────────────────────┐
│ Add Transform                 3/8 slots  Done │
│ [Transforms | Saved Groups]  [Find a transform]│
│ (All) (Mirrors & Folds) (Space Cutting) …     │  chips
│ ┌──────────────────────────────────────────┐ │
│ │ Mirrors & Folds                          │ │
│ │ [tile] [tile] [tile] [tile]              │ │  scrolling grid
│ │ [tile] [tile]                            │ │
│ │ Space Cutting                            │ │
│ │ [tile] [tile]                            │ │
│ └──────────────────────────────────────────┘ │
│ [preview] Kaleidoscope                  [Add] │  footer
│           Fold the view into N wedges         │
└──────────────────────────────────────────────┘
```

From top to bottom:

1. **Header.** Unchanged: title, slot count, Done.
2. **Tabs and search.** The segmented control and the search field share one row. Where they do not fit side by side (iPhone portrait), the search field moves to its own row below. The "Select a grid to preview" hint is removed from this tab; the footer's empty state replaces it. The Saved Groups tab keeps the hint.
3. **Chips.** One chip for All, then one per family that has at least one entry the person can add. Global Space Systems is the last chip.
4. **Grid.** The only scrolling region.
5. **Footer.** Fixed. Shows the selected entry and the Add button.

## Chips

- Single selection. All is selected each time the sheet opens. The choice is not saved.
- With All selected, the grid is grouped under family headings, in the order of `WarpFamily.allCases`, then Global Space Systems. With a family selected, the grid shows that family with no heading.
- A family with no addable entries (learning mode has not unlocked any of its transforms) has no chip and no heading.
- macOS and visionOS: chips wrap onto a second row. iPhone and iPad: one row that scrolls sideways.
- Choosing a chip keeps the selected entry if it is still visible, and clears it otherwise.

## Search

- Matches the entry's name and its family's name, as today.
- While the field has text, search covers every family and no chip is drawn as selected. Clearing the field restores the chip that was selected before.
- Results keep the family headings.
- No matches: `ContentUnavailableView.search`, as today.

## Tile

Each entry is a tile: a square thumbnail with the name under it, up to two lines, centred.

- Grid columns adapt to the width, with a minimum tile width of about 96 points. That gives four columns in the macOS sheet, five on visionOS and three on iPhone portrait.
- Thumbnail side is 64 points.

The thumbnail has two faces:

| State | Thumbnail shows |
|---|---|
| Resting | The entry's icon, in the secondary colour |
| Pointer over the tile | The icon fades out over 0.3 s, revealing the 2D grid preview at rest. Only then does the preview play its deformation animation, for as long as the pointer stays. |
| Selected | The 2D grid preview, at rest. The tile has the selection background and border. |

Details:

- The 2D grid preview is the existing `TransformGroupPlot` rendering from `TransformGroupPreviewRenderer`. It is not a 3D render of the scene.
- The preview is requested when the tile first appears, so the fade never waits on a render. Until it arrives, hovering leaves the icon in place. If rendering fails, the icon stays and the footer says the preview is unavailable.
- With Reduce Motion on, the faces swap without a fade and the preview does not animate.
- Touch has no hover. The first tap selects the tile, which shows its preview.

Interaction:

- Click or tap selects the tile. It does not add the transform.
- Double-click adds the transform, the same as pressing Add.
- Keyboard on macOS: the search field has focus when the sheet opens. Down arrow moves into the grid, arrow keys move the selection, and Return adds the selected entry.

## Transforms already in the scene

The 44-point thumbnail on a stack card and on a global system card uses the same two faces as a catalog tile, with the same icon and the same 0.3 s fade before the animation.

| State | Thumbnail shows |
|---|---|
| Resting | The transform's icon |
| Pointer over the thumbnail | The live 2D grid preview, playing its deformation animation |
| Comparison open for this card | The grid |
| A slider on the card is being dragged | The grid, so it tracks the value |

Clicking the thumbnail still opens the interactive comparison under the card. On touch there is no hover, so the thumbnail shows the icon until it is tapped. The step chain inside a group and the Saved Groups rows keep their grids: they show a sequence, which one icon cannot.

## Footer

- **Nothing selected:** one line of secondary text, "Select a transform to see what it does."
- **Entry selected:** a 52-point 2D grid preview, the name, the tagline and an Add button. Add is the default action.
- **Entry unavailable:** the reason replaces the tagline and Add is disabled. Reasons are the existing ones: "Already active" and "Unavailable for this formula" for the global systems.
- **Stack full:** "Stack full. Remove a transformation to free a slot." replaces the tagline for stack transforms and Add is disabled. Global systems do not use a slot and stay addable.
- **Add failed:** "This transformation is no longer available." replaces the tagline.

Adding closes the sheet, as today.

## Interactive comparison

Today, clicking a row's thumbnail opens the interactive comparison (`TransformDetail`) under that row. In the grid there is no row to open it under.

Proposed: clicking the footer preview opens the comparison in place of the grid, between the chips and the footer. Its close button, a chip, or a change to the search text brings the grid back. The footer stays visible, so Add works while comparing.

## Data: everything comes from the descriptor

The view holds no per-transform knowledge. It draws one list of catalog entries, and each entry supplies:

| Field | Stack transform | Global space system |
|---|---|---|
| Name | `WarpDescriptor.displayName` | `TransformSpaceSystem.title` |
| Tagline | `WarpDescriptor.tagline` | `TransformSpaceSystem.tagline` |
| Icon | `WarpDescriptor.icon` | New |
| Section | `WarpDescriptor.family` | New: Global Space Systems |
| Preview | `.single(SpaceWarpOpValue(kind:))` | `TransformSpaceSystem.preview(_:)` |
| Unavailable reason | Stack full | `unavailableReason(in:)` |
| Add action | `add(kind)` | `enable(system)` |

Changes this needs:

- `TransformSpaceSystem` gains an icon for each case.
- A catalog entry type that wraps either a `SpaceWarpKind` or a `TransformSpaceSystem` and exposes the fields above, so the grid, the chips, search and the footer all read the same values.
- `WarpDescriptor.icon` becomes visible in this dialog for the first time, so the icons need a review. Mandelbulb Step and Compression Shells both use `circle.hexagongrid` today; one of them needs a different symbol.

Which transforms are listed is still decided by `TransformationAccessPolicy.addMenuLessons`. This spec does not change it.

## Platforms

| Platform | Sheet | Columns | Chips | Preview trigger |
|---|---|---|---|---|
| macOS | 460 × 540, unchanged | 4 | Wrap | Hover, selection |
| visionOS | 540 × 580, unchanged | 5 | Wrap | Pointer hover if present, selection. Apps do not receive gaze. |
| iPad | Large detent | By width | Scroll sideways | Pointer hover if present, selection |
| iPhone | Large detent | 3 | Scroll sideways | Selection |

## Accessibility

- Each tile is one button. Label: the name. Value: the tagline, or the unavailable reason. Selected state is exposed as a trait.
- Each tile has an "Add" custom action so VoiceOver does not need the footer.
- Chips are a single-selection group labelled "Family".
- The footer preview's label is "Preview" followed by the name, as today.
- Hit targets follow the existing minimums: 24 points on macOS, 44 elsewhere.

## Localization

New text, each needing `fr-CA` in `Localizable.xcstrings` in the same change:

- "All" (chip)
- "Family" (accessibility label for the chip group)
- "Select a transform to see what it does."
- "Preview unavailable" already exists.

Family names, transform names, taglines and the unavailable reasons are already in the catalog and are reused as they are.

## Tests

- Chip list: only families with addable entries, in `WarpFamily` order, Global Space Systems last.
- Filtering: chip only, search only, and search overriding a chip then restoring it.
- Entry availability: stack full, system already active, system unsupported by the formula.
- Every catalog entry has a non-empty icon, and no two entries share one.

## Open questions

1. Is the interactive comparison in place of the grid acceptable, or should it open in a popover from the footer preview?
2. Should double-click add, or is select-then-Add enough?
3. Should the last chosen chip be remembered between opens?
