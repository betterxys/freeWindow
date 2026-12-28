import Foundation

/// Explicit outcome for a single QuickSwitcher open-to-close session.
public enum QuickSwitcherSessionOutcome: String, Equatable {
    case idle
    case pending
    case picked
    case naturalLanguageExecuted
    case cancelled
}

/// Reason why the QuickSwitcher panel is closing.
public enum QuickSwitcherDismissReason: String, Equatable {
    case userEscape
    case hotkeyToggle
    case resignKey
    case resignActive
    case picked
    case naturalLanguageAutoDismiss
    case programmatic
}

/// Deterministic decision returned by `QuickSwitcherSessionTracker.dismiss(reason:)`.
public struct QuickSwitcherDismissDecision: Equatable {
    public let shouldClosePanel: Bool
    public let shouldEmitCancelled: Bool
    public let windowCount: Int
    public let outcome: QuickSwitcherSessionOutcome

    public init(
        shouldClosePanel: Bool,
        shouldEmitCancelled: Bool,
        windowCount: Int,
        outcome: QuickSwitcherSessionOutcome
    ) {
        self.shouldClosePanel = shouldClosePanel
        self.shouldEmitCancelled = shouldEmitCancelled
        self.windowCount = windowCount
        self.outcome = outcome
    }
}

/// Single-session state machine ensuring QuickSwitcher telemetry is strictly mutually exclusive:
/// - Picking a window emits `quick_switch_pick` once and NEVER emits `quick_switch_cancelled`
///   even if `didResignKey`, `didResignActive`, `cancelOperation`, or `orderOut` subsequently fires.
/// - Executing a natural-language layout (both in-flight and during the post-success status banner)
///   NEVER emits `quick_switch_cancelled` if the panel loses focus or is dismissed.
/// - Genuine dismissals (Esc, toggle off, clicking outside before acting) emit `quick_switch_cancelled` at most once.
public final class QuickSwitcherSessionTracker {
    public private(set) var isOpen: Bool = false
    public private(set) var windowCount: Int = 0
    public private(set) var outcome: QuickSwitcherSessionOutcome = .idle
    public private(set) var isExecutingNaturalLanguageLayout: Bool = false

    public init() {}

    public func beginSession(windowCount: Int) {
        self.isOpen = true
        self.windowCount = max(0, windowCount)
        self.outcome = .pending
        self.isExecutingNaturalLanguageLayout = false
    }

    /// Marks the active session as resolved via window selection. Returns `true` at most once per open session.
    @discardableResult
    public func markPicked() -> Bool {
        guard isOpen, outcome == .pending, !isExecutingNaturalLanguageLayout else {
            return false
        }
        outcome = .picked
        return true
    }

    /// Marks that a natural-language layout command has begun executing. Prevents concurrent double-trigger.
    @discardableResult
    public func beginNaturalLanguageLayout() -> Bool {
        guard isOpen, !isExecutingNaturalLanguageLayout, outcome != .picked else {
            return false
        }
        isExecutingNaturalLanguageLayout = true
        return true
    }

    /// Records completion of a natural-language layout request.
    /// On success, transitions the session to `.naturalLanguageExecuted` so any subsequent resign/dismiss
    /// during the status toast window will NEVER emit `quick_switch_cancelled`.
    /// On failure, clears the in-flight flag while keeping `.pending` so the user may retry or cancel cleanly.
    public func finishNaturalLanguageLayout(succeeded: Bool) {
        isExecutingNaturalLanguageLayout = false
        if succeeded, outcome != .picked {
            outcome = .naturalLanguageExecuted
        }
    }

    /// Closes the current session idempotently and decides whether `quick_switch_cancelled` should be emitted.
    public func dismiss(reason: QuickSwitcherDismissReason) -> QuickSwitcherDismissDecision {
        guard isOpen else {
            return QuickSwitcherDismissDecision(
                shouldClosePanel: false,
                shouldEmitCancelled: false,
                windowCount: windowCount,
                outcome: outcome
            )
        }

        isOpen = false
        let isCancelReason: Bool
        switch reason {
        case .userEscape, .hotkeyToggle, .resignKey, .resignActive:
            isCancelReason = true
        case .picked, .naturalLanguageAutoDismiss, .programmatic:
            isCancelReason = false
        }

        if outcome == .picked || outcome == .naturalLanguageExecuted || isExecutingNaturalLanguageLayout {
            return QuickSwitcherDismissDecision(
                shouldClosePanel: true,
                shouldEmitCancelled: false,
                windowCount: windowCount,
                outcome: outcome
            )
        }

        if outcome == .pending && isCancelReason {
            outcome = .cancelled
            return QuickSwitcherDismissDecision(
                shouldClosePanel: true,
                shouldEmitCancelled: true,
                windowCount: windowCount,
                outcome: outcome
            )
        }

        return QuickSwitcherDismissDecision(
            shouldClosePanel: true,
            shouldEmitCancelled: false,
            windowCount: windowCount,
            outcome: outcome
        )
    }
}
