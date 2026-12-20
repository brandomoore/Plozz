import CoreModels
import PublicMetaDBService
import SwiftUI

package struct TrackerHistoryImportFailure: View {
    package init(error: any Error) {
        self.error = error
    }
    let error: any Error
    package var body: some View {
        if let failure = error as? TrackerHistorySyncError {
            switch failure {
            case .unavailable: Text("Ongoing sync is unavailable.")
            case .permissionChanged: Text("Sync permission changed. Review it again.")
            case .historyTooLarge: Text("History is too large for ongoing sync.")
            case .timedOut: Text("Sync timed out. Unconfirmed changes need review.")
            case .revocationFailed: Text("Sync is paused. Turn it off again before closing the app.")
            }
        } else if error is DurableLocalStateError {
            Text("Sync records could not be saved or read. Review sync before retrying.")
        } else if let failure = error as? TrackerHistoryError {
            switch failure {
            case .scopeChanged: Text("The profile, account, or tracker connection changed. Reopen this page to continue.")
            case .stalePreview: Text("Watch history changed. Try again with the latest history.")
            case .incompleteSnapshot: Text("Tracker history or the library index is incomplete. Wait for loading to finish, then try again.")
            case .invalidObservation: Text("A tracker record could not be read safely.")
            case .invalidSelection: Text("This selection is no longer available.")
            }
        } else {
            PublicMetaDBFailureMessage(error: error)
        }
    }
}

package struct PublicMetaDBFailureMessage: View {
    package init(error: any Error) {
        self.error = error
    }
    let error: any Error
    package var body: some View {
        if let failure = error as? PublicMetaDB.RatingBatchFailure {
            Text("\(failure.confirmedRecordIDs.count) ratings were confirmed changed. \(failure.unconfirmedCount) ratings remain unconfirmed.")
            if !failure.unconfirmedEpisodes.isEmpty {
                Text("Unconfirmed episodes: \(failure.unconfirmedEpisodes.map { $0.formatted() }.joined(separator: ", "))")
            }
            Text("Refresh the season and review the remaining entries before making another attempt.")
        } else if let failure = error as? PublicMetaDB.HistoryDeletionFailure {
            Text("\(failure.confirmedIDs.count) selected plays were confirmed removed. Processing stopped at the next play; \(failure.remainingIDs.count) later plays were not attempted.")
            if let reason = failure.cause as? PublicMetaDB.Failure {
                Text(reason.appError.userMessage)
            } else if let reason = failure.cause as? AppError {
                Text(reason.userMessage)
            } else if failure.cause is CancellationError {
                Text("Cancelled")
            } else {
                Text("The request could not be completed.")
            }
            Text("Refresh the history and review a new selection before continuing.")
        } else if let failure = error as? PublicMetaDB.Failure {
            switch failure {
            case .uncertainWrite:
                Text("PublicMetaDB may have saved the change, but its reply could not be confirmed. Check the record before trying again.")
            case .incompleteResponse:
                Text("PublicMetaDB returned an incomplete result. The requested operation cannot be confirmed from this response.")
            case .connectionChanged:
                Text("The profile or connection changed. Open this page again for the current profile.")
            case .invalidKey:
                Text("PublicMetaDB rejected this key. Check or replace it in Settings.")
            case .invalidInput:
                Text("Check the entered values.")
            case .invalidRatingLabel:
                Text("Use a rating label without spaces.")
            default:
                Text(failure.appError.userMessage)
            }
        } else if let error = error as? AppError {
            Text(error.userMessage)
        } else if error is CancellationError {
            Text("Cancelled")
        } else {
            Text("The request could not be completed.")
        }
    }
}
