import Foundation
import os
import CoreModels
import CoreSecureStore
import FeatureLiveTVCore
import MetadataKit
#if canImport(UIKit)
import UIKit
#endif

public enum LiveTVChannelLogoRuntime {
    private static let lifecycleInstalled = OSAllocatedUnfairLock(initialState: false)

    public static func configure() {
        LiveTVChannelLogoService.configureShared { MetadataAccessRuntime.currentConfig().tmdb }
        DispatchQueue.global(qos: .utility).async { _ = LiveTVChannelLogoService.shared }
        IPTVOrgStationDirectory.warmUp()
        #if canImport(UIKit)
        let shouldInstall = lifecycleInstalled.withLock { installed -> Bool in
            guard !installed else { return false }
            installed = true
            return true
        }
        guard shouldInstall else { return }
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                ProcessInfo.processInfo.performExpiringActivity(withReason: "Save Live TV logo choices") { expired in
                    if !expired { LiveTVChannelLogoService.shared.store.flush() }
                }
            }
        }
        #endif
    }
}

import FeatureSyncCloud

extension LiveTVChannelLogoRuntime {
    public static func serverSourcesLoader(
        profileID: String, namespace: String?
    ) -> @Sendable () -> [LiveTVServerSource] {
        {
            (try? LiveTVSourceStorage.approvalAwareStore(profileID: profileID, namespace: namespace).load().servers) ?? []
        }
    }
}

extension LiveTVChannelLogoRuntime {
    public static func syncChannel(
        stateFileURL: URL, store: LiveTVChannelLogoStore = LiveTVChannelLogoService.shared.store,
        publishDelay: Duration = .seconds(60),
        publish: @escaping @Sendable () -> Void
    ) -> CloudConfigSyncService.ChannelConfiguration {
        let coalescer = LiveTVLogoPublishCoalescer(delay: publishDelay, publish: publish)
        store.onLocalChange = { coalescer.request() }
        return .init(
            schema: .liveTVLogosV1, stateFileURL: stateFileURL,
            captureRecords: { published in LiveTVChannelLogoSync.capture(store, published: published) ?? published },
            applyRecords: { changes in LiveTVChannelLogoSync.apply(changes, to: store) },
            isHydrated: { store.isLoaded },
            applySnapshot: { snapshot in LiveTVChannelLogoSync.apply(snapshot.changes, to: store) }
        )
    }
}

final class LiveTVLogoPublishCoalescer: @unchecked Sendable {
    private let delay: Duration
    private let publish: @Sendable () -> Void
    private let lock = NSLock()
    private var scheduled = false

    init(delay: Duration, publish: @escaping @Sendable () -> Void) {
        self.delay = delay
        self.publish = publish
    }

    func request() {
        let schedule: Bool = lock.withLock {
            guard !scheduled else { return false }
            scheduled = true
            return true
        }
        guard schedule else { return }
        Task { [self] in
            try? await LiveTVTimer.sleep(for: delay)
            lock.withLock { scheduled = false }
            publish()
        }
    }
}
