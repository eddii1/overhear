import Foundation

/// Date formats for the UI. Fixed to English (en_GB, 24-hour) so dates match
/// the rest of the interface whatever the system language is.
enum Formatters {
    private static func make(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = format
        return f
    }

    static let time = make("HH:mm")
    static let longDay = make("EEEE d MMMM yyyy")
    static let longDayThisYear = make("EEEE d MMMM")
    static let shortDayTime = make("EEE d MMM, HH:mm")
    static let longDayTime = make("EEEE d MMMM yyyy, HH:mm")

    static func minutes(_ seconds: TimeInterval) -> String {
        "\(max(1, Int((seconds / 60).rounded()))) min"
    }
}
