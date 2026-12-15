import SwiftUI

/// Angle and playback controls stay together when a narrow reader wraps a row.
struct PlaneControls: View {
    let plane: CellPlane
    let angle: Double
    @Binding var planes: CellPlanes
    @State private var resumeAfterScrub = false

    private var clock: PlanePlayback { planes[plane] }
    private var horizontal: Bool { planes.horizontal == plane }
    private var vertical: Bool { planes.vertical == plane }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                position
                playback
            }
            VStack(spacing: 5) {
                position
                playback
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var assignment: Text {
        if horizontal { return Text("Horizontal drag", tableName: "Learning") }
        if vertical { return Text("Vertical drag", tableName: "Learning") }
        return Text("Rotation plane", tableName: "Learning")
    }

    private var position: some View {
        let fraction = PlanePlayback.angleFraction(angle)
        return HStack(spacing: 8) {
            if horizontal || vertical {
                Image(systemName: horizontal ? "arrow.left.and.right" : "arrow.up.and.down")
                    .frame(width: 18).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            } else {
                Button { planes.remove(plane) } label: {
                    Image(systemName: "minus.circle").frame(width: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Remove \(plane.name)", tableName: "Learning"))
                .help(Text("Remove \(plane.name)", tableName: "Learning"))
            }
            Picker(selection: Binding(get: { plane }, set: {
                planes.replace(plane, with: $0, at: CACurrentMediaTime())
            })) {
                ForEach(planes.choices, id: \.self) { choice in
                    Text(verbatim: choice.name).tag(choice)
                }
            } label: { assignment }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .help(assignment)
            ParameterSlider(value: Binding(get: { angle }, set: {
                planes[plane].seek($0, at: CACurrentMediaTime())
            }), in: 0...360, step: PlanePlayback.angleStep,
                showsValue: false, onEditingChanged: scrub)
            .accessibilityLabel(Text("\(plane.name) angle", tableName: "Learning"))
            .accessibilityValue(Text("\(fraction) radians", tableName: "Learning"))
            .frame(minWidth: 66, idealWidth: 104)
            Text(verbatim: fraction).foregroundStyle(.secondary)
                .frame(minWidth: 56, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private func scrub(_ editing: Bool) {
        if editing {
            resumeAfterScrub = clock.isPlaying
            planes[plane].setPlaying(false, at: CACurrentMediaTime())
        } else if resumeAfterScrub {
            resumeAfterScrub = false
            planes[plane].setPlaying(true, at: CACurrentMediaTime())
        }
    }

    private var playback: some View {
        let action = clock.isPlaying ? Text("Pause \(plane.name)", tableName: "Learning")
                                     : Text("Play \(plane.name)", tableName: "Learning")
        let rate = clock.signedFraction
        let speed = Text("\(rate) rad/s", tableName: "Learning")
        return HStack(spacing: 8) {
            Button {
                planes[plane].setPlaying(!clock.isPlaying, at: CACurrentMediaTime())
            } label: {
                Image(systemName: clock.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 14)
            }
            .accessibilityLabel(action)
            .help(action)
            Button {
                planes[plane].reverse(at: CACurrentMediaTime())
            } label: {
                Image(systemName: clock.reversed ? "arrow.counterclockwise" : "arrow.clockwise")
                    .frame(width: 14)
            }
            .accessibilityLabel(Text("Reverse \(plane.name)", tableName: "Learning"))
            .accessibilityValue(clock.reversed ? Text("Reverse", tableName: "Learning")
                                                 : Text("Forward", tableName: "Learning"))
            .help(Text("Reverse \(plane.name)", tableName: "Learning"))
            ParameterSlider(value: Binding(get: { Double(clock.speedStep) }, set: {
                planes[plane].setSpeedStep(Int($0.rounded()), at: CACurrentMediaTime())
            }), in: 0...Double(PlanePlayback.speeds.count - 1), step: 1, showsValue: false)
            .accessibilityLabel(Text("\(plane.name) speed", tableName: "Learning"))
            .accessibilityValue(Text("\(rate) radians per second", tableName: "Learning"))
            .frame(minWidth: 66, idealWidth: 104)
            speed.foregroundStyle(.secondary)
                .frame(minWidth: 84, alignment: .trailing)
        }
    }
}
