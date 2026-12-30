import Foundation
import CoreModels

public enum OnboardingStep: Equatable, Sendable {
    case selectingServer
    case authenticating(MediaServer)
    case selectLibraries
    case selectPlexUser
    case confirmProfile
    case selectSeerr
    case selectTheme
    case selectNavigation
}

public enum SessionState: Equatable, Sendable {
    case launching
    case onboarding(OnboardingStep, canReturnToApp: Bool)
    case ready
    case failed(AppError, canReturnToApp: Bool)
}

public enum SessionEvent: Sendable {
    case restored([Account])
    case standalonePlaybackRequested(needsProfileSetup: Bool)
    case addAccountRequested
    case serverSelected(MediaServer)
    case accountAuthenticated
    case accountAuthenticatedNeedsProfile
    case plexUserSelectionRequired
    case librarySelectionRequired
    case profileConfirmed
    case standaloneProfileConfirmed
    case seerrSelected
    case themeSelected
    case navigationSelected
    case authenticationFailed(AppError)
    case cancelOnboarding
    case cancelOnboardingToApp
    case accountsChanged([Account])
    case retry
}

public struct SessionStateMachine: Sendable {
    public private(set) var state: SessionState

    public init(state: SessionState = .launching) {
        self.state = state
    }

    public mutating func apply(
        _ event: SessionEvent,
        allowsStandalonePlayback: Bool = false
    ) {
        state = Self.reduce(
            state: state,
            event: event,
            allowsStandalonePlayback: allowsStandalonePlayback
        )
    }

    public static func reduce(
        state: SessionState,
        event: SessionEvent,
        allowsStandalonePlayback: Bool = false
    ) -> SessionState {
        switch (state, event) {
        case (.launching, .accountsChanged):
            // Credential recovery can finish before bootstrap sets up profile and PIN
            // checks. Only restore may leave the launch state.
            return state

        case let (.launching, .restored(accounts)):
            return AppAdmissionContext(
                hasMediaAccounts: !accounts.isEmpty,
                explicitStandaloneChoice: allowsStandalonePlayback
            ).canEnterApp ? .ready : .onboarding(.selectingServer, canReturnToApp: false)

        case let (.launching, .standalonePlaybackRequested(needsProfileSetup)),
             let (.onboarding(.selectingServer, _), .standalonePlaybackRequested(needsProfileSetup)),
             let (.ready, .standalonePlaybackRequested(needsProfileSetup)):
            guard allowsStandalonePlayback else { return state }
            return needsProfileSetup
                ? .onboarding(.confirmProfile, canReturnToApp: true)
                : .ready

        case (.ready, .addAccountRequested):
            return .onboarding(.selectingServer, canReturnToApp: true)

        case let (.onboarding(.selectingServer, canReturn), .serverSelected(server)),
             let (.onboarding(.authenticating, canReturn), .serverSelected(server)):
            return .onboarding(.authenticating(server), canReturnToApp: canReturn)

        case (.onboarding(.authenticating, _), .accountAuthenticated):
            return .ready
        case (.onboarding(.selectingServer, _), .plexUserSelectionRequired),
             (.onboarding(.authenticating, _), .plexUserSelectionRequired):
            return .onboarding(.selectPlexUser, canReturnToApp: true)
        case (.onboarding(.selectingServer, _), .librarySelectionRequired),
             (.onboarding(.authenticating, _), .librarySelectionRequired),
             (.onboarding(.selectPlexUser, _), .librarySelectionRequired):
            return .onboarding(.selectLibraries, canReturnToApp: true)
        case (.onboarding(.selectLibraries, _), .accountAuthenticatedNeedsProfile):
            return .onboarding(.confirmProfile, canReturnToApp: true)
        case (.onboarding(.selectLibraries, _), .accountAuthenticated):
            return .ready
        case (.onboarding(.authenticating, _), .accountAuthenticatedNeedsProfile),
             (.onboarding(.selectPlexUser, _), .accountAuthenticatedNeedsProfile):
            return .onboarding(.confirmProfile, canReturnToApp: true)
        case let (.onboarding(.selectingServer, canReturn), .authenticationFailed(error)),
             let (.onboarding(.authenticating, canReturn), .authenticationFailed(error)):
            return .failed(error, canReturnToApp: canReturn)

        case (.onboarding(.selectPlexUser, _), .accountAuthenticated):
            return .ready

        case (.onboarding(.confirmProfile, _), .profileConfirmed):
            return .onboarding(.selectSeerr, canReturnToApp: true)
        case (.onboarding(.confirmProfile, _), .standaloneProfileConfirmed):
            guard allowsStandalonePlayback else { return state }
            return .onboarding(.selectTheme, canReturnToApp: true)
        case (.onboarding(.selectSeerr, _), .seerrSelected):
            return .onboarding(.selectTheme, canReturnToApp: true)

        case (.onboarding(.selectTheme, _), .themeSelected):
            return .onboarding(.selectNavigation, canReturnToApp: true)
        case (.onboarding(.selectNavigation, _), .navigationSelected):
            return .ready

        case let (.onboarding(.authenticating, canReturn), .cancelOnboarding):
            return .onboarding(.selectingServer, canReturnToApp: canReturn)

        case let (.onboarding(.selectingServer, canReturn), .cancelOnboarding):
            return canReturn ? .ready : .onboarding(.selectingServer, canReturnToApp: false)

        case (.onboarding, .cancelOnboardingToApp):
            return .ready

        case let (.failed(_, canReturn), .retry),
             let (.failed(_, canReturn), .cancelOnboarding):
            return canReturn ? .ready : .onboarding(.selectingServer, canReturnToApp: false)
        case let (.failed(_, canReturn), .serverSelected(server)):
            return .onboarding(.authenticating(server), canReturnToApp: canReturn)

        case let (_, .accountsChanged(accounts)):
            return AppAdmissionContext(
                hasMediaAccounts: !accounts.isEmpty,
                explicitStandaloneChoice: allowsStandalonePlayback
            ).canEnterApp ? .ready : .onboarding(.selectingServer, canReturnToApp: false)

        default:
            return state
        }
    }
}
