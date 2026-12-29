//
//  TransformationsSection.swift
//  Threshold
//
//  Editor for the composable domain-transform STACK (`RenderSettings.spaceWarpStack`).
//  Order determines the sequence of application. A group can repeat that
//  sequence and optionally add its input point back after each pass.
//  Slider and music edits flow through uniforms. RenderSettings caches the
//  packed stack between edits. Catalog and model live in SpaceWarpStackModel.swift.
//

import SwiftUI
import Foundation
import simd
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct TransformationsSection: View {

    let renderSettings: RenderSettings
    /// Live UI store. `ControlStateStore` is `@Observable`, so reading its sphere-system
    /// flags in `body` auto-subscribes this view — the system cards below track the
    /// same state the Space tab / quick toggles drive (DisplayConfig, scene-persisted).
    let cache: ControlStateStore
    /// Input shows live values; Shape retains stack management.
    var parametersOnly: Bool = false
    /// Renders only the Add button, labelled "Add Transform" (the Parameters
    /// page header shortcut).
    var addMenuOnly: Bool = false
    @Binding var revealOperationID: UUID?
    @Environment(\.transformScroll) private var transformScroll

    // Local redraw token for presentation-only changes such as enable switches and
    // discrete steppers. Stack structure has its own revision in ControlStateStore;
    // continuous slider writes deliberately invalidate neither one.
    @State private var refresh: Int = 0
    @State private var isCreatingGroup = false
    /// Combine is being reviewed: the steps it concerns show as compact rows.
    @State private var isCombining = false
    /// Simplifications the user switched off in the review.
    @State private var excludedSimplifications: Set<String> = []
    /// Steps that Combine is folding together right now.
    @State private var combiningIDs: Set<UUID> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var groupSelection: Set<UUID> = []
    @State private var expandedGroups: Set<UUID> = []
    @State private var transformSheet: TransformSheet?

    private struct TransformSheet: Identifiable {
        let id = UUID()
        let draft: SavedTransformGroup?
    }

    @State private var expandedOperationIDs: Set<UUID> = []
    @State private var expandedTechnicalDetailIDs: Set<UUID> = []
    /// Cards whose guide diagram (`TransformGuideDiagram`) is showing.
    @State private var guideOperationIDs: Set<UUID> = []
    @State private var previews = TransformPreviewSelection()
    @State private var guideFocus = TransformGuideFocus()
    /// Drag-to-reorder state. The payload is set when a handle's drag starts; the
    /// gap is where the dragged unit would land, and opens (animated) in the stack
    /// while a card is hovered. `reorderHoverOwner` is the card whose drop target
    /// reported the hover, so an exit from one card can't close a gap another
    /// card has just opened. Card heights size the gap like the dragged card.
    @State private var activeReorderPayload: TransformReorderPayload?
    @State private var reorderGap: ReorderGap?
    @State private var reorderHoverOwner: UUID?
    @State private var reorderGapHeight: CGFloat = 56
    @State private var reorderCardHeights: [UUID: CGFloat] = [:]
    /// Like a slider drag, a reorder drag fades the rest of the controls so the
    /// fractal is visible: this card reports its bounds under this id to the
    /// host's slider-focus presentation (absent where the host has none).
    @Environment(\.parameterSliderPreview) private var sliderFocus
    @State private var reorderFocusID = UUID()
    /// True from the moment a reorder drag lifts until it is let go — dropped
    /// anywhere or cancelled — so the rest of the controls stay faded for the
    /// whole drag, not just while a stack card is hovered. Driven by the
    /// platform drag source's begin / end callbacks (see `ReorderDragSource`).
    @State private var isReorderDragActive = false
    private var isReorderFocused: Bool { isReorderDragActive }
    @SceneStorage("Transformations.focusedEquationLessonID.v2")
    private var focusedEquationLessonIDRaw = ""
    @State private var pendingNextEquationID: TransformationLessonID?
    @State private var expandedEducationLevelIDs: Set<Int> = []
    @State private var didInitializeEducationExpansion = false
    @AppStorage(TransformationExperienceMode.defaultsKey)
    private var experienceModeRaw = TransformationExperienceMode.justUse.rawValue
    @AppStorage(TransformationUnlockProgress.defaultsKey)
    private var mappedLessonIDsRaw = ""

    private var ops: [SpaceWarpOpValue] {
        // Observe structure only. Slider samples mutate the ignored value mirror and
        // must not rebuild this entire education/editor hierarchy.
        _ = cache.spaceWarpStructureRevision
        return cache.spaceWarpStack
    }
    private var experienceMode: TransformationExperienceMode {
        // The Transformations screen is direct-edit only. Keep the persisted
        // lesson state below for compatibility with existing scenes/settings.
        .justUse
    }
    private var mappedLessonIDs: Set<TransformationLessonID> {
        TransformationUnlockProgress.decode(mappedLessonIDsRaw)
    }
    private var mappedTransformationIDs: Set<Int32> {
        TransformationUnlockProgress.runtimeKindIDs(from: mappedLessonIDs)
    }
    private var mappedLessons: [TransformationEquationLesson] {
        TransformationEquationCatalog.lessons.filter {
            mappedLessonIDs.contains($0.id)
        }
    }
    private var addableLessons: [TransformationEquationLesson] {
        TransformationAccessPolicy.addMenuLessons(
            mode: experienceMode,
            mappedIDs: mappedTransformationIDs
        )
    }
    private var educationGuideLessons: [TransformationEquationLesson] {
        TransformationEducationPath.guideLessons(mappedIDs: mappedLessonIDs)
    }
    private var focusedEquationID: TransformationLessonID? {
        guard !focusedEquationLessonIDRaw.isEmpty else { return nil }
        return TransformationLessonID(rawValue: focusedEquationLessonIDRaw)
    }
    private var focusedEquationLesson: TransformationEquationLesson? {
        if let focusedEquationID,
           let focused = educationGuideLessons.first(where: { $0.id == focusedEquationID }) {
            return focused
        }
        return TransformationEducationPath.preferredLesson(
            mappedIDs: mappedLessonIDs
        )
    }

    private var currentEducationLevel: TransformationEducationLevel {
        TransformationEducationPath.deepestUnlockedLevel(mappedIDs: mappedLessonIDs)
    }
    private var focusedEducationLevel: TransformationEducationLevel {
        if let kind = focusedEquationLesson?.kind,
           let level = TransformationEducationPath.level(containing: kind) {
            return level
        }
        return currentEducationLevel
    }

    /// The persisted/GPU stack stays flat, but the editor presents each contiguous
    /// repeat group as a single parent unit containing its child transformations.
    private struct StackUnit: Identifiable {
        /// ForEach identity. Decoded stacks are healed so a groupID names exactly one
        /// contiguous run (`normalizingGroupContiguity`), but the live stack can also
        /// be replaced wholesale by paths that skip that healing (legacy animation
        /// scenes apply their flat `spaceWarpOps` directly), and duplicate ForEach
        /// identifiers are undefined behavior in SwiftUI. Folding in the run's start
        /// index keeps twin fragments of a split group distinct regardless. Position
        /// churn is harmless: `.id(refresh)` already re-identifies the whole stack
        /// listing on every structural edit.
        struct ID: Hashable {
            let base: UUID
            let start: Int
        }
        let id: ID
        let range: Range<Int>
        let groupID: UUID?
    }

    private var stackUnits: [StackUnit] {
        var result: [StackUnit] = []
        var index = 0
        while index < ops.count {
            let range = unitRange(containing: index, in: ops)
            let groupID = ops[index].groupID
            result.append(StackUnit(id: StackUnit.ID(base: groupID ?? ops[index].id,
                                                     start: range.lowerBound),
                                    range: range, groupID: groupID))
            index = range.upperBound
        }
        return result
    }

    // ── Space "systems": Spherical Inversion + Sphere Projection ─────────────
    //
    // These are NOT reorderable warp-stack ops — they're two standalone,
    // scene-persisted space transforms (a global pre-raymarch RAY inversion and a
    // radial domain projection) that used to live only in the Space tab. They're
    // surfaced here so the Transformations section is the one place that shows every
    // space transform currently active. Adding one flips its DisplayConfig flag;
    // removing one turns it off. Their state lives in `cache.display`, not the stack.

    private var sphericalInversionActive: Bool { cache.display.sphericalInversionMode != .off }
    private var sphereProjectionActive: Bool { cache.display.sphereProjectionEnabled }

    var body: some View {
        Group {
            if addMenuOnly {
                addPicker(title: "Add Transform")
            } else if parametersOnly {
                parameterControls
            } else {
                managementContent
            }
        }
        // Leave at least 68 points for the track beside the 44-point value.
        .environment(\.minimumEffectSliderWidth, 120)
        .onChange(of: previews.active) { _, current in
            if case .operation(let id) = current { guideOperationIDs.remove(id) }
        }
        .sheet(item: $transformSheet) { sheet in
            let catalog = TransformCatalogView(cache: cache, kinds: addableLessons.map(\.kind),
                                               add: add, enable: addSpaceSystem)
            TransformLibraryView(cache: cache, draft: sheet.draft, catalog: catalog, allows: isOpRevealed) { groupID in
                cancelGroupCreation()
                expandedGroups.insert(groupID)
                refresh &+= 1
            }
        }
    }

    private var parameterControls: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if sphericalInversionActive { sphericalInversionCard }
            if sphereProjectionActive { sphereProjectionCard }
            ForEach(ops) { op in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        if isOpRevealed(op) {
                            liveThumbnail(op.id)
                        }
                        transformTitle(op.kind.displayName, tagline: op.kind.tagline)
                        Spacer(minLength: 0)
                        guideButton(op.id, subject: op.kind.displayName).font(.caption)
                    }
                    if isOpRevealed(op) {
                        InlineTransformPreview(id: .operation(op.id), selection: previews)
                    }
                    if guideOperationIDs.contains(op.id) {
                        guideDiagram(op)
                    }
                    operationEditor(op)
                }
                .modifier(SliderCompanionScope())
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.mint.opacity(0.07)))
            }
            // Toggles rebuild the rows. Slider and order edits keep their
            // existing controls and the guide's point and camera.
            .id(refresh)
        }
    }

    /// Show the small grid with the slider unless the same card already
    /// has a full grid or teaching diagram to show the effect.
    private func liveThumbnail(_ id: UUID) -> some View {
        LiveTransformOperation(cache: cache, id: id) { op in
            TransformThumbnail(id: .operation(id), selection: previews, title: op.kind.displayName,
                               source: .single(op), side: 44, live: true, icon: op.kind.icon)
                .opacity(op.isEffectivelyEnabled ? 1 : 0.55)
        }
        .modifier(SliderCompanion(isEnabled: previews.active != .operation(id)
                                  && !guideOperationIDs.contains(id)))
    }

    private func transformTitle(_ title: String, tagline: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(tagline).font(.caption2).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var managementContent: some View {
        // LazyVStack, NOT VStack: users can stack many transforms, and a plain VStack
        // builds/hosts every op card (DisclosureGroup + sliders + toggles) synchronously
        // when the tab opens — which HANGS on a long stack. Lazy hosts only visible cards.
        // Per-card cost is kept low by the WarpSource.metalFunction cache: the 247 KB
        // shader-source scan that used to run per card, per scroll, is now memoized.
        LazyVStack(alignment: .leading, spacing: 10) {
            transformationsHeader

            if isCreatingGroup {
                Label("Select one transformation, or several adjacent ones, then choose Create Group.",
                      systemImage: "cursorarrow.click.2")
                    .font(.caption2)
                    .foregroundStyle(canCreateSelectedGroup ? .indigo : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Active space systems first (they aren't part of the reorderable stack).
            if sphericalInversionActive { sphericalInversionCard }
            if sphereProjectionActive { sphereProjectionCard }

            if !ops.isEmpty {
                HStack {
                    Label("Stack", systemImage: "square.stack.3d.up")
                        .font(.caption.weight(.semibold))
                    LiveStackWork(cache: cache)
                    PotentialBadge(cache: cache)
                    Spacer()
                    Text("Select a grid to preview")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !ops.isEmpty {
                CombineStepsBar(cache: cache, isReviewing: $isCombining, excluded: $excludedSimplifications,
                                isBusy: !combiningIDs.isEmpty) { stack, rewritten, lostMappings in
                    combine(into: stack, rewritten: rewritten, lostMappings: lostMappings)
                }
            }

            if ops.isEmpty {
                Text(emptyStackMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 10)
            } else {
                ForEach(stackUnits) { unit in
                    if let groupID = unit.groupID {
                        transformationGroupCard(groupID: groupID, range: unit.range)
                    } else if let index = unit.range.first, ops.indices.contains(index) {
                        opCard(ops[index], index: index,
                               isFirst: unit.range.lowerBound == 0,
                               isLast: unit.range.upperBound == ops.count,
                               insideGroup: false)
                    }
                }
                // Keep explicit row re-identification confined to the stack. Rebuilding
                // the whole section would discard the equation editor's keyboard cursor
                // and VoiceOver focus after a successful map.
                .id(refresh)
            }

            // What comes out of the stack goes through the formula, which is a stack of its own.
            FormulaStackSection(cache: cache, renderSettings: renderSettings)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.mint.opacity(0.07)))
        // Report this card's bounds only while a reorder drag is over the stack,
        // like a slider that only reports while it is being dragged. Transform
        // (not set) so sliders inside keep their own entries.
        .transformAnchorPreference(key: ParameterSliderBoundsKey.self, value: .bounds) { [isReorderFocused, reorderFocusID] bounds, anchor in
            if isReorderFocused { bounds[reorderFocusID] = anchor }
        }
        .onChange(of: isReorderFocused) { _, focused in
            sliderFocus?.setEditing(focused, for: reorderFocusID)
        }
        .onDisappear { endReorderDrag() }
        .task(id: revealOperationID) {
            guard let id = revealOperationID else { return }
            defer { if revealOperationID == id { revealOperationID = nil } }
            guard let op = liveOp(id), op.groupID == nil, isOpRevealed(op) else { return }
            expandedOperationIDs.insert(id)
            // Scroll once the expanded card participates in layout. Skipped
            // transforms and the space controls can precede a leading repeat.
            await Task.yield()
            guard !Task.isCancelled, let unit = stackUnits.first(where: {
                $0.groupID == nil && $0.id.base == id
            }) else { return }
            transformScroll?.scrollTo(unit.id, anchor: .top)
        }
        .onAppear {
            initializeFocusedEquationIfNeeded()
            synchronizeRuntimeInteractionAccess(
                mode: experienceMode,
                mappedIDs: mappedTransformationIDs
            )
            if ops.count == 1, let onlyOperation = ops.first {
                expandedOperationIDs.insert(onlyOperation.id)
            }
            guard !didInitializeEducationExpansion else { return }
            expandedEducationLevelIDs = [focusedEducationLevel.id]
            didInitializeEducationExpansion = true
        }
        .onChange(of: mappedLessonIDsRaw) { previousRaw, currentRaw in
            synchronizeRuntimeInteractionAccess(
                mode: experienceMode,
                mappedIDs: TransformationUnlockProgress.runtimeKindIDs(
                    from: TransformationUnlockProgress.decode(currentRaw)
                )
            )
            reconcileEducationPresentation(
                previousRaw: previousRaw,
                currentRaw: currentRaw
            )
        }
        .onChange(of: experienceModeRaw) { _, currentRaw in
            let mode = TransformationExperienceMode.decode(currentRaw)
            synchronizeRuntimeInteractionAccess(
                mode: mode,
                mappedIDs: mappedTransformationIDs
            )
            let progress = mappedLessons.count
            switch mode {
            case .education:
                postAccessibilityAnnouncement(
                    String(localized: "Learn mode. \(progress) lessons mapped.")
                )
            case .justUse:
                postAccessibilityAnnouncement(
                    String(localized: "Edit mode. The full catalog is available and \(progress) Learn mappings are preserved.")
                )
            }
        }
    }

    private var transformationsHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                transformationsTitle
                Spacer()
                transformationsHeaderActions
            }
            if !isCreatingGroup {
                HStack(spacing: 8) {
                    transformationsTitle
                    Spacer(minLength: 0)
                    transformationsHeaderActions.labelStyle(.iconOnly)
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                transformationsTitle
                HStack(spacing: 8) {
                    Spacer()
                    transformationsHeaderActions
                }
            }
        }
    }

    private var transformationsTitle: some View {
        Label("Transformations", systemImage: "circle.hexagongrid")
            .font(.headline)
    }

    private var transformationsHeaderActions: some View {
        HStack(spacing: 8) {
            groupCreationControls
            addPicker()
        }
    }

    private var emptyStackMessage: String {
        switch experienceMode {
        case .justUse:
            return String(localized: "No transformations yet. Choose Add to browse the full catalog.")
        case .education where mappedLessons.isEmpty:
            return String(localized: "No transformations yet. Map an equation to discover the first one.")
        case .education:
            return String(localized: "No transformations yet. Use Add to reuse a mapped transformation.")
        }
    }

    @ViewBuilder
    private var groupCreationControls: some View {
        if isCreatingGroup {
            Button("Cancel") { cancelGroupCreation() }
                .font(.caption)
                .transformationActionHitTarget()
            Button("Create Group") { createSelectedGroup() }
                .font(.caption.weight(.semibold))
                .transformationActionHitTarget()
                .disabled(!canCreateSelectedGroup)
        } else {
            Button { beginGroupCreation() } label: {
                Label("Group", systemImage: "rectangle.inset.filled.and.person.filled")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .transformationActionHitTarget()
            .disabled(!ops.contains {
                $0.groupID == nil && isOpRevealed($0)
            })
            .help("Place one transformation, or several adjacent ones, in a group that repeats")
        }
    }

    // MARK: - Add picker

    private func addPicker(title: String = "Add") -> some View {
        Button { transformSheet = TransformSheet(draft: nil) } label: {
            Label(title.localizedDisplay, systemImage: "plus.circle.fill")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .transformationActionHitTarget()
        .help("Add a transformation or saved group")
    }

    // MARK: - Equation mapping

    private func focusEquation(_ id: TransformationLessonID?) {
        focusedEquationLessonIDRaw = id?.rawValue ?? ""
    }

    private func initializeFocusedEquationIfNeeded() {
        guard focusedEquationID == nil else { return }
        guard let initial = TransformationEducationPath.preferredLesson(
            mappedIDs: mappedLessonIDs
        ) else { return }
        focusEquation(initial.id)
    }

    private func reconcileEducationPresentation(previousRaw: String,
                                                currentRaw: String) {
        let previous = TransformationUnlockProgress.decode(previousRaw)
        let current = TransformationUnlockProgress.decode(currentRaw)
        guard previous != current else { return }

        if pendingNextEquationID != nil {
            pendingNextEquationID = resolvedNextEquationID(
                preferredID: pendingNextEquationID,
                mappedIDs: current
            )
        }

        let guideIDs = Set(TransformationEducationPath.guideLessons(
            mappedIDs: current
        ).map(\.id))
        let focusIsInvalid = focusedEquationID.map { !guideIDs.contains($0) } ?? true

        if focusIsInvalid,
           let preferred = TransformationEducationPath.preferredLesson(mappedIDs: current) {
            focusEquation(preferred.id)
            if let level = TransformationEducationPath.level(containing: preferred.kind) {
                expandedEducationLevelIDs = [level.id]
            }
            return
        }

        let previousDeepest = TransformationEducationPath.deepestUnlockedLevel(
            mappedIDs: previous
        )
        let currentDeepest = TransformationEducationPath.deepestUnlockedLevel(
            mappedIDs: current
        )
        if previousDeepest.id != currentDeepest.id {
            expandedEducationLevelIDs.insert(currentDeepest.id)
        }
    }

    private func postAccessibilityAnnouncement(_ message: String, urgent: Bool = false) {
        PlatformAccessibilityAdapter.announce(message, urgent: urgent)
    }

    private func resolvedNextEquationID(
        preferredID: TransformationLessonID?,
        mappedIDs: Set<TransformationLessonID>
    ) -> TransformationLessonID? {
        let guideIDs = Set(TransformationEducationPath.guideLessons(
            mappedIDs: mappedIDs
        ).map(\.id))
        if let preferredID,
           preferredID != focusedEquationID,
           !mappedIDs.contains(preferredID),
           guideIDs.contains(preferredID) {
            return preferredID
        }
        guard let preferred = TransformationEducationPath.preferredLesson(
            mappedIDs: mappedIDs
        ), preferred.id != focusedEquationID,
           !mappedIDs.contains(preferred.id),
           guideIDs.contains(preferred.id) else { return nil }
        return preferred.id
    }

    // MARK: - One op card

    @ViewBuilder
    /// While Combine is being reviewed, a step it concerns shows as one compact
    /// row that can be deselected; every other step keeps its full card.
    private func opCard(_ op: SpaceWarpOpValue, index: Int, isFirst: Bool, isLast: Bool,
                        insideGroup: Bool) -> some View {
        CombineReviewCard(cache: cache, op: op, isReviewing: isCombining,
                          excluded: excludedSimplifications,
                          isFolding: combiningIDs.contains(op.id),
                          toggle: { mark in
                              withAnimation(.easeInOut(duration: 0.25)) {
                                  if mark.perStep {
                                      update(op.id) { $0.keepsSeparate = mark.selected ? true : nil }
                                  } else if mark.selected {
                                      excludedSimplifications.insert(mark.proposal)
                                  } else {
                                      excludedSimplifications.remove(mark.proposal)
                                  }
                              }
                          }) {
            fullOpCard(op, index: index, isFirst: isFirst, isLast: isLast, insideGroup: insideGroup)
        }
    }

    private func fullOpCard(_ op: SpaceWarpOpValue, index: Int, isFirst: Bool, isLast: Bool,
                            insideGroup: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let order = opOrder(op, index: index, insideGroup: insideGroup)
            let actions = opHeaderActions(op, index: index, isFirst: isFirst,
                                          isLast: isLast, insideGroup: insideGroup)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    opHeaderIdentity(op, index: index)
                    Spacer(minLength: 0)
                    actions.fixedSize(horizontal: true, vertical: false)
                    order
                }
                VStack(spacing: 5) {
                    HStack(spacing: 8) {
                        opHeaderIdentity(op, index: index)
                        Spacer(minLength: 0)
                        order
                    }
                    actions
                }
            }
            .font(.callout)

            if isOpRevealed(op) {
                InlineTransformPreview(id: .operation(op.id), selection: previews)
                if guideOperationIDs.contains(op.id) {
                    guideDiagram(op)
                }
                if insideGroup || expandedOperationIDs.contains(op.id) {
                    operationEditor(op)
                }
                if expandedTechnicalDetailIDs.contains(op.id) {
                    underTheHood(op)
                }
            } else {
                Label("Complete the \(op.kind.displayName) lesson to edit its controls and add another",
                      systemImage: "lock")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .modifier(SliderCompanionScope())
        .modifier(SkippedStepDimming(cache: cache, id: op.id))
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(
            groupSelection.contains(op.id) && !insideGroup
                ? Color.indigo.opacity(0.15) : Color.primary.opacity(0.05)))
        .modifier(CombineEdge(cache: cache, id: op.id))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(
            groupSelection.contains(op.id) && !insideGroup
                ? Color.indigo.opacity(0.65) : Color.clear, lineWidth: 1))
        .modifier(reorderSlot(key: op.id))
    }

    private func operationEditor(_ op: SpaceWarpOpValue) -> some View {
        LiveTransformOperation(cache: cache, id: op.id) { live in
            operationControls(live)
        }
    }

    @ViewBuilder
    private func operationControls(_ op: SpaceWarpOpValue) -> some View {
        let kind = op.kind
        let enabled = (liveOp(op.id) ?? op).isEffectivelyEnabled
        Group {
            if (liveOp(op.id) ?? op).isGeneralMobius {
                mobiusGeneralControls(op)
            } else {
            if kind == .coxeter && !guideOperationIDs.contains(op.id) {
                CoxeterEditor(op: liveOp(op.id) ?? op, update: coxeterUpdate(op.id))
            }

            if kind.amountIsAngle {
                AngleRingRow(
                    icon: kind.icon, label: kind.amountLabel.replacingOccurrences(of: " (°)", with: ""),
                    degrees: Binding(get: { liveOp(op.id)?.strength ?? op.strength },
                                     set: { v in update(op.id) { $0.strength = kind.sliderStrength(v) } }),
                    range: kind.strengthRange,
                    onEditingChanged: guideEditing(op, field: .strength))
            } else {
            EffectSliderRow(
                icon: kind.icon, label: kind.amountLabel,
                value: Binding(get: { kind.sliderStrength(liveOp(op.id)?.strength ?? op.strength) },
                               set: { v in update(op.id) { $0.strength = kind.sliderStrength(v) } }),
                range: kind.strengthRange,
                enabled: .constant(true), onChanged: {}, showToggle: false,
                valueFormat: kind.strengthFormat ?? { String(format: "%.2f", locale: .current, $0) },
                allowsRangeOverride: !kind.mixesByStrength && kind != .juliaStep,
                step: kind == .juliaStep ? 1 : nil,
                onEditingChanged: guideEditing(op, field: .strength))
                .environment(\.sliderMinimum, kind.strengthMinimum)
            }

            if kind == .coxeter {
                coxeterSizeRow(liveOp(op.id) ?? op)
            } else {
                let rangePair = kind.rangePair
                if let rangePair {
                    rangePairRow(op, rangePair)
                }
                ForEach(kind.params.filter { spec in
                    rangePair.map { spec.slot != $0.lower.slot && spec.slot != $0.upper.slot } ?? true
                }) { spec in
                    let discrete = kind.isDiscreteParameter(spec.slot)
                    let current = liveOp(op.id) ?? op
                    if spec.isAngle {
                        AngleRingRow(
                            icon: spec.icon, label: spec.label.replacingOccurrences(of: " (°)", with: ""),
                            degrees: Binding(
                                get: { (liveOp(op.id) ?? op)[spec.field] },
                                set: { value in update(op.id) { $0[spec.field] = $0.sliderParameter(value, spec: spec) } }),
                            range: current.parameterSliderRange(spec),
                            onEditingChanged: guideEditing(op, field: spec.field))
                    } else {
                    EffectSliderRow(
                        icon: spec.icon, label: spec.label,
                        value: Binding(
                            get: {
                                let live = liveOp(op.id) ?? op
                                return live.sliderParameter(live[spec.field], spec: spec)
                            },
                            set: { value in update(op.id) { $0[spec.field] = $0.sliderParameter(value, spec: spec) } }),
                        range: current.parameterSliderRange(spec),
                        enabled: .constant(true), onChanged: {}, showToggle: false,
                        valueFormat: { String(format: discrete ? "%.0f" : (kind == .juliaStep ? "%.3f" : "%.2f"), locale: .current, $0) },
                        allowsRangeOverride: !current.parameterIsFixed(spec.slot),
                        step: discrete ? 1 : nil,
                        onEditingChanged: guideEditing(op, field: spec.field))
                        .environment(\.sliderMinimum, current.parameterMinimum(spec.slot))
                    }
                }
            }

            if kind == .mobius {
                stepSafetyRow(op)
            }

            if let toggle = kind.toggle {
                HStack(spacing: 8) {
                    Label(toggle.label.localizedDisplay, systemImage: toggle.icon)
                        .font(.caption)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { (liveOp(op.id) ?? op).p2 > 0.5 },
                        set: { value in
                            update(op.id) { $0.p2 = value ? 1 : 0 }
                            refresh &+= 1
                        }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .compactSwitchSize()
                        .accessibilityLabel("\(kind.displayName), \(toggle.label.localizedDisplay)")
                }
            }

            if let sourceAngle = kind.sourceAngle {
                // Stored in radians; edited in degrees on the ring.
                AngleRingRow(
                    icon: sourceAngle.icon, label: sourceAngle.label,
                    degrees: Binding(
                        get: { (liveOp(op.id) ?? op).axis.z * 180 / .pi },
                        set: { value in update(op.id) { $0.axis.z = value * .pi / 180 } }
                    ),
                    range: (sourceAngle.range.lowerBound * 180 / .pi)...(sourceAngle.range.upperBound * 180 / .pi),
                    onEditingChanged: guideEditing(op, field: .axisZ)
                )
            }

            if kind.axisIsDirection {
                AxisRotationRings(
                    icon: "move.3d", label: kind.axisLabel,
                    axis: Binding(get: { (liveOp(op.id) ?? op).axis },
                                  set: { value in update(op.id) { $0.axis = value } }),
                    onEditingChanged: { index, editing in
                        guideEditing(op, field: [.axisX, .axisY, .axisZ][index])(editing)
                    })
            } else if kind.usesAxis {
                axisRow(op, "\(kind.axisLabel) X", "arrow.left.and.right", .axisX)
                axisRow(op, "\(kind.axisLabel) Y", "arrow.up.and.down", .axisY)
                axisRow(op, "\(kind.axisLabel) Z", "arrow.up.left.and.arrow.down.right", .axisZ)
            }
            }
        }
        .opacity(enabled ? 1.0 : 0.4)
        .disabled(!enabled)

    }

    private func mobiusValue(_ op: SpaceWarpOpValue) -> SpaceWarpMobiusValue {
        (liveOp(op.id) ?? op).general ?? SpaceWarpMobiusValue()
    }

    // A combined value can lie outside the usual range; widen to hold it.
    private func mobiusRow(_ op: SpaceWarpOpValue, _ label: String, _ icon: String,
                           _ path: WritableKeyPath<SpaceWarpMobiusValue, Float>,
                           _ range: ClosedRange<Float>) -> some View {
        let current = mobiusValue(op)[keyPath: path]
        let reach = max(abs(current), max(abs(range.lowerBound), abs(range.upperBound)))
        let widened = (range.lowerBound < 0 ? -reach : range.lowerBound)...reach
        return EffectSliderRow(
            icon: icon, label: label,
            value: Binding(get: { mobiusValue(op)[keyPath: path] },
                           set: { v in update(op.id) { $0.general?[keyPath: path] = v } }),
            range: widened,
            enabled: .constant(true), onChanged: {}, showToggle: false,
            valueFormat: { String(format: "%.2f", locale: .current, $0) },
            allowsRangeOverride: false)
    }

    private func mobiusToggle(_ op: SpaceWarpOpValue, _ label: LocalizedStringKey, _ icon: String,
                              _ path: WritableKeyPath<SpaceWarpMobiusValue, Bool>,
                              help: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Label(label, systemImage: icon).font(.caption)
            Spacer()
            Toggle(label, isOn: Binding(
                get: { mobiusValue(op)[keyPath: path] },
                set: { v in
                    update(op.id) { $0.general?[keyPath: path] = v }
                    refresh &+= 1
                }))
                .labelsHidden()
                .toggleStyle(.switch)
                #if os(macOS)
                .controlSize(.small)
                #endif
        }
        .help(help)
    }

    /// Edit a Möbius step by its source and sink: change them, then rebuild
    /// the packed-form values from them.
    private func setMobiusFixedPoints(_ op: SpaceWarpOpValue,
                                      _ mutate: @escaping (inout SpaceWarpMobiusFixedPoints) -> Void) {
        update(op.id) { step in
            guard var value = step.general, var points = value.fixedPoints else { return }
            mutate(&points)
            // What is shown must be what renders. Very close to Flow 1 the
            // pole of this form is too far away to compute with, so the edit
            // lands on exactly 1 (a pure twist). Points that describe no map
            // at all (source on sink) change nothing.
            var rebuilt = SpaceWarpStackSimplifier.mobiusValue(fixedPoints: points)
            if rebuilt == nil {
                points.flow = 1
                rebuilt = SpaceWarpStackSimplifier.mobiusValue(fixedPoints: points)
            }
            guard var built = rebuilt else { return }
            built.fixedPoints = points
            value = built
            step.general = value
        }
    }

    private func mobiusPointRow(_ op: SpaceWarpOpValue, _ label: String, _ icon: String,
                                _ path: WritableKeyPath<SpaceWarpMobiusFixedPoints, Float>,
                                _ range: ClosedRange<Float>) -> some View {
        let current = (mobiusValue(op).fixedPoints ?? SpaceWarpMobiusFixedPoints())[keyPath: path]
        let reach = max(abs(current), max(abs(range.lowerBound), abs(range.upperBound)))
        let widened = (range.lowerBound < 0 ? -reach : range.lowerBound)...reach
        return EffectSliderRow(
            icon: icon, label: label,
            value: Binding(get: { (mobiusValue(op).fixedPoints ?? SpaceWarpMobiusFixedPoints())[keyPath: path] },
                           set: { v in setMobiusFixedPoints(op) { $0[keyPath: path] = v } }),
            range: widened,
            enabled: .constant(true), onChanged: {}, showToggle: false,
            valueFormat: { String(format: "%.2f", locale: .current, $0) },
            allowsRangeOverride: false)
    }

    /// The editor of a general Möbius step. Two views of the same map:
    /// by its source and sink, or by its pole (the packed form).
    private func mobiusGeneralControls(_ op: SpaceWarpOpValue) -> some View {
        let live = mobiusValue(op)
        let available = SpaceWarpStackSimplifier.mobiusFixedPoints(of: live)
        return Group {
            Text("Uses two slots").font(.caption2).foregroundStyle(.secondary)
            Picker("Show as", selection: Binding(
                get: { live.fixedPoints != nil },
                set: { byPoints in
                    update(op.id) { step in
                        guard var value = step.general else { return }
                        if byPoints {
                            // Changing the view never changes the map: the
                            // points are found for display and attached. The
                            // map is rebuilt from them only when one is edited.
                            guard let points = SpaceWarpStackSimplifier.mobiusFixedPoints(of: value) else { return }
                            value.fixedPoints = points
                        } else {
                            value.fixedPoints = nil
                        }
                        step.general = value
                    }
                    refresh &+= 1
                })) {
                Text("Source and Sink").tag(true)
                Text("Pole").tag(false)
            }
            .pickerStyle(.segmented)
            .disabled(available == nil)
            .help("Source and Sink shows the two points space flows between. Pole shows the point sent to infinity and where infinity lands.")
            if available == nil {
                Text("This map has no source and sink form: it is a mirror image, a pure turn or slide, or its stretch is limited.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if live.fixedPoints != nil {
                mobiusFixedPointControls(op)
            } else {
                mobiusPoleControls(op, live)
            }
        }
    }

    private func mobiusFixedPointControls(_ op: SpaceWarpOpValue) -> some View {
        Group {
            mobiusPointRow(op, "Source X", "arrow.left.and.right", \.source.x, -2...2)
            mobiusPointRow(op, "Source Y", "arrow.up.and.down", \.source.y, -2...2)
            mobiusPointRow(op, "Source Z", "arrow.up.left.and.arrow.down.right", \.source.z, -2...2)
            mobiusPointRow(op, "Sink X", "arrow.left.and.right", \.sink.x, -2...2)
            mobiusPointRow(op, "Sink Y", "arrow.up.and.down", \.sink.y, -2...2)
            mobiusPointRow(op, "Sink Z", "arrow.up.left.and.arrow.down.right", \.sink.z, -2...2)
            EffectSliderRow(
                icon: "wind", label: "Flow",
                value: Binding(get: { mobiusValue(op).fixedPoints?.flow ?? 1 },
                               set: { v in setMobiusFixedPoints(op) { $0.flow = v } }),
                range: 0.2...5,
                enabled: .constant(true), onChanged: {}, showToggle: false,
                valueFormat: { String(format: "%.2f", locale: .current, $0) },
                allowsRangeOverride: false)
                .help("How strongly space moves from the source to the sink. 1 is no movement; below 1 it runs the other way.")
            AngleRingRow(icon: "arrow.triangle.2.circlepath", label: "Twist",
                         degrees: Binding(get: { mobiusValue(op).fixedPoints?.twistDegrees ?? 0 },
                                          set: { v in setMobiusFixedPoints(op) { $0.twistDegrees = v } }),
                         range: -180...180)
            stepSafetyRow(op)
        }
    }

    private func mobiusPoleControls(_ op: SpaceWarpOpValue, _ live: SpaceWarpMobiusValue) -> some View {
        Group {
            mobiusToggle(op, "Inversion", "circle.dashed", \.inverts,
                         help: "Turns space inside out through a sphere. Off leaves a turn, a scale and a move.")
            if live.inverts {
                mobiusRow(op, "Pole X", "arrow.left.and.right", \.centre.x, -2...2)
                mobiusRow(op, "Pole Y", "arrow.up.and.down", \.centre.y, -2...2)
                mobiusRow(op, "Pole Z", "arrow.up.left.and.arrow.down.right", \.centre.z, -2...2)
                mobiusRow(op, "Radius", "circle", \.radius, 0.05...6)
                mobiusToggle(op, "Limit Stretch", "arrow.up.and.down.square", \.limitsStretch,
                             help: "Keeps the stretch between 0.05 and 20 times, as Sphere Inversion does. Off gives the true Möbius map and changes the picture near the sphere’s middle and far away.")
            }
            AngleRingRow(icon: "rotate.3d", label: "Angle",
                         degrees: Binding(get: { mobiusValue(op).rotationDegrees },
                                          set: { v in update(op.id) { $0.general?.rotationDegrees = v } }),
                         range: -180...180)
            AxisRotationRings(
                icon: "move.3d", label: "Axis",
                axis: Binding(get: { mobiusValue(op).rotationAxis },
                              set: { v in update(op.id) { $0.general?.rotationAxis = v } }))
            Group {
                mobiusRow(op, "Scale", "arrow.up.left.and.arrow.down.right", \.scale, -3...3)
                mobiusRow(op, live.inverts ? "Infinity Lands X" : "Offset X", "arrow.left.and.right", \.move.x, -2...2)
                mobiusRow(op, live.inverts ? "Infinity Lands Y" : "Offset Y", "arrow.up.and.down", \.move.y, -2...2)
                mobiusRow(op, live.inverts ? "Infinity Lands Z" : "Offset Z", "arrow.up.left.and.arrow.down.right", \.move.z, -2...2)
                if live.inverts && !live.limitsStretch {
                    stepSafetyRow(op)
                }
            }
        }
    }

    private func stepSafetyRow(_ op: SpaceWarpOpValue) -> some View {
        EffectSliderRow(
            icon: "shield.lefthalf.filled", label: "Step Safety",
            value: Binding(get: { (liveOp(op.id) ?? op).effectiveStepSafety },
                           set: { value in update(op.id) { $0.stepSafety = value == 1 ? nil : value } }),
            range: SpaceWarpOpValue.stepSafetyRange,
            enabled: .constant(true), onChanged: {}, showToggle: false,
            valueFormat: { String(format: "%.2f", locale: .current, $0) },
            allowsRangeOverride: false)
            .help("How carefully rays step through this transform. 1 is exactly safe. Lower is faster and can cut holes in the shape. Higher only costs speed.")
    }

    /// Min/max params of one op on a single range bar.
    private func rangePairRow(_ op: SpaceWarpOpValue,
                              _ pair: (lower: WarpParamSpec, upper: WarpParamSpec, title: String)) -> some View {
        let current = liveOp(op.id) ?? op
        let lowRange = current.parameterSliderRange(pair.lower)
        let highRange = current.parameterSliderRange(pair.upper)
        func end(_ spec: WarpParamSpec, _ range: ClosedRange<Float>) -> Binding<Float> {
            Binding(
                get: { (liveOp(op.id) ?? op)[spec.field] },
                set: { value in
                    let clamped = min(max(value, range.lowerBound), range.upperBound)
                    update(op.id) { $0[spec.field] = $0.sliderParameter(clamped, spec: spec) }
                })
        }
        return HStack(spacing: 8) {
            Image(systemName: pair.upper.icon)
                .font(.caption)
                .frame(width: 16)
                .accessibilityHidden(true)
            RangeBarRow(
                label: pair.title,
                lower: end(pair.lower, lowRange),
                upper: end(pair.upper, highRange),
                bounds: min(lowRange.lowerBound, highRange.lowerBound)...max(lowRange.upperBound, highRange.upperBound),
                tint: .indigo,
                labelWidth: 135,
                onEditingChanged: guideEditing(op, field: pair.upper.field)
            )
        }
    }

    private func operationExpandedBinding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { expandedOperationIDs.contains(id) },
            set: { isExpanded in
                if isExpanded { expandedOperationIDs.insert(id) }
                else { expandedOperationIDs.remove(id) }
            }
        )
    }

    @ViewBuilder
    private func opHeaderIdentity(_ op: SpaceWarpOpValue, index: Int) -> some View {
        let kind = op.kind
        let revealed = isOpRevealed(op)
        HStack(spacing: 8) {
            if revealed {
                liveThumbnail(op.id)
            }
            VStack(alignment: .leading, spacing: 3) {
                transformTitle(kind.displayName, tagline: revealed ? op.displayTagline
                               : String(localized: "Complete its Learn lesson to edit this scene operation"))
                opMusicBadge(op, index: index)
                if revealed { skippedNote(op.id) }
                if revealed {
                    PotentialNote(cache: cache, id: op.id) { hint in
                        update(op.id) { hint.apply(to: &$0) }
                        refresh &+= 1
                    }
                }
            }
        }
    }

    /// A step that changes nothing at its current values never reaches the GPU.
    private func skippedNote(_ id: UUID) -> some View {
        LiveTransformOperation(cache: cache, id: id) { op in
            if op.isEffectivelyEnabled && SpaceWarpStackSimplifier.isSkipped(op) {
                Label("Skipped at this setting", systemImage: "forward.end")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func opOrder(_ op: SpaceWarpOpValue, index: Int, insideGroup: Bool) -> some View {
        let revealed = isOpRevealed(op)
        let subject = stackOpSubject(op, index: index)
        VStack(spacing: 2) {
            Text("\(index + 1)")
                .font(.caption2.monospacedDigit().weight(.bold))
                .foregroundStyle(.secondary)
            if revealed && !isCreatingGroup {
                reorderHandle(payload: .op(op.id), subject: subject)
            }
        }
        if isCreatingGroup && !insideGroup && revealed {
            Button { toggleGroupSelection(op.id) } label: {
                Image(systemName: groupSelection.contains(op.id)
                      ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(groupSelection.contains(op.id) ? .indigo : .secondary)
            }
            .buttonStyle(.borderless)
            .transformationActionHitTarget()
            .help("Include \(subject) in the new group")
            .accessibilityLabel(
                groupSelection.contains(op.id)
                    ? "Remove \(subject) from the new group"
                    : "Include \(subject) in the new group"
            )
        }
    }

    @ViewBuilder
    private func opMusicBadge(_ op: SpaceWarpOpValue, index: Int) -> some View {
        let kind = op.kind
        if isOpRevealed(op), let mapping = musicMappings(forSlot: index).first {
            let all = musicMappings(forSlot: index)
            let extra = all.count > 1 ? " +\(all.count - 1)" : ""
            Label(kind.musicFieldLabel(mapping.spaceWarpField) + extra,
                  systemImage: "music.note")
                .font(.caption2.weight(.semibold))
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Capsule().fill(.tint.opacity(0.18)))
                .foregroundStyle(.tint)
                .help(all.map {
                    "\(kind.musicFieldLabel($0.spaceWarpField)) ← \($0.source.displayName) (\($0.responseCurve.displayName))"
                }.joined(separator: "\n") + "\n" + String(localized: "Edit in the Music tab."))
        }
    }

    private func opHeaderActions(_ op: SpaceWarpOpValue, index: Int, isFirst: Bool,
                                 isLast: Bool, insideGroup: Bool) -> some View {
        let subject = stackOpSubject(op, index: index)
        #if os(macOS)
        let spacing: CGFloat = 4
        #else
        // Each action already reserves a full 44-point touch target.
        let spacing: CGFloat = 0
        #endif
        let controls = HStack(spacing: spacing) {
            opDisplayActions(op, subject: subject, insideGroup: insideGroup)
        }
        let actions = HStack(spacing: spacing) {
            opStackActions(op, subject: subject, isFirst: isFirst, isLast: isLast, insideGroup: insideGroup)
        }
        // Keep full touch targets when all seven actions cannot fit on one row.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: spacing) {
                controls
                Spacer(minLength: 0)
                actions
            }
            VStack(spacing: 4) {
                controls.frame(maxWidth: .infinity, alignment: .leading)
                actions.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    @ViewBuilder
    private func opDisplayActions(_ op: SpaceWarpOpValue, subject: String, insideGroup: Bool) -> some View {
        if isOpRevealed(op) {
            if !insideGroup {
                Button {
                    let binding = operationExpandedBinding(op.id)
                    binding.wrappedValue.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .foregroundStyle(expandedOperationIDs.contains(op.id) ? Color.accentColor : .secondary)
                }
                .buttonStyle(.borderless)
                .transformationActionHitTarget()
                .help(expandedOperationIDs.contains(op.id) ? "Hide parameters" : "Show parameters")
                .accessibilityLabel("\(subject) parameters")
                .accessibilityValue(expandedOperationIDs.contains(op.id) ? "Shown" : "Hidden")
            }
            guideButton(op.id, subject: subject)
            Button {
                let binding = technicalDetailExpandedBinding(op.id)
                binding.wrappedValue.toggle()
            } label: {
                Image(systemName: "function")
                    .foregroundStyle(expandedTechnicalDetailIDs.contains(op.id) ? Color.accentColor : .secondary)
            }
            .buttonStyle(.borderless)
            .transformationActionHitTarget()
            .help(expandedTechnicalDetailIDs.contains(op.id) ? "Hide equation" : "Show equation")
            .accessibilityLabel("\(subject) equation")
            .accessibilityValue(expandedTechnicalDetailIDs.contains(op.id) ? "Shown" : "Hidden")
            Toggle("", isOn: Binding(
                get: { liveOp(op.id)?.isEnabled ?? op.isEnabled },
                set: { value in
                    update(op.id) { $0.isEnabled = value }
                    refresh &+= 1
                }))
                .labelsHidden()
                .toggleStyle(.switch)
                #if os(macOS)
                .controlSize(.small)
                #endif
                .transformationActionHitTarget()
                .accessibilityLabel("\(subject) enabled")
        }
    }

    @ViewBuilder
    private func opStackActions(_ op: SpaceWarpOpValue, subject: String, isFirst: Bool,
                                isLast: Bool, insideGroup: Bool) -> some View {
        if isOpRevealed(op) {
            Button { moveTransform(op.id, by: -1, insideGroup: insideGroup) } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .transformationActionHitTarget()
            .disabled(isFirst || !canMoveTransform(op.id, by: -1, insideGroup: insideGroup))
            .accessibilityLabel("Move \(subject) up")
            Button { moveTransform(op.id, by: 1, insideGroup: insideGroup) } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .transformationActionHitTarget()
            .disabled(isLast || !canMoveTransform(op.id, by: 1, insideGroup: insideGroup))
            .accessibilityLabel("Move \(subject) down")
        }
        Button(role: .destructive) { delete(op.id) } label: {
            Image(systemName: "trash")
        }
        .buttonStyle(.borderless)
        .transformationActionHitTarget()
        .accessibilityLabel("Remove \(subject)")
    }

    private func isOpRevealed(_ op: SpaceWarpOpValue) -> Bool {
        TransformationAccessPolicy.canInteract(
            withRawKindID: op.type,
            mode: experienceMode,
            mappedIDs: mappedTransformationIDs
        )
    }

    private func synchronizeRuntimeInteractionAccess(
        mode: TransformationExperienceMode,
        mappedIDs: Set<Int32>
    ) {
        renderSettings.setSpaceWarpInteractionAccess(
            allowsUnmapped: mode == .justUse,
            mappedKindIDs: mappedIDs
        )
    }

    private func stackOpSubject(_ op: SpaceWarpOpValue, index: Int) -> String {
        String(localized: "\(op.kind.displayName) transformation \(index + 1)")
    }

    /// An explicit super-group in the editor. Its children remain ordinary
    /// transformations, but move together and repeat as a single ordered unit.
    ///
    /// `range` was captured when the ForEach data was built, but `ops` re-reads the
    /// LIVE stack — and the stack can be replaced underneath this view with NO
    /// invalidation it observes: RenderSettings is deliberately not Observable, and
    /// animation playback (`AnimationManager.play()` via hand gesture / App Intent),
    /// scene cycling, and the fractal browser window all swap the stack without a
    /// notification this body watches. A LazyVStack row can therefore (re)instantiate
    /// against a shorter stack than the one its range indexed. Bounds-check against a
    /// single snapshot — mirroring the `ops.indices.contains` guards on the ungrouped
    /// and child rows — and render nothing when stale; the next structural edit or
    /// tab open rebuilds fresh units.
    @ViewBuilder
    private func transformationGroupCard(groupID: UUID, range: Range<Int>) -> some View {
        let snapshot = ops
        if snapshot.indices.contains(range.lowerBound),
           range.upperBound <= snapshot.count,
           snapshot[range.lowerBound].groupID == groupID {
            groupCardBody(groupID: groupID, range: range, snapshot: snapshot)
        }
    }

    /// The card content proper. Reads ONLY `snapshot` (bounds-checked by the caller)
    /// so every subscript in one card describes the same instant of the stack.
    private func groupCardBody(groupID: UUID, range: Range<Int>,
                               snapshot: [SpaceWarpOpValue]) -> some View {
        let first = snapshot[range.lowerBound]
        let enabled = first.effectiveGroupEnabled
        let passes = first.effectiveGroupIterations
        let mode = first.effectiveGroupMode
        let children = range.map { snapshot[$0] }
        let childKinds = children.map(\.kind)
        let isMandelboxSequence = childKinds == [.boxFold, .sphereFold, .scale]
        let allChildrenRevealed = children.allSatisfy(isOpRevealed)
        let savedName = allChildrenRevealed ? first.groupName : nil
        let title = savedName ?? (mode == .mandelboxRecurrence && isMandelboxSequence && allChildrenRevealed
            ? String(localized: "Mandelbox Recurrence") : String(localized: "Transformation Group"))
        let expanded = expandedGroups.contains(groupID)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if allChildrenRevealed && !isCreatingGroup {
                    reorderHandle(payload: .group(groupID), subject: title)
                }
                Button {
                    if let active = previews.active,
                       active == .groupResult(groupID) || children.contains(where: {
                           active == .groupStep($0.id) || active == .operation($0.id)
                       }) {
                        previews.close()
                    }
                    if expanded { expandedGroups.remove(groupID) }
                    else { expandedGroups.insert(groupID) }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title)
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            TransformGroupSummary(steps: children, showsIterations: !allChildrenRevealed)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transformationActionHitTarget()
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
                .help(expanded ? Text("Collapse group") : Text("Edit child transformations"))
                if allChildrenRevealed {
                    groupHeaderActions(firstID: first.id, groupID: groupID, title: title)
                } else {
                    lockedGroupRemovalAction(groupID: groupID)
                }
            }

            if allChildrenRevealed {
                groupIterationControl(groupID: groupID, passes: passes)
            } else {
                Label("Map every unknown step to edit this group", systemImage: "lock")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if expanded {
                if allChildrenRevealed {
                    groupFeedbackToggle(groupID: groupID, mode: mode)
                }
                ForEach(Array(range), id: \.self) { index in
                    opCard(snapshot[index], index: index,
                           isFirst: index == range.lowerBound,
                           isLast: index == range.upperBound - 1,
                           insideGroup: true)
                }
            } else if allChildrenRevealed {
                TransformGroupFlow(groupID: groupID, cache: cache, selection: previews)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.indigo.opacity(enabled ? 0.08 : 0.03)))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(enabled ? Color.indigo.opacity(0.3) : Color.secondary.opacity(0.2)))
        .modifier(reorderSlot(key: groupID))
    }

    private func groupIterationControl(groupID: UUID, passes: Int) -> some View {
        HStack(spacing: 8) {
            Stepper(value: Binding(
                get: { cache.spaceWarpStack.first { $0.groupID == groupID }?.effectiveGroupIterations ?? passes },
                set: { count in updateGroup(groupID) { $0.groupIterations = count } }
            ), in: 1...Int(kMaxSpaceWarpGroupIterations)) {
                HStack(spacing: 6) {
                    Text("Iterations")
                    Text("\(passes)").monospacedDigit().fontWeight(.semibold)
                }
            }
            .fixedSize()
            .help("Repeat the complete child pipeline this many times")
            Spacer(minLength: 0)
            LiveStackWork(cache: cache, groupID: groupID)
        }
        .font(.caption)
    }

    private func groupFeedbackToggle(groupID: UUID, mode: SpaceWarpGroupMode) -> some View {
        Toggle("Add group input after each pass", isOn: Binding(
            get: {
                let live = cache.spaceWarpStack.first { $0.groupID == groupID }
                return (live?.effectiveGroupMode ?? mode) == .mandelboxRecurrence
            },
            set: { addInput in
                updateGroup(groupID) { $0.groupMode = addInput ? .mandelboxRecurrence : .repeatOutput }
            }
        ))
        .toggleStyle(.switch)
        .controlSize(.small)
        .font(.caption)
    }

    @ViewBuilder
    private func groupHeaderActions(firstID: UUID, groupID: UUID, title: String) -> some View {
        Toggle("", isOn: Binding(
            get: { liveOp(firstID)?.effectiveGroupEnabled ?? true },
            set: { enabled in updateGroup(groupID) { $0.groupEnabled = enabled ? nil : false } }
        ))
        .labelsHidden()
        .toggleStyle(.switch)
        #if os(macOS)
        .controlSize(.small)
        #endif
        .transformationActionHitTarget()
        .accessibilityLabel("\(title) enabled")
        .help("Toggle the group without changing individual steps")
        Menu {
            Button("Move Up", systemImage: "arrow.up") { move(firstID, by: -1) }
                .disabled(!canMoveTransform(firstID, by: -1, insideGroup: false))
            Button("Move Down", systemImage: "arrow.down") { move(firstID, by: 1) }
                .disabled(!canMoveTransform(firstID, by: 1, insideGroup: false))
            Divider()
            Button {
                if let draft = SavedTransformGroup(groupID: groupID, firstID: firstID,
                                                   in: renderSettings.spaceWarpStack),
                   draft.steps.allSatisfy(isOpRevealed) {
                    transformSheet = TransformSheet(draft: draft)
                }
            } label: {
                Label("Save Group…", systemImage: "bookmark")
            }
            Divider()
            Button { ungroup(groupID) } label: {
                Label("Dissolve Group", systemImage: "rectangle.split.3x1")
            }
            Button(role: .destructive) { deleteGroup(groupID) } label: {
                Label("Delete Group", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .transformationActionHitTarget()
        .fixedSize()
        .accessibilityLabel("\(title) actions")
        .help("Move, save, dissolve or delete this group")
    }

    private func lockedGroupRemovalAction(groupID: UUID) -> some View {
        Button(role: .destructive) { deleteGroup(groupID) } label: {
            Image(systemName: "trash")
        }
        .buttonStyle(.borderless)
        .transformationActionHitTarget()
        .accessibilityLabel("Remove locked transformation group")
        .help("Remove this locked group from the scene")
    }

    /// Self-documenting panel: what this transform does, the math, and the EXACT
    /// Metal function it runs on the GPU (pulled live from the embedded shader).
    @ViewBuilder
    private func underTheHood(_ op: SpaceWarpOpValue) -> some View {
        let kind = op.kind
        let d = kind.descriptor
        VStack(alignment: .leading, spacing: 6) {
            LiveTransformOperation(cache: cache, id: op.id) { live in
                let now = TransformSteps.arriving(at: op.id, in: cache.spaceWarpStack, from: FormulaStepsMode.shared.point)
                TransformMathCards(op: live, arriving: now.place, start: now.start) { fields in
                    update(op.id) { step in for (field, value) in fields { step[field] = value } }
                }
            }
            Text(kind.formula)
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            // Left in English: long technical notes, not part of the translated interface.
            Text(d.blurb)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let src = WarpSource.metalFunction(named: d.gpuApplyFn) {
                codeBlock(src)
            }
            if let de = d.gpuDEScaleFn, let src = WarpSource.metalFunction(named: de) {
                Text("Distance-estimator correction")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text("Keeps rays from overstepping where this step stretches space.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                codeBlock(src)
            }
            ScenesUsingTransform(kind: kind)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Guide toggle on a transformation's own card: shows / hides a small live
    /// diagram of what that transformation does with its current values.
    private func guideButton(_ id: UUID, subject: String) -> some View {
        let shown = guideOperationIDs.contains(id)
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                if shown {
                    guideOperationIDs.remove(id)
                } else {
                    if previews.active == .operation(id) { previews.close() }
                    guideOperationIDs.insert(id)
                }
            }
        } label: {
            Image(systemName: shown ? "map.fill" : "map")
                .foregroundStyle(shown ? Color.accentColor : .secondary)
        }
        .buttonStyle(.borderless)
        .transformationActionHitTarget()
        .help(shown ? "Hide diagram" : "Show diagram")
        .accessibilityLabel("\(subject) diagram")
        .accessibilityValue(shown ? "Shown" : "Hidden")
    }

    @ViewBuilder
    private func guideDiagram(_ op: SpaceWarpOpValue) -> some View {
        TransformGuideDiagram(kind: op.kind, read: { liveOp(op.id) }, focus: guideFocus,
                              coxeterUpdate: op.kind == .coxeter ? coxeterUpdate(op.id) : nil)
            .padding(.vertical, 4)
        if op.kind == .scale {
            EncyclopediaLink(topic: .lipschitz)
        }
        if op.kind == .coxeter || op.kind == .icosahedralCut {
            LiveTransformOperation(cache: cache, id: op.id) { live in
                SchlafliGuide(reading: SchlafliReading(live))
            }
        }
    }

    private func guideEditing(_ op: SpaceWarpOpValue, field: SpaceWarpField) -> (Bool) -> Void {
        { editing in guideFocus.edit(editing, op: liveOp(op.id) ?? op, field: field) }
    }

    private func technicalDetailExpandedBinding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { expandedTechnicalDetailIDs.contains(id) },
            set: { isExpanded in
                if isExpanded { expandedTechnicalDetailIDs.insert(id) }
                else { expandedTechnicalDetailIDs.remove(id) }
            }
        )
    }

    private func codeBlock(_ source: String) -> some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Text(source)
                .font(.system(.caption2, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.22)))
    }

    private func axisRow(_ op: SpaceWarpOpValue, _ label: String, _ icon: String,
                         _ field: SpaceWarpField) -> some View {
        EffectSliderRow(
            icon: icon, label: label,
            value: Binding(
                get: {
                    let v = (liveOp(op.id) ?? op)[field]
                    return op.kind == .mirror ? min(1, max(0, v)) : v
                },
                set: { v in update(op.id) { $0[field] = v } }),
            range: op.kind.axisRange,
            enabled: .constant(true), onChanged: {}, showToggle: false,
            valueFormat: { String(format: "%.2f", locale: .current, $0) },
            allowsRangeOverride: op.kind != .mirror,
            onEditingChanged: guideEditing(op, field: field))
    }

    private func coxeterUpdate(_ id: UUID) -> CoxeterEditor.Update {
        { mutate in
            update(id, mutate)
            // Refresh the Size slider without replacing the guide's point or camera.
            cache.invalidateSpaceWarpPresentation()
        }
    }

    /// Polyhedral groups are scale-free. Keep Size with the other sliders
    /// even when the order controls move into the guide.
    @ViewBuilder
    private func coxeterSizeRow(_ op: SpaceWarpOpValue) -> some View {
        let (p, q) = TransformGuideArt.coxeterOrders(op)
        let honeycomb = coxeterHoneycombName(p: p, q: q, r: Int(op.axis.x.rounded()))
        if let size = op.kind.params.first(where: { $0.field == .axisY }),
           honeycomb != nil || !TransformGuideArt.coxeterIsSpherical(op) {
            let hyperbolic = (honeycomb ?? coxeterSymmetryName(p: p, q: q)).hasPrefix("Hyperbolic")
            EffectSliderRow(
                icon: size.icon,
                label: hyperbolic ? "Ball Radius" : (honeycomb != nil ? "Cell Size" : "Tile Size"),
                value: Binding(
                    get: { liveOp(op.id)?[size.field] ?? size.defaultValue },
                    set: { value in update(op.id) { $0[size.field] = value } }),
                range: size.range,
                enabled: .constant(true), onChanged: {}, showToggle: false,
                valueFormat: { String(format: "%.2f", locale: .current, $0) },
                onEditingChanged: guideEditing(op, field: size.field))
        }
    }

    // MARK: - Space-system cards
    //
    // Rendered only while the system is active. Same card chrome as a stack op but
    // with no index / reorder chevrons (these apply globally, not in stack order) —
    // a "SPACE" badge marks them apart, and the trash button turns the system off.

    /// Global Spherical Inversion (pre-raymarch ray transform). Mode is on/off only
    /// (`.outwardIn`), so the card just exposes the Inversion Radius.
    @ViewBuilder
    private var sphericalInversionCard: some View {
        spaceSystemCard(
            system: .sphericalInversion,
            remove: {
                cache.display.sphericalInversionMode = .off
                cache.commitSphericalInversion()
                refresh &+= 1
            }
        ) {
            EffectSliderRow(icon: "circle", label: "Inversion Radius",
                value: Binding(get: { cache.display.sphericalInversionRadius },
                               set: { cache.display.sphericalInversionRadius = $0 }),
                range: ControlCatalog.sphericalInversionRadius.range,
                enabled: .constant(true),
                onChanged: { cache.commitSphericalInversion() },
                showToggle: false, rangeKey: ControlCatalog.sphericalInversionRadius.id)
        }
    }

    /// Sphere Projection (radial domain warp; capability-gated on `.sphereProjection`).
    /// Blend + radius are music-drivable (ghost markers via `musicTargetID`).
    @ViewBuilder
    private var sphereProjectionCard: some View {
        spaceSystemCard(
            system: .sphereProjection,
            remove: {
                cache.display.sphereProjectionEnabled = false
                cache.commitSphereProjection()
                refresh &+= 1
            }
        ) {
            EffectSliderRow(icon: "circle.lefthalf.filled", label: "Projection",
                value: Binding(get: { cache.display.sphereProjectionBlend },
                               set: { cache.display.sphereProjectionBlend = $0 }),
                range: ControlCatalog.sphereProjectionBlend.range,
                enabled: .constant(true),
                onChanged: { cache.commitSphereProjection() },
                showToggle: false,
                musicTargetID: ParameterTargetID.Space.sphereProjectionBlend)
            EffectSliderRow(icon: "circle", label: "Projection Radius",
                value: Binding(get: { cache.display.sphereProjectionRadius },
                               set: { cache.display.sphereProjectionRadius = $0 }),
                range: ControlCatalog.sphereProjectionRadius.range,
                enabled: .constant(true),
                onChanged: { cache.commitSphereProjection() },
                showToggle: false,
                musicTargetID: ParameterTargetID.Space.sphereProjectionRadius)
        }
    }

    /// Shared chrome for a space-system card: header (name / tagline / "SPACE" badge /
    /// remove) over the system's own sliders.
    @ViewBuilder
    private func spaceSystemCard<Content: View>(
        system: TransformSpaceSystem,
        remove: @escaping () -> Void,
        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TransformThumbnail(id: .system(system), selection: previews, title: system.title,
                                   source: system.preview(cache.display), side: 44, live: true,
                                   icon: system.icon)
                    .modifier(SliderCompanion(isEnabled: previews.active != .system(system)))
                transformTitle(system.title, tagline: system.tagline)
                Spacer(minLength: 0)
                if !parametersOnly {
                    VStack(spacing: 3) {
                        spaceSystemHeaderActions(title: system.title) {
                            if previews.active == .system(system) { previews.close() }
                            remove()
                        }
                    }
                }
            }
            .font(.caption)
            InlineTransformPreview(id: .system(system), selection: previews)
            content()
        }
        .modifier(SliderCompanionScope())
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.teal.opacity(0.08)))
    }

    @ViewBuilder
    private func spaceSystemHeaderActions(title: String,
                                          remove: @escaping () -> Void) -> some View {
        Text("SPACE")
            .font(.caption2.weight(.heavy))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Capsule().fill(.teal.opacity(0.20)))
            .foregroundStyle(.teal)
            .accessibilityLabel("Global space system")
        Button(role: .destructive) { remove() } label: {
            Image(systemName: "trash")
        }
        .buttonStyle(.borderless)
        .transformationActionHitTarget()
        .accessibilityLabel("Remove \(title)")
    }

    // MARK: - Mutations

    /// Turn a standalone space system on (its card then appears above the stack).
    /// Adding an already-active system is a no-op; Sphere Projection is gated by
    /// fractal capability.
    private func addSpaceSystem(_ system: TransformSpaceSystem) -> Bool {
        guard system.unavailableReason(in: cache) == nil else { return false }
        switch system {
        case .sphericalInversion:
            cache.display.sphericalInversionMode = .outwardIn
            cache.commitSphericalInversion()
        case .sphereProjection:
            cache.display.sphereProjectionEnabled = true
            cache.commitSphereProjection()
        }
        refresh &+= 1
        return true
    }

    private func add(_ kind: SpaceWarpKind) -> Bool {
        guard TransformationAccessPolicy.canAdd(kind, mode: experienceMode, mappedIDs: mappedTransformationIDs)
        else { return false }
        let operation = SpaceWarpOpValue(kind: kind)
        // A scene can be replaced while the picker is open.
        let added = renderSettings.withSceneTransaction {
            let live = renderSettings.spaceWarpStack
            guard live.packedSlotTotal < Int(kMaxSpaceWarpOps) else { return false }
            cache.replaceSpaceWarpStack(live + [operation])
            return true
        }
        guard added else { return false }
        expandedOperationIDs = [operation.id]
        refresh &+= 1
        return true
    }

    /// Play Combine: the replaced steps draw together, then fold into the
    /// combined step. With Reduce Motion the stack just changes.
    private func combine(into stack: [SpaceWarpOpValue], rewritten: Set<UUID>, lostMappings: Set<UUID>) {
        func apply() {
            // Remove the mappings first: the combined step keeps the first
            // step's id, and a mapping must not follow it onto another kind.
            if !lostMappings.isEmpty {
                cache.setMusicReactiveMappings(
                    cache.audioReactive.musicReactiveMappings.filter { !lostMappings.contains($0.id) })
            }
            cache.replaceSpaceWarpStack(stack)
        }
        guard !reduceMotion else {
            apply()
            isCombining = false
            excludedSimplifications = []
            refresh &+= 1
            return
        }
        // The selected rows draw together, then fold down into the Möbius step.
        withAnimation(.easeInOut(duration: 0.4)) { combiningIDs = rewritten }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(480))
            withAnimation(.spring(duration: 0.6, bounce: 0.15)) {
                apply()
                combiningIDs = []
                isCombining = false
                excludedSimplifications = []
            }
            // Re-identify the rows once the motion has settled.
            try? await Task.sleep(for: .milliseconds(700))
            refresh &+= 1
        }
    }

    private func delete(_ id: UUID) {
        var arr = cache.spaceWarpStack
        arr.removeAll { $0.id == id }
        cache.replaceSpaceWarpStack(arr)
        groupSelection.remove(id)
        expandedOperationIDs.remove(id)
        expandedTechnicalDetailIDs.remove(id)
        guideOperationIDs.remove(id)
        if previews.active == .operation(id) { previews.close() }
        refresh &+= 1
    }

    private func deleteGroup(_ groupID: UUID) {
        var arr = cache.spaceWarpStack
        let removedIDs = Set(arr.lazy.filter { $0.groupID == groupID }.map(\.id))
        arr.removeAll { $0.groupID == groupID }
        cache.replaceSpaceWarpStack(arr)
        expandedOperationIDs.subtract(removedIDs)
        expandedTechnicalDetailIDs.subtract(removedIDs)
        guideOperationIDs.subtract(removedIDs)
        if case .operation(let id) = previews.active, removedIDs.contains(id) { previews.close() }
        expandedGroups.remove(groupID)
        refresh &+= 1
    }

    private func move(_ id: UUID, by delta: Int) {
        var arr = cache.spaceWarpStack
        guard let i = arr.firstIndex(where: { $0.id == id }) else { return }
        let current = unitRange(containing: i, in: arr)
        guard current.allSatisfy({ isOpRevealed(arr[$0]) }) else { return }
        if delta < 0 {
            guard current.lowerBound > 0 else { return }
            let previous = unitRange(containing: current.lowerBound - 1, in: arr)
            guard previous.allSatisfy({ isOpRevealed(arr[$0]) }) else { return }
            arr = Array(arr[..<previous.lowerBound])
                + Array(arr[current])
                + Array(arr[previous])
                + Array(arr[current.upperBound...])
        } else {
            guard current.upperBound < arr.count else { return }
            let next = unitRange(containing: current.upperBound, in: arr)
            guard next.allSatisfy({ isOpRevealed(arr[$0]) }) else { return }
            arr = Array(arr[..<current.lowerBound])
                + Array(arr[next])
                + Array(arr[current])
                + Array(arr[next.upperBound...])
        }
        cache.replaceSpaceWarpStack(arr)
        refresh &+= 1
    }

    private func moveTransform(_ id: UUID, by delta: Int, insideGroup: Bool) {
        guard canMoveTransform(id, by: delta, insideGroup: insideGroup) else { return }
        if insideGroup {
            moveWithinGroup(id, by: delta)
        } else {
            move(id, by: delta)
        }
    }

    private func moveWithinGroup(_ id: UUID, by delta: Int) {
        var arr = cache.spaceWarpStack
        guard let index = arr.firstIndex(where: { $0.id == id }),
              let groupID = arr[index].groupID,
              isOpRevealed(arr[index]) else { return }
        let destination = index + delta
        guard arr.indices.contains(destination),
              arr[destination].groupID == groupID,
              isOpRevealed(arr[destination]) else { return }
        arr.swapAt(index, destination)
        cache.replaceSpaceWarpStack(arr)
        refresh &+= 1
    }

    private func canMoveTransform(_ id: UUID, by delta: Int,
                                  insideGroup: Bool) -> Bool {
        let arr = cache.spaceWarpStack
        guard let index = arr.firstIndex(where: { $0.id == id }),
              isOpRevealed(arr[index]) else { return false }

        if insideGroup {
            guard let groupID = arr[index].groupID else { return false }
            let destination = index + delta
            return arr.indices.contains(destination)
                && arr[destination].groupID == groupID
                && isOpRevealed(arr[destination])
        }

        let current = unitRange(containing: index, in: arr)
        let neighbor: Range<Int>
        if delta < 0 {
            guard current.lowerBound > 0 else { return false }
            neighbor = unitRange(containing: current.lowerBound - 1, in: arr)
        } else {
            guard current.upperBound < arr.count else { return false }
            neighbor = unitRange(containing: current.upperBound, in: arr)
        }
        return current.allSatisfy { isOpRevealed(arr[$0]) }
            && neighbor.allSatisfy { isOpRevealed(arr[$0]) }
    }

    private var selectedGroupIndices: [Int] {
        ops.indices.filter { groupSelection.contains(ops[$0].id) }
    }

    private var canCreateSelectedGroup: Bool {
        let indices = selectedGroupIndices
        // One step is a valid group: repeating a single recurrence step (a
        // Mandelbulb Step, say) is the point of the pass count.
        guard !indices.isEmpty,
              indices.allSatisfy({ ops[$0].groupID == nil }),
              indices.allSatisfy({ isOpRevealed(ops[$0]) }),
              let first = indices.first,
              let last = indices.last else { return false }
        return last - first + 1 == indices.count
    }

    private func beginGroupCreation() {
        guard ops.contains(where: {
            $0.groupID == nil && isOpRevealed($0)
        }) else { return }
        groupSelection.removeAll()
        isCreatingGroup = true
    }

    private func cancelGroupCreation() {
        groupSelection.removeAll()
        isCreatingGroup = false
    }

    private func toggleGroupSelection(_ id: UUID) {
        guard let op = ops.first(where: { $0.id == id }),
              isOpRevealed(op) else { return }
        if groupSelection.contains(id) {
            groupSelection.remove(id)
        } else {
            groupSelection.insert(id)
        }
        refresh &+= 1
    }

    private func createSelectedGroup() {
        guard canCreateSelectedGroup else { return }
        var arr = cache.spaceWarpStack
        let groupID = UUID()
        for index in selectedGroupIndices {
            arr[index].groupID = groupID
            arr[index].groupEnabled = nil
            arr[index].groupIterations = 1
            arr[index].groupMode = .repeatOutput
            arr[index].groupName = nil
        }
        cache.replaceSpaceWarpStack(arr)
        groupSelection.removeAll()
        isCreatingGroup = false
        refresh &+= 1
    }

    private func ungroup(_ groupID: UUID) {
        var arr = cache.spaceWarpStack
        let members = arr.filter { $0.groupID == groupID }
        guard !members.isEmpty,
              members.allSatisfy(isOpRevealed) else { return }
        for index in arr.indices where arr[index].groupID == groupID {
            arr[index].groupID = nil
            arr[index].groupEnabled = nil
            arr[index].groupIterations = nil
            arr[index].groupMode = nil
            arr[index].groupName = nil
        }
        cache.replaceSpaceWarpStack(arr)
        refresh &+= 1
    }

    private func updateGroup(_ groupID: UUID, _ mutate: (inout SpaceWarpOpValue) -> Void) {
        var arr = cache.spaceWarpStack
        let members = arr.filter { $0.groupID == groupID }
        guard !members.isEmpty,
              members.allSatisfy(isOpRevealed) else { return }
        for index in arr.indices where arr[index].groupID == groupID {
            mutate(&arr[index])
        }
        cache.replaceSpaceWarpStack(arr)
    }

    // ── Drag to reorder ──────────────────────────────────────────────────────
    //
    // The handle on each card (and on each group header) drags that unit; dropping
    // it on another card puts it in that card's place — after it when moving down,
    // before it when moving up. Dropping a step on a step inside a group puts it
    // in that group; dropping a grouped step on a card outside its group takes
    // it out (see `reorderPlan`). Groups always stay contiguous. The chevron
    // buttons remain for keyboard / VoiceOver and move within a container only.

    @ViewBuilder
    private func reorderHandle(payload: TransformReorderPayload, subject: String) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .transformationActionHitTarget()
            .contentShape(Rectangle())
            .overlay {
                ReorderDragSource(
                    payload: payload.encoded,
                    preview: ReorderDragPreview(subject: subject),
                    onBegin: { beginReorderDrag(payload) },
                    onEnd: { endReorderDrag() }
                )
            }
            .help("Drag to reorder")
            // Reordering stays reachable through the Move up / Move down buttons.
            .accessibilityHidden(true)
    }

    /// Move the dragged unit into `targetID`'s place. `targetID` is an op's UUID
    /// or, for a group card, the group's UUID. Returns false (drop rejected) when
    /// the move would split a group or touch a locked transformation.
    private func dropTransform(_ payload: TransformReorderPayload, onto targetID: UUID) -> Bool {
        guard let arr = reorderedStack(payload, onto: targetID) else { return false }
        cache.replaceSpaceWarpStack(arr)
        refresh &+= 1
        return true
    }

    /// The committed stack with the dragged unit moved into `targetID`'s place,
    /// or nil when that drop is rejected.
    private func reorderedStack(_ payload: TransformReorderPayload, onto targetID: UUID) -> [SpaceWarpOpValue]? {
        reorderPlan(payload, onto: targetID)?.stack
    }

    /// Where the dragged unit would land if dropped on `targetID`'s card, without
    /// mutating. The gap opens on the landing unit: the target step, or the whole
    /// group when the drop lands beside a group. nil = the drop would be rejected.
    private func reorderGap(for payload: TransformReorderPayload, over targetID: UUID) -> ReorderGap? {
        reorderPlan(payload, onto: targetID)?.gap
    }

    private struct ReorderPlan {
        let stack: [SpaceWarpOpValue]
        let gap: ReorderGap
    }

    /// One rule set for the drop and for the gap that previews it.
    ///
    /// - A step dropped on a step INSIDE a group takes that step's place and
    ///   joins its group, whether it came from the top level, from the same
    ///   group (a plain reorder) or from another group.
    /// - A step dropped on an ungrouped card, or on a group's own card, lands
    ///   beside that unit at the top level. A grouped step leaves its group that
    ///   way; dropping it on its own group's card is rejected.
    /// - A whole group only moves beside other top-level units.
    ///
    /// Every case keeps each group one contiguous run. `targetID` is an op's id
    /// or, for a group card, the group's id.
    private func reorderPlan(_ payload: TransformReorderPayload, onto targetID: UUID) -> ReorderPlan? {
        var arr = cache.spaceWarpStack
        guard let targetIndex = arr.firstIndex(where: {
            $0.id == targetID || $0.groupID == targetID
        }) else { return nil }

        let source: Range<Int>
        var leavesGroup = false
        switch payload {
        case .op(let id):
            guard let index = arr.firstIndex(where: { $0.id == id }) else { return nil }
            let target = arr[targetIndex]
            if target.id == targetID, let groupID = target.groupID {
                // Onto a step inside a group: join (or stay in) that group.
                guard index != targetIndex,
                      isOpRevealed(arr[index]),
                      arr.allSatisfy({ $0.groupID != groupID || isOpRevealed($0) }) else { return nil }
                var moving = arr.remove(at: index)
                moving.groupID = groupID
                moving.groupEnabled = target.groupEnabled
                moving.groupIterations = target.groupIterations
                moving.groupMode = target.groupMode
                moving.groupName = target.groupName
                // The target's index was taken before the removal, so this is
                // after it when moving down and before it when moving up.
                arr.insert(moving, at: targetIndex)
                return ReorderPlan(stack: arr,
                                   gap: ReorderGap(key: targetID,
                                                            edge: index < targetIndex ? .bottom : .top))
            }
            source = index..<(index + 1)
            leavesGroup = arr[index].groupID != nil
        case .group(let groupID):
            guard let index = arr.firstIndex(where: { $0.groupID == groupID }) else { return nil }
            source = unitRange(containing: index, in: arr)
        }

        // Beside a top-level unit: an ungrouped card or a whole group.
        let target = unitRange(containing: targetIndex, in: arr)
        guard !target.contains(source.lowerBound),
              source.allSatisfy({ isOpRevealed(arr[$0]) }),
              target.allSatisfy({ isOpRevealed(arr[$0]) }) else { return nil }
        let first = arr[target.lowerBound]
        let gap = ReorderGap(key: first.groupID ?? first.id,
                                      edge: source.lowerBound < target.lowerBound ? .bottom : .top)

        var moving = Array(arr[source])
        if leavesGroup {
            for index in moving.indices {
                moving[index].groupID = nil
                moving[index].groupEnabled = nil
                moving[index].groupIterations = nil
                moving[index].groupMode = nil
                moving[index].groupName = nil
            }
        }
        arr.removeSubrange(source)
        let insertion = source.lowerBound < target.lowerBound
            ? target.upperBound - source.count   // moving down: after the target
            : target.lowerBound                  // moving up: before the target
        arr.insert(contentsOf: moving, at: insertion)
        return ReorderPlan(stack: arr, gap: gap)
    }

    private func beginReorderDrag(_ payload: TransformReorderPayload) {
        activeReorderPayload = payload
        isReorderDragActive = true
    }

    /// Undo every trace of a reorder drag: the gap and the controls fade. Runs
    /// when the drag ends (drop, cancel, or release outside the stack) and when
    /// the section goes away mid-drag. The fractal itself only changes on drop.
    private func endReorderDrag() {
        isReorderDragActive = false
        withAnimation(reorderGapAnimation) {
            reorderHoverOwner = nil
            reorderGap = nil
        }
        // The payload is left in place: a session-ended report can arrive just
        // before `performDrop`, which still needs it. A stale payload is inert
        // (nothing reads it without a hover) and the next drag replaces it.
        sliderFocus?.setEditing(false, for: reorderFocusID)
    }

    private var reorderGapAnimation: Animation {
        .spring(response: 0.3, dampingFraction: 0.86)
    }

    /// Drop target + animated gap for one card. `key` is the op's UUID, or the
    /// group's UUID for a group card (the same key `ReorderGap` uses).
    private func reorderSlot(key: UUID) -> ReorderSlot {
        let isSource = activeReorderPayload?.id == key
        return ReorderSlot(
            key: key,
            gap: reorderGap,
            gapHeight: reorderGapHeight,
            // Only while the drag is over the stack, so a cancelled drag (which
            // reports no end) can't leave a card dimmed.
            isDragSource: isSource && reorderGap != nil,
            onHeight: { height in
                if abs((reorderCardHeights[key] ?? 0) - height) > 0.5 {
                    reorderCardHeights[key] = height
                }
            },
            delegate: ReorderDropDelegate(
                isValid: {
                    guard let payload = activeReorderPayload else { return false }
                    return reorderGap(for: payload, over: key) != nil
                },
                onEnter: {
                    guard let payload = activeReorderPayload else { return }
                    let gap = reorderGap(for: payload, over: key)
                    let sourceHeight = reorderCardHeights[payload.id] ?? 56
                    withAnimation(reorderGapAnimation) {
                        reorderHoverOwner = key
                        reorderGapHeight = min(max(sourceHeight, 40), 140)
                        reorderGap = gap
                    }
                },
                onExit: {
                    guard reorderHoverOwner == key else { return }
                    withAnimation(reorderGapAnimation) {
                        reorderHoverOwner = nil
                        reorderGap = nil
                    }
                },
                onPerform: {
                    guard let payload = activeReorderPayload else { return false }
                    // The moved card takes the gap's place in the same frame,
                    // so drop without animating the gap closed.
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    var moved = false
                    withTransaction(transaction) {
                        moved = dropTransform(payload, onto: key)
                        reorderGap = nil
                        reorderHoverOwner = nil
                        activeReorderPayload = nil
                        isReorderDragActive = false
                    }
                    return moved
                }
            )
        )
    }

    /// One reorderable unit is either an ungrouped op or a whole contiguous group.
    private func unitRange(containing index: Int, in stack: [SpaceWarpOpValue]) -> Range<Int> {
        guard stack.indices.contains(index), let groupID = stack[index].groupID else {
            return index..<(index + 1)
        }
        var lower = index
        var upper = index + 1
        while lower > 0 && stack[lower - 1].groupID == groupID { lower -= 1 }
        while upper < stack.count && stack[upper].groupID == groupID { upper += 1 }
        return lower..<upper
    }

    /// Read-modify-write one op by id (slider drags). No `refresh` bump so the
    /// drag stays smooth — the binding reads the stored value back directly.
    private func update(_ id: UUID, _ mutate: (inout SpaceWarpOpValue) -> Void) {
        guard let op = cache.spaceWarpStack.first(where: { $0.id == id }),
              isOpRevealed(op) else { return }
        cache.updateSpaceWarpOp(id: id, mutate)
    }

    /// LIVE lookup of an op by id. Every slider/stepper binding's `get` MUST read
    /// through this, not the captured ForEach snapshot — otherwise the control
    /// freezes at the snapshot value (RenderSettings isn't Observable, so a `set`
    /// never re-snapshots the closure). A captured `strength` default of 1.0 in a
    /// 0…2 range is exactly mid-track, which read as a thumb "stuck in the centre".
    private func liveOp(_ id: UUID) -> SpaceWarpOpValue? {
        cache.spaceWarpStack.first { $0.id == id }
    }

    /// Enabled music mappings driving any field of this stack slot — drives the ♪
    /// badge so a music link set in the Music tab is visible right here on the card.
    /// Slot index == the model stack index the audio offset folds into.
    private func musicMappings(forSlot index: Int) -> [MusicReactiveMapping] {
        renderSettings.musicReactiveMappings.filter {
            $0.isEnabled && $0.target.spaceWarpSlot == index
        }
    }
}

struct TransformGroupSummary: View {
    let steps: [SpaceWarpOpValue]
    var showsIterations = true

    var body: some View {
        let count = steps.count
        let passes = steps.first?.effectiveGroupIterations ?? 1
        HStack(spacing: 5) {
            if steps.first?.effectiveGroupEnabled == false {
                Text("Off").fontWeight(.semibold)
                Text("·").accessibilityHidden(true)
            }
            (count == 1 ? Text("1 step") : Text("\(count) steps"))
            if showsIterations {
                Text("·").accessibilityHidden(true)
                (passes == 1 ? Text("1 iteration") : Text("\(passes) iterations"))
            }
            if steps.first?.effectiveGroupMode == .mandelboxRecurrence {
                Text("+p₀")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Adds the group input after every pass")
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}

/// What a group or the entire stack costs after skipped steps.
private struct LiveStackWork: View {
    let cache: ControlStateStore
    var groupID: UUID? = nil

    var body: some View {
        let _ = cache.spaceWarpPreviewRevision
        let ops = groupID.map { id in cache.spaceWarpStack.filter { $0.groupID == id } } ?? cache.spaceWarpStack
        let steps = SpaceWarpStackSimplifier.stepsPerSample(ops)
        Text("\(steps) steps / sample")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(steps > 32 ? .orange : .secondary)
            .lineLimit(1)
            .help("Transform steps the renderer runs on every distance sample, after skipped steps")
    }
}

/// A step the renderer leaves out at its current values is drawn greyed out.
/// It stays fully usable: moving its slider off the identity value restores it.
private struct SkippedStepDimming: ViewModifier {
    let cache: ControlStateStore
    let id: UUID

    func body(content: Content) -> some View {
        let _ = cache.spaceWarpPreviewRevision
        let skipped = cache.spaceWarpStack.first(where: { $0.id == id }).map {
            $0.isEffectivelyEnabled && SpaceWarpStackSimplifier.isSkipped($0)
        } ?? false
        content
            .saturation(skipped ? 0 : 1)
            .opacity(skipped ? 0.5 : 1)
    }
}

/// A coloured edge on every step a simplification concerns, one colour per
/// kind: solid with a tint when it is selected, dashed when the user left it
/// out. Colour only: nothing changes until the user confirms the review.
private struct CombineEdge: ViewModifier {
    static let color = Color.teal
    let cache: ControlStateStore
    let id: UUID

    /// Music-driven steps: a rule that relies on a step staying as it is
    /// must not rely on one of these.
    static func pins(_ cache: ControlStateStore) -> Set<UUID> {
        SpaceWarpStackSimplifier.pinnedIDs(in: cache.spaceWarpStack,
                                           mappings: cache.audioReactive.musicReactiveMappings)
    }

    static func color(_ kind: SpaceWarpStackSimplifier.SimplificationKind) -> Color {
        switch kind {
        case .closure: .teal
        case .closedForm: .pink
        case .repeated: .purple
        case .doesNothing: .gray
        case .absorbed: .orange
        case .movesPast: .blue
        }
    }
    static func name(_ kind: SpaceWarpStackSimplifier.SimplificationKind) -> String {
        switch kind {
        case .closure: String(localized: "Runs as one step")
        case .closedForm: String(localized: "All passes in one step")
        case .repeated: String(localized: "Twice equals once")
        case .doesNothing: String(localized: "Does nothing")
        case .absorbed: String(localized: "Done by the fold beside it")
        case .movesPast: String(localized: "Trades places to combine")
        }
    }
    /// What happens to a step, in words.
    static func label(_ mark: SpaceWarpStackSimplifier.StepReview) -> String {
        guard mark.selected else {
            return mark.perStep ? String(localized: "Kept separate") : String(localized: "Left as it is")
        }
        switch (mark.kind, mark.outcome) {
        case (.repeated, _): return String(localized: "Same as the fold before it")
        case (.absorbed, .nothing): return String(localized: "The fold before it already does this")
        case (.movesPast, _): return String(localized: "Trades places, with the fold restated")
        case (.doesNothing, _): return String(localized: "Does nothing at this value")
        case (_, .mobius): return String(localized: "Becomes \(SpaceWarpKind.mobius.displayName)")
        case (_, .step(let kind)): return String(localized: "Becomes \(kind.displayName)")
        case (_, .nothing): return String(localized: "Cancels out")
        }
    }

    func body(content: Content) -> some View {
        let _ = cache.spaceWarpPreviewRevision
        let mark = SpaceWarpStackSimplifier.review(cache.spaceWarpStack, pinned: Self.pins(cache))[id]
        let color = mark.map { Self.color($0.kind) } ?? Self.color
        // A step with a hint and no simplification of its own gets a dotted edge.
        let hinted = mark == nil
            && SpaceWarpStackSimplifier.potentials(cache.spaceWarpStack, pinned: Self.pins(cache))[id] != nil
        content
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(color.opacity(mark?.selected == true ? 0.12 : 0)))
            .overlay(alignment: .leading) {
                if mark != nil || hinted {
                    GeometryReader { proxy in
                        Path { path in
                            path.move(to: CGPoint(x: 1.5, y: 6))
                            path.addLine(to: CGPoint(x: 1.5, y: proxy.size.height - 6))
                        }
                        .stroke(color.opacity(hinted ? 0.6 : 1),
                                style: StrokeStyle(lineWidth: 3, lineCap: .round,
                                                   dash: hinted ? [1, 6] : (mark?.selected == true ? [] : [4, 5])))
                    }
                    .frame(width: 3)
                    .accessibilityHidden(true)
                }
            }
    }
}

/// In the Stack header: how many steps carry a hint. A hint is easy to miss
/// on a card further down a long stack.
private struct PotentialBadge: View {
    let cache: ControlStateStore

    var body: some View {
        let _ = cache.spaceWarpPreviewRevision
        let count = SpaceWarpStackSimplifier.potentials(cache.spaceWarpStack, pinned: CombineEdge.pins(cache)).count
        if count > 0 {
            Label("\(count)", systemImage: "lightbulb.fill")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(CombineEdge.color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(CombineEdge.color.opacity(0.15)))
                .help("Steps marked with a lightbulb could simplify at another value")
                .accessibilityLabel("\(count) steps could simplify at another value")
        }
    }
}

/// A hint under a step's name: the value at which the stack would simplify
/// further. Pressing it makes that edit, with the exact value. It changes the
/// picture, so it is the user's choice and never part of the review.
private struct PotentialNote: View {
    let cache: ControlStateStore
    let id: UUID
    let apply: (SpaceWarpStackSimplifier.PotentialHint) -> Void

    static func text(_ hint: SpaceWarpStackSimplifier.PotentialHint) -> String {
        // Enough digits to tell the value apart; the button sets it exactly.
        func number(_ value: Float) -> String { String(format: "%.4g", locale: .current, value) }
        switch hint {
        case .fullStrength: return String(localized: "Could simplify at full strength")
        case .everyAxis: return String(localized: "Could simplify when it folds every axis fully")
        case .positiveScale: return String(localized: "Could simplify with a positive Scale")
        case .cancellingScale(let value): return String(localized: "At \(number(value)) it would undo the Scale before it")
        case .cancellingAngle(let value): return String(localized: "At \(number(value))° it would undo the Rotate before it")
        case .oppositeMove: return String(localized: "At the opposite offset it would undo the Move before it")
        }
    }

    var body: some View {
        let _ = cache.spaceWarpPreviewRevision
        if let hint = SpaceWarpStackSimplifier.potentials(cache.spaceWarpStack, pinned: CombineEdge.pins(cache))[id] {
            Button { apply(hint) } label: {
                Label(Self.text(hint), systemImage: "lightbulb")
                    .font(.caption2)
                    .foregroundStyle(CombineEdge.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
            .help("Set this value. It changes the picture.")
        }
    }
}

/// One step during the review. A step a simplification concerns collapses to
/// a compact row in its kind's colour: filled while selected, dashed once
/// deselected. Any other step, and every step outside the review, shows `full`.
private struct CombineReviewCard<Full: View>: View {
    let cache: ControlStateStore
    let op: SpaceWarpOpValue
    let isReviewing: Bool
    let excluded: Set<String>
    let isFolding: Bool
    let toggle: (SpaceWarpStackSimplifier.StepReview) -> Void
    @ViewBuilder let full: () -> Full

    var body: some View {
        let _ = cache.spaceWarpPreviewRevision
        let mark = isReviewing
            ? SpaceWarpStackSimplifier.review(cache.spaceWarpStack, excluding: excluded, pinned: CombineEdge.pins(cache))[op.id] : nil
        Group {
            if let mark {
                row(mark)
            } else {
                full()
            }
        }
        // On confirm the selected rows draw together, then fold away.
        .scaleEffect(x: isFolding ? 0.97 : 1, y: isFolding ? 0.8 : 1, anchor: .center)
        .padding(.vertical, isFolding ? -6 : 0)
        .transition(.asymmetric(insertion: .opacity,
                                removal: .scale(scale: 0.2, anchor: .top).combined(with: .opacity)))
    }

    private func row(_ mark: SpaceWarpStackSimplifier.StepReview) -> some View {
        let selected = mark.selected
        let color = CombineEdge.color(mark.kind)
        return Button { toggle(mark) } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? color : .secondary)
                Image(systemName: op.kind.icon)
                    .foregroundStyle(selected ? .primary : .secondary)
                    .frame(width: 20)
                Text(op.kind.displayName)
                    .font(.callout.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                Spacer(minLength: 8)
                Text(CombineEdge.label(mark)).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(selected ? color.opacity(0.22) : Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(color.opacity(selected ? 0.9 : 0.5),
                        style: StrokeStyle(lineWidth: selected ? 1.5 : 1, dash: selected ? [] : [4, 4])))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(op.kind.displayName), \(CombineEdge.name(mark.kind))")
        .accessibilityValue(selected ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// The offer to simplify: a bar under the Stack header, shown while any
/// simplification applies. "Review…" starts the review: the steps concerned
/// collapse into coloured rows the user can deselect. Nothing changes until
/// the user confirms there.
private struct CombineStepsBar: View {
    let cache: ControlStateStore
    @Binding var isReviewing: Bool
    @Binding var excluded: Set<String>
    let isBusy: Bool
    /// The new stack, the ids of the steps it replaces, and the ids of the
    /// music mappings that go with them.
    let perform: ([SpaceWarpOpValue], Set<UUID>, Set<UUID>) -> Void
    @Environment(AppModel.self) private var appModel
    /// The renderer is showing the simplified stack, uncommitted.
    @State private var isPreviewing = false
    /// GPU time per frame just before the preview began.
    @State private var gpuBefore: Double = 0
    /// The stack structure the preview was started on.
    @State private var previewStructure = 0

    private func setPreview(_ stack: [SpaceWarpOpValue]?) {
        cache.renderSettings?.spaceWarpPreviewStack = stack
        if stack == nil { isPreviewing = false }
    }

    private var isAllowed: Bool {
        // Locked lesson steps are not rewritten from under the learner.
        guard let editable = cache.zoomControls.editableKinds else { return true }
        return editable.contains(SpaceWarpKind.mobius.rawValue)
            && cache.spaceWarpStack.allSatisfy { editable.contains($0.type) }
    }

    private func plan(excluding: Set<String>)
        -> (stack: [SpaceWarpOpValue], before: Int, after: Int, rewritten: Set<UUID>)? {
        isAllowed ? SpaceWarpStackSimplifier.simplifying(cache.spaceWarpStack, excluding: excluding,
                                                         pinned: CombineEdge.pins(cache)) : nil
    }

    /// Mappings that drive a step the rewrite replaces. They go with it.
    private func mappingsLost(_ rewritten: Set<UUID>) -> [MusicReactiveMapping] {
        let stack = cache.spaceWarpStack
        return cache.audioReactive.musicReactiveMappings.filter { mapping in
            guard let slot = mapping.target.spaceWarpSlot, stack.indices.contains(slot) else { return false }
            return rewritten.contains(stack[slot].id)
        }
    }

    /// The colours in use, each with what it stands for.
    @ViewBuilder private var legend: some View {
        let marks = SpaceWarpStackSimplifier.review(cache.spaceWarpStack, excluding: excluded, pinned: CombineEdge.pins(cache)).values
        let kinds = SpaceWarpStackSimplifier.SimplificationKind.allCases.filter { kind in
            marks.contains { $0.kind == kind }
        }
        if !kinds.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { legendEntries(kinds) }
                VStack(alignment: .leading, spacing: 3) { legendEntries(kinds) }
            }
        }
    }

    private func legendEntries(_ kinds: [SpaceWarpStackSimplifier.SimplificationKind]) -> some View {
        ForEach(Array(kinds.enumerated()), id: \.offset) { _, kind in
            HStack(spacing: 4) {
                Circle().fill(CombineEdge.color(kind)).frame(width: 8, height: 8)
                Text(CombineEdge.name(kind)).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        let _ = cache.spaceWarpPreviewRevision
        let offered = plan(excluding: [])
        let plan = isReviewing ? self.plan(excluding: excluded) : offered
        if offered != nil || isReviewing {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.merge")
                        .font(.title3)
                        .foregroundStyle(CombineEdge.color)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        if let plan, plan.before != plan.after {
                            Text(isReviewing ? "Combine \(plan.before) steps into \(plan.after)?"
                                 : "\(plan.before) steps can run as \(plan.after)")
                                .font(.callout.weight(.semibold))
                        } else if plan != nil {
                            Text("The stack can be tidied").font(.callout.weight(.semibold))
                        } else {
                            Text("Nothing is selected to combine").font(.callout.weight(.semibold))
                        }
                        Text(isReviewing ? "Deselect any step you want to keep as it is"
                             : "Same picture, less work for every pixel")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if isReviewing {
                        Button("Cancel") {
                            setPreview(nil)
                            withAnimation(.easeInOut(duration: 0.3)) {
                                isReviewing = false
                                excluded = []
                            }
                        }
                        .disabled(isBusy)
                        Button(isPreviewing ? "Stop Preview" : "Preview") {
                            if isPreviewing {
                                setPreview(nil)
                            } else if let plan {
                                gpuBefore = appModel.renderMetrics.gpuFrameMs
                                previewStructure = cache.spaceWarpStructureRevision
                                isPreviewing = true
                                setPreview(plan.stack)
                            }
                        }
                        .disabled(plan == nil || isBusy)
                        .help("Render the simplified steps without committing, to compare the picture and the GPU time")
                        Button("Combine") {
                            guard let plan else { return }
                            setPreview(nil)
                            perform(plan.stack, plan.rewritten, Set(mappingsLost(plan.rewritten).map(\.id)))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(CombineEdge.color)
                        .disabled(plan == nil || isBusy)
                    } else {
                        Button("Combine Steps…") { withAnimation(.easeInOut(duration: 0.35)) { isReviewing = true } }
                            .buttonStyle(.borderedProminent)
                            .tint(CombineEdge.color)
                            .help("Review the steps that can run as fewer steps with the same picture")
                    }
                }
                legend
                if isPreviewing {
                    let now = appModel.renderMetrics.gpuFrameMs
                    HStack(spacing: 6) {
                        Image(systemName: "speedometer").foregroundStyle(.secondary)
                        Text("GPU frame: \(LocaleFormat.milliseconds(gpuBefore, fractionDigits: 2)) before, \(LocaleFormat.milliseconds(now, fractionDigits: 2)) in preview")
                            .font(.caption.monospacedDigit())
                    }
                    Text("Showing the simplified steps. Nothing is saved yet. Music does not drive transforms while previewing. Give the number a few seconds to settle.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isReviewing, let plan {
                    Text(mappingsLost(plan.rewritten).isEmpty
                         ? "The picture stays the same. The separate steps are replaced and cannot be brought back."
                         : "The picture stays the same. The separate steps are replaced and cannot be brought back. Music mappings on these steps will be removed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if cache.spaceWarpStack.contains(where: { $0.groupID != nil && plan.rewritten.contains($0.id) }) {
                        Text("Inside a repeat group the shape stays the same. Coloring by iteration and fold seams can change, because they count its steps and passes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(CombineEdge.color.opacity(isReviewing ? 0.2 : 0.12)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(CombineEdge.color.opacity(isReviewing ? 0.9 : 0.55),
                                                               lineWidth: isReviewing ? 1.5 : 1))
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
            // The preview follows what is selected, and ends with the review
            // or with any change to the stack's structure (an edit, a new scene).
            .onChange(of: plan?.stack) { _, stack in
                if isPreviewing, cache.spaceWarpStructureRevision == previewStructure { setPreview(stack) }
            }
            .onChange(of: cache.spaceWarpStructureRevision) { _, _ in
                setPreview(nil)
                if !isBusy {
                    isReviewing = false
                    excluded = []
                }
            }
            .onChange(of: isReviewing) { _, reviewing in
                if !reviewing { setPreview(nil) }
            }
            .onDisappear { setPreview(nil) }
        }
    }
}

/// Keep updates local so a drag never rebuilds the stack or its diagrams.
private struct LiveTransformOperation<Content: View>: View {
    let cache: ControlStateStore
    let id: UUID
    @ViewBuilder let content: (SpaceWarpOpValue) -> Content

    var body: some View {
        let _ = cache.spaceWarpPreviewRevision
        if let op = cache.spaceWarpStack.first(where: { $0.id == id }) {
            content(op)
        }
    }
}

/// What a reorder drag carries: one transformation, or a whole group. Encoded as
/// plain text with a private prefix so drops of unrelated text are ignored.
private enum TransformReorderPayload {
    case op(UUID)
    case group(UUID)

    private static let opPrefix = "threshold.transform.op:"
    private static let groupPrefix = "threshold.transform.group:"

    /// The dragged op's or group's UUID (the reorder slot key of its card).
    var id: UUID {
        switch self {
        case .op(let id), .group(let id): return id
        }
    }

    var encoded: String {
        switch self {
        case .op(let id): return Self.opPrefix + id.uuidString
        case .group(let id): return Self.groupPrefix + id.uuidString
        }
    }

    init?(encoded: String) {
        if encoded.hasPrefix(Self.opPrefix),
           let id = UUID(uuidString: String(encoded.dropFirst(Self.opPrefix.count))) {
            self = .op(id)
        } else if encoded.hasPrefix(Self.groupPrefix),
                  let id = UUID(uuidString: String(encoded.dropFirst(Self.groupPrefix.count))) {
            self = .group(id)
        } else {
            return nil
        }
    }
}


extension View {
    @ViewBuilder
    func transformationActionHitTarget() -> some View {
        #if os(macOS)
        frame(minWidth: 22, minHeight: 22)
            .contentShape(Rectangle())
        #else
        frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        #endif
    }
}

/// Pulls the EXACT Metal source of a `warp…` function out of the embedded shader,
/// so the panel can show users what a transform really runs on the GPU. Returns nil
/// if the function isn't found (the UI then shows just the readable formula).
enum WarpSource {
    // Scanning the ~247 KB embedded shader string char-by-char is expensive, and this
    // is called from the Transform op-card bodies — inside an `if let` in a
    // DisclosureGroup's ViewBuilder, so it runs for EVERY card each time that card is
    // laid out during scroll, even while the disclosure is collapsed. That per-card,
    // per-scroll scan was the Transform tab's scroll stall. Memoize by function name:
    // the embedded source is constant, so each function is scanned at most once.
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String?] = [:]

    static func metalFunction(named fn: String) -> String? {
        cacheLock.lock()
        let cached = cache[fn]
        cacheLock.unlock()
        if let cached { return cached }   // present in the dict; the value itself may be nil

        let result = scan(named: fn)

        cacheLock.lock()
        cache[fn] = result
        cacheLock.unlock()
        return result
    }

    private static func scan(named fn: String) -> String? {
        let src = EmbeddedMetalSources.shadersMetal
        // Warp kernels have different arities (the Mandelbox step also receives
        // p0; its DE update receives derivative state), so locate the authored
        // definition by name rather than assuming the common two-argument shape.
        // Definitions precede every call site in the embedded shader source.
        guard let sig = src.range(of: "\(fn)(") else { return nil }
        // Back up to the start of the declaration line (the FORCE_INLINE return type).
        let lineStart = src[..<sig.lowerBound].lastIndex(of: "\n").map { src.index(after: $0) } ?? src.startIndex
        // First "{" after the signature, then balance braces to the matching "}".
        guard let open = src.range(of: "{", range: sig.upperBound..<src.endIndex) else { return nil }
        var depth = 0
        var i = open.lowerBound
        var end = src.endIndex
        while i < src.endIndex {
            let c = src[i]
            if c == "{" { depth += 1 }
            else if c == "}" { depth -= 1; if depth == 0 { end = src.index(after: i); break } }
            i = src.index(after: i)
        }
        return String(src[lineStart..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Coxeter–Dynkin diagram

/// The live stack is not observable. Keep the displayed orders in sync
/// with each edit and retain the stored r when p or q temporarily rules it out.
struct CoxeterEditor: View {
    typealias Update = ((inout SpaceWarpOpValue) -> Void) -> Void

    struct Guide {
        let selected: CoxeterAngle?
        let facing: CoxeterAngle?
        let edit: (CoxeterAngle?) -> Void
        let view: (CoxeterAngle) -> Void
    }

    let guide: Guide?
    let update: Update
    @State private var p: Int
    @State private var q: Int
    @State private var storedR: Int

    init(op: SpaceWarpOpValue, guide: Guide? = nil, update: @escaping Update) {
        self.guide = guide
        self.update = update
        let orders = TransformGuideArt.coxeterOrders(op)
        _p = State(initialValue: orders.p)
        _q = State(initialValue: orders.q)
        _storedR = State(initialValue: Int(op.axis.x.rounded()))
    }

    private var orders: [Int] {
        [p, q] + (coxeterHoneycombOrders(p: p, q: q).contains(storedR) ? [storedR] : [])
    }

    var body: some View {
        CoxeterDynkinDiagram(orders: orders, guide: guide, setOrder: setOrder) { angle, increase in
            // Held buttons repeat the original action. Read the live orders
            // on each repeat so the next step follows the last one.
            guard let value = angle.nextOrder(in: orders, increase: increase) else { return }
            setOrder(angle, value)
        }
    }

    private func setOrder(_ angle: CoxeterAngle, _ value: Int) {
        guide?.edit(value == 0 ? nil : angle)
        switch angle {
        case .p:
            p = value
            update { $0.p1 = Float(value) }
        case .q:
            q = value
            update { $0.p2 = Float(value) }
        case .r:
            storedR = value
            update { $0.axis.x = Float(value) }
        }
    }
}

/// Each position in the Schläfli symbol joins two consecutive mirrors.
/// The middle mirrors are shared, even when two orders happen to be equal.
enum CoxeterAngle: Int, CaseIterable {
    case p, q, r

    var letter: String { String(describing: self) }
    var mirrors: ClosedRange<Int> { rawValue...(rawValue + 1) }
    var pairName: String { String(localized: "Mirrors \(mirrors.lowerBound + 1) and \(mirrors.upperBound + 1)") }

    func order(in op: SpaceWarpOpValue) -> Int {
        switch self {
        case .p: Int(op.p1.rounded())
        case .q: Int(op.p2.rounded())
        case .r: Int(op.axis.x.rounded())
        }
    }

    /// Zero removes the fourth mirror. Only valid honeycomb orders follow it.
    func availableOrders(in orders: [Int]) -> [Int] {
        self == .r ? [0] + coxeterHoneycombOrders(p: orders[0], q: orders[1]) : Array(2...8)
    }

    func nextOrder(in orders: [Int], increase: Bool) -> Int? {
        let current = orders.indices.contains(rawValue) ? orders[rawValue] : 0
        let choices = availableOrders(in: orders)
        return increase ? choices.first { $0 > current } : choices.last { $0 < current }
    }

    func color(in scheme: SwiftUI.ColorScheme) -> Color {
        switch (self, scheme == .dark) {
        case (.p, false): Color(red: 0.0, green: 0.45, blue: 0.37)
        case (.p, true):  Color(red: 0.19, green: 0.87, blue: 0.71)
        case (.q, false): Color(red: 0.44, green: 0.23, blue: 0.78)
        case (.q, true):  Color(red: 0.75, green: 0.61, blue: 1)
        case (.r, false): Color(red: 0.79, green: 0.08, blue: 0.31)
        case (.r, true):  Color(red: 1, green: 0.46, blue: 0.61)
        }
    }
}

/// Each link shows how its order divides a half-turn between adjacent mirrors.
struct CoxeterDynkinDiagram: View {
    let orders: [Int]
    let guide: CoxeterEditor.Guide?
    let setOrder: (CoxeterAngle, Int) -> Void
    let stepOrder: (CoxeterAngle, Bool) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredAngle: CoxeterAngle?

    nonisolated static func mirrorAngleRadians(order: Int) -> Double {
        .pi / Double(max(order, 2))
    }

    private let nodeSize: CGFloat = 12

    private var name: String {
        let honeycomb = orders.count == 3 ? coxeterHoneycombName(p: orders[0], q: orders[1], r: orders[2]) : nil
        return (honeycomb ?? coxeterSymmetryName(p: orders[0], q: orders[1])).localizedDisplay
    }

    var body: some View {
        VStack(spacing: guide == nil ? 6 : 4) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(CoxeterAngle.allCases.prefix(orders.count), id: \.self) { angle in
                    let order = orders[angle.rawValue]
                    if let guide {
                        link(angle, order: order, guide: guide)
                    } else {
                        orderLabel(angle, order: order)
                    }
                }
            }
            .padding(.horizontal, nodeSize / 2)
            .environment(\.layoutDirection, .leftToRight)

            HStack(spacing: 4) {
                Text(name)
                    .fontWeight(.medium)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                if orders.count == 2, let first = CoxeterAngle.r.nextOrder(in: orders, increase: true) {
                    Button {
                        stepOrder(.r, true)
                    } label: {
                        Label("r", systemImage: "plus")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(CoxeterAngle.r.color(in: scheme))
                            .padding(.horizontal, 5).frame(height: 22)
                            .background(Capsule().fill(CoxeterAngle.r.color(in: scheme).opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .accessibilityLabel("Add honeycomb order r")
                    .help("Add a fourth mirror with order \(first)")
                }
            }
        }
        .frame(maxWidth: guide == nil ? CGFloat(orders.count) * 72 + nodeSize : 200)
        .font(guide == nil ? .caption : .caption2)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(guide == nil ? "Schläfli symbol" : "Schläfli symbol and mirror angles")
        .onChange(of: orders.count) { _, count in
            if let hoveredAngle, hoveredAngle.rawValue >= count { self.hoveredAngle = nil }
        }
    }

    private func orderLabel(_ angle: CoxeterAngle, order: Int) -> some View {
        let color = angle.color(in: scheme)
        return VStack(spacing: guide == nil ? 3 : 0) {
            Text(angle.letter).fontWeight(.semibold).foregroundStyle(color).accessibilityHidden(true)
            Group {
                if guide == nil {
                    orderMenu(angle, order: order)
                } else {
                    Text("\(order)").foregroundStyle(color)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 22)
            .overlay(alignment: .leading) {
                if angle == .p { Text("{").offset(x: -nodeSize / 2).accessibilityHidden(true) }
            }
            .overlay(alignment: .trailing) {
                if angle.rawValue == orders.count - 1 { Text("}").offset(x: nodeSize / 2).accessibilityHidden(true) }
                else { Text(",").offset(x: 2).accessibilityHidden(true) }
            }
            .font(.system(size: guide == nil ? 18 : 15, weight: .semibold, design: .rounded).monospacedDigit())
        }
    }

    private func orderMenu(_ angle: CoxeterAngle, order: Int) -> some View {
        let color = angle.color(in: scheme)
        return Menu {
            Picker("Order \(angle.letter)", selection: Binding(get: { order }, set: { setOrder(angle, $0) })) {
                ForEach(angle.availableOrders(in: orders), id: \.self) { value in
                    if value == 0 { Text("Off").tag(value) }
                    else { Text("\(value)").tag(value) }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text("\(order)")
                .frame(width: 44, height: 30)
                .overlay(alignment: .trailing) {
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).padding(.trailing, 4)
                }
                .foregroundStyle(color)
                .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.1)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose order \(angle.letter)")
        .accessibilityLabel("Order \(angle.letter)")
        .accessibilityValue("\(order)")
    }

    private func orderButton(_ angle: CoxeterAngle, order: Int, increase: Bool, diameter: CGFloat) -> some View {
        let next = angle.nextOrder(in: orders, increase: increase)
        let label = next == 0 ? String(localized: "Turn off honeycomb r") : (increase ? String(localized: "Increase \(angle.letter)") : String(localized: "Decrease \(angle.letter)"))
        let color = angle.color(in: scheme)
        return Button {
            stepOrder(angle, increase)
        } label: {
            Image(systemName: increase ? "plus" : "minus")
                .font(.system(size: diameter * 0.68, weight: .heavy))
                .foregroundStyle(next == nil ? Color.secondary : color)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(.background))
                .overlay(Circle().strokeBorder(color.opacity(next == nil ? 0.15 : 0.55), lineWidth: 0.8))
                .opacity(hoveredAngle == angle ? 1 : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: hoveredAngle == angle)
                // Inset the glyph from the curved rim without shrinking its hit area.
                .offset(x: diameter * (increase ? -0.25 : 0.25), y: diameter * 0.18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .disabled(next == nil || hoveredAngle != angle)
        .accessibilityLabel(label)
        .accessibilityValue("\(order)")
        .help(label)
    }

    private func fanControls(_ angle: CoxeterAngle, order: Int) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            let diameter = min(18, size.width * 0.27)
            #if !os(macOS)
            // The first tap reveals the controls without editing or turning the view.
            Color.clear.contentShape(Rectangle()).onTapGesture {
                hoveredAngle = hoveredAngle == angle ? nil : angle
            }
            #endif
            HStack(spacing: size.width * 0.12) {
                orderButton(angle, order: order, increase: false, diameter: diameter)
                orderButton(angle, order: order, increase: true, diameter: diameter)
            }
            .environment(\.layoutDirection, .leftToRight)
            .allowsHitTesting(hoveredAngle == angle)
            .accessibilityHidden(hoveredAngle != angle)
        }
        // Keep one hover region across both buttons and the gap between them.
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredAngle = angle }
            else if hoveredAngle == angle { hoveredAngle = nil }
        }
    }

    private func node(_ index: Int) -> some View {
        let color = guide?.selected.flatMap { $0.mirrors.contains(index) ? $0.color(in: scheme) : nil } ?? Color.secondary
        return Text("\(index + 1)")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(color)
            .frame(width: nodeSize, height: nodeSize)
            .background(Circle().fill(color.opacity(0.09)))
            .overlay(Circle().strokeBorder(color, lineWidth: 1.1))
            .accessibilityHidden(true)
    }

    private func link(_ angle: CoxeterAngle, order: Int, guide: CoxeterEditor.Guide) -> some View {
        let radians = Self.mirrorAngleRadians(order: order)
        let degrees = radians * 180 / .pi
        let color = angle.color(in: scheme)
        let active = guide.selected == angle
        return VStack(spacing: 2) {
            orderLabel(angle, order: order)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Rectangle().fill(color)
                .frame(height: active ? 2 : 1)
                .padding(.horizontal, nodeSize / 2)
                .frame(height: nodeSize)
                .overlay(alignment: .leading) {
                    if angle == .p { node(0).offset(x: -nodeSize / 2) }
                }
                .overlay(alignment: .trailing) {
                    node(angle.rawValue + 1).offset(x: nodeSize / 2)
                }
                .allowsHitTesting(false)
            Canvas { context, size in
                let centre = CGPoint(x: size.width / 2, y: size.height - 1)
                let radius = max(0, size.height - 2)
                var fan = Path()
                fan.addArc(center: centre, radius: radius, startAngle: .zero, endAngle: .radians(-.pi), clockwise: true)
                for i in 0...order {
                    let a = Double(i) * radians
                    fan.move(to: centre)
                    fan.addLine(to: CGPoint(x: centre.x + radius * cos(a), y: centre.y - radius * sin(a)))
                }
                context.stroke(fan, with: .color(.secondary), lineWidth: 1)
                var wedge = Path()
                wedge.move(to: centre)
                wedge.addArc(center: centre, radius: radius, startAngle: .zero, endAngle: .radians(-radians), clockwise: true)
                wedge.closeSubpath()
                context.fill(wedge, with: .color(color.opacity(active ? 0.46 : 0.22)))
                context.stroke(wedge, with: .color(color), lineWidth: active ? 2.1 : 1.6)
            }
            .aspectRatio(2, contentMode: .fit)
            .allowsHitTesting(false)
            .overlay { fanControls(angle, order: order) }
            .frame(maxWidth: 52)
            ViewThatFits(in: .horizontal) {
                Text("\(radians, format: .number.precision(.fractionLength(2))) rad")
                    .fixedSize()
                VStack(spacing: 0) {
                    Text("\(radians, format: .number.precision(.fractionLength(2)))")
                    Text("rad").foregroundStyle(.secondary)
                }
            }
            .fontWeight(.medium)
            .padding(.horizontal, 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            Text("\(degrees, format: .number.precision(.fractionLength(0...1)))°")
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .padding(.bottom, 3)
        .frame(minWidth: 0, maxWidth: .infinity)
        .background {
            // The number and readout turn the camera. The two step buttons never do.
            Button {
                #if !os(macOS)
                hoveredAngle = nil
                #endif
                guide.view(angle)
            } label: {
                RoundedRectangle(cornerRadius: 6).fill(color.opacity(active ? 0.12 : 0))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(guide.facing == angle ? "Return to the overview" : "View the angle between \(angle.pairName.lowercased()) head-on")
            .accessibilityLabel("\(angle.letter), order \(order). \(angle.pairName)")
            .accessibilityValue("\(radians, specifier: "%.2f") radians, \(degrees, specifier: "%.1f") degrees")
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: stepOrder(angle, true)
                case .decrement: stepOrder(angle, false)
                @unknown default: break
                }
            }
        }
    }
}

// MARK: - Coxeter fold preview

/// Tiny picture of the [p,q] mirror arrangement: the same reflections the GPU
/// fold runs, sampled on a grid. Tiles alternate by reflection parity and the
/// fundamental chamber (where every sample lands) is tinted. Spherical groups
/// show the front hemisphere, hyperbolic ones the Poincaré disk, Euclidean ones
/// a patch of the flat tiling.
struct CoxeterFoldPreview: View {
    let p: Int
    let q: Int
    let side: CGFloat

    var body: some View {
        let images = CoxeterFoldPreviewCache.images(p: p, q: q)
        let isRound = coxeterSymmetryName(p: p, q: q) != "Euclidean"
        ZStack {
            if let images {
                Image(decorative: images.tiling, scale: 1)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.medium)
                    .foregroundStyle(.primary)
                Image(decorative: images.chamber, scale: 1)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.medium)
                    .foregroundStyle(.tint)
            }
            if isRound {
                Circle().strokeBorder(.secondary.opacity(0.5), lineWidth: 1)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: isRound ? side / 2 : 6))
        .accessibilityHidden(true)
    }
}

@MainActor
enum CoxeterFoldPreviewCache {
    struct Images {
        let tiling: CGImage
        let chamber: CGImage
    }
    private struct Key: Hashable { let p: Int; let q: Int }
    private static var store: [Key: Images] = [:]
    private static let pixels = 144

    static func images(p: Int, q: Int) -> Images? {
        let key = Key(p: p, q: q)
        if let cached = store[key] { return cached }
        guard let made = render(p: p, q: q) else { return nil }
        if store.count > 64 { store.removeAll() }
        store[key] = made
        return made
    }

    private static func render(p: Int, q: Int) -> Images? {
        let m = coxeterMirrors(p: Float(p), q: Float(q), size: 1)
        let isEuclidean = m.axisY == 0
        let extent: Float = isEuclidean ? 2.6 : 1.0
        let n = pixels
        var tiling = [UInt8](repeating: 0, count: n * n * 4)
        var chamber = [UInt8](repeating: 0, count: n * n * 4)
        for j in 0..<n {
            let y = extent * (1 - 2 * (Float(j) + 0.5) / Float(n))
            for i in 0..<n {
                let x = extent * (2 * (Float(i) + 0.5) / Float(n) - 1)
                let start: SIMD3<Float>
                if isEuclidean {
                    start = SIMD3(x, y, 0)
                } else {
                    let rr = x * x + y * y
                    if rr >= 1 { continue }
                    // Spherical: front hemisphere of the unit sphere (orthographic);
                    // hyperbolic: the z = 0 slice of the Poincaré ball.
                    start = SIMD3(x, y, m.axisY > 0 ? (1 - rr).squareRoot() : 0)
                }
                let o = (j * n + i) * 4
                guard let count = TransformGuideArt.coxeterFoldCount(start, m) else {
                    write(&tiling, o, alpha: 0.06)
                    continue
                }
                write(&tiling, o, alpha: count % 2 == 0 ? 0.12 : 0.34)
                if count == 0 { write(&chamber, o, alpha: 0.85) }
            }
        }
        guard let tilingImage = makeImage(tiling, side: n),
              let chamberImage = makeImage(chamber, side: n) else { return nil }
        return Images(tiling: tilingImage, chamber: chamberImage)
    }

    private static func write(_ buffer: inout [UInt8], _ offset: Int, alpha: Float) {
        let a = UInt8(max(0, min(255, (alpha * 255).rounded())))
        buffer[offset] = a; buffer[offset + 1] = a; buffer[offset + 2] = a; buffer[offset + 3] = a
    }

    private static func makeImage(_ bytes: [UInt8], side: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: side, height: side,
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}
