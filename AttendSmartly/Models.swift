import Foundation
import SwiftData

enum AttendanceStatus: String, CaseIterable {
    case unmarked = "UNMARKED"
    case present = "PRESENT"
    case absent = "ABSENT"
    case bunked = "BUNKED"
    case cancelled = "CANCELLED"
    /// Missed for an attended event (OD). Counts neither for nor against attendance.
    case eventAttended = "EVENT_ATTENDED"

    static func parse(_ raw: String?) -> AttendanceStatus {
        switch (raw ?? "").trimmingCharacters(in: .whitespaces).uppercased() {
        case "PRESENT", "ATTENDED", "YES": return .present
        case "ABSENT", "MISSED", "NO": return .absent
        case "BUNKED": return .bunked
        case "CANCELLED", "CANCELED", "HOLIDAY": return .cancelled
        case "EVENT_ATTENDED", "EVENT", "ON_DUTY", "OD": return .eventAttended
        default: return .unmarked
        }
    }
}

/// Mirrors the Android SubjectEntity. Dates are ISO strings (yyyy-MM-dd) and
/// times are "HH:mm" strings, exactly like the Android backup format.
@Model
final class Subject {
    var id: UUID = UUID()
    var name: String = ""
    var code: String = ""
    var type: String = "Lecture"
    var teacherName: String = ""
    var room: String = ""
    var colorValue: Int = 0xFF2196F3
    var iconName: String = "Book"
    var targetPercentage: Double = 75
    var notes: String = ""
    var isArchived: Bool = false
    var defaultSessionDurationMinutes: Int = 60
    var attendanceUnitMinutes: Int = 60
    var defaultAttendanceUnits: Int = 1
    var defaultReminderMinutes: Int = 10
    /// Classroom location for GPS auto-attendance.
    var latitude: Double?
    var longitude: Double?
    var locationRadiusMeters: Int = 50
    var createdAt: Date = Date()

    @Relationship(deleteRule: .cascade, inverse: \TimetableEntry.subject)
    var timetableEntries: [TimetableEntry] = []

    @Relationship(deleteRule: .cascade, inverse: \AttendanceSession.subject)
    var sessions: [AttendanceSession] = []

    init(name: String) {
        self.name = name
    }
}

@Model
final class TimetableEntry {
    var id: UUID = UUID()
    /// 1 = Monday ... 7 = Sunday (same as Android)
    var dayOfWeek: Int = 1
    var startTime: String = "09:00"
    var endTime: String = "10:00"
    var startDate: String = ""
    var endDate: String = ""
    var repeatType: String = "WEEKLY"
    var attendanceUnitCount: Int = 1
    var roomOverride: String = ""
    var teacherOverride: String = ""
    var notes: String = ""
    var isActive: Bool = true
    var reminderMinutes: Int = 10
    /// This class's own classroom; nil uses the subject's.
    var latitude: Double?
    var longitude: Double?
    var locationRadiusMeters: Int = 50
    /// Optional HH:mm check window inside the class, and the minutes to stay in it (nil uses Settings).
    var autoMarkWindowStart: String?
    var autoMarkWindowEnd: String?
    var autoMarkRequiredMinutes: Int?
    var subject: Subject?

    init() {}
}

extension Subject {
    /// Subjects whose names share a first word ("VCP-II VSR Lab", "VCP-II Gynae") form one course.
    /// Only courses with two or more subjects are returned, sorted by name.
    static func courseGroups(_ subjects: [Subject]) -> [(name: String, subjects: [Subject])] {
        func firstWord(_ s: Subject) -> String {
            s.name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        }
        return Dictionary(grouping: subjects) { firstWord($0).lowercased() }
            .filter { !$0.key.isEmpty && $0.value.count > 1 }
            .map { (name: firstWord($0.value[0]), subjects: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

extension TimetableEntry {
    /// Moves attendance records back to their class's subject. A class reassigned to another
    /// subject (or wrongly matched by the timetable scanner) used to leave its records behind,
    /// so the old subject kept counting them. Returns how many records moved.
    @discardableResult
    static func syncSessionSubjects(in context: ModelContext) throws -> Int {
        let entries = try context.fetch(FetchDescriptor<TimetableEntry>())
        let subjectByEntry = Dictionary(entries.compactMap { e in e.subject.map { (e.id, $0) } },
                                        uniquingKeysWith: { first, _ in first })
        var moved = 0
        for session in try context.fetch(FetchDescriptor<AttendanceSession>()) {
            guard let id = session.timetableEntryID, let subject = subjectByEntry[id],
                  session.subject?.id != subject.id else { continue }
            session.subject = subject
            moved += 1
        }
        if moved > 0 { try context.save() }
        return moved
    }
}

@Model
final class AttendanceSession {
    var id: UUID = UUID()
    var sessionDate: String = ""
    var startTime: String = "09:00"
    var endTime: String = "10:00"
    var expectedUnitCount: Int = 1
    var notes: String = ""
    var isRescheduled: Bool = false
    var timetableEntryID: UUID?
    /// Marked Present by GPS auto-attendance.
    var autoMarked: Bool = false
    var createdAt: Date = Date()
    var subject: Subject?

    @Relationship(deleteRule: .cascade, inverse: \AttendanceUnit.session)
    var units: [AttendanceUnit] = []

    /// The original slot of a class moved to another day (see HomeView.reschedule).
    var isRescheduledAway: Bool { isRescheduled && notes.hasPrefix("Rescheduled to") }

    init(sessionDate: String, startTime: String, endTime: String, expectedUnitCount: Int) {
        self.sessionDate = sessionDate
        self.startTime = startTime
        self.endTime = endTime
        self.expectedUnitCount = max(1, expectedUnitCount)
    }
}

@Model
final class AttendanceUnit {
    var id: UUID = UUID()
    var unitIndex: Int = 0
    var statusRaw: String = AttendanceStatus.unmarked.rawValue
    var markedAt: Date = Date()
    var session: AttendanceSession?

    var status: AttendanceStatus {
        get { AttendanceStatus(rawValue: statusRaw) ?? .unmarked }
        set { statusRaw = newValue.rawValue }
    }

    init(unitIndex: Int, status: AttendanceStatus) {
        self.unitIndex = unitIndex
        self.statusRaw = status.rawValue
    }
}

@Model
final class Holiday {
    var id: UUID = UUID()
    var date: String = ""
    var title: String = "Holiday"
    var notes: String = ""

    init(date: String, title: String) {
        self.date = date
        self.title = title
    }
}

/// An event the student attended instead of class (mirrors the Android EventEntity).
/// Classes overlapping its time window are marked Event Attended.
@Model
final class AttendedEvent {
    var id: UUID = UUID()
    var date: String = ""
    var title: String = "Event"
    var startTime: String = "09:00"
    var endTime: String = "17:00"
    var location: String = ""
    var organizer: String = ""
    var notes: String = ""
    var createdAt: Date = Date()

    init(date: String, title: String, startTime: String, endTime: String) {
        self.date = date
        self.title = title
        self.startTime = startTime
        self.endTime = endTime
    }
}
