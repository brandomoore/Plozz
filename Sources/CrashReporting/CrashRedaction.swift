#if canImport(Sentry)
import CoreModels
import Foundation
import Sentry

enum CrashRedaction {
    static func scrub(_ event: Event) -> Event? {
        event.user = nil
        event.request = nil
        event.serverName = nil
        var context: [String: [String: Any]] = [:]
        for (category, keys) in [
            "device": ["memory_size", "free_memory", "usable_memory"],
            "app": ["app_memory"]
        ] {
            var safe: [String: Any] = [:]
            for key in keys {
                if let value = event.context?[category]?[key] as? NSNumber,
                   CFGetTypeID(value) != CFBooleanGetTypeID(),
                   value.doubleValue.isFinite, value.doubleValue >= 0 {
                    safe[key] = value
                }
            }
            if category == "device",
               let value = event.context?[category]?["low_memory"] as? Bool {
                safe["low_memory"] = value
            }
            if category == "app" {
                for key in ["in_foreground", "is_active"] {
                    if let value = event.context?[category]?[key] as? NSNumber,
                       CFGetTypeID(value) == CFBooleanGetTypeID() {
                        safe[key] = value.boolValue
                    }
                }
            }
            if !safe.isEmpty { context[category] = safe }
        }
        if let raw = event.context?[CrashPerformanceContext.key],
           let safe = CrashPerformanceContext.scrub(raw) {
            context[CrashPerformanceContext.key] = safe
        }
        if event.tags?["report.kind"] == "user-feedback" || event.type == "feedback" {
            guard let raw = event.context?["feedback"],
                  raw["source"] as? String == "custom",
                  let message = raw["message"] as? String,
                  !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let association = raw["associated_event_id"] as? String else { return nil }
            let eventID = SentryId(uuidString: association)
            guard eventID != .empty else { return nil }
            context["feedback"] = [
                "message": message,
                "source": "custom",
                "associated_event_id": eventID.sentryIdString
            ]
            event.type = "feedback"
            event.threads = nil
            event.debugMeta = nil
        }
        if event.tags?["report.kind"] == "playlist-import-limit",
           let limit = event.tags?["import.limit"],
           LiveTVPlaylistLimitDiagnostic.Limit(rawValue: limit) != nil {
            var counts: [String: Any] = [:]
            for key in ["observed", "maximum"] {
                if let value = event.context?["playlist_import"]?[key] as? NSNumber,
                   CFGetTypeID(value) != CFBooleanGetTypeID(),
                   value.doubleValue.isFinite, value.doubleValue > 0,
                   value.doubleValue.rounded(.down) == value.doubleValue,
                   value.doubleValue <= Double(Int64.max) {
                    counts[key] = value
                }
            }
            if !counts.isEmpty { context["playlist_import"] = counts }
        }
        if event.tags?["report.kind"] == "device-setup" {
            guard let raw = event.context?["device_setup"],
                  let bytes = try? JSONSerialization.data(withJSONObject: raw),
                  let diagnostic = try? JSONDecoder().decode(DeviceSetupDiagnostic.self, from: bytes),
                  diagnostic.isValid, diagnostic.outcome == .failed else { return nil }
            context["device_setup"] = SentryCrashReporter.deviceSetupData(diagnostic)
            event.message = SentryMessage(formatted: "Device setup failed")
            event.fingerprint = ["device_setup", diagnostic.failureKey]
            var tags = coarseSetupTags(event.tags ?? [:])
            tags["report.kind"] = "device-setup"
            tags["setup.role"] = diagnostic.role.rawValue
            tags["setup.route"] = diagnostic.route.rawValue
            tags["setup.stage"] = diagnostic.stage.rawValue
            tags["setup.failure"] = diagnostic.reason.rawValue
            event.tags = tags
        }
        if event.tags?["report.kind"] == "launch" {
            guard let raw = event.context?["launch"],
                  let bytes = try? JSONSerialization.data(withJSONObject: raw),
                  let diagnostic = try? JSONDecoder().decode(LaunchDiagnostic.self, from: bytes),
                  diagnostic.isValid else { return nil }
            context["launch"] = SentryCrashReporter.launchData(diagnostic)
            let message = switch diagnostic.kind {
            case .slow: "Slow launch"
            case .unfinished: "Launch never reached a screen"
            case .restore: "Slow or failed iCloud setup restore"
            }
            event.message = SentryMessage(formatted: message)
            event.fingerprint = SentryCrashReporter.launchFingerprint(diagnostic)
            var tags = coarseSetupTags(event.tags ?? [:])
            tags["report.kind"] = "launch"
            tags["launch.kind"] = diagnostic.kind.rawValue
            tags["launch.restore"] = diagnostic.restore.rawValue
            tags["launch.restore_pending"] = diagnostic.restorePendingAtLaunch ? "yes" : "no"
            if let step = diagnostic.slowest { tags["launch.slowest"] = step.rawValue }
            if let step = diagnostic.last { tags["launch.last"] = step.rawValue }
            if let screen = diagnostic.screen { tags["launch.screen"] = screen.rawValue }
            event.tags = tags
            event.threads = nil
            event.exceptions = nil
            event.debugMeta = nil
        }
        if event.tags?["report.kind"] == "silo-setup" {
            guard let raw = event.context?["silo_setup"],
                  let bytes = try? JSONSerialization.data(withJSONObject: raw),
                  let diagnostic = try? JSONDecoder().decode(SiloSetupDiagnostic.self, from: bytes),
                  diagnostic.isValid else { return nil }
            context["silo_setup"] = SentryCrashReporter.siloSetupData(diagnostic)
            event.message = SentryMessage(formatted: "Silo setup failed")
            event.fingerprint = [
                "silo_setup", diagnostic.stage.rawValue, diagnostic.reason.rawValue,
                diagnostic.httpStatus.map(String.init) ?? "none", diagnostic.response.rawValue
            ]
            var tags = coarseSetupTags(event.tags ?? [:])
            tags["report.kind"] = "silo-setup"
            tags["setup.stage"] = diagnostic.stage.rawValue
            tags["setup.failure"] = diagnostic.reason.rawValue
            event.tags = tags
        }
        if event.tags?["report.kind"] == "iptv-setup" {
            guard let raw = event.context?["iptv_setup"], let data = setupData(raw),
                  data["outcome"] as? String == "failed",
                  let source = data["source"] as? String,
                  let stage = data["stage"] as? String,
                  let authentication = data["authentication"] as? String,
                  let entry = data["entry"] as? String,
                  let reason = data["reason"] as? String else { return nil }
            context["iptv_setup"] = data
            event.message = SentryMessage(formatted: "IPTV setup failed")
            event.fingerprint = [
                "iptv_setup", source, stage, reason,
                (data["http_status"] as? Int).map(String.init) ?? "none",
                (data["network_code"] as? Int).map(String.init) ?? "none"
            ]
            if let code = data["sqlite_code"] as? Int { event.fingerprint?.append(String(code)) }
            var tags = coarseSetupTags(event.tags ?? [:])
            tags.merge([
                "report.kind": "iptv-setup", "setup.source": source, "setup.stage": stage,
                "setup.failure": reason, "setup.authentication": authentication, "setup.entry": entry
            ]) { _, value in value }
            event.tags = tags
            if let status = data["http_status"] as? Int { event.tags?["setup.http_status"] = String(status) }
        }
        if event.tags?["report.kind"] == "playback-failure" {
            guard let raw = event.context?["playback_failure"],
                  let bytes = try? JSONSerialization.data(withJSONObject: raw),
                  let diagnostic = try? JSONDecoder().decode(PlaybackFailureDiagnostic.self, from: bytes),
                  diagnostic.isValid else { return nil }
            context["playback_failure"] = SentryCrashReporter.playbackData(diagnostic)
            event.message = SentryMessage(formatted: "Playback failed")
            event.fingerprint = SentryCrashReporter.playbackFingerprint(diagnostic)
            var tags = coarseSetupTags(event.tags ?? [:])
            tags.merge([
                "report.kind": "playback-failure", "playback.layer": diagnostic.layer.rawValue,
                "playback.content": diagnostic.content.rawValue, "playback.stage": diagnostic.stage.rawValue,
                "playback.failure": diagnostic.reason.rawValue, "playback.engine_failure": diagnostic.engineFailure.rawValue
            ]) { _, value in value }
            if let status = diagnostic.httpStatus { tags["playback.http_status"] = String(status) }
            event.tags = tags
        }
        event.context = context.isEmpty ? nil : context
        event.extra = nil

        if let crumbs = event.breadcrumbs {
            event.breadcrumbs = crumbs.compactMap { scrub($0) }
        }
        return event
    }

    static func scrub(_ crumb: Breadcrumb) -> Breadcrumb? {
        if crumb.category == "plozz.live_tv_sync_limit" {
            guard let raw = crumb.data,
                  let limit = (raw["limit"] as? String).flatMap(LiveTVSyncLimitDiagnostic.Limit.init(rawValue:))
            else { return nil }
            func count(_ key: String) -> Int? {
                guard let value = raw[key] as? NSNumber,
                      CFGetTypeID(value) != CFBooleanGetTypeID(),
                      value.doubleValue.isFinite, value.doubleValue > 0,
                      value.doubleValue.rounded(.down) == value.doubleValue,
                      value.doubleValue <= Double(LiveTVSyncLimitDiagnostic.maximumMeasurement) else { return nil }
                return value.intValue
            }
            guard let observed = count("observed"), let maximum = count("maximum"),
                  let diagnostic = LiveTVSyncLimitDiagnostic(limit: limit, observed: observed, maximum: maximum)
            else { return nil }
            crumb.type = "default"
            crumb.message = "Live TV sync size limit"
            crumb.data = [
                "limit": diagnostic.limit.rawValue, "observed": diagnostic.observed, "maximum": diagnostic.maximum
            ]
            return crumb
        }
        if crumb.category == "plozz.iptv_setup" {
            guard let raw = crumb.data, let data = setupData(raw) else { return nil }
            crumb.type = "default"
            crumb.message = "IPTV setup"
            crumb.data = data
            return crumb
        }
        if crumb.category == "plozz.screen",
           let message = crumb.message, let screen = CrashReportScreen(rawValue: message) {
            crumb.type = "navigation"
            crumb.message = screen.rawValue
            crumb.data = nil
            return crumb
        }
        guard crumb.category == "plozz.live_tv_sync",
              let data = crumb.data,
              let operation = (data["operation"] as? String).flatMap(LiveTVSyncDiagnostic.Operation.init(rawValue:)),
              let stage = (data["stage"] as? String).flatMap(LiveTVSyncDiagnostic.Stage.init(rawValue:)),
              let outcome = (data["outcome"] as? String).flatMap(LiveTVSyncDiagnostic.Outcome.init(rawValue:))
        else { return nil }
        var cleaned: [String: Any] = [
            "operation": operation.rawValue, "stage": stage.rawValue, "outcome": outcome.rawValue
        ]
        if outcome == .failed {
            guard let reason = (data["reason"] as? String).flatMap(LiveTVSyncDiagnostic.Failure.Reason.init(rawValue:))
            else { return nil }
            cleaned["reason"] = reason.rawValue
            if let code = data["code"] as? Int { cleaned["code"] = code }
        }
        crumb.type = "default"
        crumb.message = "Live TV sync"
        crumb.data = cleaned
        return crumb
    }

    private static func setupData(_ raw: [String: Any]) -> [String: Any]? {
        guard let source = (raw["source"] as? String).flatMap(IPTVSetupDiagnostic.Source.init(rawValue:)),
              let authentication = (raw["authentication"] as? String).flatMap(IPTVSetupDiagnostic.Authentication.init(rawValue:)),
              let entry = (raw["entry"] as? String).flatMap(IPTVSetupDiagnostic.Entry.init(rawValue:)),
              let stage = (raw["stage"] as? String).flatMap(IPTVSetupDiagnostic.Stage.init(rawValue:)),
              let outcome = (raw["outcome"] as? String).flatMap(IPTVSetupDiagnostic.Outcome.init(rawValue:))
        else { return nil }
        var safe: [String: Any] = [
            "source": source.rawValue, "authentication": authentication.rawValue, "entry": entry.rawValue,
            "stage": stage.rawValue, "outcome": outcome.rawValue
        ]
        func copyInteger(_ key: String, range: ClosedRange<Int>) {
            guard let value = raw[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                  value.doubleValue.isFinite, value.doubleValue.rounded(.down) == value.doubleValue,
                  value.doubleValue >= Double(range.lowerBound),
                  value.doubleValue <= Double(range.upperBound) else { return }
            safe[key] = value.intValue
        }
        for key in ["elapsed_ms", "stage_ms"] {
            copyInteger(key, range: 0...IPTVSetupAttempt.maximumMilliseconds)
        }
        for key in ["entries", "playlist_bytes", "skipped_entries", "requests"] {
            copyInteger(key, range: 0...IPTVSetupAttempt.maximumCount)
        }
        copyInteger("http_status", range: 100...599)
        if let response = (raw["response"] as? String).flatMap(IPTVSetupDiagnostic.Response.init(rawValue:)) {
            safe["response"] = response.rawValue
        }
        if outcome == .failed {
            guard let reason = (raw["reason"] as? String).flatMap(IPTVSetupDiagnostic.Failure.Reason.init(rawValue:)),
                  reason != .cancelled else { return nil }
            safe["reason"] = reason.rawValue
            copyInteger("network_code", range: -4_000 ... -1)
            if reason == .storage { copyInteger("sqlite_code", range: 1...65_535) }
        }
        return safe
    }

    private static func coarseSetupTags(_ raw: [String: String]) -> [String: String] {
        var safe: [String: String] = [:]
        for key in ["app.version", "app.build", "os.version"] {
            if let value = raw[key],
               value.range(of: #"^[0-9]{1,8}(\.[0-9]{1,8}){0,2}$"#, options: .regularExpression) != nil {
                safe[key] = value
            }
        }
        if let model = raw["device.model"],
           ["arm64", "x86_64"].contains(model)
            || model.range(of: #"^(AppleTV|iPhone|iPad)[0-9]{1,3},[0-9]{1,3}$"#, options: .regularExpression) != nil {
            safe["device.model"] = model
        }
        if let screen = raw["last_screen"].flatMap(CrashReportScreen.init(rawValue:)) {
            safe["last_screen"] = screen.rawValue
        }
        return safe
    }
}
#endif
