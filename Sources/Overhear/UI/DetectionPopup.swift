import AppKit
import SwiftUI

/// "Microsoft Teams is using your microphone. Record?" Shown top-right when a
/// call app takes the mic; disappears when the call ends or after 60 s.
struct DetectionPopup: View {
    @ObservedObject var controller: AppController

    var body: some View {
        if let call = controller.detectedCall {
            HStack(spacing: 12) {
                AppIcon(bundleID: call.bundleID)
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Call in \(call.name)")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text("Record this meeting?")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button {
                    Task { await controller.startRecording(app: call) }
                } label: {
                    Label("Record", systemImage: "record.circle.fill")
                }
                .buttonStyle(RedCapsuleButtonStyle())
                Button {
                    controller.dismissDetection()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Not this time")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(width: 360)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
            .padding(1)
        }
    }
}

/// A red action button that looks the same in a non-key panel (the system
/// prominent style turns grey when its window is not key, which a
/// non-activating panel never is).
struct RedCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color(red: 0.86, green: 0.18, blue: 0.2)))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

struct AppIcon: View {
    var bundleID: String?

    var body: some View {
        if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .interpolation(.high)
        } else {
            Image(systemName: "waveform.circle.fill")
                .resizable()
                .foregroundStyle(.secondary)
        }
    }
}
