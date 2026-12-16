import Foundation

/// Pure helpers for IAB in-app TCF binary consent strings such as IABTCF_PurposeConsents.
///
/// The strings are 1-indexed: position i (1-based) corresponds to IAB id i. A char of '1' means
/// the id is set; anything else (including '0' or absent) means it is not. Leading/trailing
/// whitespace is trimmed so a malformed persisted value such as " 1011" does not silently zero
/// out consent; internal whitespace is simply not-set, consistent with the IAB spec.
public enum TcfBinaryString {

    /// Ascending list of 1-based IAB ids whose corresponding character is '1'.
    public static func idsOf(_ binary: String?) -> [Int] {
        guard let binary else { return [] }
        let trimmed = binary.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        var result: [Int] = []
        for (index, char) in trimmed.enumerated() where char == "1" {
            result.append(index + 1) // 0-based index -> 1-based id
        }
        return result
    }

    /// True only when `id` is within 1...length and the character at that position is '1'.
    public static func isSet(_ binary: String?, id: Int) -> Bool {
        guard let binary, id >= 1 else { return false }
        let trimmed = Array(binary.trimmingCharacters(in: .whitespaces))
        guard id <= trimmed.count else { return false }
        return trimmed[id - 1] == "1"
    }
}
