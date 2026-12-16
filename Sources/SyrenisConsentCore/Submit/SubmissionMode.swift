import Foundation

public enum SubmissionMode {
    public static let autoInit = "auto-init"

    public static func forButton(onPreferenceCentre: Bool, action: String) -> String? {
        switch action {
        case "accept_all": return onPreferenceCentre ? "l2-accept-all" : "l1-accept-all"
        case "reject_all": return onPreferenceCentre ? "l2-reject-all" : "l1-reject-all"
        case "save_preferences": return "l2-submit"
        case "opt_out_sale": return onPreferenceCentre ? nil : "l1-do-not-sell"
        default: return nil
        }
    }
}
