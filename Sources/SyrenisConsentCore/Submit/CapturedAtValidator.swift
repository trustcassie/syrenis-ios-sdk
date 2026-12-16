import Foundation

/// Validates the `capturedAt` timestamp on a consent decision.
///
/// The format is fixed by the wire contract: ISO-8601 UTC, `Z` suffix, optional 1-7 fractional
/// second digits. `ConsentClient` rejects anything else before persisting or submitting.
public enum CapturedAtValidator {

    // [0-9], NOT \d: ICU's \d matches any Unicode decimal digit, while the Kotlin/Java reference
    // pattern's \d is ASCII-only by default. Explicit [0-9] keeps the two validators equivalent.
    private static let pattern = #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,7})?Z$"#
    private static let regex = try? NSRegularExpression(pattern: pattern)

    public static func isValid(_ raw: String) -> Bool {
        // Whole-string match, the equivalent of Kotlin Regex.matches: the match range must cover
        // the entire input, so ICU's "$ before a trailing newline" laxness cannot creep in.
        guard let regex else { return false }
        let fullRange = NSRange(raw.startIndex..., in: raw)
        guard let match = regex.firstMatch(in: raw, range: fullRange) else { return false }
        return match.range == fullRange
    }
}
