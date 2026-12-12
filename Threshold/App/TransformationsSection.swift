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
    /// Renders only the Add menu, labelled "Add Transform" (the Parameters
    /// page header shortcut).
    var addMenuOnly: Bool = false

    // Local redraw token for presentation-only changes such as enable switches and
    // discrete steppers. Stack structure has its own revision in ControlStateStore;
    // continuous slider writes deliberately invalidate neither one.
    @State private var refresh: Int = 0
    @State private var isCreatingGroup = false
    @State private var groupSelection: Set<UUID> = []
    @State private var expandedGroups: Set<UUID> = []
    @State private var expandedOperationIDs: Set<UUID> = []
    @State private var expandedTechnicalDetailIDs: Set<UUID> = []
    /// Drag-to-reorder state. The payload is set when a handle's drag starts; the
    /// gap is where the dragged unit would land, and opens (animated) in the stack
    /// while a card is hovered. `reorderHoverOwner` is the card whose drop target
    /// reported the hover, so an exit from one card can't close a gap another
    /// card has just opened. Card heights size the gap like the dragged card.
    @State private var activeReorderPayload: TransformReorderPayload?
    @State private var reorderGap: TransformReorderGap?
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
    /// platform drag source's begin / end callbacks (see `TransformReorderDragSource`).
    @State private var isReorderDragActive = false
    private var isReorderFocused: Bool { isReorderDragActive }
    @SceneStorage("Transformations.educationEquationDrafts.v2")
    private var equationDraftsRaw = ""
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
    private var hasStackCapacity: Bool { ops.count < Int(kMaxSpaceWarpOps) }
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
    private enum SpaceSystem { case sphericalInversion, sphereProjection }

    private var sphericalInversionActive: Bool { cache.display.sphericalInversionMode != .off }
    private var sphereProjectionActive: Bool { cache.display.sphereProjectionEnabled }

    var body: some View {
        if addMenuOnly {
            addMenu(title: "Add Transform")
        } else if parametersOnly {
            parameterControls
        } else {
            managementContent
        }
    }

    private var parameterControls: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if sphericalInversionActive { sphericalInversionCard }
            if sphereProjectionActive { sphereProjectionCard }
            ForEach(ops) { op in
                VStack(alignment: .leading, spacing: 8) {
                    parameterHeader(title: op.kind.displayName, icon: op.kind.icon)
                    operationEditor(op)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.mint.opacity(0.07)))
            }
            // Discrete controls (Coxeter p / q / r steppers, toggles) redraw by
            // bumping `refresh`; RenderSettings isn't Observable, so without this
            // dependency their numbers kept the old value. Sliders don't bump it,
            // so drags aren't interrupted.
            .id(refresh)
        }
    }

    private func parameterHeader(title: String, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label(title, systemImage: icon)
                .font(.headline)
            Spacer(minLength: 8)
            Text("Transformations")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var managementContent: some View {
        // LazyVStack, NOT VStack: users can stack many transforms, and a plain VStack
        // builds/hosts every op card (DisclosureGroup + sliders + toggles) synchronously
        // when the tab opens — which HANGS on a long stack. Lazy hosts only visible cards.
        // Per-card cost is kept low by the WarpSource.metalFunction cache: the 247 KB
        // shader-source scan that used to run per card, per scroll, is now memoized.
        LazyVStack(alignment: .leading, spacing: 10) {
            transformationsHeader

            Text("Direct editing. Transformations run from top to bottom; open a card only when you want to tune it.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            if isCreatingGroup {
                Label("Select two or more adjacent transformations, then choose Create Group.",
                      systemImage: "cursorarrow.click.2")
                    .font(.caption2)
                    .foregroundStyle(canCreateSelectedGroup ? .indigo : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Active space systems first (they aren't part of the reorderable stack).
            if sphericalInversionActive { sphericalInversionCard }
            if sphereProjectionActive { sphereProjectionCard }

            HStack {
                Label("Transformation Stack", systemImage: "square.stack.3d.up")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text("TOP → BOTTOM")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.tertiary)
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
                    "Learn mode. \(progress) \(progress == 1 ? "lesson" : "lessons") mapped."
                )
            case .justUse:
                postAccessibilityAnnouncement(
                    "Edit mode. The full catalog is available and \(progress) Learn \(progress == 1 ? "mapping is" : "mappings are") preserved."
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
            addMenu()
        }
    }

    private var emptyStackMessage: String {
        switch experienceMode {
        case .justUse:
            return "No transformations yet. Choose Add to browse the full catalog."
        case .education where mappedLessons.isEmpty:
            return "No transformations yet. Map an equation to discover the first one."
        case .education:
            return "No transformations yet. Use Add to reuse a mapped transformation."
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
            .disabled(ops.filter {
                $0.groupID == nil && isOpRevealed($0)
            }.count < 2)
            .help("Select adjacent transformations and place them in an iterated group")
        }
    }

    // MARK: - Add menu

    private func addMenu(title: String = "Add") -> some View {
        Menu {
            if experienceMode == .education && mappedLessons.isEmpty {
                Section("Transformations") {
                    Text("Map an equation below to complete a lesson")
                }
            }
            if !hasStackCapacity {
                Section("Stack Capacity") {
                    Text("Remove a transformation before adding another")
                }
            }
            // Standalone space systems (Spherical Inversion + Sphere Projection) —
            // not stack ops; adding one flips its DisplayConfig flag on.
            Section("Global Space Systems") {
                Button { addSpaceSystem(.sphericalInversion) } label: {
                    Label("Spherical Inversion", systemImage: AppIcons.circleDashedInsetFilled)
                }
                .disabled(sphericalInversionActive)
                Button { addSpaceSystem(.sphereProjection) } label: {
                    Label("Sphere Projection", systemImage: AppIcons.globeAsiaAustralia)
                }
                .disabled(sphereProjectionActive || !cache.fractalType.supports(.sphereProjection))
            }
            // Education lists mapped lessons; Just Use lists the whole catalog.
            ForEach(WarpFamily.allCases, id: \.self) { family in
                let familyLessons = addableLessons.filter { $0.kind.family == family }
                if !familyLessons.isEmpty {
                    Section(family.rawValue) {
                        ForEach(familyLessons) { lesson in
                            Button { add(lesson.kind) } label: {
                                Label(lesson.kind.displayName, systemImage: lesson.kind.icon)
                            }
                            .disabled(!hasStackCapacity)
                        }
                    }
                }
            }
        } label: {
            Label(title, systemImage: "plus.circle.fill")
                .font(.caption.weight(.semibold))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .transformationActionHitTarget()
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
    private func opCard(_ op: SpaceWarpOpValue, index: Int, isFirst: Bool, isLast: Bool,
                        insideGroup: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    opHeaderIdentity(op, index: index, insideGroup: insideGroup)
                    Spacer(minLength: 4)
                    opHeaderActions(op, index: index, isFirst: isFirst, isLast: isLast,
                                    insideGroup: insideGroup)
                }
                VStack(alignment: .leading, spacing: 5) {
                    opHeaderIdentity(op, index: index, insideGroup: insideGroup)
                    HStack(spacing: 8) {
                        Spacer()
                        opHeaderActions(op, index: index, isFirst: isFirst, isLast: isLast,
                                        insideGroup: insideGroup)
                    }
                }
            }
            .font(.caption)

            if isOpRevealed(op) {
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
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(
            groupSelection.contains(op.id) && !insideGroup
                ? Color.indigo.opacity(0.15) : Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(
            groupSelection.contains(op.id) && !insideGroup
                ? Color.indigo.opacity(0.65) : Color.clear, lineWidth: 1))
        .modifier(reorderSlot(key: op.id))
    }

    @ViewBuilder
    private func operationEditor(_ op: SpaceWarpOpValue) -> some View {
        let kind = op.kind
        let enabled = liveOp(op.id)?.isEnabled ?? op.isEnabled
        Group {
            EffectSliderRow(
                icon: kind.icon, label: kind.amountLabel,
                value: Binding(get: { liveOp(op.id)?.strength ?? op.strength },
                               set: { v in update(op.id) { $0.strength = v } }),
                range: kind.strengthRange,
                enabled: .constant(true), onChanged: {}, showToggle: false,
                valueFormat: { String(format: "%.2f", $0) })

            if kind == .coxeter {
                coxeterEditor(op)
            } else {
                ForEach(kind.params) { spec in
                    EffectSliderRow(
                        icon: spec.icon, label: spec.label,
                        value: Binding(
                            get: { (liveOp(op.id) ?? op)[spec.field] },
                            set: { value in update(op.id) { $0[spec.field] = value } }),
                        range: spec.range,
                        enabled: .constant(true), onChanged: {}, showToggle: false,
                        valueFormat: { String(format: "%.2f", $0) })
                }
            }

            if let toggle = kind.toggle {
                HStack(spacing: 8) {
                    Label(toggle.label, systemImage: toggle.icon)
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
                        .controlSize(.mini)
                        .accessibilityLabel("\(kind.displayName), \(toggle.label)")
                }
            }

            if let sourceAngle = kind.sourceAngle {
                EffectSliderRow(
                    icon: sourceAngle.icon, label: sourceAngle.label,
                    value: Binding(
                        get: { (liveOp(op.id) ?? op).axis.z },
                        set: { value in update(op.id) { $0.axis.z = value } }
                    ),
                    range: sourceAngle.range,
                    enabled: .constant(true), onChanged: {}, showToggle: false,
                    valueFormat: {
                        String(format: "%.0f°", $0 * 180 / Float.pi)
                    }
                )
            }

            if kind.usesAxis {
                axisRow(op, "\(kind.axisLabel) X", "arrow.left.and.right", \.x)
                axisRow(op, "\(kind.axisLabel) Y", "arrow.up.and.down", \.y)
                axisRow(op, "\(kind.axisLabel) Z", "arrow.up.left.and.arrow.down.right", \.z)
            }
        }
        .opacity(enabled ? 1.0 : 0.4)
        .disabled(!enabled)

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
    private func opHeaderIdentity(_ op: SpaceWarpOpValue, index: Int,
                                  insideGroup: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                opHeaderPrimary(op, index: index, insideGroup: insideGroup)
                opMusicBadge(op, index: index)
            }
            VStack(alignment: .leading, spacing: 4) {
                opHeaderPrimary(op, index: index, insideGroup: insideGroup)
                HStack(spacing: 6) {
                    Spacer()
                    opMusicBadge(op, index: index)
                }
            }
        }
    }

    @ViewBuilder
    private func opHeaderPrimary(_ op: SpaceWarpOpValue, index: Int,
                                 insideGroup: Bool) -> some View {
        let kind = op.kind
        let revealed = isOpRevealed(op)
        let subject = stackOpSubject(op, index: index)
        HStack(spacing: 8) {
            if revealed && !isCreatingGroup {
                reorderHandle(payload: .op(op.id), subject: subject)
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
            Text("\(index + 1)")
                .font(.caption2.monospacedDigit().weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Label(kind.displayName, systemImage: kind.icon)
                    .font(.subheadline.weight(.medium))
                Text(revealed ? kind.tagline : "Complete its Learn lesson to edit this scene operation")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)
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
                }.joined(separator: "\n") + "\nEdit in the Music tab.")
        }
    }

    @ViewBuilder
    private func opHeaderActions(_ op: SpaceWarpOpValue, index: Int, isFirst: Bool,
                                 isLast: Bool, insideGroup: Bool) -> some View {
        let subject = stackOpSubject(op, index: index)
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
                .transformationActionHitTarget()
                .accessibilityLabel("\(subject) enabled")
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
        "\(op.kind.displayName) transformation \(index + 1)"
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
        let passes = first.effectiveGroupIterations
        let mode = first.effectiveGroupMode
        let children = range.map { snapshot[$0] }
        let childKinds = children.map(\.kind)
        let isMandelboxSequence = childKinds == [.boxFold, .sphereFold, .scale]
        let allChildrenRevealed = children.allSatisfy(isOpRevealed)
        let title = mode == .mandelboxRecurrence && isMandelboxSequence && allChildrenRevealed
            ? "Mandelbox Recurrence" : "Transformation Group"
        let sequence = children.map(\.kind.displayName).joined(separator: "  →  ")
        let transformWork = range.count * passes
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    groupHeaderIdentity(title: title, stepCount: range.count, mode: mode,
                                        dragGroupID: allChildrenRevealed ? groupID : nil)
                    Spacer(minLength: 4)
                    if allChildrenRevealed {
                        groupHeaderActions(
                            firstID: first.id,
                            groupID: groupID,
                            title: title,
                            canMoveUp: canMoveTransform(first.id, by: -1, insideGroup: false),
                            canMoveDown: canMoveTransform(first.id, by: 1, insideGroup: false)
                        )
                    } else {
                        lockedGroupRemovalAction(groupID: groupID)
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    groupHeaderIdentity(title: title, stepCount: range.count, mode: mode,
                                        dragGroupID: allChildrenRevealed ? groupID : nil)
                    HStack(spacing: 8) {
                        Spacer()
                        if allChildrenRevealed {
                            groupHeaderActions(
                                firstID: first.id,
                                groupID: groupID,
                                title: title,
                                canMoveUp: canMoveTransform(first.id, by: -1, insideGroup: false),
                                canMoveDown: canMoveTransform(first.id, by: 1, insideGroup: false)
                            )
                        } else {
                            lockedGroupRemovalAction(groupID: groupID)
                        }
                    }
                }
            }

            Text(sequence)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if allChildrenRevealed {
                HStack(spacing: 8) {
                    Text("Passes")
                        .font(.caption.weight(.semibold))
                    Stepper(value: Binding(
                        get: {
                            cache.spaceWarpStack.first(where: { $0.groupID == groupID })?
                                .effectiveGroupIterations ?? passes
                        },
                        set: { count in
                            updateGroup(groupID) { $0.groupIterations = count }
                        }),
                        in: 1...Int(kMaxSpaceWarpGroupIterations)) {
                        Text("\(passes)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                    .fixedSize()
                    .help("Repeat the complete child pipeline this many times")
                    Spacer()
                    Text("\(transformWork) transform steps / distance sample")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(transformWork > 32 ? .orange : .secondary)
                }
                Toggle("Add group input after each pass", isOn: Binding(
                    get: {
                        let live = cache.spaceWarpStack.first { $0.groupID == groupID }
                        return (live?.effectiveGroupMode ?? mode) == .mandelboxRecurrence
                    },
                    set: { addInput in
                        updateGroup(groupID) {
                            $0.groupMode = addInput ? .mandelboxRecurrence : .repeatOutput
                        }
                    }
                ))
                .font(.caption)
                .toggleStyle(.switch)
                .controlSize(.small)
            } else {
                Label("Map every unknown step to edit this group", systemImage: "lock")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if mode == .mandelboxRecurrence {
                Text(allChildrenRevealed && isMandelboxSequence
                     ? "After each complete pass, the point that entered the group is added back (+p₀). That feedback is what makes this the Mandelbox recurrence."
                     : "After each complete pass, the point that entered the group is added back as recurrence feedback (+p₀).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("One pass runs every child top → bottom. The next pass receives the previous pass’s output.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if cache.fractalType == .constructionPrimitive {
                Text("The analytic base shape is evaluated once after this loop; Formula Iterations do not apply.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                Text("This transform loop runs before the base formula. Formula Iterations are a separate loop, not another pass setting for this group.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            DisclosureGroup(isExpanded: groupExpandedBinding(groupID)) {
                // DisclosureGroup still evaluates its content builder while closed.
                // Gate the heavy slider cards explicitly so a collapsed group is
                // genuinely cheap to open/scroll on a cold launch.
                if expandedGroups.contains(groupID) {
                    ForEach(Array(range), id: \.self) { index in
                        if ops.indices.contains(index) {
                            opCard(ops[index], index: index,
                                   isFirst: index == range.lowerBound,
                                   isLast: index == range.upperBound - 1,
                                   insideGroup: true)
                                .padding(.leading, 8)
                        }
                    }
                }
            } label: {
                Label("Edit child transformations", systemImage: "slider.horizontal.3")
                    .font(.caption.weight(.semibold))
                    .transformationActionHitTarget()
            }
            .tint(.indigo)
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.indigo.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .stroke(Color.indigo.opacity(0.45), lineWidth: 1))
        .modifier(reorderSlot(key: groupID))
    }

    @ViewBuilder
    private func groupHeaderIdentity(title: String, stepCount: Int,
                                     mode: SpaceWarpGroupMode,
                                     dragGroupID: UUID? = nil) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if let dragGroupID, !isCreatingGroup {
                    reorderHandle(payload: .group(dragGroupID), subject: title)
                }
                Label(title, systemImage: "repeat")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.indigo)
                groupHeaderBadges(stepCount: stepCount, mode: mode)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if let dragGroupID, !isCreatingGroup {
                        reorderHandle(payload: .group(dragGroupID), subject: title)
                    }
                    Label(title, systemImage: "repeat")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.indigo)
                }
                HStack(spacing: 6) {
                    groupHeaderBadges(stepCount: stepCount, mode: mode)
                }
            }
        }
    }

    @ViewBuilder
    private func groupHeaderBadges(stepCount: Int, mode: SpaceWarpGroupMode) -> some View {
        Text("\(stepCount) STEPS")
            .font(.caption2.weight(.heavy))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Capsule().fill(.indigo.opacity(0.16)))
            .foregroundStyle(.indigo)
        if mode == .mandelboxRecurrence {
            Text("+ p₀ FEEDBACK")
                .font(.caption2.weight(.heavy))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Capsule().fill(.orange.opacity(0.17)))
                .foregroundStyle(.orange)
                .accessibilityLabel("Adds the group input after every pass")
        }
    }

    @ViewBuilder
    private func groupHeaderActions(firstID: UUID, groupID: UUID, title: String,
                                    canMoveUp: Bool, canMoveDown: Bool) -> some View {
        // Resolve by stable UUIDs captured at render time. The live stack can be
        // replaced before a click arrives, and every mutation safely no-ops then.
        Button { move(firstID, by: -1) } label: {
            Image(systemName: "chevron.up")
        }
        .buttonStyle(.borderless)
        .transformationActionHitTarget()
        .disabled(!canMoveUp)
        .accessibilityLabel("Move \(title) up")
        Button { move(firstID, by: 1) } label: {
            Image(systemName: "chevron.down")
        }
        .buttonStyle(.borderless)
        .transformationActionHitTarget()
        .disabled(!canMoveDown)
        .accessibilityLabel("Move \(title) down")
        Menu {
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
        .transformationActionHitTarget()
        .fixedSize()
        .accessibilityLabel("\(title) actions")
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

    private func groupExpandedBinding(_ groupID: UUID) -> Binding<Bool> {
        Binding(
            get: { expandedGroups.contains(groupID) },
            set: { isExpanded in
                if isExpanded { expandedGroups.insert(groupID) }
                else { expandedGroups.remove(groupID) }
            }
        )
    }

    /// Self-documenting panel: what this transform does, the math, and the EXACT
    /// Metal function it runs on the GPU (pulled live from the embedded shader).
    @ViewBuilder
    private func underTheHood(_ op: SpaceWarpOpValue) -> some View {
        let kind = op.kind
        let d = kind.descriptor
        VStack(alignment: .leading, spacing: 6) {
            Text(kind.formula)
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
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
                codeBlock(src)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                         _ comp: WritableKeyPath<SIMD3<Float>, Float>) -> some View {
        EffectSliderRow(
            icon: icon, label: label,
            value: Binding(
                get: { (liveOp(op.id) ?? op).axis[keyPath: comp] },
                set: { v in update(op.id) { $0.axis[keyPath: comp] = v } }),
            range: op.kind.axisRange,
            enabled: .constant(true), onChanged: {}, showToggle: false,
            valueFormat: { String(format: "%.2f", $0) })
    }

    /// Dedicated editor for the discrete part of the Coxeter group: Schläfli
    /// symbol, diagram, integer p / q / r steppers and Size. The common editor
    /// supplies the continuous Mirror and Source Angle sliders.
    private func coxeterEditor(_ op: SpaceWarpOpValue) -> some View {
        CoxeterEditor(
            op: liveOp(op.id) ?? op,
            read: { liveOp(op.id) },
            update: { mutate in update(op.id, mutate) },
            didChangeStructure: { refresh &+= 1 })
        .id(op.id)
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
            title: "Spherical Inversion",
            icon: AppIcons.circleDashedInsetFilled,
            tagline: "Turn space inside-out through a sphere — global ray warp",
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
                showToggle: false)
        }
    }

    /// Sphere Projection (radial domain warp; capability-gated on `.sphereProjection`).
    /// Blend + radius are music-drivable (ghost markers via `musicTargetID`).
    @ViewBuilder
    private var sphereProjectionCard: some View {
        spaceSystemCard(
            title: "Sphere Projection",
            icon: AppIcons.globeAsiaAustralia,
            tagline: "Pull this shape's detail onto a spherical shell — domain warp",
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
        title: String, icon: String, tagline: String,
        remove: @escaping () -> Void,
        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if parametersOnly {
                parameterHeader(title: title, icon: icon)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        spaceSystemHeaderIdentity(title: title, icon: icon, tagline: tagline)
                        Spacer(minLength: 4)
                        spaceSystemHeaderActions(title: title, remove: remove)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        spaceSystemHeaderIdentity(title: title, icon: icon, tagline: tagline)
                        HStack(spacing: 8) {
                            Spacer()
                            spaceSystemHeaderActions(title: title, remove: remove)
                        }
                    }
                }
                .font(.caption)
            }

            content()
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.teal.opacity(0.08)))
    }

    @ViewBuilder
    private func spaceSystemHeaderIdentity(title: String, icon: String,
                                           tagline: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
            Text(tagline)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .layoutPriority(1)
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
    private func addSpaceSystem(_ system: SpaceSystem) {
        switch system {
        case .sphericalInversion:
            guard !sphericalInversionActive else { return }
            cache.display.sphericalInversionMode = .outwardIn
            cache.commitSphericalInversion()
        case .sphereProjection:
            guard !sphereProjectionActive,
                  cache.fractalType.supports(.sphereProjection) else { return }
            cache.display.sphereProjectionEnabled = true
            cache.commitSphereProjection()
        }
        refresh &+= 1
    }

    private func add(_ kind: SpaceWarpKind,
                     mappedIDs: Set<Int32>? = nil) {
        var arr = cache.spaceWarpStack
        let effectiveMappedIDs = mappedIDs ?? mappedTransformationIDs
        guard TransformationAccessPolicy.canAdd(
            kind,
            mode: experienceMode,
            mappedIDs: effectiveMappedIDs
        ), arr.count < Int(kMaxSpaceWarpOps) else { return }
        let operation = SpaceWarpOpValue(kind: kind)
        arr.append(operation)
        cache.replaceSpaceWarpStack(arr)
        expandedOperationIDs = [operation.id]
        refresh &+= 1
    }

    private func delete(_ id: UUID) {
        var arr = cache.spaceWarpStack
        arr.removeAll { $0.id == id }
        cache.replaceSpaceWarpStack(arr)
        groupSelection.remove(id)
        expandedOperationIDs.remove(id)
        expandedTechnicalDetailIDs.remove(id)
        refresh &+= 1
    }

    private func deleteGroup(_ groupID: UUID) {
        var arr = cache.spaceWarpStack
        let removedIDs = Set(arr.lazy.filter { $0.groupID == groupID }.map(\.id))
        arr.removeAll { $0.groupID == groupID }
        cache.replaceSpaceWarpStack(arr)
        expandedOperationIDs.subtract(removedIDs)
        expandedTechnicalDetailIDs.subtract(removedIDs)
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
        guard indices.count >= 2,
              indices.allSatisfy({ ops[$0].groupID == nil }),
              indices.allSatisfy({ isOpRevealed(ops[$0]) }),
              let first = indices.first,
              let last = indices.last else { return false }
        return last - first + 1 == indices.count
    }

    private func beginGroupCreation() {
        guard ops.filter({
            $0.groupID == nil && isOpRevealed($0)
        }).count >= 2 else { return }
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
            arr[index].groupIterations = 1
            arr[index].groupMode = .repeatOutput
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
            arr[index].groupIterations = nil
            arr[index].groupMode = nil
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
        refresh &+= 1
    }

    // ── Drag to reorder ──────────────────────────────────────────────────────
    //
    // The handle on each card (and on each group header) drags that unit; dropping
    // it on another card puts it in that card's place — after it when moving down,
    // before it when moving up. Top-level units are ungrouped ops or whole groups,
    // so groups always stay contiguous; a child transformation only reorders
    // inside its own group. The chevron buttons remain for keyboard / VoiceOver.

    @ViewBuilder
    private func reorderHandle(payload: TransformReorderPayload, subject: String) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .transformationActionHitTarget()
            .contentShape(Rectangle())
            .overlay {
                TransformReorderDragSource(
                    payload: payload.encoded,
                    preview: TransformReorderDragPreview(subject: subject),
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
        var arr = cache.spaceWarpStack
        guard let targetIndex = arr.firstIndex(where: {
            $0.id == targetID || $0.groupID == targetID
        }) else { return nil }

        let source: Range<Int>
        switch payload {
        case .op(let id):
            guard let index = arr.firstIndex(where: { $0.id == id }) else { return nil }
            if let groupID = arr[index].groupID {
                // A child: only reorders among its own group's children.
                guard arr[targetIndex].id == targetID,
                      arr[targetIndex].groupID == groupID,
                      index != targetIndex,
                      isOpRevealed(arr[index]),
                      isOpRevealed(arr[targetIndex]) else { return nil }
                let moving = arr.remove(at: index)
                arr.insert(moving, at: targetIndex)
                return arr
            }
            source = index..<(index + 1)
        case .group(let groupID):
            guard let index = arr.firstIndex(where: { $0.groupID == groupID }) else { return nil }
            source = unitRange(containing: index, in: arr)
        }

        // A top-level unit dropped anywhere on a group (its card or a child card)
        // lands relative to the whole group.
        let target = unitRange(containing: targetIndex, in: arr)
        guard target != source,
              source.allSatisfy({ isOpRevealed(arr[$0]) }),
              target.allSatisfy({ isOpRevealed(arr[$0]) }) else { return nil }

        let moving = Array(arr[source])
        arr.removeSubrange(source)
        let insertion = source.lowerBound < target.lowerBound
            ? target.upperBound - source.count   // moving down: after the target
            : target.lowerBound                  // moving up: before the target
        arr.insert(contentsOf: moving, at: insertion)
        return arr
    }

    /// Where the dragged unit would land if dropped on `targetID`'s card — the
    /// same rules as `dropTransform`, without mutating. The gap opens on the
    /// landing unit: the target op, or the whole group when a top-level unit is
    /// over any part of a group. nil = the drop would be rejected.
    private func reorderGap(for payload: TransformReorderPayload, over targetID: UUID) -> TransformReorderGap? {
        let arr = cache.spaceWarpStack
        guard let targetIndex = arr.firstIndex(where: {
            $0.id == targetID || $0.groupID == targetID
        }) else { return nil }

        let source: Range<Int>
        switch payload {
        case .op(let id):
            guard let index = arr.firstIndex(where: { $0.id == id }) else { return nil }
            if let groupID = arr[index].groupID {
                guard arr[targetIndex].id == targetID,
                      arr[targetIndex].groupID == groupID,
                      index != targetIndex,
                      isOpRevealed(arr[index]),
                      isOpRevealed(arr[targetIndex]) else { return nil }
                return TransformReorderGap(key: targetID, edge: index < targetIndex ? .bottom : .top)
            }
            source = index..<(index + 1)
        case .group(let groupID):
            guard let index = arr.firstIndex(where: { $0.groupID == groupID }) else { return nil }
            source = unitRange(containing: index, in: arr)
        }

        let target = unitRange(containing: targetIndex, in: arr)
        guard target != source,
              source.allSatisfy({ isOpRevealed(arr[$0]) }),
              target.allSatisfy({ isOpRevealed(arr[$0]) }) else { return nil }
        let first = arr[target.lowerBound]
        return TransformReorderGap(key: first.groupID ?? first.id,
                                   edge: source.lowerBound < target.lowerBound ? .bottom : .top)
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
    /// group's UUID for a group card (the same key `TransformReorderGap` uses).
    private func reorderSlot(key: UUID) -> TransformReorderSlot {
        let isSource = activeReorderPayload?.id == key
        return TransformReorderSlot(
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
            delegate: TransformReorderDropDelegate(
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

/// Where a reorder drag would land: a gap before (`.top`) or after (`.bottom`)
/// the card keyed `key` (an op's UUID, or a group's UUID).
private struct TransformReorderGap: Equatable {
    let key: UUID
    let edge: VerticalEdge
}

/// Wraps a stack card with its drop target and the two collapsible gap slots.
/// The gap grows from zero height inside the state change's animation, so the
/// cards around it slide apart instead of the space appearing at once.
private struct TransformReorderSlot: ViewModifier {
    let key: UUID
    let gap: TransformReorderGap?
    let gapHeight: CGFloat
    let isDragSource: Bool
    let onHeight: (CGFloat) -> Void
    let delegate: TransformReorderDropDelegate

    /// Matches the stack's LazyVStack spacing so an open gap reads as one card slot.
    private let spacing: CGFloat = 10

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            gapSlot(edge: .top)
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
                .opacity(isDragSource ? 0.35 : 1)
            gapSlot(edge: .bottom)
        }
        // The open gap belongs to this card's drop area. When a card is dragged
        // UP, the gap opens above the hovered card and pushes it down, so the
        // finger ends up over the gap; if the gap weren't part of the target
        // the hover would end, the gap close, the card slide back under the
        // finger and the gap reopen — a flicker loop.
        .contentShape(Rectangle())
        .onDrop(of: [UTType.text], delegate: delegate)
    }

    private func gapSlot(edge: VerticalEdge) -> some View {
        let isOpen = gap?.key == key && gap?.edge == edge
        return RoundedRectangle(cornerRadius: 10)
            .fill(Color.accentColor.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor.opacity(0.55),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            )
            .frame(height: gapHeight)
            .padding(edge == .top ? .bottom : .top, spacing)
            // Collapsed to zero height when closed; anchored to the card so the
            // slot unfolds away from it.
            .frame(height: isOpen ? gapHeight + spacing : 0,
                   alignment: edge == .top ? .bottom : .top)
            .clipped()
            .opacity(isOpen ? 1 : 0)
            .accessibilityHidden(true)
    }
}

/// The floating chip shown under the finger / pointer during a reorder drag.
private struct TransformReorderDragPreview: View {
    let subject: String

    var body: some View {
        Label(subject, systemImage: "line.3.horizontal")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.mint.opacity(0.35)))
            .overlay(Capsule().strokeBorder(Color.mint.opacity(0.7), lineWidth: 1))
    }
}

#if canImport(UIKit)
/// Starts reorder drags through `UIDragInteraction` rather than SwiftUI's
/// `onDrag`, because only the UIKit delegate reports when a drag ends on
/// iOS / visionOS 26 (`didEndWith` fires for a drop, a cancel, or a release
/// outside every target). That end edge is what keeps the controls faded for
/// the full drag. Drops still land on the SwiftUI `DropDelegate`s.
private struct TransformReorderDragSource: UIViewRepresentable {
    let payload: String
    let preview: TransformReorderDragPreview
    let onBegin: () -> Void
    let onEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(source: self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let interaction = UIDragInteraction(delegate: context.coordinator)
        interaction.isEnabled = true   // off by default on iPhone
        view.addInteraction(interaction)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.source = self
        context.coordinator.colorScheme = context.environment.colorScheme
    }

    @MainActor
    final class Coordinator: NSObject, UIDragInteractionDelegate {
        var source: TransformReorderDragSource
        var colorScheme: SwiftUI.ColorScheme = .dark
        private var isDragging = false

        init(source: TransformReorderDragSource) { self.source = source }

        func dragInteraction(_ interaction: UIDragInteraction,
                             itemsForBeginning session: UIDragSession) -> [UIDragItem] {
            [UIDragItem(itemProvider: NSItemProvider(object: source.payload as NSString))]
        }

        func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: UIDragSession) {
            isDragging = true
            source.onBegin()
        }

        func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession,
                             didEndWith operation: UIDropOperation) {
            guard isDragging else { return }
            isDragging = false
            source.onEnd()
        }

        func dragInteraction(_ interaction: UIDragInteraction,
                             sessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool {
            true
        }

        func dragInteraction(_ interaction: UIDragInteraction,
                             sessionAllowsMoveOperation session: UIDragSession) -> Bool {
            true
        }

        func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem,
                             session: UIDragSession) -> UITargetedDragPreview? {
            guard let view = interaction.view, view.window != nil else { return nil }
            let renderer = ImageRenderer(content: source.preview
                .environment(\.colorScheme, colorScheme))
            renderer.scale = view.traitCollection.displayScale
            guard let image = renderer.uiImage else { return nil }
            let imageView = UIImageView(image: image)
            imageView.frame = CGRect(origin: .zero, size: image.size)
            let parameters = UIDragPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = UIBezierPath(roundedRect: imageView.bounds,
                                                  cornerRadius: image.size.height / 2)
            let target = UIDragPreviewTarget(container: view,
                                             center: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
            return UITargetedDragPreview(view: imageView, parameters: parameters, target: target)
        }
    }
}
#elseif canImport(AppKit)
/// Mac counterpart: an AppKit dragging session, whose `endedAt` callback
/// reports the end of every drag (drop, cancel, or release outside a target).
private struct TransformReorderDragSource: NSViewRepresentable {
    let payload: String
    let preview: TransformReorderDragPreview
    let onBegin: () -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> DragSourceView {
        let view = DragSourceView()
        view.source = self
        view.colorScheme = context.environment.colorScheme
        return view
    }

    func updateNSView(_ nsView: DragSourceView, context: Context) {
        nsView.source = self
        nsView.colorScheme = context.environment.colorScheme
    }

    final class DragSourceView: NSView, NSDraggingSource {
        var source: TransformReorderDragSource?
        var colorScheme: SwiftUI.ColorScheme = .dark
        private var mouseDownLocation: NSPoint?
        private var isDragging = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            mouseDownLocation = convert(event.locationInWindow, from: nil)
        }

        override func mouseUp(with event: NSEvent) {
            mouseDownLocation = nil
        }

        override func mouseDragged(with event: NSEvent) {
            guard !isDragging, let start = mouseDownLocation, let source else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard hypot(point.x - start.x, point.y - start.y) > 3 else { return }
            mouseDownLocation = nil

            let item = NSDraggingItem(pasteboardWriter: source.payload as NSString)
            let renderer = ImageRenderer(content: source.preview
                .environment(\.colorScheme, colorScheme))
            renderer.scale = window?.backingScaleFactor ?? 2
            if let image = renderer.nsImage {
                let frame = NSRect(x: point.x - image.size.width / 2,
                                   y: point.y - image.size.height / 2,
                                   width: image.size.width, height: image.size.height)
                item.setDraggingFrame(frame, contents: image)
            } else {
                item.setDraggingFrame(bounds, contents: nil)
            }
            isDragging = true
            source.onBegin()
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? [.move, .generic] : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                             operation: NSDragOperation) {
            guard isDragging else { return }
            isDragging = false
            source?.onEnd()
        }
    }
}
#endif

private struct TransformReorderDropDelegate: DropDelegate {
    let isValid: () -> Bool
    let onEnter: () -> Void
    let onExit: () -> Void
    let onPerform: () -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [UTType.text])
    }

    func dropEntered(info: DropInfo) { onEnter() }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: isValid() ? .move : .forbidden)
    }

    func dropExited(info: DropInfo) { onExit() }

    func performDrop(info: DropInfo) -> Bool { onPerform() }
}

private extension View {
    @ViewBuilder
    func transformationActionHitTarget() -> some View {
        #if os(macOS)
        self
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

/// Coxeter card body. RenderSettings isn't Observable, so the integer orders
/// live in view state: a tap updates the numbers, symbol and diagram at once,
/// and the next tap steps from the shown value. Every write still goes to the
/// live op.
private struct CoxeterEditor: View {
    let read: () -> SpaceWarpOpValue?
    let update: ((inout SpaceWarpOpValue) -> Void) -> Void
    let didChangeStructure: () -> Void
    private let sizeSpec: WarpParamSpec?

    @State private var p: Int
    @State private var q: Int
    /// Stored honeycomb order (axis.x); 0 = off. Kept while p / q change, and
    /// only applied when {p,q,r} is a honeycomb.
    @State private var storedR: Int

    init(op: SpaceWarpOpValue,
         read: @escaping () -> SpaceWarpOpValue?,
         update: @escaping ((inout SpaceWarpOpValue) -> Void) -> Void,
         didChangeStructure: @escaping () -> Void) {
        self.read = read
        self.update = update
        self.didChangeStructure = didChangeStructure
        sizeSpec = op.kind.params.first { $0.field == .axisY }
        _p = State(initialValue: max(Int(op.p1.rounded()), 2))
        _q = State(initialValue: max(Int(op.p2.rounded()), 2))
        _storedR = State(initialValue: max(Int(op.axis.x.rounded()), 0))
    }

    private var honeycombOrders: [Int] { coxeterHoneycombOrders(p: p, q: q) }
    private var r: Int? { honeycombOrders.contains(storedR) ? storedR : nil }
    private var honeycombName: String? { r.flatMap { coxeterHoneycombName(p: p, q: q, r: $0) } }

    var body: some View {
        let r = self.r
        let orders = honeycombOrders
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(r.map { "{\(p), \(q), \($0)}" } ?? "{\(p), \(q)}")
                    .font(.title2.monospacedDigit().weight(.semibold))
                Spacer()
                Text(honeycombName ?? coxeterSymmetryName(p: p, q: q))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(.tint.opacity(0.16)))
                    .foregroundStyle(.tint)
            }
            // Coxeter–Dynkin diagram: linear, one node per mirror, labelled edges.
            Text(r.map { "○—\(p)—○—\(q)—○—\($0)—○" } ?? "○—\(p)—○—\(q)—○")
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)

            orderStepper("p", value: $p) { value in update { $0.p1 = Float(value) } }
            orderStepper("q", value: $q) { value in update { $0.p2 = Float(value) } }
            if !orders.isEmpty {
                honeycombStepper(orders: orders, current: r)
            }
            sizeRow(r: r)
        }
    }

    private func orderStepper(_ label: String, value: Binding<Int>,
                              write: @escaping (Int) -> Void) -> some View {
        Stepper(value: Binding(
            get: { value.wrappedValue },
            set: { newValue in
                value.wrappedValue = newValue
                write(newValue)
                didChangeStructure()
            }),
            in: 2...8) {
            HStack {
                Text(label).font(.subheadline.weight(.medium))
                Spacer()
                Text("\(value.wrappedValue)")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.tint)
            }
        }
    }

    /// Off, then each r that makes {p,q,r} a flat or hyperbolic honeycomb.
    private func honeycombStepper(orders: [Int], current: Int?) -> some View {
        let choices: [Int?] = [nil] + orders.map { Optional($0) }
        return Stepper(value: Binding(
            get: { choices.firstIndex(of: current) ?? 0 },
            set: { index in
                let chosen = choices[min(max(index, 0), choices.count - 1)] ?? 0
                storedR = chosen
                update { $0.axis.x = Float(chosen) }
                didChangeStructure()
            }),
            in: 0...(choices.count - 1)) {
            HStack {
                Text("Honeycomb r").font(.subheadline.weight(.medium))
                Spacer()
                Text(current.map(String.init) ?? "Off")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.tint)
            }
        }
    }

    /// Polyhedral groups are scale-free; Size only shapes flat tilings and
    /// honeycombs, and the hyperbolic Poincaré ball.
    @ViewBuilder
    private func sizeRow(r: Int?) -> some View {
        let isHyperbolic = honeycombName.map { $0.hasPrefix("Hyperbolic") }
            ?? (coxeterSymmetryName(p: p, q: q) == "Hyperbolic")
        if let size = sizeSpec, r != nil || 1.0 / Double(p) + 1.0 / Double(q) <= 0.5 + 1e-9 {
            EffectSliderRow(
                icon: size.icon,
                label: isHyperbolic ? "Ball Radius" : (r != nil ? "Cell Size" : "Tile Size"),
                value: Binding(
                    get: { read()?[size.field] ?? size.defaultValue },
                    set: { value in update { $0[size.field] = value } }),
                range: size.range,
                enabled: .constant(true), onChanged: {}, showToggle: false,
                valueFormat: { String(format: "%.2f", $0) })
        }
    }
}
