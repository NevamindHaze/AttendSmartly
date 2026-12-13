import CoreLocation
import SwiftData
import UserNotifications

extension PrefKey {
    static let autoAttendanceEnabled = "autoAttendanceEnabled"
    static let autoAttendanceDwellMinutes = "autoAttendanceDwellMinutes"
    static let autoAttendanceCheckTiming = "autoAttendanceCheckTiming"
}

/// Classroom radius limits, shared with the Android RadiusSelector.
enum ClassroomRadius {
    static let presets = [5, 10, 20, 25, 50, 100, 150]
    static let range = 1...5000
    static let fallback = 50

    static func clamp(_ value: Int?) -> Int {
        guard let value, range.contains(value) else { return fallback }
        return value
    }
}

/// GPS auto-attendance (port of the Android LocationAttendanceManager and ClassGeofenceManager).
///
/// iOS can't wake the app at a set time, so it watches each classroom as a region. Entering one
/// (or a significant location change) wakes the app. While a class's check window is open, or
/// starts within the hour and the student is already nearby, location updates keep the app running
/// so it can time the required dwell and mark the class Present.
@MainActor
final class AutoAttendance: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = AutoAttendance()

    /// iOS monitors at most 20 regions per app.
    static let maxRegions = 20
    private static let regionPrefix = "classroom|"
    /// Region monitoring is unreliable below about 100 m, so regions only wake the app; the real radius is checked with GPS.
    private static let minimumRegionRadius = 100.0
    private static let waitAheadSeconds = 60 * 60

    @Published private(set) var authorization = CLAuthorizationStatus.notDetermined

    private let manager = CLLocationManager()
    private var container: ModelContainer?
    private enum Mode { case off, waiting, checking }
    private var mode = Mode.off
    private var timer: Timer?
    private var lastCheck = Date.distantPast
    private var pendingFix: [CheckedContinuation<CLLocation?, Never>] = []

    private override init() {
        super.init()
        authorization = manager.authorizationStatus
        manager.delegate = self
    }

    private var enabled: Bool { UserDefaults.standard.bool(forKey: PrefKey.autoAttendanceEnabled) }

    /// Call at launch, before iOS delivers a region event that relaunched the app.
    func start(_ container: ModelContainer) {
        self.container = container
        refresh()
    }

    /// Asks for Always access: the first prompt grants While Using, a second call offers the upgrade.
    func requestAlways() {
        manager.requestAlwaysAuthorization()
    }

    var permissionSummary: String {
        switch authorization {
        case .authorizedAlways: return "Always"
        case .authorizedWhenInUse: return "Only while using the app"
        case .denied, .restricted: return "Off"
        default: return "Not asked yet"
        }
    }

    /// One location fix for "Use current location". Asks for While Using access first if needed.
    func currentLocation() async -> CLLocation? {
        if mode == .checking, let fresh = manager.location, fresh.timestamp.timeIntervalSinceNow > -30 { return fresh }
        return await withCheckedContinuation { continuation in
            pendingFix.append(continuation)
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .denied, .restricted: resolveFix(nil)
            default: manager.requestLocation()
            }
        }
    }

    private func resolveFix(_ location: CLLocation?) {
        let waiting = pendingFix
        pendingFix = []
        waiting.forEach { $0.resume(returning: location) }
    }

    // MARK: Regions

    /// Re-syncs the watched classrooms with the timetable and settings.
    func refresh() {
        authorization = manager.authorizationStatus
        guard let container else { return }
        let ours = manager.monitoredRegions.filter { $0.identifier.hasPrefix(Self.regionPrefix) }
        guard enabled, authorization == .authorizedAlways else {
            ours.forEach { manager.stopMonitoring(for: $0) }
            manager.stopMonitoringSignificantLocationChanges()
            setMode(.off)
            return
        }

        var wanted: [String: CLCircularRegion] = [:]
        for site in Self.sitesByNextClass(in: container.mainContext) where wanted.count < Self.maxRegions {
            // iOS clamps a radius above maximumRegionMonitoringDistance itself.
            let radius = max(Double(site.radius), Self.minimumRegionRadius)
            // The radius is part of the id, so a changed radius replaces the watched region.
            let id = Self.regionPrefix + String(format: "%.5f,%.5f,%.0f", site.center.latitude, site.center.longitude, radius)
            guard wanted[id] == nil else { continue }
            let region = CLCircularRegion(center: site.center, radius: radius, identifier: id)
            region.notifyOnEntry = true
            region.notifyOnExit = true
            wanted[id] = region
        }
        for region in ours where wanted[region.identifier] == nil { manager.stopMonitoring(for: region) }
        let watched = Set(ours.map(\.identifier))
        for (id, region) in wanted where !watched.contains(id) { manager.startMonitoring(for: region) }
        manager.startMonitoringSignificantLocationChanges()
        evaluate(manager.location)
    }

    /// Distinct classroom sites of active classes, soonest class first, so the 20-region cap keeps the ones that matter next.
    private static func sitesByNextClass(in context: ModelContext) -> [(center: CLLocationCoordinate2D, radius: Int)] {
        let entries = (try? context.fetch(FetchDescriptor<TimetableEntry>())) ?? []
        let now = Date()
        let today = DateUtils.dayOfWeek(now)
        let nowHHMM = DateUtils.hhmm(now)
        func daysAway(_ e: TimetableEntry) -> Int {
            let d = (e.dayOfWeek - today + 7) % 7
            return d == 0 && e.endTime < nowHHMM ? 7 : d
        }
        return entries
            .filter { $0.isActive && $0.subject?.isArchived == false }
            .sorted { (daysAway($0), $0.startTime) < (daysAway($1), $1.startTime) }
            .compactMap(site)
    }

    /// The entry's own classroom, else its subject's.
    static func site(_ e: TimetableEntry) -> (center: CLLocationCoordinate2D, radius: Int)? {
        if let lat = e.latitude, let lng = e.longitude {
            return (CLLocationCoordinate2D(latitude: lat, longitude: lng), e.locationRadiusMeters)
        }
        if let s = e.subject, let lat = s.latitude, let lng = s.longitude {
            return (CLLocationCoordinate2D(latitude: lat, longitude: lng), s.locationRadiusMeters)
        }
        return nil
    }

    // MARK: Checking

    private struct Candidate {
        let entry: TimetableEntry
        let subject: Subject
        let session: AttendanceSession?
        let center: CLLocation
        let radius: Int
        let window: CheckWindow
    }

    /// Today's classes that can still be auto-marked: unmarked, not on a holiday, not covered by an event.
    private func candidates(on date: Date, in context: ModelContext) -> [Candidate] {
        let iso = DateUtils.isoString(date)
        let d = UserDefaults.standard
        let semester = SemesterRange(
            enabled: d.bool(forKey: PrefKey.semesterEnabled),
            start: d.string(forKey: PrefKey.semesterStart) ?? "",
            end: d.string(forKey: PrefKey.semesterEnd) ?? ""
        )
        guard semester.includes(iso) else { return [] }
        let holidays = (try? context.fetchCount(FetchDescriptor<Holiday>(predicate: #Predicate { $0.date == iso }))) ?? 0
        guard holidays == 0 else { return [] }
        let events = (try? context.fetch(FetchDescriptor<AttendedEvent>(predicate: #Predicate { $0.date == iso }))) ?? []
        let sessions = (try? context.fetch(FetchDescriptor<AttendanceSession>(predicate: #Predicate { $0.sessionDate == iso }))) ?? []
        let entries = (try? context.fetch(FetchDescriptor<TimetableEntry>())) ?? []
        let dwell = d.integer(forKey: PrefKey.autoAttendanceDwellMinutes)
        let timing = CheckTiming(rawValue: d.string(forKey: PrefKey.autoAttendanceCheckTiming) ?? "") ?? .fullClass

        return entries.compactMap { e -> Candidate? in
            guard DateUtils.isScheduled(e, on: date), let subject = e.subject, !subject.isArchived,
                  let site = Self.site(e) else { return nil }
            let session = sessions.first { $0.timetableEntryID == e.id }
            if let session, session.isRescheduledAway || session.units.contains(where: { $0.status != .unmarked }) { return nil }
            if EventOverlap.firstOverlapping(e.startTime, e.endTime, in: events) != nil { return nil }
            guard let window = AutoAttendanceWindow.resolve(
                classStart: e.startTime, classEnd: e.endTime,
                windowStart: e.autoMarkWindowStart, windowEnd: e.autoMarkWindowEnd,
                requiredMinutes: e.autoMarkRequiredMinutes,
                defaultDwellMinutes: dwell > 0 ? dwell : 5, defaultTiming: timing
            ) else { return nil }
            return Candidate(
                entry: e, subject: subject, session: session,
                center: CLLocation(latitude: site.center.latitude, longitude: site.center.longitude),
                radius: site.radius, window: window
            )
        }
    }

    private func evaluate(_ location: CLLocation?) {
        guard let container, enabled, authorization == .authorizedAlways else { setMode(.off); return }
        let context = container.mainContext
        let now = Date()
        lastCheck = now
        let iso = DateUtils.isoString(now)
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: now)
        let nowSeconds = (c.hour ?? 0) * 3600 + (c.minute ?? 0) * 60 + (c.second ?? 0)
        let defaults = UserDefaults.standard
        // A fix older than two minutes or vaguer than 100 m says nothing about this room.
        let fix = location.flatMap { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 100 && $0.timestamp.timeIntervalSinceNow > -120 ? $0 : nil }
        var next = Mode.off
        var marked: [String] = []

        for candidate in candidates(on: now, in: context) {
            let key = "first_seen_\(candidate.entry.id.uuidString)_\(iso)_\(candidate.window.start)"
            let firstSeen = defaults.double(forKey: key)
            guard AutoAttendanceWindow.isWithin(nowSeconds: nowSeconds, window: candidate.window, hasFirstSeen: firstSeen > 0) else {
                let untilStart = candidate.window.startMinute * 60 - nowSeconds
                if untilStart <= 0 {
                    defaults.removeObject(forKey: key)
                } else if untilStart <= Self.waitAheadSeconds, next == .off {
                    // Stay awake (coarse location) until the window opens, but only near the classroom.
                    let wake = max(Double(candidate.radius), Self.minimumRegionRadius)
                    if location.map({ $0.distance(from: candidate.center) - $0.horizontalAccuracy <= wake }) ?? true { next = .waiting }
                }
                continue
            }
            next = .checking
            guard let fix else { continue }
            guard fix.distance(from: candidate.center) <= Double(candidate.radius) else {
                defaults.removeObject(forKey: key)
                continue
            }
            if firstSeen == 0 {
                defaults.set(now.timeIntervalSince1970, forKey: key)
            } else if now.timeIntervalSince1970 - firstSeen >= Double(candidate.window.effectiveRequiredSeconds) {
                markPresent(candidate, on: iso, in: context)
                defaults.removeObject(forKey: key)
                marked.append(candidate.subject.name)
            }
        }

        if !marked.isEmpty {
            try? context.save()
            WidgetSnapshotWriter.update(context)
            for name in marked { notify(name) }
            // Marking may have closed the last open window.
            return evaluate(location)
        }
        setMode(next)
    }

    private func markPresent(_ c: Candidate, on iso: String, in context: ModelContext) {
        let session: AttendanceSession
        if let existing = c.session {
            session = existing
        } else {
            session = AttendanceSession(
                sessionDate: iso, startTime: c.entry.startTime, endTime: c.entry.endTime,
                expectedUnitCount: c.entry.attendanceUnitCount
            )
            session.timetableEntryID = c.entry.id
            context.insert(session)
            session.subject = c.subject
        }
        session.autoMarked = true
        if session.notes.isEmpty {
            let span = c.window.hasCustomWindow
                ? " during \(DateUtils.displayTime(c.window.start))–\(DateUtils.displayTime(c.window.end))" : ""
            session.notes = "Auto-marked Present via location (\(c.window.requiredMinutes)+ min\(span))"
        }
        let indices = Set(session.units.map(\.unitIndex)).union(0..<max(1, session.expectedUnitCount))
        for index in indices {
            if let unit = session.units.first(where: { $0.unitIndex == index }) {
                unit.status = .present
                unit.markedAt = Date()
            } else {
                let unit = AttendanceUnit(unitIndex: index, status: .present)
                context.insert(unit)
                unit.session = session
            }
        }
    }

    private func notify(_ subjectName: String) {
        let content = UNMutableNotificationContent()
        content.title = "Marked present"
        content.body = "You were in the classroom for \(subjectName), so it's marked Present."
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "auto-\(UUID().uuidString)", content: content, trigger: nil)
        )
    }

    private func setMode(_ new: Mode) {
        guard new != mode else { return }
        mode = new
        timer?.invalidate()
        timer = nil
        guard new != .off else {
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
            return
        }
        // Coarse updates while waiting are cheap and keep the app running until the window opens.
        manager.desiredAccuracy = new == .checking ? kCLLocationAccuracyNearestTenMeters : kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
        // Updates can stall while standing still, so re-check on a timer too.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate(self?.manager.location) }
        }
    }

    // MARK: CLLocationManagerDelegate (called on the main thread, where the manager was made)

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            switch manager.authorizationStatus {
            case .notDetermined: break
            case .denied, .restricted: resolveFix(nil)
            default: if !pendingFix.isEmpty { manager.requestLocation() }
            }
            refresh()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            if !pendingFix.isEmpty { resolveFix(locations.last) }
            // Updates come about once a second; the dwell is timed in minutes.
            if Date().timeIntervalSince(lastCheck) >= 15 { evaluate(locations.last) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { resolveFix(nil) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        MainActor.assumeIsolated { refresh() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        MainActor.assumeIsolated { refresh() }
    }
}
