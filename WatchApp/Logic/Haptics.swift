import WatchKit

/// Haptic moments of the watch app, mapped to the system's `WKHapticType`s.
enum HapticEvent: Equatable {
    /// The dictionary word cursor moved by a button or a VoiceOver adjust (the Digital Crown already
    /// plays its own detent haptics, so crown turns do not use this).
    case cursorMoved
    case lookupSucceeded
    case lookupFailed
    /// A bookmark was added from the reader menu.
    case bookmarkAdded
    /// The start word of a highlight was set in the highlight picker (#165).
    case highlightStartSet
    /// A highlight was saved (the picker's Save or a VoiceOver action).
    case highlightSaved
    /// Auto-scroll started or resumed (the crown's speed changes play the crown's own detents).
    case autoScrollStarted
    /// Auto-scroll paused, stopped or reached the end of the book.
    case autoScrollStopped

    var hapticType: WKHapticType {
        switch self {
        case .cursorMoved: return .click
        case .lookupSucceeded: return .success
        case .lookupFailed: return .failure
        case .bookmarkAdded: return .success
        case .highlightStartSet: return .directionUp
        case .highlightSaved: return .success
        case .autoScrollStarted: return .start
        case .autoScrollStopped: return .stop
        }
    }
}

protocol HapticPlaying {
    func play(_ event: HapticEvent)
}

/// Plays through `WKInterfaceDevice`. The system skips haptics when the user turned them off.
struct WatchHaptics: HapticPlaying {
    func play(_ event: HapticEvent) {
        WKInterfaceDevice.current().play(event.hapticType)
    }
}

/// Silent player for previews and tests.
struct NoHaptics: HapticPlaying {
    func play(_ event: HapticEvent) {}
}
