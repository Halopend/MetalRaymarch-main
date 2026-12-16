import SwiftUI

/// A reference, separate from the scene. Changing the count or the
/// dimension here must never replace a seed or edit the stack.
struct ShapeNameGuide: View {
    let primitive: FractalPrimitiveKind?
    @State private var cross = false
    @State private var crossShape: CrossPolytope = .octahedron
    @State private var example: PlatonicSolid?

    var body: some View {
        let solid = example ?? primitive.flatMap(PlatonicSolid.init(primitive:)) ?? .octahedron
        VStack(spacing: 9) {
            Picker(selection: $cross) {
                Text("Angles & faces", tableName: "Learning").tag(false)
                Text("Cross-polytopes", tableName: "Learning").tag(true)
            } label: {
                Text("Explore", tableName: "Learning")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            if cross {
                CrossPolytopeGuide(shape: $crossShape)
            } else {
                Text("**Poly** means many. **\(solid.numberRoot)** means \(solid.faceCount).", tableName: "Learning")
                Picker(selection: Binding(get: { solid }, set: { example = $0 })) {
                    ForEach(PlatonicSolid.allCases, id: \.self) { value in
                        Text(verbatim: String(value.faceCount)).tag(value)
                    }
                } label: {
                    Text("Number of corners or faces", tableName: "Learning")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                ShapePair(solid: solid, compareNames: true)
                Text("A **polygon** has many corners, from Greek *gōnía*. A **polyhedron** has many faces. The Greek word *hédra* means a seat or base.", tableName: "Learning")
                    .foregroundStyle(.secondary)
                if solid == .cube {
                    Text("A regular hexahedron is a cube. Set Box roundness to zero to make one.", tableName: "Learning")
                } else if solid == .tetrahedron {
                    Text("A regular tetragon is a square.", tableName: "Learning")
                } else if solid == .dodecahedron {
                    Text("Greek *dōdeka* combines two and ten. You can rest this solid on any of its 12 pentagons.", tableName: "Learning")
                } else if solid == .icosahedron {
                    Text("This regular icosahedron has 20 triangles. The app’s irregular seed has 8 triangles and 12 heptagons.", tableName: "Learning")
                }
            }
            EncyclopediaLink(topic: cross ? .building : solid == .tetrahedron ? .simplexes : .chambers,
                             solid: solid)
        }
        .multilineTextAlignment(.center)
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
        .onChange(of: primitive) { example = nil }
    }
}

/// The names guide compares the same number of angles and faces. The
/// Schläfli guide instead places one actual face next to the whole solid.
struct ShapePair: View {
    let solid: PlatonicSolid
    let compareNames: Bool
    @State private var showFace = false
    @State private var resting = false
    @State private var rotation = DiagramRotation()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let matchCount = compareNames && !showFace
        let n = matchCount ? solid.faceCount : solid.p
        let polygon = matchCount ? solid.matchingPolygonName : solid.faceShape
        let count = matchCount ? String(localized: "\(n) corners", table: "Learning")
                               : String(localized: "\(n) sides", table: "Learning")
        let name = compareNames && solid == .cube ? String(localized: "Hexahedron", table: "Learning") : solid.name
        let face = CoxeterAngle.p.color(in: scheme)
        let vertex = CoxeterAngle.q.color(in: scheme)
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                plot(polygon, count: count) {
                    PolygonDiagram(sides: n, tint: face, corner: vertex, allCorners: matchCount)
                }
                plot(name, count: solid.faceSummary) {
                    SolidDiagram(solid: solid, tint: face, corner: vertex, rest: resting ? 1 : 0, rotation: rotation)
                        #if os(visionOS) && SPATIAL_PREVIEWS
                        .modifier(RotateByDragging { rotation = rotation.dragged(by: $0) })
                        #endif
                }
            }
            HStack(spacing: 6) {
                if compareNames {
                    Button {
                        showFace.toggle()
                    } label: {
                        (showFace ? Text("Compare names", tableName: "Learning") : Text("Show one face", tableName: "Learning"))
                            .frame(maxWidth: .infinity, minHeight: 26)
                            .contentShape(Rectangle())
                    }
                }
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.75)) { resting.toggle() }
                } label: {
                    Label {
                        resting ? Text("Lift solid", tableName: "Learning") : Text("Rest on face", tableName: "Learning")
                    } icon: {
                        Image(systemName: resting ? "arrow.up.from.line" : "arrow.down.to.line")
                    }
                    .frame(maxWidth: .infinity, minHeight: 26)
                    .contentShape(Rectangle())
                }
            }
            .font(.caption.weight(.medium))
            .buttonStyle(.plain)
            .foregroundStyle(face)
        }
        .onChange(of: solid) { resting = false; rotation = DiagramRotation() }
    }

    private func plot(_ name: String, count: String, @ViewBuilder art: () -> some View) -> some View {
        VStack(spacing: 2) {
            Text(name).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.78)
            #if os(visionOS) && SPATIAL_PREVIEWS
            art().frame(height: 150)
            #else
            art().frame(height: 100).accessibilityHidden(true)
            #endif
            Text(count).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .frame(minWidth: 0, maxWidth: .infinity)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        #if os(visionOS) && SPATIAL_PREVIEWS
        .accessibilityElement(children: .contain)
        #else
        .accessibilityElement(children: .combine)
        #endif
    }
}
