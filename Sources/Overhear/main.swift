import AppKit

// Command-line tools share the binary: `Overhear --import-anarlog`, `Overhear --probe-mic`.
let arguments = Array(CommandLine.arguments.dropFirst())
if let command = arguments.first, command.hasPrefix("--") {
    exit(CommandLineTool.run(arguments))
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
