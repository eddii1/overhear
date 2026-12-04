import AppKit
import CoreAudio
import Darwin
import Foundation

/// An app that currently has the microphone open.
struct MicUser: Hashable, Sendable {
    /// Bundle ID of the app the user sees (the parent of helper processes).
    var bundleID: String
    var name: String
}

/// Apps whose microphone use means "you are probably in a call".
/// Anything else (Siri, dictation, Sound settings, Overhear itself) is ignored.
enum MeetingApps {
    static let exact: [String: String] = [
        "com.microsoft.teams2": "Microsoft Teams",
        "com.microsoft.teams": "Microsoft Teams",
        "us.zoom.xos": "Zoom",
        "Cisco-Systems.Spark": "Webex",
        "com.cisco.webexmeetingsapp": "Webex",
        "com.tinyspeck.slackmacgap": "Slack",
        "net.whatsapp.WhatsApp": "WhatsApp",
        "desktop.WhatsApp": "WhatsApp",
        "com.apple.FaceTime": "FaceTime",
        "ru.keepcoder.Telegram": "Telegram",
        "org.telegram.desktop": "Telegram",
        "org.whispersystems.signal-desktop": "Signal",
        "com.skype.skype": "Skype",
        // Browsers: a browser holding the mic is almost always Google Meet or another web call.
        "com.google.Chrome": "Google Chrome",
        "com.google.Chrome.canary": "Google Chrome",
        "company.thebrowser.Browser": "Arc",
        "company.thebrowser.dia": "Dia",
        "com.microsoft.edgemac": "Microsoft Edge",
        "com.brave.Browser": "Brave",
        "org.mozilla.firefox": "Firefox",
        "com.vivaldi.Vivaldi": "Vivaldi",
        "com.operasoftware.Opera": "Opera",
        "com.apple.Safari": "Safari",
    ]

    /// Safari's media runs in shared WebKit processes outside any app bundle.
    static let prefixes: [(prefix: String, name: String)] = [
        ("com.apple.WebKit.", "Safari"),
        ("com.google.Chrome.app.", "Google Chrome"),
    ]

    static func name(for bundleID: String) -> String? {
        if let name = exact[bundleID] { return name }
        return prefixes.first { bundleID.hasPrefix($0.prefix) }?.name
    }
}

/// Reads which processes have audio input running, straight from Core Audio.
enum AudioProcesses {
    struct Entry {
        var pid: pid_t
        var bundleID: String
    }

    static func inputUsers() -> [Entry] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }

        return objects.compactMap { object in
            guard read(UInt32.self, object, kAudioProcessPropertyIsRunningInput) == 1,
                  let pid = read(pid_t.self, object, kAudioProcessPropertyPID)
            else { return nil }
            return Entry(pid: pid, bundleID: bundleID(object) ?? "")
        }
    }

    private static func read<T>(_ type: T.Type, _ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.pointee
    }

    private static func bundleID(_ object: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
              let string = value?.takeRetainedValue()
        else { return nil }
        return string as String
    }

    /// The outermost `.app` bundle containing the process executable, so a
    /// "Google Chrome Helper" resolves to Google Chrome.
    static func parentApp(of pid: pid_t) -> (bundleID: String, name: String)? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(cString: buffer)
        guard let range = path.range(of: ".app/") else { return nil }
        let appURL = URL(fileURLWithPath: String(path[..<range.lowerBound]) + ".app")
        guard let bundle = Bundle(url: appURL), let id = bundle.bundleIdentifier else { return nil }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? appURL.deletingPathExtension().lastPathComponent
        return (id, name)
    }

    /// Meeting apps currently using the microphone, excluding this process.
    static func meetingMicUsers() -> Set<MicUser> {
        let own = getpid()
        var users = Set<MicUser>()
        for entry in inputUsers() where entry.pid != own {
            if let parent = parentApp(of: entry.pid), let name = MeetingApps.name(for: parent.bundleID) {
                users.insert(MicUser(bundleID: parent.bundleID, name: name))
            } else if let name = MeetingApps.name(for: entry.bundleID) {
                users.insert(MicUser(bundleID: entry.bundleID, name: name))
            }
        }
        return users
    }
}

/// Turns raw "who has the mic" polls into debounced call-started / call-ended events.
///
/// Started: a meeting app has held the mic for `startAfter` (filters out a quick
/// mic test). Ended: it has released the mic for `endAfter` (a call app that
/// reconnects or switches device briefly does not end the meeting).
@MainActor
final class MeetingDetector {
    var onStart: ((MicUser) -> Void)?
    var onEnd: ((MicUser) -> Void)?

    var pollInterval: TimeInterval = 1.5
    var startAfter: TimeInterval = 2
    var endAfter: TimeInterval = 20

    private var timer: Timer?
    private var firstSeen: [MicUser: Date] = [:]
    private var lastSeen: [MicUser: Date] = [:]
    private(set) var active: Set<MicUser> = []

    /// Injectable for tests.
    var probe: () -> Set<MicUser> = { AudioProcesses.meetingMicUsers() }

    func start() {
        stop()
        let timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func poll(now: Date = Date()) {
        let seen = probe()
        for user in seen {
            lastSeen[user] = now
            if firstSeen[user] == nil { firstSeen[user] = now }
            if !active.contains(user), let first = firstSeen[user], now.timeIntervalSince(first) >= startAfter {
                active.insert(user)
                onStart?(user)
            }
        }
        for user in Array(firstSeen.keys) where !seen.contains(user) {
            let last = lastSeen[user] ?? now
            if active.contains(user) {
                if now.timeIntervalSince(last) >= endAfter {
                    active.remove(user)
                    firstSeen[user] = nil
                    lastSeen[user] = nil
                    onEnd?(user)
                }
            } else {
                // Released before it counted as a call.
                firstSeen[user] = nil
                lastSeen[user] = nil
            }
        }
    }
}
