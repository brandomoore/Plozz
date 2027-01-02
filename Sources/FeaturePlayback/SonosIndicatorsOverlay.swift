#if os(tvOS)
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

enum SonosReading: Equatable {
    case volume(Int)
    case muted
    case format(String)
}

@MainActor
enum SonosMonitor {
    static func run(
        _ settings: SonosIndicators, http: (any HTTPClient)? = nil,
        present: @escaping @MainActor (SonosReading) -> Void
    ) async {
        guard let speaker = settings.monitoredSpeaker else { return }
        do {
            let reader = try SonosReader(address: speaker.address, http: http)
            guard try await reader.speaker().id == speaker.id, !Task.isCancelled else { return }
            async let volume: Void = poll(
                enabled: settings.showVolume, every: .milliseconds(500), announceInitial: false, present: present
            ) {
                let value = try await reader.volume()
                return value.muted ? .muted : .volume(value.level)
            }
            async let format: Void = poll(
                enabled: settings.showFormat, every: .seconds(3), announceInitial: true, present: present
            ) {
                try await reader.audioFormat().map(SonosReading.format)
            }
            _ = try await (volume, format)
        } catch where Task.isCancelled {
            return
        } catch {
            PlozzLog.playback.debug("Sonos speaker unavailable; skipping playback indicators.")
        }
    }

    private static func poll(
        enabled: Bool, every interval: Duration, announceInitial: Bool,
        present: @MainActor (SonosReading) -> Void,
        read: @MainActor () async throws -> SonosReading?
    ) async throws {
        guard enabled else { return }
        var previous: SonosReading?
        while !Task.isCancelled {
            let delay: Duration
            do {
                let reading = try await read()
                try Task.checkCancellation()
                if let reading, reading != previous {
                    if announceInitial || previous != nil { present(reading) }
                    previous = reading
                }
                delay = interval
            } catch where !Task.isCancelled {
                PlozzLog.playback.debug("Sonos reading unavailable; retrying.")
                if !announceInitial { previous = nil }
                delay = .seconds(10)
            }
            try await Task.sleep(for: delay)
        }
    }
}

public struct SonosIndicatorsOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.plozzHardwareTier) private var tier
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var phase
    @State private var reading: SonosReading?
    private let settings: SonosIndicators

    public init(settings: SonosIndicators) {
        self.settings = settings
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            if let reading, phase == .active {
                indicator(reading)
                    .fixedSize()
                    .transition(.identity)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 28)
                    .frame(height: 76)
                    .clipShape(Capsule())
                    .playerPanelBackground(cornerRadius: 38)
                    .padding(.trailing, 90)
                    .padding(.top, 64)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .environment(\.plozzReducePanelGlass, tier.isLegacy || reduceTransparency)
        .playerPlatformAppearance()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: reading)
        .task(id: phase) {
            reading = nil
            guard phase == .active else { return }
            await SonosMonitor.run(settings) { reading = $0 }
        }
        .task(id: reading) {
            guard reading != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { reading = nil }
        }
    }

    @ViewBuilder
    private func indicator(_ reading: SonosReading) -> some View {
        switch reading {
        case .format(let name):
            Label { Text(verbatim: name) } icon: { Image(systemName: "waveform") }
        case .muted:
            Label("Muted", systemImage: "speaker.slash.fill")
        case .volume(let level):
            HStack(spacing: 16) {
                Image(systemName: level == 0 ? "speaker.fill" : "speaker.wave.2.fill")
                    .frame(width: 44)
                Capsule()
                    .fill(.white.opacity(0.28))
                    .frame(width: 210, height: 8)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(.white).frame(width: 210 * CGFloat(level) / 100)
                    }
                    .clipShape(Capsule())
                Text(level, format: .number)
                    .monospacedDigit()
                    .contentTransition(.identity)
                    .frame(minWidth: 38, alignment: .trailing)
            }
        }
    }
}
#endif
