#if canImport(SwiftUI)
import SwiftUI

public struct LoadingMessagesView: View {
    @State private var model: LoadingMessageModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let spinnerScale: CGFloat
    private let spinnerTint: Color?
    private let messageColor: Color
    private let showsMessages: Bool

    public init(
        messages: [LoadingMessage] = LoadingMessage.playfulDefaults,
        initialDelay: TimeInterval = LoadingMessageSequencer.defaultInitialDelay,
        cycleInterval: TimeInterval = 5.5,
        spinnerScale: CGFloat = 1.5,
        spinnerTint: Color? = nil,
        messageColor: Color = .secondary,
        showsMessages: Bool = true
    ) {
        _model = State(initialValue: LoadingMessageModel(
            sequencer: LoadingMessageSequencer(
                messages: messages,
                initialDelay: initialDelay,
                cycleInterval: cycleInterval
            )
        ))
        self.spinnerScale = spinnerScale
        self.spinnerTint = spinnerTint
        self.messageColor = messageColor
        self.showsMessages = showsMessages
    }

    public var body: some View {
        VStack(spacing: 28) {
            ProgressView()
                .scaleEffect(spinnerScale)
                .tint(spinnerTint)

            ZStack {
                if showsMessages, let message = model.currentMessage {
                    Text(verbatim: message.text)
                        .font(.title3)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(messageColor)
                        .frame(maxWidth: 900)
                        .id(message.id)
                        .transition(messageTransition)
                        .accessibilityLabel(Text(message.spokenText))
                }
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(messageAnimation, value: model.currentMessage)
        .task(id: showsMessages) {
            if showsMessages { model.start() } else { model.stop() }
        }
        .onDisappear { model.stop() }
        .onChange(of: model.currentMessage) { _, message in
            guard showsMessages, let message else { return }
            announce(message)
        }
    }

    private var messageTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .opacity.combined(with: .scale(scale: 0.94))
    }

    private var messageAnimation: Animation {
        .easeInOut(duration: reduceMotion ? 0.3 : 0.6)
    }

    private func announce(_ message: LoadingMessage) {
        #if os(tvOS) || os(iOS)
        AccessibilityNotification.Announcement(message.spokenText).post()
        #endif
    }
}
#endif
