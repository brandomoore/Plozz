#if canImport(UIKit)
import UIKit
import CoreModels

final class PlayerSurfacePanGestureRecognizer: UIPanGestureRecognizer {
    var click = RemoteClickInterpreter()
    var onStationaryTap: (() -> Void)?
    private var tap = RemoteTapInterpreter()
    private weak var tapTouch: UITouch?
    private(set) var contactStartTimestamp: TimeInterval?
    private(set) var sampleTimestamp: TimeInterval?
    private var traceOrigin: CGPoint?
    private var peakDistance: CGFloat = 0

    private func traceContact(_ result: String, touches: Set<UITouch>, event: UIEvent) {
        guard let origin = traceOrigin, let start = contactStartTimestamp,
              let touch = touches.first else { return }
        let point = touch.location(in: view)
        let speed = velocity(in: view)
        HandoffDiagnostics.emit(
            "input CONTACT id=\(start) result=\(result) ms=\((event.timestamp - start) * 1000)"
                + " dx=\(point.x - origin.x) dy=\(point.y - origin.y) peak=\(peakDistance)"
                + " vx=\(speed.x) vy=\(speed.y) state=\(state.rawValue)"
        )
        traceOrigin = nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        click.touchBegan()
        if tapTouch == nil, touches.count == 1, let touch = touches.first, touch.type == .indirect {
            tapTouch = touch
            tap.began(at: touch.location(in: view), timestamp: event.timestamp)
            if HandoffDiagnostics.remoteTouchTrace {
                traceOrigin = touch.location(in: view)
                peakDistance = 0
            }
        } else {
            tap.cancel()
        }
        contactStartTimestamp = event.timestamp
        sampleTimestamp = event.timestamp
        ScrubDiagnostics.note("remote-touch began")
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        sampleTimestamp = event.timestamp
        observeTapMovement(in: event)
        super.touchesMoved(touches, with: event)
        if state != .possible { tap.cancel() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        sampleTimestamp = event.timestamp
        observeTapMovement(in: event)
        ScrubDiagnostics.note("remote-touch ended click=\(click.suppressesPan)")
        let stationary: Bool
        if let touch = tapTouch, touches.contains(touch), !click.suppressesPan, state == .possible {
            stationary = tap.ended(at: touch.location(in: view), timestamp: event.timestamp)
        } else {
            stationary = false
        }
        tap.cancel()
        tapTouch = nil
        if HandoffDiagnostics.remoteTouchTrace {
            traceContact(click.suppressesPan ? "click" : (stationary ? "tap" : "lift"), touches: touches, event: event)
        }
        super.touchesEnded(touches, with: event)
        if stationary { onStationaryTap?() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        sampleTimestamp = event.timestamp
        if HandoffDiagnostics.remoteTouchTrace {
            traceContact("cancelled", touches: touches, event: event)
        }
        tap.cancel()
        tapTouch = nil
        super.touchesCancelled(touches, with: event)
    }

    func cancelTap() {
        tap.cancel()
    }

    private func observeTapMovement(in event: UIEvent) {
        guard let touch = tapTouch else { return }
        for sample in event.coalescedTouches(for: touch) ?? [touch] {
            let point = sample.location(in: view)
            tap.moved(to: point)
            if let origin = traceOrigin {
                peakDistance = max(peakDistance, hypot(point.x - origin.x, point.y - origin.y))
            }
        }
    }

    override func reset() {
        super.reset()
        traceOrigin = nil
        tap.cancel()
        tapTouch = nil
    }
}
#endif

#if os(tvOS)
import GameController

/// Leave navigation to UIKit. Only observe the Siri Remote's Play/Pause button.
@MainActor
final class RemoteTouchInput {
    private var pads: [(pad: GCMicroGamepad, originalAbsolute: Bool)] = []
    private var buttons: [GCControllerButtonInput] = []
    private var onPlayPause: (() -> Void)?

    func start(onPlayPause: @escaping () -> Void) {
        stop()
        self.onPlayPause = onPlayPause
        NotificationCenter.default.addObserver(
            self, selector: #selector(controllersChanged),
            name: .GCControllerDidConnect, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(controllersChanged),
            name: .GCControllerDidDisconnect, object: nil)
        refreshControllers()
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        onPlayPause = nil
        for button in buttons { button.pressedChangedHandler = nil }
        buttons.removeAll()
        for (pad, originalAbsolute) in pads {
            pad.reportsAbsoluteDpadValues = originalAbsolute
        }
        pads.removeAll()
    }

    func pressedPosition(at timestamp: TimeInterval) -> RemoteClickInterpreter.Position? {
        refreshControllers()
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let nowUnixTime = Date().timeIntervalSince1970
        for (pad, _) in pads {
            let snapshot = pad.capture()
            let inputUnixTime = pad.lastEventTimestamp
            let age = nowUnixTime - (nowUptime - timestamp) - inputUnixTime
            ScrubDiagnostics.note(
                "remote-click-sample x=\(snapshot.dpad.xAxis.value) y=\(snapshot.dpad.yAxis.value) "
                    + "pressed=\(snapshot.buttonA.isPressed) age=\(age)")
            // UIKit may deliver a short click after GameController has already
            // published its release. Match the event streams by timestamp rather
            // than requiring the button to still be physically down.
            guard RemoteClickInterpreter.matchesInput(
                pressUptime: timestamp, inputUnixTime: inputUnixTime,
                nowUptime: nowUptime, nowUnixTime: nowUnixTime) else { continue }
            return .init(x: snapshot.dpad.xAxis.value, y: snapshot.dpad.yAxis.value)
        }
        return nil
    }

    @objc private func controllersChanged() {
        refreshControllers()
    }

    private func refreshControllers() {
        guard onPlayPause != nil else { return }
        let remotes = GCController.controllers().compactMap(\.microGamepad)
        buttons.removeAll { button in
            guard !remotes.contains(where: { $0.buttonX === button }) else { return false }
            button.pressedChangedHandler = nil
            return true
        }
        for pad in remotes where pad.buttonX.pressedChangedHandler == nil {
            buttons.append(pad.buttonX)
            pad.buttonX.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                Task { @MainActor in self?.onPlayPause?() }
            }
        }
        let connected = remotes.filter { !($0 is GCDirectionalGamepad) }
        pads.removeAll { entry in
            guard !connected.contains(where: { $0 === entry.pad }) else { return false }
            entry.pad.reportsAbsoluteDpadValues = entry.originalAbsolute
            return true
        }
        for pad in connected where !pads.contains(where: { $0.pad === pad }) {
            pads.append((pad, pad.reportsAbsoluteDpadValues))
            pad.reportsAbsoluteDpadValues = true
            ScrubDiagnostics.note("remote-controller connected first-generation touchpad")
        }
    }
}
#endif
