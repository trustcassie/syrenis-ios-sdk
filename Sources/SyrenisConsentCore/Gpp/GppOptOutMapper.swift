import Foundation

/// Derives the usnat opt-out axes of a `GppDecision` from the container's authored MSPA opt-out
/// category keys and the live consent decision map.
///
/// This must agree with the other Syrenis consent surfaces, so the same decision produces the same
/// GPP opt-outs everywhere: the opt-out is the **inverse of consent** for the linked category.
///
///  - category denied  -> opted out (`true`)
///  - category granted -> did not opt out (`false`)
///  - key nil (Not Applicable), or a key absent from the current decisions -> `false`
///
/// A mapped category missing from the decision map yields `false` rather than a crash or a stale
/// value: absent is not evidence of an opt-out.
///
/// usnat only. The usca (California) section has no targeted-advertising axis and is out of scope
/// here, matching both the Kotlin mapper and the web banner, which encode usnat exclusively.
public enum GppOptOutMapper {

    /// Build the usnat section decision for `mspa` given the current `decisions`
    /// (category key -> granted).
    public static func usnatDecision(
        mspa: MspaConfig,
        decisions: [String: Bool]
    ) -> UsSectionDecision {
        UsSectionDecision(
            saleOptOut: optedOut(mspa.saleOptOut, decisions),
            sharingOptOut: optedOut(mspa.sharingOptOut, decisions),
            targetedAdvertisingOptOut: optedOut(mspa.targetedAdvertisingOptOut, decisions)
        )
    }

    /// True when `categoryKey` names a category the user has denied. A nil key, or a key absent
    /// from `decisions`, resolves to false (Not Applicable / did not opt out).
    private static func optedOut(_ categoryKey: String?, _ decisions: [String: Bool]) -> Bool {
        guard let categoryKey, let granted = decisions[categoryKey] else { return false }
        return !granted
    }
}
