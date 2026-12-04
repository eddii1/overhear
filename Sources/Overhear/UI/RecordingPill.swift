import SwiftUI

/// The small on-screen indicator while recording: pulsing dot, elapsed time,
/// live levels for you and the call, and a stop button. Drag it anywhere; the
/// position is remembered.
struct RecordingPill: View {
    @ObservedObject var controller: AppController
    @State private var now = Date()
    @State private var micLevel: Float = 0
    @State private var systemLevel: Float = 0
    @State private var pulse = false
    private let tick = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Circle()
                    .fill(.red)
                    .frame(width: 9, height: 9)
                    .opacity(pulse ? 0.35 : 1)
                    .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
                Text(elapsed)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 44, alignment: .leading)
                VStack(spacing: 3) {
                    LevelBar(label: "Mic", level: micLevel)
                    LevelBar(label: "Call", level: systemLevel)
                }
                Button {
                    controller.stopRecording()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(.red))
                }
                .buttonStyle(.plain)
                .help("Stop recording")
            }
            if controller.systemAudioWarning != nil {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text("Call audio is not recorded")
                    Spacer(minLength: 4)
                    Button("Fix") {
                        NSWorkspace.shared.open(URL(string:
                            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                    .buttonStyle(.link)
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.orange)
                .help(controller.systemAudioWarning ?? "")
                .padding(.trailing, 5)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: shape)
        .overlay(shape.strokeBorder(.separator, lineWidth: 0.5))
        .padding(1)
        .onAppear { pulse = true }
        .onReceive(tick) { date in
            now = date
            // Map RMS to a perceptual 0...1 (speech peaks around 0.1 RMS).
            micLevel = min(1, sqrt(controller.micLevel * 10))
            systemLevel = min(1, sqrt(controller.systemLevel * 10))
            if Int(date.timeIntervalSince1970 * 10) % 10 == 0 { controller.checkSystemAudio() }
        }
        .help(controller.recording?.app.map { "Recording \($0.name)" } ?? "Recording")
    }

    /// A capsule while compact; a rounded rectangle once the warning row makes it two lines tall.
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: controller.systemAudioWarning == nil ? 20 : 14, style: .continuous)
    }

    private var elapsed: String {
        guard let start = controller.recording?.startedAt else { return "0:00" }
        let s = max(0, Int(now.timeIntervalSince(start)))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}

private struct LevelBar: View {
    var label: String
    var level: Float

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(.green.opacity(0.85))
                        .frame(width: geo.size.width * CGFloat(level))
                }
            }
            .frame(width: 44, height: 3)
        }
    }
}
