import SwiftUI
import VerifiedEngine

/// The same numbers in the Mac window and on the headset.
struct FrameReadout: View {
    let meter: FrameMeter, width: Int, height: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(format: "%.0f fps", meter.framesPerSecond)).font(.title3.bold())
            Text(String(format: "%.1f ms a frame, slowest %.1f", meter.frame * 1000, meter.slowest * 1000))
            Text(String(format: "%.1f ms on the GPU", meter.gpu * 1000))
            Text(verbatim: "\(width) × \(height)")
        }.monospacedDigit()
    }
}
