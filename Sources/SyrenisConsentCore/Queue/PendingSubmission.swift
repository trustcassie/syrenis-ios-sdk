import Foundation

/// A submission waiting to be sent.
///
/// Three kinds, matching what iOS actually has to retry:
///
///  - `categoryReceipt`: a fully-built `BannerSubmission` JSON ready to POST. The decision is
///    already persisted before enqueueing; this is purely the audit receipt for the server.
///  - `iabEncode`: an IAB TCF encode request that must POST to the encode endpoint and write the
///    `IABTCF_*` keys on success.
///  - `gppEncode`: a GPP encode request that must POST and write the `IABGPP_*` /
///    `IABUSPrivacy_*` keys on success.
///
///  - `hybridIabThenReceipt`: an IAB encode for a container that is BOTH IAB and category-driven.
///    One user action, two outputs: the encode produces a TC string, and the category receipt must
///    carry it. So the receipt cannot exist until the encode returns, and this kind carries the
///    metadata needed to build it afterwards.
///
/// Android has a further kind, `IabReceiptSubmission`, for IAB audit receipts. iOS has no IAB
/// audit-receipt path, so it has no such kind.
///
/// **Persistence shape.** Encoded with an explicit `kind` discriminator rather than relying on
/// Swift's synthesised enum coding. The queue survives app launches, so its on-disk form is a
/// compatibility surface: a synthesised shape would silently change if a case were renamed or
/// reordered, orphaning whatever is already queued on a user's device. An explicit discriminator
/// also makes a stored queue readable when debugging, and lets an unknown kind be dropped
/// deliberately instead of failing the whole queue decode.
///
/// `init(from:)` below still THROWS on an unknown `kind`, having no way to represent one. The
/// dropping happens a level up, in `UserDefaultsSubmissionQueue.LenientEntry`, which decodes each
/// entry independently and skips the ones this build cannot understand.
public enum PendingSubmission: Sendable, Equatable {
    case categoryReceipt(submitUrl: String, receiptJson: String)
    case iabEncode(encodeUrl: String, requestJson: String)
    case gppEncode(encodeUrl: String, requestJson: String)
    case hybridIabThenReceipt(encodeUrl: String, requestJson: String, receipt: HybridReceiptMetadata)

    /// Stable on-disk discriminator. Never renumber or rename these: a stored queue written by an
    /// older build must still decode.
    private enum Kind: String, Codable {
        case categoryReceipt
        case iabEncode
        case gppEncode
        case hybridIabThenReceipt
    }

    private enum CodingKeys: String, CodingKey {
        case kind, url, json, receipt
    }

    /// The destination URL, whatever the kind. Used for logging and by the handlers.
    public var url: String {
        switch self {
        case .categoryReceipt(let url, _), .iabEncode(let url, _), .gppEncode(let url, _):
            return url
        case .hybridIabThenReceipt(let url, _, _):
            return url
        }
    }

    /// The request body, whatever the kind.
    public var json: String {
        switch self {
        case .categoryReceipt(_, let json), .iabEncode(_, let json), .gppEncode(_, let json):
            return json
        case .hybridIabThenReceipt(_, let json, _):
            return json
        }
    }

    /// Short label for log lines. Never include the body: a receipt carries the decision map.
    public var kindLabel: String {
        switch self {
        case .categoryReceipt: return "categoryReceipt"
        case .iabEncode: return "iabEncode"
        case .gppEncode: return "gppEncode"
        case .hybridIabThenReceipt: return "hybridIabThenReceipt"
        }
    }
}

extension PendingSubmission: Codable {

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .categoryReceipt(let url, let json):
            try c.encode(Kind.categoryReceipt, forKey: .kind)
            try c.encode(url, forKey: .url)
            try c.encode(json, forKey: .json)
        case .iabEncode(let url, let json):
            try c.encode(Kind.iabEncode, forKey: .kind)
            try c.encode(url, forKey: .url)
            try c.encode(json, forKey: .json)
        case .gppEncode(let url, let json):
            try c.encode(Kind.gppEncode, forKey: .kind)
            try c.encode(url, forKey: .url)
            try c.encode(json, forKey: .json)
        case .hybridIabThenReceipt(let url, let json, let receipt):
            try c.encode(Kind.hybridIabThenReceipt, forKey: .kind)
            try c.encode(url, forKey: .url)
            try c.encode(json, forKey: .json)
            try c.encode(receipt, forKey: .receipt)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let url = try c.decode(String.self, forKey: .url)
        let json = try c.decode(String.self, forKey: .json)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .categoryReceipt: self = .categoryReceipt(submitUrl: url, receiptJson: json)
        case .iabEncode: self = .iabEncode(encodeUrl: url, requestJson: json)
        case .gppEncode: self = .gppEncode(encodeUrl: url, requestJson: json)
        case .hybridIabThenReceipt:
            self = .hybridIabThenReceipt(
                encodeUrl: url,
                requestJson: json,
                receipt: try c.decode(HybridReceiptMetadata.self, forKey: .receipt)
            )
        }
    }
}
