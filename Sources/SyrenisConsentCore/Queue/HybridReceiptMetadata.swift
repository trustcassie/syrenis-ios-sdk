import Foundation

/// Everything needed to build a category receipt AFTER an IAB encode returns.
///
/// A hybrid container is both IAB and category-driven, so one user action produces two things: a TC
/// string from the encoder, and a category receipt that must CARRY that string. The receipt therefore
/// cannot be built up front, and the inputs have to survive process death in the queue.
///
/// **Why this duplicates `BannerSubmissionBuilder`'s inputs.** It mirrors Kotlin's
/// `PendingSubmission.IabSubmission`, whose sixteen `category*` fields this replaces with one named
/// struct. Storing the container instead would let the existing builder be reused verbatim, at
/// roughly 3KB an entry; the flattened form is used so a stuck queue has the same on-disk shape on
/// both platforms. The cost is real and lives here: a change to the
/// receipt shape has to be made in `BannerSubmissionBuilder` AND in `buildReceipt` below, with no
/// compiler error connecting them.
///
/// `interactionType` and `iabReceiptUrl` are deliberately absent: iOS has no IAB audit-receipt
/// path.
public struct HybridReceiptMetadata: Codable, Sendable, Equatable {

    public let submitUrl: String
    public let decisions: [String: Bool]
    public let visitGuid: String
    public let submittedAtIso: String
    public let licenseID: String
    public let resolvedLanguage: String
    public let resolvedGeo: String?
    public let containerId: String
    public let consentStructureGuid: String
    public let consentModel: String
    public let consentLevel: String
    public let configVersion: Int
    public let consentExpiryDays: Int
    public let sdkVersion: String
    /// The authored categories, in sort order, carrying exactly the fields the receipt builder
    /// consumes: ids and NAMES for the vehicle map, keys to look decisions up by, and service ids
    /// and names for a service-level container. Ordered because `orderedNodeIds` is authored order,
    /// not incidental.
    public let vehicles: [HybridVehicle]
    public let submissionMode: String?

    public init(
        submitUrl: String,
        decisions: [String: Bool],
        visitGuid: String,
        submittedAtIso: String,
        licenseID: String,
        resolvedLanguage: String,
        resolvedGeo: String?,
        containerId: String,
        consentStructureGuid: String,
        consentModel: String,
        consentLevel: String,
        configVersion: Int,
        consentExpiryDays: Int,
        sdkVersion: String,
        vehicles: [HybridVehicle],
        submissionMode: String? = nil
    ) {
        self.submitUrl = submitUrl
        self.decisions = decisions
        self.visitGuid = visitGuid
        self.submittedAtIso = submittedAtIso
        self.licenseID = licenseID
        self.resolvedLanguage = resolvedLanguage
        self.resolvedGeo = resolvedGeo
        self.containerId = containerId
        self.consentStructureGuid = consentStructureGuid
        self.consentModel = consentModel
        self.consentLevel = consentLevel
        self.configVersion = configVersion
        self.consentExpiryDays = consentExpiryDays
        self.sdkVersion = sdkVersion
        self.vehicles = vehicles
        self.submissionMode = submissionMode
    }

    /// Flattened form of one authored category: exactly the fields the receipt builder reads, and
    /// no more. `required` is deliberately absent - the builder never consults it, and carrying
    /// unused fields here is how the two copies drift.
    public struct HybridVehicle: Codable, Sendable, Equatable {
        public let categoryId: String
        public let categoryKey: String
        public let categoryName: String
        public let services: [HybridService]

        public init(categoryId: String, categoryKey: String, categoryName: String, services: [HybridService]) {
            self.categoryId = categoryId
            self.categoryKey = categoryKey
            self.categoryName = categoryName
            self.services = services
        }
    }

    /// A service within a category: id for the vehicle key, name for its row.
    public struct HybridService: Codable, Sendable, Equatable {
        public let serviceId: String
        public let name: String

        public init(serviceId: String, name: String) {
            self.serviceId = serviceId
            self.name = name
        }
    }

    /// Capture the metadata from a resolved config at decision time.
    ///
    /// Throws when `licenseID` is missing, matching `BannerSubmissionBuilder`: a receipt with no
    /// licence key is rejected by the server, so failing here surfaces it at the point of the
    /// decision rather than after a process death and a background drain.
    public static func capture(
        config: MobileConfigResponseV1,
        decisions: [String: Bool],
        visitGuid: String,
        submittedAtIso: String,
        sdkVersion: String,
        submissionMode: String? = nil
    ) throws -> HybridReceiptMetadata {
        guard let licenseID = config.licenseID, !licenseID.isEmpty else {
            throw ConsentClient.ClientError.invalidConfig(
                "licenseID (tenant licence key) is required to submit consent"
            )
        }
        let container = config.container
        return HybridReceiptMetadata(
            submitUrl: config.submitUrl,
            decisions: decisions,
            visitGuid: visitGuid,
            submittedAtIso: submittedAtIso,
            licenseID: licenseID,
            resolvedLanguage: config.resolvedLanguage,
            resolvedGeo: config.resolvedGeo,
            containerId: container.containerId,
            consentStructureGuid: container.consentStructureGuid,
            consentModel: container.consentModel,
            consentLevel: container.consentLevel,
            configVersion: container.configVersion,
            consentExpiryDays: container.consentExpiryDays,
            sdkVersion: sdkVersion,
            vehicles: container.categories
                .sorted { $0.sortOrder < $1.sortOrder }
                .map { category in
                    HybridVehicle(
                        categoryId: category.id,
                        categoryKey: category.key,
                        categoryName: category.name,
                        services: category.services.map {
                            HybridService(serviceId: $0.serviceId, name: $0.name)
                        }
                    )
                },
            submissionMode: submissionMode
        )
    }
}
