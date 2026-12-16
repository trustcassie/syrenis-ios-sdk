import SwiftUI
import SyrenisConsentCore

/// The IAB TCF disclosure and consent sections, without any surrounding chrome.
///
/// Rendered by `ConsentSheet` below the category toggles, where Kotlin's layer 2 draws IAB
/// purposes and vendors.
///
/// Vendors render INLINE here, in their own sections at the end. There is no separate vendor
/// screen: a partner list behind a link is a second layer the user has to discover.
///
/// Renders `Section`s, so it must be placed inside a `List`. It owns the illustration-expansion
/// state, because that is presentation-only and belongs with the rows that use it - not in
/// `IabUiState`, which is the recorded decision.
struct IabDisclosureSections: View {

    let iab: IabConfig
    @ObservedObject var state: IabUiState
    let copy: UiCopy
    let palette: ThemePalette

    /// Which purposes/special features have their illustrations expanded. Per-section id
    /// namespaces, so purpose 1 and special feature 1 expand independently.
    @State private var expandedPurposeIllustrations: Set<Int> = []
    @State private var expandedLegIntPurposeIllustrations: Set<Int> = []
    @State private var expandedSfIllustrations: Set<Int> = []

    private var sortedPurposes: [IabPurpose] { iab.gvl.purposes.values.sorted { $0.id < $1.id } }
    private var sortedSpecialFeatures: [IabPurpose] { iab.gvl.specialFeatures.values.sorted { $0.id < $1.id } }
    private var sortedFeatures: [IabPurpose] { iab.gvl.features.values.sorted { $0.id < $1.id } }
    private var sortedSpecialPurposes: [IabPurpose] { iab.gvl.specialPurposes.values.sorted { $0.id < $1.id } }

    /// Purposes for which TCF v2.2 permits legitimate interest (never 1 or 3-6).
    private var legIntPurposes: [IabPurpose] {
        sortedPurposes.filter { IabPolicy.isLegitimateInterestPermissible(purposeId: $0.id) }
    }

    private var sortedVendors: [IabVendor] { iab.gvl.vendors.values.sorted { $0.id < $1.id } }

    /// Vendors the user can CONSENT to: those declaring at least one consent-based purpose. A
    /// vendor that operates only under legitimate interest has no consent to give, so listing it
    /// here would offer a control that means nothing. Matches Kotlin's `vendorsWithConsent` filter.
    private var consentVendors: [IabVendor] {
        sortedVendors.filter { !$0.purposes.isEmpty || !$0.specialPurposes.isEmpty }
    }

    /// Vendors declaring at least one legitimate-interest purpose. Kotlin's `vendorsWithLegInt`.
    private var legIntVendors: [IabVendor] {
        sortedVendors.filter { !$0.legIntPurposes.isEmpty }
    }

    /// Google ATPs: served alongside the GVL, listed after the IAB vendors, and only when the
    /// container actually serves any.
    private var sortedAtpProviders: [GoogleAtpProvider] {
        iab.googleAtpProviders.values.sorted { $0.id < $1.id }
    }

    var body: some View {
            Section {
                ForEach(sortedPurposes, id: \.id) { purpose in
                    purposeRow(purpose)
                }
            } header: {
                sectionHeader(served(iab.purposes?.title) ?? copy.text(.iabPcPurposesHeader))
            }

            // Legitimate interest is a SEPARATE legal basis from consent, so it gets its own
            // section rather than a second toggle inside each purpose row (matching
            // the Kotlin sheet). Presenting the two bases together would invite reading the LI
            // toggle as a sub-setting of the consent toggle above it, which is not what it means.
            //
            // Only purposes where v2.2 permits LI appear here at all - never 1 or 3-6.
            if !legIntPurposes.isEmpty {
                Section {
                    ForEach(legIntPurposes, id: \.id) { purpose in
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle(purpose.name, isOn: Binding(
                                get: { state.isPurposeLegInt(purpose.id) },
                                set: { state.setPurposeLegInt(purpose.id, $0) }
                            ))
                            .accessibilityIdentifier("iab-purpose-li-\(purpose.id)")
                            .syrenisSwitch(palette)
                            // .combine, not ConsentSheet's Toggle("") + .accessibilityLabel idiom:
                            // this row has nowhere else to show the name, so the toggle's title
                            // must stay visible. .combine merges that visible title and the switch
                            // (which SyrenisSwitchStyle renders as a separate child) into the one
                            // labelled element VoiceOver reads, without hiding the text.
                            .accessibilityElement(children: .combine)

                            Text(purpose.description).font(.caption).foregroundColor(palette.text)

                            let legIntCount = IabPolicy.legIntVendorCount(seeking: purpose.id, in: iab.gvl)
                            Text(copy.text(.iabPcVendorCountLegInt, ["count": String(legIntCount)]))
                                .font(.caption2)
                                .foregroundColor(palette.text)
                                .accessibilityIdentifier("iab-purpose-li-counts-\(purpose.id)")

                            illustrationsDisclosure(
                                purpose.illustrations,
                                itemName: purpose.name,
                                isExpanded: expandedLegIntPurposeIllustrations.contains(purpose.id),
                                toggleIdentifier: "iab-purpose-li-illustrations-toggle-\(purpose.id)",
                                contentIdentifier: "iab-purpose-li-illustrations-\(purpose.id)",
                                onToggle: { toggle(purpose.id, in: &expandedLegIntPurposeIllustrations) }
                            )
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("iab-purpose-li-row-\(purpose.id)")
                    }
                } header: {
                    sectionHeader(copy.text(.iabPcLegIntPurposesHeader))
                }
            }

            // Features and special purposes are DISCLOSURE-ONLY under TCF v2.2: neither is
            // consentable, so these sections carry no toggles. They exist because the user has to
            // be told about them, which is also why they render whenever the GVL declares any.
            if !sortedFeatures.isEmpty {
                Section {
                    ForEach(sortedFeatures, id: \.id) { feature in
                        disclosureOnlyRow(feature, identifier: "iab-feature")
                    }
                } header: {
                    sectionHeader(served(iab.features?.title) ?? copy.text(.iabPcFeaturesHeader))
                }
            }

            if !sortedSpecialFeatures.isEmpty {
                Section {
                    ForEach(sortedSpecialFeatures, id: \.id) { feature in
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle(feature.name, isOn: Binding(
                                get: { state.isSpecialFeatureOptedIn(feature.id) },
                                set: { state.setSpecialFeature(feature.id, $0) }
                            ))
                            .accessibilityIdentifier("iab-special-feature-\(feature.id)")
                            .syrenisSwitch(palette)
                            Text(feature.description).font(.caption).foregroundColor(palette.text)

                            // GVL v3 special features may carry illustrations too.
                            illustrationsDisclosure(
                                feature.illustrations,
                                itemName: feature.name,
                                isExpanded: expandedSfIllustrations.contains(feature.id),
                                toggleIdentifier: "iab-sf-illustrations-toggle-\(feature.id)",
                                contentIdentifier: "iab-sf-illustrations-\(feature.id)",
                                onToggle: { toggle(feature.id, in: &expandedSfIllustrations) }
                            )
                        }
                        .accessibilityElement(children: .contain)
                    }
                } header: {
                    sectionHeader(served(iab.specialFeatures?.title) ?? copy.text(.iabPcSpecialFeaturesHeader))
                }
            }

            if !sortedSpecialPurposes.isEmpty {
                Section {
                    ForEach(sortedSpecialPurposes, id: \.id) { purpose in
                        disclosureOnlyRow(purpose, identifier: "iab-special-purpose")
                    }
                } header: {
                    sectionHeader(served(iab.specialPurposes?.title) ?? copy.text(.iabPcSpecialPurposesHeader))
                }
            }

            if !consentVendors.isEmpty {
                Section {
                    ForEach(consentVendors, id: \.id) { vendor in
                        vendorRow(vendor)
                    }
                } header: {
                    sectionHeader(served(iab.vendors?.title) ?? copy.text(.iabPcVendorsHeader))
                }
            }

            // Legitimate interest gets its own vendor section rather than a second toggle tucked
            // inside each vendor row: it is a separate legal basis, and only vendors that actually
            // DECLARE an LI purpose appear, so the list is not padded with vendors the choice
            // cannot apply to.
            if !legIntVendors.isEmpty {
                Section {
                    ForEach(legIntVendors, id: \.id) { vendor in
                        vendorLegIntRow(vendor)
                    }
                } header: {
                    sectionHeader(copy.text(.iabPcVendorsLegIntHeader))
                }
            }

            if !sortedAtpProviders.isEmpty {
                Section {
                    ForEach(sortedAtpProviders, id: \.id) { provider in
                        atpRow(provider)
                    }
                } header: {
                    sectionHeader(copy.text(.vendorListGoogleAtpHeader))
                }
            }
    }

    /// An IAB section heading.
    ///
    /// A `List`'s default section header is small, grey and uppercased by the list style, which
    /// reads as disabled next to the rows it introduces. So it takes the container's `text` token
    /// and a weight one step above the row titles below it - `headline` over the rows' `body` -
    /// mirroring Kotlin's `titleMedium` + `Bold` over `titleSmall`. `textCase(nil)` is what stops
    /// the list style uppercasing an authored title the tenant wrote in sentence case.
    @ViewBuilder
    private func served(_ title: String?) -> String? {
        guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return title
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundColor(palette.text)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }

    /// A name-and-description row for a GVL item the user cannot consent to. Deliberately has no
    /// Toggle: offering one for a feature or special purpose would imply a choice that does not
    /// exist under TCF v2.2.
    @ViewBuilder
    private func disclosureOnlyRow(_ item: IabPurpose, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.name).font(.body)
            Text(item.description).font(.caption).foregroundColor(palette.text)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("\(identifier)-\(item.id)")
    }

    @ViewBuilder
    private func purposeRow(_ purpose: IabPurpose) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(purpose.name, isOn: Binding(
                get: { state.isPurposeConsented(purpose.id) },
                set: { state.setPurposeConsent(purpose.id, $0) }
            ))
            .accessibilityIdentifier("iab-purpose-\(purpose.id)")
            .syrenisSwitch(palette)

            Text(purpose.description).font(.caption).foregroundColor(palette.text)

            // Per-purpose vendor counts on the second layer.
            let consentCount = IabPolicy.vendorCount(seeking: purpose.id, in: iab.gvl)
            let legIntCount = IabPolicy.legIntVendorCount(seeking: purpose.id, in: iab.gvl)
            Text(copy.text(.iabPcVendorCountConsent, ["count": String(consentCount)])
                + (legIntCount > 0 ? "; " + copy.text(.iabPcVendorCountLegInt, ["count": String(legIntCount)]) : ""))
                .font(.caption2)
                .foregroundColor(palette.text)
                .accessibilityIdentifier("iab-purpose-counts-\(purpose.id)")

            // Purpose illustrations accessible from the second layer via a
            // collapsed-by-default disclosure.
            illustrationsDisclosure(
                purpose.illustrations,
                itemName: purpose.name,
                isExpanded: expandedPurposeIllustrations.contains(purpose.id),
                toggleIdentifier: "iab-purpose-illustrations-toggle-\(purpose.id)",
                contentIdentifier: "iab-purpose-illustrations-\(purpose.id)",
                onToggle: { toggle(purpose.id, in: &expandedPurposeIllustrations) }
            )

        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("iab-purpose-row-\(purpose.id)")
    }

    /// A vendor's consent row: the toggle, the purposes it declares, and its TCF disclosures.
    @ViewBuilder
    private func vendorRow(_ vendor: IabVendor) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(vendor.name, isOn: Binding(
                get: { state.isVendorConsented(vendor.id) },
                set: { state.setVendorConsent(vendor.id, $0) }
            ))
            .accessibilityIdentifier("iab-vendor-\(vendor.id)")
            .syrenisSwitch(palette)

            if !vendor.purposes.isEmpty {
                Text(copy.text(.vendorListConsentPurposes,
                               ["list": vendor.purposes.map(String.init).joined(separator: ", ")]))
                    .font(.caption2).foregroundColor(palette.text)
            }
            vendorDisclosures(vendor)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("iab-vendor-row-\(vendor.id)")
    }

    /// A vendor's legitimate-interest row: the LI toggle and the purposes it covers. Separate from
    /// `vendorRow` so the two legal bases are never presented as one control stacked on another.
    @ViewBuilder
    private func vendorLegIntRow(_ vendor: IabVendor) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(vendor.name, isOn: Binding(
                get: { state.isVendorLegInt(vendor.id) },
                set: { state.setVendorLegInt(vendor.id, $0) }
            ))
            .accessibilityIdentifier("iab-vendor-li-\(vendor.id)")
            .syrenisSwitch(palette)
            // .combine over ConsentSheet's Toggle("") + .accessibilityLabel idiom: same reasoning
            // as the purpose LI toggle above - the title has to stay visible, so this merges it
            // with the switch rather than hiding it behind an external label.
            .accessibilityElement(children: .combine)

            Text(copy.text(.vendorListLegIntPurposes,
                           ["list": vendor.legIntPurposes.map(String.init).joined(separator: ", ")]))
                .font(.caption2)
                .foregroundColor(palette.text)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("iab-vendor-li-row-\(vendor.id)")
    }

    /// A Google ATP row: the provider name with a single consent toggle. ATPs carry one
    /// consent axis only (no legitimate interest - the AC string has no LI concept), driven by
    /// the idempotent setAtpConsent value setter, never a blind toggle.
    @ViewBuilder
    private func atpRow(_ provider: GoogleAtpProvider) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(provider.name, isOn: Binding(
                get: { state.isAtpConsented(provider.id) },
                set: { state.setAtpConsent(provider.id, $0) }
            ))
            .accessibilityIdentifier("iab-atp-toggle-\(provider.id)")
            .syrenisSwitch(palette)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("iab-atp-row-\(provider.id)")
    }

    /// TCF v2.2 per-vendor disclosures: retention, declared data categories (names resolved from
    /// the GVL), and the privacy / LI-claim / storage links. Absent fields are simply not shown.
    /// Link URLs render as tappable Links.
    @ViewBuilder
    private func vendorDisclosures(_ vendor: IabVendor) -> some View {
        if let days = vendor.stdRetention {
            Text(copy.text(.vendorListDataRetention, ["days": String(days)]))
                .font(.caption2).foregroundColor(palette.text)
                .accessibilityIdentifier("iab-vendor-retention-\(vendor.id)")
        }
        let names = vendor.dataDeclaration.compactMap { iab.gvl.dataCategories[String($0)]?.name }
        if !names.isEmpty {
            Text(copy.text(.vendorListDataCollected, ["categories": names.joined(separator: ", ")]))
                .font(.caption2).foregroundColor(palette.text)
                .accessibilityIdentifier("iab-vendor-datacategories-\(vendor.id)")
        }
        // Scheme allowlist: GVL URLs are vendor-supplied, so a link is only
        // rendered when its scheme is http/https (see DisclosureUrlPolicy). A custom-scheme deep
        // link or file:// URL is dropped here rather than handed to the system opener.
        if let url = DisclosureUrlPolicy.openableUrl(vendor.policyUrl) {
            Link(copy.text(.vendorListPrivacyPolicy), destination: url)
                .font(.caption2)
                .tint(palette.primary)
                .accessibilityIdentifier("iab-vendor-privacy-\(vendor.id)")
        }
        if let url = DisclosureUrlPolicy.openableUrl(vendor.legitimateInterestUrl) {
            Link(copy.text(.vendorListLegIntClaim), destination: url)
                .font(.caption2)
                .tint(palette.primary)
                .accessibilityIdentifier("iab-vendor-liclaim-\(vendor.id)")
        }
        if let url = DisclosureUrlPolicy.openableUrl(vendor.deviceStorageDisclosureUrl) {
            Link(copy.text(.vendorListStorageDisclosure), destination: url)
                .font(.caption2)
                .tint(palette.primary)
                .accessibilityIdentifier("iab-vendor-storage-\(vendor.id)")
        }
    }

    /// An expandable "Examples" disclosure for a purpose's (or special feature's) GVL v3
    /// illustrations. Collapsed by default; the button toggles visibility of the illustration
    /// sentences. Renders nothing when the GVL carries no illustrations for the item.
    @ViewBuilder
    private func illustrationsDisclosure(
        _ illustrations: [String],
        itemName: String,
        isExpanded: Bool,
        toggleIdentifier: String,
        contentIdentifier: String,
        onToggle: @escaping () -> Void
    ) -> some View {
        if !illustrations.isEmpty {
            Button {
                onToggle()
            } label: {
                HStack(spacing: 4) {
                    Text(copy.text(.iabPcIllustrationsLabel)).font(.caption)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .accessibilityHidden(true)
                }
                // Label and chevron both take the container's primary rather than the system
                // accent. The raw token, as authored: see ThemePalette on why no contrast floor
                // is applied.
                .foregroundColor(palette.primary)
                .padding(.leading, 12)
                .padding(.vertical, 8)
            }
            // Borderless keeps the tap scoped to the disclosure, not the whole List row.
            .buttonStyle(.borderless)
            .accessibilityIdentifier(toggleIdentifier)
            // Contextual label: every purpose row carries one of these buttons, and without the
            // item name VoiceOver announces them all identically in linear navigation.
            .accessibilityLabel(Text("\(itemName) \(copy.text(.iabPcIllustrationsLabel))"))
            .accessibilityValue(isExpanded ? "expanded" : "collapsed")

            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(illustrations.enumerated()), id: \.offset) { _, illustration in
                        Text(illustration).font(.caption).foregroundColor(palette.text)
                    }
                }
                .padding(.bottom, 12)
                .accessibilityIdentifier(contentIdentifier)
            }
        }
    }

    private func toggle(_ id: Int, in set: inout Set<Int>) {
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
    }
}
