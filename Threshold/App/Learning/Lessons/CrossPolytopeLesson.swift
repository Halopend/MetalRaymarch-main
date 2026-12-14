import SwiftUI

struct CrossPolytopeLesson: View {
    var body: some View {
        Text("A **cross-polytope** starts with a pair of opposite points on each axis. Each time you add a dimension, you add two points. A simplex adds one.", tableName: "Learning")
        CrossPolytopeGuide().font(.subheadline).multilineTextAlignment(.center)
        Text("A symmetry must keep opposite tips opposite. Try swapping the X and Y axes in your head. Then try reversing just one axis. Both moves preserve the whole shape.", tableName: "Learning")
    }
}
