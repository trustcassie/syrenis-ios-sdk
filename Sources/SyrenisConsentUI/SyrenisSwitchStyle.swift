import SwiftUI

/// The consent switch, shaped and coloured to match the Android SDK.
///
/// SwiftUI's stock switch cannot be reshaped - `.tint` recolours the track and nothing more - so the
/// control is drawn here. The geometry is Material 3's, which is what `Switch` gives Kotlin:
/// a 52x32 capsule track, and a circular thumb that GROWS from 16 to 24 when it turns on. That growth
/// is the most recognisable difference from a stock iOS switch, whose thumb never changes size.
///
/// Colors are the same on Kotlin (`SwitchPalette`):
///  - thumb: the container's `backgroundColor` token, in both states
///  - checked track: the primary token
///  - unchecked track: the text token at 20%, so it holds up on a dark-themed container
///  - borders: none
///  - disabled: the whole control at 60%, so a required row reads as on-but-dimmed rather than
///    as an ordinary greyed-out control
///
/// The checked track takes the raw `primary` token, exactly as Kotlin passes it. The SDK applies
/// no contrast correction at render time - see ThemePalette.
struct SyrenisSwitchStyle: ToggleStyle {

    let palette: ThemePalette

    // Material 3 switch metrics.
    private let trackWidth: CGFloat = 52
    private let trackHeight: CGFloat = 32
    private let thumbOn: CGFloat = 24
    private let thumbOff: CGFloat = 16

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 0) {
            configuration.label
            Spacer(minLength: 8)
            switchBody(configuration)
        }
        // Whole row toggles, matching a List row's behaviour, and gives a target far larger than the
        // 24x24 WCAG 2.2 minimum.
        .contentShape(Rectangle())
        .onTapGesture {
            guard isEnabled else { return }
            configuration.isOn.toggle()
        }
    }

    private func switchBody(_ configuration: Configuration) -> some View {
        let dim = isEnabled ? 1.0 : 0.6

        return ZStack {
            Capsule()
                .fill(trackColor(isOn: configuration.isOn).opacity(dim))
                .frame(width: trackWidth, height: trackHeight)

            Circle()
                .fill(palette.background.opacity(dim))
                .frame(
                    width: configuration.isOn ? thumbOn : thumbOff,
                    height: configuration.isOn ? thumbOn : thumbOff
                )
                // An off thumb sits further from the edge than an on one, as Material's does.
                .offset(x: configuration.isOn ? 10 : -10)
        }
        // 48, not 44. Material 3's Switch applies `minimumInteractiveComponentSize()`, so its
        // layout box is 48dp tall around a 32dp track - 8dp of clearance above and below. A 44pt
        // box here would give 6pt and sit the track 2pt higher than Android's. Still comfortably
        // over the 24x24 WCAG 2.2 minimum, and over iOS's own 44pt guidance.
        .frame(width: trackWidth, height: 48)
        .animation(.easeInOut(duration: 0.15), value: configuration.isOn)
        .accessibilityHidden(true)              // the Toggle itself carries the semantics
    }

    private func trackColor(isOn: Bool) -> Color {
        guard isOn else {
            return palette.text.opacity(0.2)
        }
        return palette.primary
    }
}

extension View {
    /// Applies the consent switch style, themed from `palette`.
    func syrenisSwitch(_ palette: ThemePalette) -> some View {
        toggleStyle(SyrenisSwitchStyle(palette: palette))
    }
}
