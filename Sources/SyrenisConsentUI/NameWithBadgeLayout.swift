import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A category name followed by an optional badge: beside the name and centred against it when
/// ``badgeFitsBeside(availableWidth:longestWordWidth:badgeWidth:gap:)``, otherwise left-aligned
/// below it. The badge never shrinks: beside the name it keeps its ideal size and the name absorbs
/// the squeeze by wrapping; below the name it wraps onto further lines only when it is wider than
/// the row.
///
/// A custom layout rather than `ViewThatFits`, which would drop the badge as soon as the name
/// needed a second line.
///
/// Subviews are the name, then the badge. With only the name it is laid out alone.
///
/// The `Layout` conformance is iOS 16+; the fit rule and measurements stay available unconditionally
/// so ``NameWithBadgeStack`` decides identically on iOS 15.
struct NameWithBadgeLayout {
    /// The name's widest word in its rendered font. SwiftUI cannot report this for a `Text`
    /// subview: proposing a near-zero width breaks it per character, not per word.
    let longestWordWidth: CGFloat

    static let sideGap: CGFloat = 8
    static let stackGap: CGFloat = 4

    /// Judged on the name's longest word rather than its full width, so a long name wraps at word
    /// boundaries beside the badge and only a word that could not fit beside it moves the badge.
    static func badgeFitsBeside(
        availableWidth: CGFloat,
        longestWordWidth: CGFloat,
        badgeWidth: CGFloat,
        gap: CGFloat
    ) -> Bool {
        longestWordWidth + gap + badgeWidth <= availableWidth
    }

    /// Below the name a badge that fits is proposed no width at all, so it takes its ideal size:
    /// proposing exactly its measured width could wrap it over a sub-point rounding difference.
    /// A badge wider than the row is offered only the row, so it wraps instead of making the layout
    /// report more width than it was offered, which would push the whole row off-screen.
    static func stackedBadgeProposalWidth(idealWidth: CGFloat, availableWidth: CGFloat) -> CGFloat? {
        idealWidth <= availableWidth ? nil : availableWidth
    }

    /// Width of the widest unbreakable segment of `name` in the `.headline` font at
    /// `dynamicTypeSize` and `legibilityWeight`, which is how the category name renders.
    static func longestWordWidth(
        of name: String,
        dynamicTypeSize: DynamicTypeSize,
        legibilityWeight: LegibilityWeight? = nil
    ) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: headlineFont(dynamicTypeSize, bold: legibilityWeight == .bold),
        ]
        let widest = breakSegments(of: name)
            .map { ($0 as NSString).size(withAttributes: attributes).width }
            .max() ?? 0
        return widest.rounded(.up)
    }

    /// The pieces a line can break between. Each word carries the punctuation that follows it up
    /// to the next word, so "Third-party" gives "Third-" and "party", as the text engine breaks
    /// after a hyphen. Word enumeration also segments scripts written without spaces. The first
    /// segment starts at the beginning of the name, so leading punctuation such as "(" is measured.
    static func breakSegments(of name: String) -> [String] {
        var starts: [String.Index] = []
        name.enumerateSubstrings(in: name.startIndex..<name.endIndex, options: [.byWords, .substringNotRequired]) {
            _, range, _, _ in starts.append(range.lowerBound)
        }
        guard !starts.isEmpty else {
            return name.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        }
        return starts.indices.map { i in
            let end = i + 1 < starts.count ? starts[i + 1] : name.endIndex
            let start = i == 0 ? name.startIndex : starts[i]
            return String(name[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    #if canImport(UIKit)
    private static func headlineFont(_ size: DynamicTypeSize, bold: Bool) -> UIFont {
        UIFont.preferredFont(
            forTextStyle: .headline,
            compatibleWith: UITraitCollection(traitsFrom: [
                UITraitCollection(preferredContentSizeCategory: contentSizeCategory(size)),
                UITraitCollection(legibilityWeight: bold ? .bold : .regular),
            ])
        )
    }

    private static func contentSizeCategory(_ size: DynamicTypeSize) -> UIContentSizeCategory {
        switch size {
        case .xSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .xLarge: return .extraLarge
        case .xxLarge: return .extraExtraLarge
        case .xxxLarge: return .extraExtraExtraLarge
        case .accessibility1: return .accessibilityMedium
        case .accessibility2: return .accessibilityLarge
        case .accessibility3: return .accessibilityExtraLarge
        case .accessibility4: return .accessibilityExtraExtraLarge
        case .accessibility5: return .accessibilityExtraExtraExtraLarge
        @unknown default: return .large
        }
    }
    #else
    // macOS has no Dynamic Type; this branch exists so the package unit-tests on the host.
    private static func headlineFont(_ size: DynamicTypeSize, bold: Bool) -> NSFont {
        let font = NSFont.preferredFont(forTextStyle: .headline)
        return bold ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font
    }
    #endif
}

@available(iOS 16.0, macOS 13.0, *)
extension NameWithBadgeLayout: Layout {
    private struct Arrangement {
        let beside: Bool
        let name: CGSize
        let badge: CGSize
        let badgeProposal: ProposedViewSize
        let size: CGSize
    }

    private func arrange(width: CGFloat?, subviews: Subviews) -> Arrangement {
        let nameView = subviews[0]
        guard subviews.count > 1 else {
            let name = nameView.sizeThatFits(ProposedViewSize(width: width, height: nil))
            return Arrangement(beside: true, name: name, badge: .zero, badgeProposal: .unspecified, size: name)
        }
        let badge = subviews[1].sizeThatFits(.unspecified)
        guard let width, width.isFinite else {
            let name = nameView.sizeThatFits(.unspecified)
            return besideArrangement(name: name, badge: badge)
        }
        if Self.badgeFitsBeside(
            availableWidth: width,
            longestWordWidth: longestWordWidth,
            badgeWidth: badge.width,
            gap: Self.sideGap
        ) {
            let nameWidth = max(0, width - Self.sideGap - badge.width)
            let name = nameView.sizeThatFits(ProposedViewSize(width: nameWidth, height: nil))
            return besideArrangement(name: name, badge: badge)
        }
        let name = nameView.sizeThatFits(ProposedViewSize(width: width, height: nil))
        let badgeProposal = ProposedViewSize(
            width: Self.stackedBadgeProposalWidth(idealWidth: badge.width, availableWidth: width),
            height: nil
        )
        let stackedBadge = subviews[1].sizeThatFits(badgeProposal)
        return Arrangement(
            beside: false,
            name: name,
            badge: stackedBadge,
            badgeProposal: badgeProposal,
            size: CGSize(
                width: min(max(name.width, stackedBadge.width), width),
                height: name.height + Self.stackGap + stackedBadge.height
            )
        )
    }

    private func besideArrangement(name: CGSize, badge: CGSize) -> Arrangement {
        Arrangement(
            beside: true,
            name: name,
            badge: badge,
            badgeProposal: .unspecified,
            size: CGSize(
                width: name.width + Self.sideGap + badge.width,
                height: max(name.height, badge.height)
            )
        )
    }

    private func nameOrigin(_ arrangement: Arrangement, in bounds: CGRect) -> CGPoint {
        let y = arrangement.beside ? (bounds.height - arrangement.name.height) / 2 : 0
        return CGPoint(x: bounds.minX, y: bounds.minY + y)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        return arrange(width: proposal.width, subviews: subviews).size
    }

    // Placement and the guide re-derive the arrangement from the proposal, not from `bounds`:
    // bounds is the size this layout reported, which can be narrower than the measured longest
    // word plus the badge, and re-judging the fit against it could flip the arrangement.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let arrangement = arrange(width: proposal.width, subviews: subviews)
        subviews[0].place(
            at: nameOrigin(arrangement, in: bounds),
            proposal: ProposedViewSize(arrangement.name)
        )
        guard subviews.count > 1 else { return }
        let badgeOrigin = arrangement.beside
            ? CGPoint(
                x: bounds.minX + arrangement.name.width + Self.sideGap,
                y: bounds.minY + (bounds.height - arrangement.badge.height) / 2
            )
            : CGPoint(x: bounds.minX, y: bounds.minY + arrangement.name.height + Self.stackGap)
        subviews[1].place(at: badgeOrigin, proposal: arrangement.badgeProposal)
    }

    /// Forwards the name's `.categoryTitle` guide, offset to where the name is placed, so the
    /// chevron and toggle beside this layout keep lining up with the name in either arrangement.
    func explicitAlignment(
        of guide: VerticalAlignment,
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGFloat? {
        guard guide == .categoryTitle, !subviews.isEmpty else { return nil }
        let arrangement = arrange(width: proposal.width, subviews: subviews)
        guard let nameGuide = subviews[0].dimensions(in: ProposedViewSize(arrangement.name))[explicit: guide] else {
            return nil
        }
        return nameOrigin(arrangement, in: bounds).y + nameGuide
    }
}

/// iOS 15 rendering of ``NameWithBadgeLayout``, built from stacks because `Layout` is iOS 16+.
///
/// It applies the same fit rule from two measurements, each taken from a view whose size does not
/// depend on the result: the row width from a frame that reports exactly its proposed width, never
/// its content's, and the badge's single-line width from a hidden, fixed-size copy.
///
/// Unlike the layout, it needs a render pass to measure: the first pass puts the badge beside the
/// name, and a row that cannot fit it then flips to stacked once the measurements arrive.
struct NameWithBadgeStack<Name: View, Badge: View>: View {
    let longestWordWidth: CGFloat
    let name: Name
    let badge: Badge?

    @State private var availableWidth: CGFloat?
    @State private var badgeWidth: CGFloat?

    var body: some View {
        arrangement
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: AvailableWidthKey.self, value: proxy.size.width)
                }
            )
            .background(alignment: .topLeading) {
                if let badge {
                    badge
                        .fixedSize()
                        .background(
                            GeometryReader { proxy in
                                Color.clear.preference(key: BadgeWidthKey.self, value: proxy.size.width)
                            }
                        )
                        .hidden()
                        .accessibilityHidden(true)
                }
            }
            .onPreferenceChange(AvailableWidthKey.self) { availableWidth = $0 }
            .onPreferenceChange(BadgeWidthKey.self) { badgeWidth = $0 }
    }

    @ViewBuilder
    private var arrangement: some View {
        if let badge, let availableWidth, let badgeWidth,
           !NameWithBadgeLayout.badgeFitsBeside(
               availableWidth: availableWidth,
               longestWordWidth: longestWordWidth,
               badgeWidth: badgeWidth,
               gap: NameWithBadgeLayout.sideGap
           ) {
            VStack(alignment: .leading, spacing: NameWithBadgeLayout.stackGap) {
                name
                // A badge wider than the row takes the row width the stack offers it and wraps.
                if NameWithBadgeLayout.stackedBadgeProposalWidth(
                    idealWidth: badgeWidth,
                    availableWidth: availableWidth
                ) == nil {
                    badge.fixedSize()
                } else {
                    badge
                }
            }
        } else {
            HStack(alignment: .center, spacing: NameWithBadgeLayout.sideGap) {
                name
                if let badge { badge.fixedSize() }
            }
        }
    }
}

private struct AvailableWidthKey: PreferenceKey {
    static var defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

private struct BadgeWidthKey: PreferenceKey {
    static var defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}
