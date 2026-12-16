import Foundation
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

/// Biometric consent gating.
///
/// The SDK consumes only the OS VERDICT - "the device owner confirmed presence" - never
/// biometric data itself; LocalAuthentication exposes nothing else. Gating is symmetric by
/// construction (a tenant mode gates grant and withdraw alike), and
/// consent capture is never blocked by hardware: missing or unenrolled biometrics proceed
/// UNGATED with the attestation method recording `unavailable:<reason>`.

/// Outcome of a gate evaluation. `proceed` carries the method vocabulary the bioauth.v1
/// attestation (and the server's validator) accepts: "biometric", "deviceCredential", or
/// "unavailable:<reason>". `abandoned` means the user cancelled or failed the prompt - the
/// gated action must NOT happen.
public enum BiometricGateResult: Equatable, Sendable {
    case proceed(method: String)
    case abandoned
}

/// Seam over the OS biometric prompt so gating flows are testable with a fake. The system
/// implementation is `SystemBiometricAuthenticator`.
public protocol BiometricAuthenticating: Sendable {
    /// Run the gate: prompt for biometrics (falling back to the device credential when the
    /// tenant allows), or proceed ungated when the hardware cannot authenticate at all.
    /// `reason` is the OS prompt's localised explanation (LAContext localizedReason).
    func authenticate(allowDeviceCredentialFallback: Bool, reason: String) async -> BiometricGateResult
}

/// Pure gating policy: which actions a container's `biometricGating` mode gates.
public enum BiometricGatePolicy {

    /// LITERAL mode semantics: "decision" is gated only when mode ==
    /// "decisions"; "resurface" only when mode == "resurface". "off", a nil block, and any
    /// unrecognised mode gate nothing - consent is never blocked by configuration the SDK
    /// does not understand.
    public static func requiresGate(container: MobileConsentContainer, action: String) -> Bool {
        if container.consentModel == ConsentModelResolver.noticeOnly || container.consentModel == ConsentModelResolver.none { return false }
        switch container.biometricGating?.mode {
        case "decisions": return action == "decision"
        case "resurface": return action == "resurface"
        default: return false
        }
    }
}

#if canImport(LocalAuthentication)
/// LocalAuthentication-backed gate. Each call uses a FRESH LAContext: contexts are
/// single-evaluation, so reuse would replay a stale verdict.
///
/// Behaviour: the SDK receives only the OS verdict - whether the device
/// owner confirmed presence - never fingerprint or face data. Hardware that cannot
/// authenticate (no sensor, nothing enrolled) proceeds immediately and UNGATED with the
/// method recording `unavailable:<reason>`; consent capture is never blocked by missing
/// hardware. Cancelling or failing the prompt abandons the gated action (fail-safe: any
/// unexpected error abandons rather than silently proceeding).
public struct SystemBiometricAuthenticator: BiometricAuthenticating {

    public init() {}

    public func authenticate(allowDeviceCredentialFallback: Bool, reason: String) async -> BiometricGateResult {
        let context = LAContext()
        var availabilityError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &availabilityError) else {
            // Biometric lockout can surface here (from canEvaluatePolicy) OR be thrown by
            // evaluatePolicy below - both routes lead to the same idempotent device-credential
            // fallback. Everything else (no sensor, not enrolled, no passcode) proceeds ungated
            // immediately - consent is never blocked by hardware.
            if allowDeviceCredentialFallback,
               (availabilityError as? LAError)?.code == .biometryLockout {
                return await evaluateDeviceCredential(reason: reason)
            }
            return .proceed(method: "unavailable:\(Self.reasonToken(availabilityError))")
        }

        do {
            try await evaluate(context, policy: .deviceOwnerAuthenticationWithBiometrics, reason: reason)
            return .proceed(method: "biometric")
        } catch {
            switch (error as? LAError)?.code {
            case .userCancel, .appCancel, .systemCancel:
                return .abandoned
            case .biometryLockout, .authenticationFailed, .userFallback:
                // biometryLockout thrown here mirrors the canEvaluatePolicy path above - same
                // idempotent device-credential fallback in both cases.
                guard allowDeviceCredentialFallback else { return .abandoned }
                return await evaluateDeviceCredential(reason: reason)
            default:
                // Fail-safe: an unexpected error must never let the gated action through.
                return .abandoned
            }
        }
    }

    /// The fallback leg: .deviceOwnerAuthentication (passcode/credential, with biometrics
    /// still offered by the OS where possible). Success reports "deviceCredential"; any
    /// failure or cancel abandons.
    ///
    /// NOTE: "deviceCredential" records the SDK code path taken, NOT the mechanism the user
    /// ultimately used. The wider .deviceOwnerAuthentication policy may still present Face ID
    /// or Touch ID depending on OS state - mirroring Android's AUTHENTICATION_RESULT_TYPE split
    /// where the result type distinguishes the policy used, not the specific user gesture.
    private func evaluateDeviceCredential(reason: String) async -> BiometricGateResult {
        let context = LAContext() // fresh context: single-evaluation, see type doc
        do {
            try await evaluate(context, policy: .deviceOwnerAuthentication, reason: reason)
            return .proceed(method: "deviceCredential")
        } catch {
            return .abandoned
        }
    }

    /// Continuation wrapper over the callback API (evaluatePolicy's async variant is not
    /// available on every supported OS). Throws the LAError on failure.
    private func evaluate(_ context: LAContext, policy: LAPolicy, reason: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            context.evaluatePolicy(policy, localizedReason: reason) { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? LAError(.authenticationFailed))
                }
            }
        }
    }

    /// Maps a canEvaluatePolicy failure to the `unavailable:<reason>` token. LAError case
    /// names are the token vocabulary (cross-platform note: Android mirrors with its
    /// BiometricManager status names; the server validates only the `unavailable:` prefix).
    private static func reasonToken(_ error: NSError?) -> String {
        switch (error as? LAError)?.code {
        case .biometryNotAvailable: return "biometryNotAvailable"
        case .biometryNotEnrolled: return "biometryNotEnrolled"
        case .biometryLockout: return "biometryLockout"
        case .passcodeNotSet: return "passcodeNotSet"
        default: return "unknown"
        }
    }
}
#endif
