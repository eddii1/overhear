import Foundation

/// Removes the call's own audio that your microphone picked up.
///
/// On speakers (no headphones) the mic hears the other participants too, so the
/// same sentence would appear twice: once as "Call" and once as you. A mic
/// segment is dropped when it overlaps a system segment in time and most of its
/// words also appear there. Pure logic, unit-tested.
enum EchoFilter {
    /// Share of the mic segment's distinct words that must appear in overlapping
    /// call speech for it to count as echo. 0.6: echo transcribes slightly
    /// differently, while a real reply rarely repeats most of what it answers.
    static let threshold = 0.6
    /// Extra time allowed around a system segment, for the speaker-to-mic delay
    /// and the model's emission timing. Seconds.
    static let slack = 1.5

    static func removeEcho(from segments: [Segment]) -> [Segment] {
        let system = segments.filter { $0.role == .system }
        guard !system.isEmpty else { return segments }
        return segments.filter { segment in
            guard segment.role == .mic else { return true }
            let words = normalizedWords(segment.text)
            guard words.count >= 2 else {
                // One-word mic segments ("yeah") are kept unless the call said exactly that at that moment.
                return !system.contains { overlaps($0, segment) && normalizedWords($0.text) == words }
            }
            let callWords = system.filter { overlaps($0, segment) }.reduce(into: Set<String>()) {
                $0.formUnion(normalizedWords($1.text))
            }
            let shared = Double(words.intersection(callWords).count) / Double(words.count)
            return shared < threshold
        }
    }

    static func overlaps(_ a: Segment, _ b: Segment) -> Bool {
        a.start - slack < b.end && b.start - slack < a.end
    }

    static func normalizedWords(_ text: String) -> Set<String> {
        Set(text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty })
    }
}
