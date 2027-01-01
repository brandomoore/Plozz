#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVGlassReminderSetupSheet: View {
    static let width: CGFloat = 780

    let lead: LiveTVReminders.Lead
    let action: LiveTVReminders.Action
    let onCycleLead: () -> Void
    let onCycleAction: () -> Void
    let onTurnOn: () -> Void
    let onNotNow: () -> Void

    @FocusState private var focused: LiveTVReminderSetupControl?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "bell")
                .font(PlozzTypography.font(size: 40, weight: .regular))
                .frame(width: 84, height: 84)
                .background(Circle().fill(.white.opacity(0.12)))
                .overlay { Circle().strokeBorder(.white.opacity(0.14), lineWidth: 1) }
                .accessibilityHidden(true)
            Text("Turn On Reminders")
                .font(PlozzTypography.font(size: 50, weight: .bold))
                .tracking(-1)
                .padding(.top, 26)
            Text("Get a banner before a programme starts.")
                .font(PlozzTypography.font(size: 29, weight: .regular))
                .foregroundStyle(.white.opacity(0.66))
                .padding(.top, 10)
            VStack(spacing: 6) {
                choice(.when, title: "When", value: LiveTVReminderText.leadResource(lead), action: onCycleLead)
                choice(.then, title: "Then", value: LiveTVReminderText.actionResource(action), action: onCycleAction)
            }
            .padding(.top, 34)
            HStack(spacing: 18) {
                button(.turnOn, title: "Turn On", action: onTurnOn)
                button(.notNow, title: "Not Now", action: onNotNow)
            }
            .focusSection()
            .defaultFocus($focused, LiveTVReminderSetupControl.turnOn, priority: .userInitiated)
            .padding(.top, 34)
        }
        .foregroundStyle(.white)
        .padding(EdgeInsets(top: 58, leading: 56, bottom: 52, trailing: 56))
        .frame(width: Self.width, alignment: .topLeading)
        .liveTVGlassSurface(cornerRadius: 56)
        .focusSection()
        .defaultFocus($focused, LiveTVReminderSetupControl.initial)
        .onAppear { focused = LiveTVReminderSetupControl.initial }
        .onExitCommand { TVBackConsumption.closePanel("reminderSetup") { onNotNow() } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live-tv-reminder-setup")
    }

    private func choice(_ control: LiveTVReminderSetupControl, title: LocalizedStringKey, value: LocalizedStringResource, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ChoiceRow(title: title, value: value)
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        .focusEffectDisabled()
        .focused($focused, equals: control)
        .frame(height: 72)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value))
        .accessibilityIdentifier(control.accessibilityIdentifier)
    }

    private func button(_ control: LiveTVReminderSetupControl, title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ActionLabel(title: title)
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        .focusEffectDisabled()
        .focused($focused, equals: control)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier(control.accessibilityIdentifier)
    }
}

private struct ChoiceRow: View {
    let title: LocalizedStringKey
    let value: LocalizedStringResource
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk.opacity(0.55) : .white.opacity(0.6))
            Spacer(minLength: 12)
            Text(value)
                .fontWeight(.semibold)
            Image(systemName: "chevron.right")
                .font(PlozzTypography.font(size: 22, weight: .semibold))
                .opacity(0.45)
        }
        .font(PlozzTypography.font(size: 30, weight: .medium))
        .lineLimit(1)
        .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk : .white)
        .padding(.horizontal, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(isFocused ? LiveTVGlassInk.focusedFill : .white.opacity(0.07)))
        .scaleEffect(isFocused && !reduceMotion ? 1.03 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
    }
}

private struct ActionLabel: View {
    let title: LocalizedStringKey
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(title)
            .font(PlozzTypography.font(size: 31, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk : .white)
            .frame(maxWidth: .infinity)
            .frame(height: 76)
            .background {
                Capsule().fill(isFocused ? LiveTVGlassInk.focusedFill : .white.opacity(0.1))
                    .overlay { if !isFocused { Capsule().strokeBorder(.white.opacity(0.13), lineWidth: 1) } }
            }
            .scaleEffect(isFocused && !reduceMotion ? 1.03 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
    }
}
#endif
