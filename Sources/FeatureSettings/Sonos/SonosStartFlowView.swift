#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

extension View {
    /// Back on Apple TV, for a step of the flow that handles it itself.
    @ViewBuilder func sonosExitCommand(_ action: @escaping () -> Void) -> some View {
        #if os(tvOS)
        onExitCommand(perform: action)
        #else
        self
        #endif
    }
}

/// How a room's speakers read on one line: "Arc Ultra · 2 Era 300 · 2 Sub 4". Repeats are counted, in order.
enum SonosRoomSummary {
    /// "Arc Ultra · 2 Era 300 · 2 Sub 4": the room's own speaker, then its surrounds, then its subs.
    static func room(model: String, satellites: [String]) -> String {
        guard !satellites.isEmpty else { return model }
        let isSub = { (name: String) in name.hasPrefix("Sub") }
        return members([model] + satellites.filter { !isSub($0) } + satellites.filter(isSub), fallback: model)
    }

    static func members(_ members: [String], fallback: String) -> String {
        guard !members.isEmpty else { return fallback }
        var order: [String] = []
        var counts: [String: Int] = [:]
        for member in members {
            if counts[member] == nil { order.append(member) }
            counts[member, default: 0] += 1
        }
        return order.map { name in (counts[name] ?? 1) > 1 ? "\(counts[name] ?? 1) \(name)" : name }.joined(separator: " · ")
    }
}

/// First run: Start → Looking → Found → Connected, or Nothing found. Nothing is looked for until the
/// person presses "Find my Sonos", because looking is what makes Apple TV ask for local-network access.
struct SonosStartFlowView: View {
    let model: SonosSettingsModel
    let onProfiles: () -> Void
    let onDone: () -> Void
    /// Back to the profiles page, when a room is already chosen and another one is being looked for.
    var onCancel: (() -> Void)?

    var body: some View {
        Group {
            switch model.step {
            case .start:
                SonosColumn(
                    title: "Sonos",
                    message: "See your speaker’s real volume on screen, and let Plozz set its sound for what you watch.",
                    action: "Find my Sonos",
                    fine: "Plozz looks on your home network, so Apple TV may ask for permission. Finding a speaker changes nothing on it.",
                    perform: { model.find() })
            case .looking:
                SonosColumn(
                    title: "Looking for Sonos", message: "Checking your home network. This takes a few seconds.",
                    action: "Stop", fine: nil, rings: true, perform: stop)
                    .sonosExitCommand(stop)
            case .nothingFound:
                SonosColumn(
                    title: "No Sonos found",
                    message: "Check that your Sonos and this Apple TV are on the same network, and that Plozz is allowed to use the local network in Apple TV’s privacy settings.",
                    action: "Look again", fine: nil, isDimmed: true, perform: { model.find() })
                    .sonosExitCommand(back)
            case .found, .connected:
                SonosRoomsView(model: model, onProfiles: onProfiles, onDone: onDone, onBack: back)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { SettingsPageBackground() }
    }

    private func stop() {
        if let onCancel { onCancel() } else { model.stopSearching() }
    }

    private func back() {
        if let onCancel { onCancel() } else { model.backToStart() }
    }
}

/// One centred column: a glass disc with the speaker symbol, a title, a sentence, one button and a line of fine print.
/// Start, Looking and Nothing found share it; the button always holds the focus.
private struct SonosColumn: View {
    let title: LocalizedStringResource
    let message: LocalizedStringResource
    let action: LocalizedStringResource
    let fine: LocalizedStringResource?
    var rings = false
    var isDimmed = false
    let perform: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var pulse = false
    @FocusState private var buttonFocused: Bool

    var body: some View {
        let ink = SonosInk(scheme: scheme)
        VStack(spacing: 0) {
            disc(ink)
            Text(title)
                .font(.system(size: 60, weight: .bold))
                .tracking(-1.2)
                .padding(.top, 40)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.system(size: 28))
                .lineSpacing(28 * 0.38 - 4)
                .foregroundStyle(ink.text(SonosInk.secondary))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 860)
                .padding(.top, 16)
            Button(action: perform) { Text(action) }
                .buttonStyle(SonosPillStyle(height: 76, horizontalPadding: 50, font: .system(size: 28, weight: .semibold)))
                .focused($buttonFocused)
                .padding(.top, 46)
                .accessibilityIdentifier("sonos-flow-action")
            Group {
                if let fine { Text(fine) } else { Text(verbatim: " ") }
            }
                .font(.system(size: 21))
                .lineSpacing(21 * 0.42 - 4)
                .foregroundStyle(ink.text(SonosInk.tertiary))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 800)
                .padding(.top, 34)
                .accessibilityHidden(fine == nil)
        }
        .frame(width: 1000)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 232 - 36)
        .onAppear {
            pulse = true
            buttonFocused = true
        }
    }

    private func disc(_ ink: SonosInk) -> some View {
        ZStack {
            if rings {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .strokeBorder(ink.text(0.45), lineWidth: 2)
                        .scaleEffect(pulse && !reduceMotion ? 1.7 : 1)
                        .opacity(reduceMotion ? 0 : (pulse ? 0 : 0.6))
                        .animation(
                            reduceMotion ? nil : .easeOut(duration: 2.7).repeatForever(autoreverses: false).delay(Double(index) * 0.9),
                            value: pulse)
                }
            }
            SonosGlass(shape: Circle())
            Image(systemName: "speaker.wave.2")
                .font(.system(size: 62))
                .opacity(isDimmed ? 0.45 : 1)
        }
        .frame(width: 132, height: 132)
        .accessibilityHidden(true)
    }
}

/// Found and Connected: one picture per room with the room's name as the choice, home theater rooms
/// first. Select connects it; the two buttons under it then take the focus.
private struct SonosRoomsView: View {
    let model: SonosSettingsModel
    let onProfiles: () -> Void
    let onDone: () -> Void
    let onBack: () -> Void

    @Environment(\.colorScheme) private var scheme
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case room(String), again, profiles, done }

    private var isConnected: Bool { model.step == .connected }
    private var chosenID: String? { model.profiles.selectedPlayerID }

    var body: some View {
        let ink = SonosInk(scheme: scheme)
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                headline
                    .font(.system(size: 52, weight: .bold))
                    .tracking(-1)
                    .accessibilityAddTraits(.isHeader)
                subhead
                    .font(.system(size: 26))
                    .foregroundStyle(ink.text(SonosInk.secondary))
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 1300)
            .padding(.top, 150 - 36)

            // Columns of one width, centred as a group: each speaker sits over its own room pill.
            // More than four are wider than the screen.
            Group {
                if model.rooms.count > 4 {
                    ScrollView(.horizontal, showsIndicators: false) { roomColumns(ink) }
                        .scrollClipDisabled()
                } else {
                    roomColumns(ink).frame(maxWidth: .infinity)
                }
            }
            .padding(.top, 40)

            HStack(spacing: 12) {
                if isConnected {
                    Button(action: onProfiles) { Text("Set up sound profiles") }
                        .buttonStyle(SonosPillStyle(height: 60, horizontalPadding: 30, font: .system(size: 24, weight: .medium), focusScale: 1.05))
                        .focused($focus, equals: .profiles)
                        .accessibilityIdentifier("sonos-set-up-profiles")
                    Button(action: onDone) { Text("Done") }
                        .buttonStyle(SonosPillStyle(height: 60, horizontalPadding: 30, font: .system(size: 24, weight: .medium), focusScale: 1.05))
                        .focused($focus, equals: .done)
                        .accessibilityIdentifier("sonos-done")
                } else {
                    Button { model.find() } label: { Text("Look again") }
                        .buttonStyle(SonosPillStyle(height: 60, horizontalPadding: 30, font: .system(size: 24, weight: .medium), quiet: true, focusScale: 1.05))
                        .focused($focus, equals: .again)
                        .accessibilityIdentifier("sonos-look-again")
                }
            }
            .padding(.top, 60)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sonosExitCommand { isConnected ? model.chooseAnother() : onBack() }
        .onAppear { focus = isConnected ? .profiles : model.rooms.first.map { .room($0.id) } }
        .onChange(of: model.step) { _, step in
            if step == .connected { focus = .profiles } else if step == .found { focus = model.rooms.first.map { .room($0.id) } }
        }
    }

    private func roomColumns(_ ink: SonosInk) -> some View {
        HStack(alignment: .top, spacing: model.rooms.count > 2 ? 40 : 80) {
            ForEach(model.rooms) { room in
                roomColumn(room, ink: ink)
                    .frame(width: columnWidth)
            }
        }
        .padding(.horizontal, 120)
    }

    @ViewBuilder private var headline: some View {
        if isConnected {
            Text("\(model.roomName ?? "") is connected")
        } else {
            Text("Found your Sonos")
        }
    }

    @ViewBuilder private var subhead: some View {
        if isConnected, model.hasSoundProfiles {
            Text("Plozz now shows its volume on screen. Your sound profiles are kept.")
        } else if isConnected {
            Text("Plozz now shows its volume on screen. Sound profiles stay off until you set one up.")
        } else {
            Text("Which room does your Apple TV play through?")
        }
    }

    /// Wide enough for the room pill; narrower with more rooms so four fit across the screen.
    private var columnWidth: CGFloat {
        switch model.rooms.count {
        case ...1: 760
        case 2: 640
        default: 420
        }
    }

    private func roomColumn(_ room: SonosPlayer, ink: SonosInk) -> some View {
        let mine = isConnected && room.id == chosenID
        let gone = isConnected && !mine
        let kind = SonosSpeakerArt.kind(for: room.modelName)
        let artWidth: CGFloat = kind == .soundbar ? columnWidth : min(270, columnWidth)
        return VStack(spacing: 0) {
            SonosSpeakerArt(kind: kind, opacity: gone ? 0.25 : 1)
                .frame(width: artWidth)
                .frame(width: columnWidth, height: 260)
            Button { model.choose(room) } label: {
                HStack(spacing: 14) {
                    Text(verbatim: room.roomName).font(.system(size: 26, weight: .semibold))
                    Text(verbatim: SonosRoomSummary.room(model: room.modelName, satellites: room.groupMembers))
                        .font(.system(size: 26))
                        .opacity(0.7)
                    if mine {
                        Image(systemName: "checkmark").font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(Color(red: 0.29, green: 0.64, blue: 1))
                    }
                }
                .lineLimit(1)
                .padding(.horizontal, 32)
                .frame(height: 68)
                .background {
                    if !isRoomFocused(room) { SonosGlass(shape: Capsule(), brighter: mine) }
                }
            }
            .buttonStyle(SonosRoomStyle(isFocusedRoom: isRoomFocused(room)))
            .focused($focus, equals: .room(room.id))
            .disabled(isConnected)
            .opacity(gone ? 0.3 : 1)
            .accessibilityIdentifier("sonos-room-\(room.id)")
            .padding(.top, 4)
        }
    }

    private func isRoomFocused(_ room: SonosPlayer) -> Bool { focus == .room(room.id) }
}

/// The room's name is the choice: glass at rest, the white plate (scaled up a touch) when focused.
private struct SonosRoomStyle: ButtonStyle {
    var isFocusedRoom: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let ink = SonosInk(scheme: scheme)
        configuration.label
            .foregroundStyle(isFocusedRoom ? ink.onPlate : Color.primary)
            .background {
                if isFocusedRoom { Capsule().fill(ink.plate).shadow(color: .black.opacity(0.4), radius: 14, y: 10) }
            }
            .scaleEffect(isFocusedRoom && !reduceMotion ? 1.06 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isFocusedRoom)
    }
}
#endif
