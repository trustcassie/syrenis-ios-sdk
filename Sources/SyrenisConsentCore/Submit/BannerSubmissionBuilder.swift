import Foundation

/// Builds a BannerSubmission from a loaded config and a user decision map.
///
/// The resulting value matches the BannerSubmission wire shape (the same
/// contract as the web banner).
enum BannerSubmissionBuilder {

    /// Shared ISO8601 formatter: allocated once, not per build() call.
    ///
    /// EMITS without fractional seconds, deliberately - this is what stamps `submittedAt` and
    /// `expiresAt` on the wire. Do not add `.withFractionalSeconds` here; it would change every
    /// receipt we send.
    private static let formatter = ISO8601DateFormatter()

    /// Parses an incoming `capturedAt`, which is a different problem from emitting one.
    ///
    /// `CapturedAtValidator` accepts 1-7 fractional digits, but `formatter` above cannot parse
    /// them: `ISO8601DateFormatter` only reads fractional seconds when `.withFractionalSeconds`
    /// is set, and once set it then refuses strings WITHOUT them. Neither option alone covers
    /// what the validator lets through, so both are kept and tried in turn.
    ///
    /// Without it, a validator-accepted `capturedAt` with fractional seconds would parse to nil,
    /// and the hybrid receipt would carry no `expiresAt` where the `build(config:)` twin, which
    /// formats from a `Date` rather than parsing a string, carries one.
    private static let fractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// Date from a validator-accepted `capturedAt`, with or without fractional seconds.
    private static func parseCapturedAt(_ iso: String) -> Date? {
        formatter.date(from: iso) ?? fractionalFormatter.date(from: iso)
    }

    /// The consent level value that identifies a service-level container.
    private static let consentLevelServices = "services"

    /// Build a BannerSubmission ready for JSON encoding and POST.
    ///
    /// - Parameters:
    ///   - config: The loaded container config.
    ///   - decisions: User's grant/withdraw decisions, keyed by category key.
    ///   - visitGUID: A fresh UUID string for this submission session.
    ///   - now: The current time (injectable for deterministic testing).
    ///   - iabTcString: The IAB TCF TC string, or nil when IAB is inactive.
    /// - Throws: `ConsentClient.ClientError.invalidConfig` when `config.licenseID` is nil or empty.
    static func build(
        config: MobileConfigResponseV1,
        decisions: [String: Bool],
        visitGUID: String,
        now: Date,
        iabTcString: String?,
        submissionMode: String? = nil
    ) throws -> BannerSubmission {
        guard let licenseID = config.licenseID, !licenseID.isEmpty else {
            throw ConsentClient.ClientError.invalidConfig("licenseID (tenant licence key) is required to submit consent")
        }

        let container = config.container

        let submittedAt = formatter.string(from: now)
        let expiresAt: String? = container.consentExpiryDays > 0
            ? formatter.string(from: now.addingTimeInterval(TimeInterval(container.consentExpiryDays) * 86_400))
            : nil

        let orderedNodeIds = buildOrderedNodeIds(container: container)
        let vehicles = buildVehicles(container: container, decisions: decisions)

        return BannerSubmission(
            licenseID: licenseID,
            visitGUID: visitGUID,
            websiteURL: nil,
            referrer: nil,
            structureId: container.consentStructureGuid,
            structureVersion: container.configVersion,
            orderedNodeIds: orderedNodeIds,
            timing: BannerTiming(submittedAt: submittedAt, expiresAt: expiresAt),
            consent: BannerConsent(vehicles: vehicles, iabTcString: iabTcString),
            metadata: BannerMetadata(
                mode: container.consentModel,
                level: container.consentLevel,
                containerId: container.containerId,
                gpcSignal: nil,
                profile: nil,
                languageCode: config.resolvedLanguage,
                submissionMode: submissionMode
            ),
            userAgent: nil,
            geoLocation: config.resolvedGeo,
            source: "mobile-sdk",
            platform: "ios",
            sdkVersion: SdkInfo.sdkVersion,
            appId: Bundle.main.bundleIdentifier ?? ""
        )
    }

    /// Build a BannerSubmission from captured hybrid metadata plus the TC string the encoder
    /// returned.
    ///
    /// The twin of `build(config:...)` for the case where the receipt cannot be built at decision
    /// time, because the TC string it must carry does not exist until the IAB encode returns. It
    /// produces the same wire shape from a flattened snapshot instead of a live config.
    ///
    /// **These two builders must stay in step.** Any field added to the submission has to be added
    /// here and to `HybridReceiptMetadata`, and the compiler will not say so.
    ///
    /// - Parameter iabTcString: the encoded TC string, or nil when the encode was permanently
    ///   rejected. A nil string still submits the receipt: the category decision was real and the
    ///   user made it, so losing the audit record because the IAB half failed would be worse than
    ///   submitting it without the string.
    static func build(
        metadata: HybridReceiptMetadata,
        iabTcString: String?
    ) -> BannerSubmission {
        let submittedAtDate = parseCapturedAt(metadata.submittedAtIso)
        let expiresAt: String? = {
            guard metadata.consentExpiryDays > 0, let submittedAtDate else { return nil }
            return formatter.string(
                from: submittedAtDate.addingTimeInterval(TimeInterval(metadata.consentExpiryDays) * 86_400)
            )
        }()

        let isServiceLevel = metadata.consentLevel == consentLevelServices
        let orderedNodeIds: [String] = isServiceLevel
            ? metadata.vehicles.flatMap { $0.services.map(\.serviceId) }
            : metadata.vehicles.map(\.categoryId)

        var vehicles: [String: ConsentVehicle] = [:]
        for vehicle in metadata.vehicles {
            let granted = metadata.decisions[vehicle.categoryKey] ?? false
            if isServiceLevel {
                for service in vehicle.services {
                    vehicles[service.serviceId] = ConsentVehicle(
                        name: service.name,
                        type: "service",
                        granted: granted,
                        categoryGuid: vehicle.categoryId
                    )
                }
            } else {
                vehicles[vehicle.categoryId] = ConsentVehicle(
                    name: vehicle.categoryName,
                    type: "category",
                    granted: granted,
                    categoryGuid: vehicle.categoryId
                )
            }
        }

        return BannerSubmission(
            licenseID: metadata.licenseID,
            visitGUID: metadata.visitGuid,
            websiteURL: nil,
            referrer: nil,
            structureId: metadata.consentStructureGuid,
            structureVersion: metadata.configVersion,
            orderedNodeIds: orderedNodeIds,
            timing: BannerTiming(submittedAt: metadata.submittedAtIso, expiresAt: expiresAt),
            consent: BannerConsent(vehicles: vehicles, iabTcString: iabTcString),
            metadata: BannerMetadata(
                mode: metadata.consentModel,
                level: metadata.consentLevel,
                containerId: metadata.containerId,
                gpcSignal: nil,
                profile: nil,
                languageCode: metadata.resolvedLanguage,
                submissionMode: metadata.submissionMode
            ),
            userAgent: nil,
            geoLocation: metadata.resolvedGeo,
            source: "mobile-sdk",
            platform: "ios",
            sdkVersion: metadata.sdkVersion,
            appId: Bundle.main.bundleIdentifier ?? ""
        )
    }

    // MARK: - Private helpers

    /// Derive orderedNodeIds from the container's category array, sorted by sortOrder.
    ///
    /// For service-level containers: flatten service IDs from each category (sorted by sortOrder).
    /// For category-level containers: the category IDs sorted by sortOrder.
    private static func buildOrderedNodeIds(container: MobileConsentContainer) -> [String] {
        let sorted = container.categories.sorted { $0.sortOrder < $1.sortOrder }
        if container.consentLevel == consentLevelServices {
            return sorted.flatMap { $0.services.map { $0.serviceId } }
        }
        return sorted.map { $0.id }
    }

    /// Build the consent vehicle map.
    ///
    /// Vehicles are keyed by node ID - the same identifier `orderedNodeIds` carries - because the
    /// server looks each `orderedNodeIds` entry up directly in this map. The vehicles key set must therefore equal the `orderedNodeIds` set.
    ///
    /// For category-level containers: one vehicle per category, keyed by category ID. The granted
    /// flag is looked up from `decisions` by category key.
    /// For service-level containers: one vehicle per service, keyed by serviceId; the granted
    /// flag derives from the parent category's key decision.
    private static func buildVehicles(
        container: MobileConsentContainer,
        decisions: [String: Bool]
    ) -> [String: ConsentVehicle] {
        var vehicles: [String: ConsentVehicle] = [:]

        if container.consentLevel == consentLevelServices {
            for category in container.categories {
                let granted = decisions[category.key] ?? false
                for service in category.services {
                    vehicles[service.serviceId] = ConsentVehicle(
                        name: service.name,
                        type: "service",
                        granted: granted,
                        categoryGuid: category.id
                    )
                }
            }
        } else {
            for category in container.categories {
                vehicles[category.id] = ConsentVehicle(
                    name: category.name,
                    type: "category",
                    granted: decisions[category.key] ?? false,
                    categoryGuid: category.id
                )
            }
        }

        return vehicles
    }
}
