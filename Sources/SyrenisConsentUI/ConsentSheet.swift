import SwiftUI
import SyrenisConsentCore

/// The themed consent sheet: the iOS counterpart of the Android ConsentSheet composable.
///
/// Renders the categories (and, in service mode, their services) with toggles pre-filled by
/// ConsentSheetState from the authored defaults, plus the three standard actions. The host owns
/// the state object (`@StateObject`) and supplies `onSubmit`, which receives the point-in-time
/// decisions map ready to record.
public struct ConsentSheet: View {

    @ObservedObject private var state: ConsentSheetState
    private let palette: ThemePalette
    private let onSubmit: ([String: Bool], String?) -> Void
    private let onAcknowledge: () -> Void

    /// Dismissal without a decision. Nil when the host does not allow it, which is what suppresses
    /// the close control entirely.
    private let onDismiss: (() -> Void)?

    /// Whether to offer a close affordance: the authored surface has to permit it AND the host has
    /// to have supplied a dismissal path.
    ///
    /// `forceInteraction` is checked per layer here, not left to the host withholding `onDismiss`.
    /// The host's flag is resolved from the BANNER (`Phase.requiresInteraction`), so a container
    /// with `banner.showClose: true` and `preferenceCenter.forceInteraction: true` supplies a
    /// dismissal path, and without this check layer 2 would offer a close control the tenant has
    /// forbidden. The Android SDK does the same per-layer check.
    private var canDismiss: Bool {
        guard onDismiss != nil else { return false }
        return showingPreferenceCentre
            ? (state.preferenceCenter.map { $0.showClose && !$0.forceInteraction } ?? false)
            : (state.banner.map { $0.showClose && !$0.forceInteraction } ?? false)
    }

    /// The GVL for a hybrid container, needed to RENDER the IAB half. `ConsentSheetState.iabState`
    /// carries the decision; this carries what the decision is about.
    private let iabConfig: IabConfig?

    /// Whether the vendor list is presented over the sheet.
    /// Categories whose child services are disclosed (detailLevel "services"). Collapsed by
    /// default, matching Android's PreferenceCenterSheet.
    @State private var expandedCategories: Set<String> = []

    /// Which layer is on screen. Layer navigation lives HERE rather than in `ConsentFlowModel`,
    /// matching Kotlin's `ConsentSheet`, which owns the same transition behind its own
    /// `startAtPreferenceCenter` flag. The orchestrator decides which SURFACE to show, not which
    /// half of a surface.
    @State private var showingPreferenceCentre: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    public init(
        state: ConsentSheetState,
        startAtPreferenceCenter: Bool = false,
        iabConfig: IabConfig? = nil,
        onDismiss: (() -> Void)? = nil,
        onAcknowledge: @escaping () -> Void = {},
        onSubmit: @escaping ([String: Bool], String?) -> Void
    ) {
        self.state = state
        self.palette = ThemePalette(tokens: state.theme)
        self.onSubmit = onSubmit
        self.onAcknowledge = onAcknowledge
        self.onDismiss = onDismiss
        self.iabConfig = iabConfig
        // Start at layer 2 when asked (a resurface) AND the container actually authored one -
        // Kotlin guards the same way, because a noticeOnly container has a banner and no preference
        // centre, and jumping to a layer that does not exist would show an empty sheet. Also start
        // there whenever there is no authored banner to serve as a first layer.
        _showingPreferenceCentre = State(
            initialValue: (startAtPreferenceCenter && state.preferenceCenter != nil) || state.banner == nil
        )
    }

    public var body: some View {
        // Layer 1 is a BANNER: bottom-anchored and sized to its content, over the host's own UI.
        // Layer 2 fills the screen, because it is a scrollable list of categories.
        //
        // Matches Kotlin, where BannerSheet is a full-screen Box with contentAlignment = BottomCenter
        // holding a wrap-height Surface, while PreferenceCenterSheet is fillMaxSize.
        if showingPreferenceCentre {
            sheetContent
        } else {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                sheetContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var sheetContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Close affordance: only when the container authors one AND a decision is not being
            // forced. Kotlin renders the same control under the same condition.
            if canDismiss {
                HStack {
                    Spacer()
                    Button {
                        onDismiss?()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundColor(palette.text)
                            .frame(width: 44, height: 44)   // WCAG 2.2 AA touch target
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // Hardcoded, matching Kotlin's contentDescription = "Close". Not a copy-registry
                    // key on either platform, so adding one here would be an iOS-only divergence.
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("consent-close-button")
                }
                // The 44pt button carries its own padding, so pull the content back up to it.
                .padding(.bottom, -12)
            }

            // Title takes PRIMARY and body takes TEXT, matching Kotlin's BannerSheet and
            // PreferenceCenterSheet (both paint the title with the primary token).
            //
            // Authored or absent - there is nothing to resolve. The contract types both as a
            // non-optional String, so "not authored" arrives as "", which is why the check is on
            // emptiness rather than nil (same as footerCopy below). An empty Text would otherwise
            // still draw this stack's 16pt spacing and leave a gap where nothing was authored.
            if let title = (showingPreferenceCentre ? state.preferenceCenter?.title : state.banner?.title),
               !title.isEmpty {
                Text(title)
                    .font(.title2)
                    .foregroundColor(palette.primary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("consent-sheet-title")
            }

            if let body = (showingPreferenceCentre ? state.preferenceCenter?.body : state.banner?.body),
               !body.isEmpty {
                Text(body)
                    .font(.subheadline)
                    .foregroundColor(palette.text)
                    .accessibilityIdentifier("consent-sheet-description")
            }

            // The toggles belong to layer 2. A first layer that listed every category would not be
            // a first layer at all - it would be the preference centre with a different title.
            if showingPreferenceCentre {
                // A List rather than a ScrollView of VStacks, because the IAB half below renders
                // `Section`s and they need a List to sit in.
                List {
                    Section {
                        ForEach(state.categories, id: \.id) { category in
                            categoryRow(category)
                                // No rules between categories: Kotlin's PreferenceCenterSheet
                                // separates its category items with a 12dp Spacer and draws no
                                // divider, so the hairlines a SwiftUI List adds by default are
                                // hidden here. Applied per ROW rather than to the Section so
                                // the List builder still sees a plain Section - and scoped to these
                                // rows deliberately, because the IAB block below SHOULD keep its
                                // separators: Kotlin emits a HorizontalDivider between each
                                // purpose/feature/vendor row.
                                .hidingRowSeparator()
                                // A plain List indents every row by its own leading inset, on top
                                // of the 20pt the sheet already applies, so categories would sit
                                // further right than the title and body above them. Kotlin gives
                                // its category items the SAME horizontal 20dp as the header, so
                                // they line up. Zero here means "flush with the List's frame",
                                // and that frame is already inside the sheet's padding.
                                // Vertical 6+6 reproduces Kotlin's 12dp inter-item Spacer, which
                                // the default insets would otherwise provide.
                                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        }
                    }
                    .listRowBackground(palette.background)

                    // Hybrid container: the TCF surfaces render BELOW the category toggles, which is
                    // where Kotlin's layer 2 puts them. Without this the sheet would carry iabState
                    // and display none of it, so an IAB container would lose its disclosure entirely.
                    if let iabState = state.iabState, let iab = iabConfig {
                        IabDisclosureSections(
                            iab: iab,
                            state: iabState,
                            copy: UiCopy(overrides: state.uiCopyOverrides),
                            palette: palette
                        )
                        .listRowBackground(palette.background)
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    }

                    // The tail rides INSIDE the List, as Kotlin's links/footer/button items ride
                    // inside its LazyColumn. Left outside, the List is greedy vertically: it would
                    // fill the screen and pin the footer and buttons to the bottom, leaving a void
                    // under the last category. Kotlin stacks them straight after it and lets the
                    // empty space fall BELOW the buttons.
                    Section {
                        preferenceCentreTail
                    }
                    .listRowBackground(palette.background)
                    .hidingRowSeparator()
                    // 22 + the last category row's own 6pt bottom inset = Kotlin's 28dp gap between
                    // the final category and the policy links (its 12dp item Spacer plus the
                    // links item's leading 16dp Spacer).
                    .listRowInsets(EdgeInsets(top: 22, leading: 0, bottom: 0, trailing: 0))
                }
                .listStyle(.plain)
                // A List paints its OWN background over the sheet's, so without this layer 2 would
                // render on the system background, not the container's backgroundColor - Kotlin's
                // LazyColumn sits inside Surface(color = background) and stays themed. The row
                // backgrounds above and the scroll background here are separate surfaces; both have
                // to be cleared or the token only half applies.
                .modifier(ThemedListBackground(color: palette.background))
            } else {
                // Below the body copy, above the buttons - Kotlin's BannerSheet placement. The extra
                // 4pt under them makes 20 with the stack's 16, Kotlin's links-to-buttons gap. Gated
                // on hasLinks, so a banner with no links keeps its spacing unchanged.
                let links = PolicyLinks(
                    showImprint: state.banner?.showImprint ?? false,
                    showPrivacyPolicy: state.banner?.showPrivacyPolicy ?? false,
                    imprintUrl: state.imprintUrl,
                    privacyPolicyUrl: state.privacyPolicyUrl,
                    linkColor: palette.primary
                )
                if links.hasLinks {
                    links.padding(.bottom, 4)
                }

                // Layer 1 has no List, so its buttons sit directly in this stack and take the
                // enclosing 16pt spacing.
                actions
            }
        }
        .padding(20)
        .background(palette.background)
        // Layer 1 floats over the host's content, so it takes the container's authored shadowLevel.
        // Layer 2 covers the screen and has nothing to cast a shadow onto. The values come from the
        // web banner's scale, not from a native invention - see ThemePalette.Shadow.
        .compositingGroup()
        .shadow(
            color: showingPreferenceCentre ? .clear : palette.shadow.color,
            radius: showingPreferenceCentre ? 0 : palette.shadow.radius,
            y: showingPreferenceCentre ? 0 : palette.shadow.y
        )
        // .contain keeps this container's identifier WITHOUT propagating it onto every child
        // (a bare identifier on a non-element container overrides the children's own ids,
        // which silently breaks UI-test selectors).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("consent-sheet")
    }

    /// Footer copy, policy links and the buttons, as one List row beneath the categories.
    ///
    /// Kotlin's LazyColumn has NO inter-item spacing: every gap here is an explicit Spacer on the
    /// element above, plus the button item's own vertical padding. Reproduced with spacing 0,
    /// because a uniform stack spacing can only ever ADD to per-element padding, never reduce it.
    ///
    ///   footer -> links     12   the footer's bottom padding
    ///   links  -> buttons   28   the links' 12 plus the buttons' 16
    ///   footer -> buttons   28   the footer's 12 plus the buttons' 16 (no links rendered)
    @ViewBuilder
    private var preferenceCentreTail: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let footer = state.preferenceCenter?.footerCopy, !footer.isEmpty {
                Text(footer)
                    .font(.caption)
                    .foregroundColor(palette.text)
                    .padding(.bottom, 12)
                    .accessibilityIdentifier("consent-sheet-footer")
            }

            // The 12pt trailing gap is gated on hasLinks, so an empty one reserves no space.
            let links = PolicyLinks(
                showImprint: state.preferenceCenter?.showImprint ?? false,
                showPrivacyPolicy: state.preferenceCenter?.showPrivacyPolicy ?? false,
                imprintUrl: state.imprintUrl,
                privacyPolicyUrl: state.privacyPolicyUrl,
                linkColor: palette.primary
            )
            if links.hasLinks {
                links.padding(.bottom, 12)
            }

            // Kotlin's layer-2 button item carries padding(vertical = 16.dp).
            actions
                .padding(.top, 16)
        }
    }

    @ViewBuilder
    private func categoryRow(_ category: MobileConsentCategory) -> some View {
        // A container with detailLevel "services" but no authored services under a category has
        // nothing to expand, so it gets no disclosure affordance.
        let expandable = state.showsServices && !category.services.isEmpty
        let expanded = expandedCategories.contains(category.key)
        VStack(alignment: .leading, spacing: 8) {
            // Aligned on the TITLE, not on the row's midpoint. A plain HStack centres the toggle
            // against the whole name+description block, so a long description would leave the
            // switch floating halfway down the row, detached from the thing it controls. The
            // custom guide below pins the chevron and the switch to the title's centre line
            // regardless of how far the description wraps, and holds up under Dynamic Type because
            // it reads the measured centre rather than assuming a line height.
            HStack(alignment: .categoryTitle, spacing: 8) {
                // The tap region spans the chevron and the text but stops short of the toggle: an
                // accessibility identifier on a container that HOLDS the toggle shadows the
                // toggle's own identifier and breaks every selector that targets it.
                HStack(alignment: .categoryTitle, spacing: 4) {
                    if expandable {
                        // Decorative - the tappable region below owns the affordance for VoiceOver.
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(palette.secondary)
                            .frame(width: 24, height: 24)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        categoryName(category)
                        Text(category.description)
                            .font(.caption)
                            // Kotlin splits this across two composables and colours them
                            // differently: CategoryRow (detailLevel "categories") paints the
                            // description with the TEXT token, ServiceCategoryRow (detailLevel
                            // "services") with SECONDARY. iOS renders both modes from this one
                            // row, so the mode has to be read here to match.
                            .foregroundColor(state.showsServices ? palette.secondary : palette.text)
                    }
                }
                // maxWidth .infinity is SwiftUI's `Modifier.weight(1f)`, which is what Kotlin gives
                // the text Column: the text block claims everything up to the toggle and wraps only
                // at the real edge.
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
                .modifier(
                    CategoryDisclosure(
                        category: category,
                        expandable: expandable,
                        expanded: expanded,
                        onToggle: { toggleExpansion(category.key) }
                    )
                )
                // No Spacer: the text block above already expands to fill, so a Spacer here would
                // take width back off it and make the description wrap early. The toggle keeps its
                // intrinsic size, exactly as Kotlin's Switch does beside a weight(1f) Column.
                categoryToggle(category)
            }
            if state.isServiceMode {
                // Per-service toggles. Not shown while service-level collection is off, because
                // `isServiceMode` is then always false.
                ForEach(category.services, id: \.serviceId) { service in
                    serviceRow(
                        service,
                        locked: state.isServiceLocked(service.serviceId),
                        categoryRequired: category.required
                    )
                }
            } else if expandable, expanded {
                // detailLevel "services": the services are disclosed so the user can see what the
                // category covers. The category toggle above is still the only control, because
                // consent is collected per category.
                ForEach(category.services, id: \.serviceId) { service in
                    serviceDetailRow(service)
                }
            }
        }
        // No card: Kotlin's CategoryRow is a plain row, so this draws no border or padding of its
        // own. The List supplies the row insets.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("category-row-\(category.key)")
    }

    @ViewBuilder
    private func categoryName(_ category: MobileConsentCategory) -> some View {
        let name = Text(category.name)
            .font(.headline)
            .foregroundColor(palette.text)
            .accessibilityIdentifier("category-name-\(category.key)")
            // The only explicit guide in the row. It makes the enclosing stacks report the TITLE's
            // centre as their .categoryTitle line; everything else falls back to its own centre via
            // CategoryTitleAlignment.defaultValue and lines up against it. NameWithBadgeLayout and
            // NameWithBadgeStack forward it from wherever they place the name.
            .alignmentGuide(.categoryTitle) { $0[VerticalAlignment.center] }
        let badge = nonBlank(category.required).map {
            AlwaysActiveBadge(text: $0, identifier: "category-badge-\(category.key)", palette: palette)
        }
        let longestWordWidth = NameWithBadgeLayout.longestWordWidth(
            of: category.name,
            dynamicTypeSize: dynamicTypeSize,
            legibilityWeight: legibilityWeight
        )
        if #available(iOS 16.0, macOS 13.0, *) {
            NameWithBadgeLayout(longestWordWidth: longestWordWidth) {
                name
                if let badge { badge }
            }
        } else {
            NameWithBadgeStack(longestWordWidth: longestWordWidth, name: name, badge: badge)
        }
    }

    @ViewBuilder
    private func categoryToggle(_ category: MobileConsentCategory) -> some View {
        let locked = state.isLocked(category.key)
        Toggle("", isOn: state.isServiceMode ? categoryMasterBinding(category) : categoryBinding(category))
            .labelsHidden()
            .disabled(locked)
            .syrenisSwitch(palette)
            // Collapse to the control's own width. SyrenisSwitchStyle lays out as
            // `HStack { label; Spacer(minLength: 8); switch }` so that a LABELLED toggle (every IAB
            // row) puts its title left and the switch right. Here the label is empty, but a custom
            // ToggleStyle still renders `configuration.label` and that Spacer - `.labelsHidden()`
            // is only a hint to the BUILT-IN styles - so without this the toggle would stay greedy,
            // take roughly half the row, and squeeze the description into wrapping early.
            //
            // Also shrinks the style's tap region from that greedy half-row to the control itself,
            // so tapping the blank gap between the description and the switch does not toggle
            // consent. Kotlin's CategoryRow puts the click on the Switch alone. Still 60x44, far
            // above the 24x24 WCAG 2.2 minimum.
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(Text(category.name))
            .accessibilityHint(Text(locked ? nonBlank(category.required) ?? "" : ""))
            .accessibilityIdentifier("category-toggle-\(category.key)")
    }

    @ViewBuilder
    private func serviceRow(_ service: MobileConsentService, locked: Bool, categoryRequired: String?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(service.name)
                    .font(.subheadline)
                    .foregroundColor(palette.text)
                if let company = service.companyName {
                    Text(company)
                        .font(.caption2)
                        // 0.8 alpha, matching Kotlin's ServiceCategoryRow.
                        .foregroundColor(palette.secondary.opacity(0.8))
                }
            }
            Spacer()
            Toggle("", isOn: serviceBinding(service))
                .labelsHidden()
                .disabled(locked)
                .syrenisSwitch(palette)
                .accessibilityLabel(Text(service.name))
                .accessibilityHint(Text(locked ? nonBlank(categoryRequired) ?? "" : ""))
                .accessibilityIdentifier("service-toggle-\(service.serviceId)")
        }
        .padding(.leading, 12)
    }

    /// A child service disclosed under its category when the container's detailLevel is
    /// "services". Display only: consent is collected per category, so there is nothing for a
    /// per-service control to write to.
    @ViewBuilder
    private func serviceDetailRow(_ service: MobileConsentService) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(service.name)
                .font(.subheadline)
                .foregroundColor(palette.text)
            if let company = service.companyName {
                Text(company)
                    .font(.caption2)
                    // 0.8 alpha, matching Kotlin's ServiceCategoryRow.
                    .foregroundColor(palette.secondary.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("service-detail-\(service.serviceId)")
    }

    private func toggleExpansion(_ key: String) {
        if expandedCategories.contains(key) {
            expandedCategories.remove(key)
        } else {
            expandedCategories.insert(key)
        }
    }

    /// The buttons the config authored for the layer on screen. No buttons authored means no
    /// buttons rendered.
    @ViewBuilder
    private var actions: some View {
        if let buttons = showingPreferenceCentre ? state.preferenceCenter?.buttons : state.banner?.buttons {
            DynamicButtonList(buttons: buttons, palette: palette) { perform($0) }
        }
    }

    /// Performs an authored action. Everything terminal routes through `onSubmit`, so the host sees
    /// one completion path however the user got there.
    private func perform(_ action: ConsentButtonAction) {
        let mode = SubmissionMode.forButton(onPreferenceCentre: showingPreferenceCentre, action: action.rawValue)
        switch action {
        case .acceptAll:
            state.acceptAll()
            onSubmit(state.decisions(), mode)
        case .rejectAll:
            state.rejectAll()
            onSubmit(state.decisions(), mode)
        case .savePreferences:
            onSubmit(state.decisions(), mode)
        case .acknowledge:
            onAcknowledge()
        case .openPreferenceCenter:
            showingPreferenceCentre = true
        case .doNotSell:
            // Deliberately NOT rejectAll: the MSPA block names the categories carrying the opt-out
            // axes, and only those are denied. Anything else the user granted stays granted.
            state.optOutOfSaleAndSharing()
            onSubmit(state.decisions(), mode)
        }
    }

    // Bindings pass the received value through the idempotent setters. Never `toggle()` here: a
    // Binding can deliver the value the control already shows (VoiceOver activate, XCUITest
    // adjust), and a blind flip would invert the user's state.
    private func categoryBinding(_ category: MobileConsentCategory) -> Binding<Bool> {
        Binding(
            get: { state.isGranted(category.key) },
            set: { state.setGranted(category.key, $0) }
        )
    }

    private func categoryMasterBinding(_ category: MobileConsentCategory) -> Binding<Bool> {
        Binding(
            get: { state.isCategoryRolledUp(category.key) },
            set: { state.setCategory(category.key, granted: $0) }
        )
    }

    private func serviceBinding(_ service: MobileConsentService) -> Binding<Bool> {
        Binding(
            get: { state.isServiceGranted(service.serviceId) },
            set: { state.setServiceGranted(service.serviceId, $0) }
        )
    }
}

extension View {
    /// Hides the `List` row separator where the platform can.
    ///
    /// `listRowSeparator` is iOS 15 but macOS 13, and `Package.swift` declares `.macOS(.v12)`, so
    /// the call has to be guarded to compile at all - every SUPPORTED iOS version has it, but
    /// SwiftPM builds the macOS slice on the host and type-checks against that minimum too.
    ///
    /// macOS is declared there for one reason, stated in `Package.swift`: so the core library can
    /// unit-test on the host without a simulator. It is not a distribution target - no macOS app
    /// consumes `SyrenisConsentUI`. So the `else` branch is a COMPILATION concern, not a product
    /// one, and it keeps the separator because macOS 12 has no API to hide it; the only real
    /// alternative is hand-rolling the rows to avoid `List`, which is a large rewrite for a
    /// cosmetic hairline nobody sees. Same pattern and rationale as
    /// `BackgroundDrain.swift`'s macOS no-op.
    ///
    /// If the package ever raises its macOS minimum to 13, delete this helper and call
    /// `listRowSeparator(.hidden)` directly.
    @ViewBuilder
    func hidingRowSeparator() -> some View {
        if #available(iOS 15.0, macOS 13.0, *) {
            self.listRowSeparator(.hidden)
        } else {
            self
        }
    }
}

/// Lines a category row's controls up with its TITLE rather than with the row's midpoint.
///
/// Kotlin's `CategoryRow` puts the switch in a `Row(verticalAlignment = CenterVertically)`, which
/// reads as title-aligned there because the name and description together are barely taller than
/// the switch. On iOS the same centring drifts: the description wraps further, so the switch ends
/// up halfway down a tall row with nothing beside it.
///
/// The default value is each view's own centre, so only the title needs an explicit guide - the
/// chevron and the switch then align their centres to the title's.
private enum CategoryTitleAlignment: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat {
        context[VerticalAlignment.center]
    }
}

extension VerticalAlignment {
    /// Internal rather than private: `@ViewBuilder` bodies in this file resolve `.categoryTitle`
    /// through this extension, and a private one is not visible at those use sites.
    static let categoryTitle = VerticalAlignment(CategoryTitleAlignment.self)
}

/// Clears a `List`'s own scroll background so the container's `backgroundColor` token shows
/// through, and paints the token behind it.
///
/// `scrollContentBackground(.hidden)` is iOS 16+ and the package targets iOS 15, hence the guard.
/// On iOS 15 the list keeps the system background and the token applies to the rows only. The
/// alternative - `UITableView.appearance().backgroundColor = .clear` - is a global appearance
/// mutation that would leak out of the SDK and restyle the HOST app's own tables, which is a worse
/// bug than the one it fixes.
private struct ThemedListBackground: ViewModifier {
    let color: Color

    func body(content: Content) -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            content
                .scrollContentBackground(.hidden)
                .background(color)
        } else {
            content
        }
    }
}

/// Makes a category's chevron-and-text region the expand/collapse control for its child services,
/// and only when there is something to expand: a non-expandable category must not be announced as
/// a button. Kept as a modifier so the tap and the accessibility traits are applied together.
private struct CategoryDisclosure: ViewModifier {
    let category: MobileConsentCategory
    let expandable: Bool
    let expanded: Bool
    let onToggle: () -> Void

    func body(content: Content) -> some View {
        if expandable {
            content
                .onTapGesture(perform: onToggle)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(Text(expanded ? "Expanded" : "Collapsed"))
                .accessibilityIdentifier("category-expand-\(category.key)")
        } else {
            content
        }
    }
}

private func nonBlank(_ text: String?) -> String? {
    guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return text
}

/// Pill beside a category name that mirrors the web preference-center badge. The uppercasing is
/// visual only: VoiceOver is given the text as the server sent it.
private struct AlwaysActiveBadge: View {
    let text: String
    let identifier: String
    let palette: ThemePalette

    @ScaledMetric(relativeTo: .caption2) private var fontSize: CGFloat = 11

    var body: some View {
        Text(text.uppercased(with: .current))
            .font(.caption2.weight(.semibold))
            .kerning(fontSize * 0.02)
            .multilineTextAlignment(.leading)
            // Takes whatever height its lines need. It only wraps when offered less than its
            // single-line width, which happens only below the name, in a row narrower than it.
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: fontSize * 1.3)
            .padding(.vertical, 4)
            .padding(.horizontal, 9)
            .foregroundColor(palette.secondary)
            .background(RoundedRectangle(cornerRadius: 4).fill(palette.primary))
            .accessibilityLabel(Text(text))
            .accessibilityIdentifier(identifier)
    }
}
