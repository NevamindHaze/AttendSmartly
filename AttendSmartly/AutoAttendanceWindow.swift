import Foundation

/// When, inside a class, the student has to be in the classroom (port of the Android AutoAttendanceWindowMode).
enum CheckTiming: String, CaseIterable, Identifiable {
    case fullClass = "FULL_CLASS"
    case startOfClass = "START_OF_CLASS"
    case midClass = "MID_CLASS"
    case endOfClass = "END_OF_CLASS"
    /// A window from an Android backup that matches no preset.
    case custom = "CUSTOM"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fullClass: return "Full class"
        case .startOfClass: return "Start of class"
        case .midClass: return "Middle of class"
        case .endOfClass: return "End of class"
        case .custom: return "Custom"
        }
    }

    static let presets: [CheckTiming] = [.fullClass, .startOfClass, .midClass, .endOfClass]
}

/// A resolved check window. Minutes count from midnight and pass 1440 for a class that runs past midnight.
struct CheckWindow: Equatable {
    var start: String
    var end: String
    var startMinute: Int
    var endMinute: Int
    var requiredMinutes: Int
    var effectiveRequiredSeconds: Int
    var completionGraceSeconds: Int
    var hasCustomWindow: Bool
}

/// Port of the Android AutoAttendanceWindowHelper.
enum AutoAttendanceWindow {
    private static let day = 24 * 60

    static func hhmm(_ minutes: Int) -> String {
        let m = ((minutes % day) + day) % day
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    private static func minutes(_ hhmm: String?) -> Int? {
        hhmm.flatMap(EventOverlap.minutes)
    }

    static func resolve(
        classStart: String,
        classEnd: String,
        windowStart: String?,
        windowEnd: String?,
        requiredMinutes: Int?,
        defaultDwellMinutes: Int,
        defaultTiming: CheckTiming = .fullClass
    ) -> CheckWindow? {
        guard let start = minutes(classStart), let rawEnd = minutes(classEnd) else { return nil }
        let end = rawEnd <= start ? rawEnd + day : rawEnd

        // A window counts only when it lies inside the class.
        func fit(_ s: Int?, _ e: Int?) -> (Int, Int)? {
            guard let s, let e else { return nil }
            let adjS = s < start && end > day ? s + day : s
            let adjE = e <= adjS ? e + day : e
            return adjS >= start && adjE <= end && adjE > adjS ? (adjS, adjE) : nil
        }

        let required = max(1, requiredMinutes ?? defaultDwellMinutes)
        var chosen = fit(minutes(windowStart), minutes(windowEnd))
        if chosen == nil, defaultTiming != .fullClass, defaultTiming != .custom,
           let preset = presetWindow(classStart: classStart, classEnd: classEnd, timing: defaultTiming, durationMinutes: required) {
            chosen = fit(minutes(preset.start), minutes(preset.end))
        }

        let winStart = chosen?.0 ?? start
        let winEnd = chosen?.1 ?? end
        let span = max(1, winEnd - winStart)
        let clamped = min(required, span)
        let effective: Int
        if clamped >= span {
            // Presence across the whole window: allow a little GPS fix latency.
            let margin = min(60, span * 60 * 15 / 100)
            effective = max(30, span * 60 - margin)
        } else {
            effective = clamped * 60
        }

        return CheckWindow(
            start: hhmm(winStart),
            end: hhmm(winEnd),
            startMinute: winStart,
            endMinute: winEnd,
            requiredMinutes: clamped,
            effectiveRequiredSeconds: effective,
            completionGraceSeconds: clamped >= span ? 90 : 60,
            hasCustomWindow: chosen != nil
        )
    }

    /// `nowSeconds` counts from midnight. A dwell already under way gets a short grace past the window end.
    static func isWithin(nowSeconds: Int, window: CheckWindow, hasFirstSeen: Bool) -> Bool {
        var now = nowSeconds
        if window.endMinute >= day && now / 60 < window.startMinute { now += day * 60 }
        let s = window.startMinute * 60
        let e = window.endMinute * 60
        if now < s { return false }
        if now <= e { return true }
        return hasFirstSeen && now <= e + window.completionGraceSeconds
    }

    /// The window a preset gives, or nil for the full class.
    static func presetWindow(classStart: String, classEnd: String, timing: CheckTiming, durationMinutes: Int) -> (start: String, end: String)? {
        guard timing != .fullClass, let start = minutes(classStart), let rawEnd = minutes(classEnd) else { return nil }
        let end = rawEnd <= start ? rawEnd + day : rawEnd
        let dur = min(max(1, durationMinutes), max(1, end - start))
        let s: Int, e: Int
        switch timing {
        case .midClass:
            let first = max(start, (start + end) / 2 - dur / 2)
            e = min(first + dur, end)
            s = max(start, e - dur)
        case .startOfClass:
            s = start
            e = min(start + dur, end)
        case .endOfClass:
            s = max(start, end - dur)
            e = end
        case .custom:
            s = start
            e = end
        case .fullClass:
            return nil
        }
        return (hhmm(s), hhmm(e))
    }

    /// Which preset a stored window matches.
    static func detectTiming(classStart: String, classEnd: String, windowStart: String?, windowEnd: String?) -> CheckTiming {
        guard let ws = minutes(windowStart), let we = minutes(windowEnd),
              let cs = minutes(classStart), let ce = minutes(classEnd) else { return .fullClass }
        if ws == cs && we == ce { return .fullClass }
        let span = (we - ws + day) % day
        for timing in [CheckTiming.midClass, .startOfClass, .endOfClass] {
            if let p = presetWindow(classStart: hhmm(cs), classEnd: hhmm(ce), timing: timing, durationMinutes: span),
               p.start == hhmm(ws), p.end == hhmm(we) {
                return timing
            }
        }
        return .custom
    }
}
