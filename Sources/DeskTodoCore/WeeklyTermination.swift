import Foundation

public enum WeeklyTerminationSaveChoice: Equatable {
    case retry
    case cancel
    case discard

    /// Maps an alert button index to its action. Only an explicit third-button
    /// choice may discard unsaved data; every unexpected response cancels the
    /// termination so data is never dropped silently.
    public init(alertButtonIndex: Int) {
        switch alertButtonIndex {
        case 0:
            self = .retry
        case 2:
            self = .discard
        default:
            self = .cancel
        }
    }
}

public enum WeeklyTerminationOutcome: Equatable {
    case readyToTerminate
    case cancelled
}

/// Coordinates normal application termination with timer persistence.
///
/// A running timer is paused first, then the store's `hasPendingTimerSave`
/// flag (not the in-memory mutation return value) decides whether the user
/// must choose to retry, cancel quitting, or explicitly discard unsaved data.
public enum WeeklyTerminationGuard {
    @discardableResult
    public static func prepareForTermination(
        store: WeeklyPlanStore,
        at date: Date? = nil,
        monotonicNow: TimeInterval? = nil,
        prompt: (String?) -> WeeklyTerminationSaveChoice
    ) -> WeeklyTerminationOutcome {
        _ = store.pauseActiveTimerForLifecycle(at: date, monotonicNow: monotonicNow)
        while store.hasPendingTimerSave {
            switch prompt(store.lastSaveError) {
            case .cancel:
                return .cancelled
            case .discard:
                // Only reached after the user explicitly confirms discarding
                // unsaved timer data in the termination dialog.
                return .readyToTerminate
            case .retry:
                if store.retryPendingSave(at: date, monotonicNow: monotonicNow) {
                    return .readyToTerminate
                }
            }
        }
        return .readyToTerminate
    }
}
