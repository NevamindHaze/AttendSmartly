import XCTest
import SwiftData
import CoreGraphics
@testable import AttendSmartly

final class AttendSmartlyTests: XCTestCase {
    func testAttendanceSummaryCountsPresentAndAbsentUnitsButExcludesCancelled() {
        let summary = AttendanceCalculator.summary(
            statuses: [.present, .present, .absent, .bunked, .cancelled, .unmarked]
        )

        XCTAssertEqual(summary.present, 2)
        XCTAssertEqual(summary.absent, 2)
        XCTAssertEqual(summary.cancelled, 1)
        XCTAssertEqual(summary.conducted, 4)
        XCTAssertEqual(summary.percentage, 50, accuracy: 0.001)
    }

    func testSafeBunkAndRecoveryBoundaries() {
        let safeBunk = AttendanceCalculator.summary(
            statuses: Array(repeating: .present, count: 12) + Array(repeating: .absent, count: 3),
            target: 75
        )
        XCTAssertEqual(safeBunk.percentage, 80, accuracy: 0.001)
        XCTAssertEqual(safeBunk.safeBunks, 1)

        let recovery = AttendanceCalculator.summary(
            statuses: Array(repeating: .present, count: 3) + Array(repeating: .absent, count: 2),
            target: 75
        )
        XCTAssertEqual(recovery.requiredUnits, 3)
    }

    func testOneHundredPercentTargetCannotRecoverAfterAnAbsence() {
        let summary = AttendanceCalculator.summary(statuses: [.present, .absent], target: 100)

        XCTAssertEqual(summary.requiredUnits, Int.max)
        XCTAssertEqual(summary.safeBunks, 0)
    }

    func testScheduleDateBoundsAreInclusiveAndRespectWeekdayAndActiveState() throws {
        let selectedDate = try makeDate("2026-10-26")
        let entry = TimetableEntry()
        entry.dayOfWeek = DateUtils.dayOfWeek(selectedDate)
        entry.startDate = "2026-10-26"
        entry.endDate = "2026-10-26"

        XCTAssertTrue(DateUtils.isScheduled(entry, on: selectedDate), "Both date boundaries are inclusive.")

        entry.startDate = "2026-10-27"
        XCTAssertFalse(DateUtils.isScheduled(entry, on: selectedDate), "A future start date must hide the class.")

        entry.startDate = ""
        entry.endDate = "2026-10-25"
        XCTAssertFalse(DateUtils.isScheduled(entry, on: selectedDate), "An expired end date must hide the class.")

        entry.endDate = ""
        entry.isActive = false
        XCTAssertFalse(DateUtils.isScheduled(entry, on: selectedDate), "Inactive entries must not appear as scheduled.")

        entry.isActive = true
        entry.dayOfWeek = entry.dayOfWeek % 7 + 1
        XCTAssertFalse(DateUtils.isScheduled(entry, on: selectedDate), "An entry for another weekday must not match.")
    }

    func testWeekdaySelectionResolvesWithinTheReferenceWeek() throws {
        let referenceDate = try makeDate("2026-10-28") // Wednesday
        let monday = DateUtils.date(forDayOfWeek: 1, inWeekContaining: referenceDate)
        let sunday = DateUtils.date(forDayOfWeek: 7, inWeekContaining: referenceDate)

        XCTAssertEqual(DateUtils.isoString(monday), "2026-10-26")
        XCTAssertEqual(DateUtils.isoString(sunday), "2026-11-01")
    }

    func testAndroidBackupFixtureImportsAndExportsCoreRelationships() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let fixtureURL = try XCTUnwrap(
            Bundle(for: type(of: self)).url(forResource: "android-backup", withExtension: "json")
        )
        let fixture = try Data(contentsOf: fixtureURL)

        let result = try BackupService.importData(fixture, into: context, replaceExisting: true)
        XCTAssertEqual(result.subjects, 1)
        XCTAssertEqual(result.entries, 1)
        XCTAssertEqual(result.sessions, 1)
        XCTAssertEqual(result.units, 2)
        XCTAssertEqual(result.holidays, 1)
        XCTAssertEqual(result.skipped, 0)

        let subject = try XCTUnwrap(context.fetch(FetchDescriptor<Subject>()).first)
        let entry = try XCTUnwrap(context.fetch(FetchDescriptor<TimetableEntry>()).first)
        let session = try XCTUnwrap(context.fetch(FetchDescriptor<AttendanceSession>()).first)
        let units = try context.fetch(FetchDescriptor<AttendanceUnit>())
        let holiday = try XCTUnwrap(context.fetch(FetchDescriptor<Holiday>()).first)

        XCTAssertEqual(subject.name, "Mathematics")
        XCTAssertEqual(subject.code, "MATH101")
        XCTAssertEqual(entry.subject?.id, subject.id)
        XCTAssertEqual(entry.startDate, "2026-01-12")
        XCTAssertEqual(entry.endDate, "2026-12-21")
        XCTAssertEqual(session.subject?.id, subject.id)
        XCTAssertEqual(session.timetableEntryID, entry.id)
        XCTAssertEqual(session.sessionDate, "2026-10-26")
        XCTAssertEqual(units.map(\.statusRaw).sorted(), ["ABSENT", "PRESENT"])
        XCTAssertEqual(holiday.date, "2026-12-25")
        XCTAssertEqual(holiday.title, "Winter holiday")

        let exported = try BackupService.exportData(from: context)
        let backup = try JSONDecoder().decode(BackupFile.self, from: exported)
        XCTAssertEqual(backup.subjects?.first?.name, "Mathematics")
        XCTAssertEqual(backup.timetableEntries?.first?.startDate, "2026-01-12")
        XCTAssertEqual(backup.timetableEntries?.first?.endDate, "2026-12-21")
        XCTAssertEqual(backup.sessions?.first?.timetableEntryId, backup.timetableEntries?.first?.id)
        XCTAssertEqual(backup.units?.compactMap(\.status).sorted(), ["ABSENT", "PRESENT"])
        XCTAssertEqual(backup.holidays?.first?.title, "Winter holiday")
    }

    func testMergingTheSameBackupTwiceDoesNotDuplicateData() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let fixtureURL = try XCTUnwrap(
            Bundle(for: type(of: self)).url(forResource: "android-backup", withExtension: "json")
        )
        let fixture = try Data(contentsOf: fixtureURL)

        _ = try BackupService.importData(fixture, into: context, replaceExisting: true)
        let second = try BackupService.importData(fixture, into: context, replaceExisting: false)

        XCTAssertEqual(second.subjects, 0)
        XCTAssertEqual(second.entries, 0)
        XCTAssertEqual(second.sessions, 0)
        XCTAssertEqual(second.units, 0)
        XCTAssertEqual(second.holidays, 0)
        XCTAssertGreaterThan(second.alreadyPresent, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Subject>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TimetableEntry>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<AttendanceSession>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<AttendanceUnit>()).count, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Holiday>()).count, 1)
    }

    // MARK: Timetable scanner

    func testScannerReadsCommonTimeFormats() {
        XCTAssertEqual(TimetableScanner.timeRange("9:00-10:00")?.0, "09:00")
        XCTAssertEqual(TimetableScanner.timeRange("9:00-10:00")?.1, "10:00")
        XCTAssertEqual(TimetableScanner.timeRange("2-4 pm")?.0, "14:00")
        XCTAssertEqual(TimetableScanner.timeRange("2-4 pm")?.1, "16:00")
        XCTAssertEqual(TimetableScanner.timeRange("11-1 pm")?.0, "11:00")
        XCTAssertEqual(TimetableScanner.timeRange("11-1 pm")?.1, "13:00")
        XCTAssertEqual(TimetableScanner.timeRange("11 am to 1 pm")?.1, "13:00")
        XCTAssertEqual(TimetableScanner.timeRange("09.00 – 10.00")?.0, "09:00")
        XCTAssertEqual(TimetableScanner.timeRange("4-6")?.0, "16:00")
        XCTAssertNil(TimetableScanner.timeRange("Anatomy"))
        XCTAssertEqual(TimetableScanner.dayIndex("Thurs"), 4)
        XCTAssertEqual(TimetableScanner.dayIndex("SUNDAY"), 7)
        XCTAssertNil(TimetableScanner.dayIndex("Monsoon"))
    }

    func testScannerReadsGridWithDaysDownTheSide() {
        func t(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> ScannedText {
            ScannedText(text: text, box: CGRect(x: x, y: y, width: w, height: h))
        }
        let slots = ["9:00-10:00", "10:00-11:00", "11-12", "2-4 pm"]
        var items = [t("Day", 0.02, 0.05, 0.1, 0.03)]
        for (i, slot) in slots.enumerated() {
            items.append(t(slot, 0.16 + CGFloat(i) * 0.2, 0.05, 0.18, 0.03))
        }
        items += [
            t("Monday", 0.02, 0.20, 0.12, 0.03),
            t("Tuesday", 0.02, 0.40, 0.12, 0.03),
            t("Anatomy", 0.18, 0.20, 0.12, 0.03),
            t("LH-1", 0.18, 0.24, 0.08, 0.02),
            t("Physiology", 0.38, 0.20, 0.14, 0.03),
            t("Surgery Lab", 0.56, 0.40, 0.34, 0.03),
            t("Lunch", 0.78, 0.20, 0.1, 0.03),
        ]

        let found = TimetableScanner.parse(items)
        XCTAssertEqual(found, [
            ScannedClass(day: 1, start: "09:00", end: "10:00", name: "Anatomy"),
            ScannedClass(day: 1, start: "10:00", end: "11:00", name: "Physiology"),
            ScannedClass(day: 2, start: "11:00", end: "16:00", name: "Surgery Lab"),
        ])
    }

    func testScannerReadsGridWithDaysAcrossTheTopAndMergesDoubleSlots() {
        func t(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> ScannedText {
            ScannedText(text: text, box: CGRect(x: x, y: y, width: w, height: h))
        }
        var items = [t("Time", 0.02, 0.02, 0.1, 0.03)]
        for (i, day) in ["Mon", "Tue", "Wed"].enumerated() {
            items.append(t(day, 0.2 + CGFloat(i) * 0.2, 0.02, 0.1, 0.03))
        }
        for (i, slot) in ["9.00-10.00", "10.00-11.00", "1.00-2.00"].enumerated() {
            items.append(t(slot, 0.02, 0.12 + CGFloat(i) * 0.1, 0.14, 0.03))
        }
        items += [
            t("VSR Lab", 0.2, 0.12, 0.12, 0.03),
            t("VSR Lab", 0.2, 0.22, 0.12, 0.03),
            t("VMD Theory", 0.4, 0.32, 0.15, 0.03),
            t("Pharmacology", 0.6, 0.12, 0.15, 0.03),
        ]

        let found = TimetableScanner.parse(items)
        XCTAssertEqual(found, [
            ScannedClass(day: 1, start: "09:00", end: "11:00", name: "VSR Lab"),
            ScannedClass(day: 2, start: "13:00", end: "14:00", name: "VMD Theory"),
            ScannedClass(day: 3, start: "09:00", end: "10:00", name: "Pharmacology"),
        ])
    }

    func testScannerReadsSingleLineList() {
        let items = [
            ScannedText(text: "Monday 9:00-10:00 Anatomy", box: CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.03)),
            ScannedText(text: "Friday 2-4 pm Surgery Lab", box: CGRect(x: 0.1, y: 0.2, width: 0.6, height: 0.03)),
        ]
        XCTAssertEqual(TimetableScanner.parse(items), [
            ScannedClass(day: 1, start: "09:00", end: "10:00", name: "Anatomy"),
            ScannedClass(day: 5, start: "14:00", end: "16:00", name: "Surgery Lab"),
        ])
    }

    // MARK: Widget snapshot

    func testWidgetSnapshotPicksTodaysClassesAndRespectsHolidays() throws {
        let monday = try XCTUnwrap(DateUtils.date(fromISO: "2026-10-26"))
        let item = WidgetSnapshot.ClassItem(
            weekday: 1, date: nil, startTime: "09:00", endTime: "10:00", name: "Anatomy",
            room: "", colorARGB: 0, startDate: "", endDate: ""
        )
        var snapshot = WidgetSnapshot(
            generatedAt: monday, userName: "Marshal", percentage: 80, target: 75, present: 8, conducted: 10,
            message: "", classes: [item], holidays: [:], skipped: []
        )
        XCTAssertEqual(snapshot.classes(on: monday).map(\.name), ["Anatomy"])

        snapshot.skipped = ["2026-10-26|09:00|Anatomy"]
        XCTAssertTrue(snapshot.classes(on: monday).isEmpty)

        snapshot.skipped = []
        snapshot.holidays = ["2026-10-26": "Diwali"]
        XCTAssertTrue(snapshot.classes(on: monday).isEmpty)
    }

    // MARK: Assignments

    func testAssignmentStatusCoversEveryCase() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-26T12:00:00Z"))
        let hour: TimeInterval = 3600
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))

        XCTAssertEqual(AssignmentStatus.of(due: now.addingTimeInterval(5 * hour), completedAt: nil, now: now, calendar: utc), .dueToday)
        XCTAssertEqual(AssignmentStatus.of(due: now.addingTimeInterval(30 * hour), completedAt: nil, now: now, calendar: utc), .dueSoon)
        XCTAssertEqual(AssignmentStatus.of(due: now.addingTimeInterval(5 * 24 * hour), completedAt: nil, now: now, calendar: utc), .upcoming)
        XCTAssertEqual(
            AssignmentStatus.of(due: now.addingTimeInterval(-2 * 24 * hour), completedAt: nil, now: now, calendar: utc),
            .overdue(by: 2 * 24 * hour)
        )
        XCTAssertEqual(
            AssignmentStatus.of(due: now, completedAt: now.addingTimeInterval(-hour), now: now, calendar: utc),
            .doneOnTime
        )
        XCTAssertEqual(
            AssignmentStatus.of(due: now, completedAt: now.addingTimeInterval(3 * hour), now: now, calendar: utc),
            .doneLate(by: 3 * hour)
        )
        XCTAssertEqual(AssignmentStatus.overdue(by: 2 * 24 * hour).label, "Overdue by 2 days")
        XCTAssertEqual(AssignmentStatus.doneLate(by: 3 * hour).label, "Done 3 hours late")
    }

    func testDueDateIsEndOfDaySevenDaysAfterItWasSet() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let assigned = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-26T09:30:00Z"))
        let due = Assignment.dueDate(assignedOn: assigned, days: 7, calendar: utc)
        XCTAssertEqual(ISO8601DateFormatter().string(from: due), "2026-11-02T23:59:00Z")

        let a = Assignment(title: "Case report", dueDate: due, assignedDate: assigned)
        let thursday = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-29T10:00:00Z"))
        XCTAssertEqual(a.daysLeft(now: thursday, calendar: utc), 4)
        XCTAssertEqual(a.daysLeft(now: due, calendar: utc), 0)
    }

    func testNextNumberCountsPerSubjectAndKind() throws {
        let surgery = UUID(), anatomy = UUID()
        let p1 = Assignment(title: "", dueDate: Date(), subjectID: surgery)
        p1.kind = AssignmentKind.practical.rawValue
        p1.number = 1
        let p4 = Assignment(title: "", dueDate: Date(), subjectID: surgery)
        p4.kind = AssignmentKind.practical.rawValue
        p4.number = 4
        let other = Assignment(title: "Essay", dueDate: Date(), subjectID: anatomy)
        other.kind = AssignmentKind.practical.rawValue
        other.number = 9
        let all = [p1, p4, other]

        XCTAssertEqual(Assignment.nextNumber(subjectID: surgery, kind: .practical, among: all), 5)
        XCTAssertEqual(Assignment.nextNumber(subjectID: surgery, kind: .project, among: all), 1)
        XCTAssertEqual(Assignment.nextNumber(subjectID: surgery, kind: .practical, among: all, excluding: p4), 2)
        XCTAssertEqual(p4.displayTitle, "Practical 4")
        XCTAssertEqual(other.displayTitle, "Practical 9: Essay")
    }

    func testKnownInstructorsPreferSameTypeThenNewest() throws {
        let surgery = UUID()
        func make(_ name: String, _ kind: AssignmentKind, _ age: TimeInterval) -> Assignment {
            let a = Assignment(title: "x", dueDate: Date(), subjectID: surgery)
            a.kind = kind.rawValue
            a.instructor = name
            a.createdAt = Date(timeIntervalSince1970: 1_000_000 - age)
            return a
        }
        let all = [
            make("Dr. Old", .practical, 300),
            make("Dr. Rao", .practical, 100),
            make("Dr. Lee", .assignment, 0),
            make("dr. rao", .assignment, 50),
            make("", .practical, 0)
        ]

        XCTAssertEqual(Assignment.knownInstructors(subjectID: surgery, kind: .practical, among: all), ["Dr. Rao", "Dr. Old", "Dr. Lee"])
        XCTAssertEqual(Assignment.knownInstructors(subjectID: surgery, kind: .assignment, among: all), ["Dr. Lee", "dr. rao", "Dr. Old"])
        XCTAssertEqual(Assignment.knownInstructors(subjectID: UUID(), kind: .practical, among: all), [])
        XCTAssertEqual(Assignment.knownInstructors(subjectID: nil, kind: .practical, among: all), [])
    }

    func testEveryGroupingPutsEachAssignmentInExactlyOneSection() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-26T12:00:00Z"))
        let day: TimeInterval = 86_400
        let surgery = Subject(name: "Surgery")
        let overdue = Assignment(title: "A", dueDate: now - 2 * day, subjectID: surgery.id)
        let soon = Assignment(title: "B", dueDate: now + 1.5 * day, subjectID: surgery.id)
        soon.kind = AssignmentKind.practical.rawValue
        let later = Assignment(title: "C", dueDate: now + 9 * day, subjectID: UUID())
        let open = [overdue, soon, later]

        let due = AssignmentGrouping.due.sections(of: open, subjects: [surgery], now: now)
        XCTAssertEqual(due.map(\.title), ["Overdue", "Due in the next 3 days", "Later"])
        XCTAssertEqual(AssignmentGrouping.subject.sections(of: open, subjects: [surgery], now: now).map(\.title), ["Surgery", "No subject"])
        XCTAssertEqual(AssignmentGrouping.type.sections(of: open, subjects: [surgery], now: now).map(\.title), ["Assignment", "Practical"])
        for grouping in AssignmentGrouping.allCases {
            let sections = grouping.sections(of: open, subjects: [surgery], now: now)
            XCTAssertEqual(sections.flatMap(\.items).count, open.count, "\(grouping)")
            XCTAssertEqual(Set(sections.map(\.id)).count, sections.count, "\(grouping)")
        }

        overdue.completedAt = now
        soon.completedAt = now
        XCTAssertEqual(
            AssignmentGrouping.due.sections(of: [overdue, soon], subjects: [], now: now).map(\.title),
            ["Handed in late", "Handed in on time"]
        )
    }

    func testAssignmentsSurviveBackupRoundTripWithoutDuplicates() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let subject = Subject(name: "Surgery")
        context.insert(subject)
        let due = Date(timeIntervalSince1970: 1_793_000_000)
        let done = Assignment(title: "Case report", dueDate: due, subjectID: subject.id)
        done.completedAt = due.addingTimeInterval(-3600)
        done.kind = AssignmentKind.practical.rawValue
        done.number = 3
        done.instructor = "Dr. Rao"
        context.insert(done)
        context.insert(Assignment(title: "Reading log", dueDate: due.addingTimeInterval(86_400)))
        try context.save()

        let exported = try BackupService.exportData(from: context)

        let fresh = ModelContext(try makeContainer())
        let first = try BackupService.importData(exported, into: fresh, replaceExisting: true)
        XCTAssertEqual(first.assignments, 2)
        let restored = try fresh.fetch(FetchDescriptor<Assignment>(sortBy: [SortDescriptor(\.dueDate)]))
        XCTAssertEqual(restored.map(\.displayTitle), ["Practical 3: Case report", "Reading log"])
        XCTAssertEqual(restored.first?.instructor, "Dr. Rao")
        let restoredSubject = try XCTUnwrap(fresh.fetch(FetchDescriptor<Subject>()).first)
        XCTAssertEqual(restored.first?.subjectID, restoredSubject.id)
        XCTAssertEqual(restored.first?.status(now: due), .doneOnTime)
        XCTAssertNil(restored.last?.completedAt)

        let second = try BackupService.importData(exported, into: fresh, replaceExisting: false)
        XCTAssertEqual(second.assignments, 0)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<Assignment>()).count, 2)
    }

    func testInvalidBackupIsRejected() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        XCTAssertThrowsError(
            try BackupService.importData(Data("not an AttendSmartly backup".utf8), into: context, replaceExisting: false)
        )
    }

    // MARK: Core v4 port: events, holiday ranges, reports, reminders

    func testEventAttendedIsExcludedFromAttendance() {
        let summary = AttendanceCalculator.summary(statuses: [.present, .absent, .eventAttended, .eventAttended])
        XCTAssertEqual(summary.conducted, 2)
        XCTAssertEqual(summary.eventAttended, 2)
        XCTAssertEqual(summary.percentage, 50, accuracy: 0.001)
        XCTAssertEqual(AttendanceStatus.parse("OD"), .eventAttended)
        XCTAssertEqual(AttendanceStatus.parse("EVENT_ATTENDED"), .eventAttended)
    }

    func testEventOverlapMatchesAndroidBoundaries() {
        XCTAssertTrue(EventOverlap.overlaps(classStart: "09:00", classEnd: "10:00", eventStart: "09:30", eventEnd: "12:00"))
        XCTAssertFalse(EventOverlap.overlaps(classStart: "09:00", classEnd: "10:00", eventStart: "10:00", eventEnd: "12:00"),
                       "Touching end points don't overlap.")
        XCTAssertFalse(EventOverlap.overlaps(classStart: "09:00", classEnd: "10:00", eventStart: "12:00", eventEnd: "11:00"),
                       "An inverted event window never overlaps.")
        XCTAssertTrue(EventOverlap.overlaps(classStart: "09:00", classEnd: "09:00", eventStart: "08:00", eventEnd: "09:01"),
                      "A zero-length class still occupies its start minute.")
    }

    func testEventMarksOverlappingClassesKeepsManualMarksAndRevertsOnDelete() throws {
        let context = ModelContext(try makeContainer())
        let day = try makeDate("2026-10-26")
        let subject = Subject(name: "Physics")
        context.insert(subject)
        func entry(_ start: String, _ end: String) -> TimetableEntry {
            let e = TimetableEntry()
            e.dayOfWeek = DateUtils.dayOfWeek(day)
            e.startTime = start
            e.endTime = end
            context.insert(e)
            e.subject = subject
            return e
        }
        let morning = entry("09:00", "10:00")
        _ = entry("11:00", "12:00")
        let afternoon = entry("14:00", "15:00")

        // A manual Present mark on the morning class must survive the event.
        let marked = AttendanceSession(sessionDate: "2026-10-26", startTime: "09:00", endTime: "10:00", expectedUnitCount: 1)
        marked.timetableEntryID = morning.id
        context.insert(marked)
        marked.subject = subject
        let present = AttendanceUnit(unitIndex: 0, status: .present)
        context.insert(present)
        present.session = marked
        try context.save()

        let event = AttendedEvent(date: "2026-10-26", title: "Hackathon", startTime: "09:30", endTime: "12:30")
        context.insert(event)
        let count = try EventService.apply(event, previous: nil, overrideMarks: false, in: context)
        XCTAssertEqual(count, 1, "Only the unmarked 11:00 class is newly marked.")
        XCTAssertEqual(present.status, .present)

        let sessions = try context.fetch(FetchDescriptor<AttendanceSession>())
        let eleven = try XCTUnwrap(sessions.first { $0.startTime == "11:00" })
        XCTAssertEqual(eleven.units.map(\.status), [.eventAttended])
        XCTAssertEqual(eleven.notes, "Event: Hackathon")
        XCTAssertNil(sessions.first { $0.timetableEntryID == afternoon.id }, "Classes outside the window are untouched.")

        try EventService.apply(event, previous: nil, overrideMarks: true, in: context)
        XCTAssertEqual(present.status, .eventAttended, "Overwrite replaces manual marks.")

        try EventService.delete(event, in: context)
        XCTAssertEqual(eleven.units.map(\.status), [.unmarked])
        XCTAssertEqual(eleven.notes, "")
        XCTAssertTrue(try context.fetch(FetchDescriptor<AttendedEvent>()).isEmpty)
    }

    func testRenamingAnEventUpdatesItsClassNotes() throws {
        let context = ModelContext(try makeContainer())
        let day = try makeDate("2026-10-26")
        let subject = Subject(name: "Physics")
        context.insert(subject)
        let e = TimetableEntry()
        e.dayOfWeek = DateUtils.dayOfWeek(day)
        context.insert(e)
        e.subject = subject
        let event = AttendedEvent(date: "2026-10-26", title: "Tech Fest", startTime: "09:00", endTime: "12:00")
        context.insert(event)
        try EventService.apply(event, previous: nil, overrideMarks: false, in: context)

        let before = EventService.Window(date: event.date, start: event.startTime, end: event.endTime, title: event.title)
        event.title = "Hackathon"
        try EventService.apply(event, previous: before, overrideMarks: false, in: context)
        let session = try XCTUnwrap(try context.fetch(FetchDescriptor<AttendanceSession>()).first)
        XCTAssertEqual(session.notes, "Event: Hackathon")
        XCTAssertEqual(session.units.map(\.status), [.eventAttended])
    }

    func testDuplicateAssignmentsInOneBackupImportOnce() throws {
        let context = ModelContext(try makeContainer())
        let row = #"{"title":"Lab record","dueDate":1793000000000,"kind":"Assignment","number":0}"#
        let json = #"{"subjects":[],"assignments":["# + row + "," + row + "]}"
        let result = try BackupService.importData(Data(json.utf8), into: context, replaceExisting: false)
        XCTAssertEqual(result.assignments, 1)
        XCTAssertEqual(result.alreadyPresent, 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Assignment>()), 1)
    }

    func testAndroidHolidayRangesEventsAndLabSubjectsImport() throws {
        let context = ModelContext(try makeContainer())
        let existing = Subject(name: "DAA")
        existing.type = "Lecture"
        context.insert(existing)
        try context.save()

        let json = """
        {"subjects":[{"id":1,"name":"DAA","type":"Lab"},{"id":2,"name":"daa","type":"Lecture"}],
         "holidays":[{"date":"2026-12-24","endDate":"2026-12-26","title":"Winter break"},
                     {"date":"2026-11-01","endDate":"","title":"Founders day"}],
         "events":[{"date":"2026-10-26","title":"Tech Fest","startTime":"10:00","endTime":"14:00","location":"Hall A"}]}
        """
        let result = try BackupService.importData(Data(json.utf8), into: context, replaceExisting: false)
        XCTAssertEqual(result.subjects, 1, "DAA Lab is new; daa Lecture matches the existing DAA Lecture.")
        XCTAssertEqual(result.holidays, 4)
        XCTAssertEqual(result.events, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Holiday>()).map(\.date).sorted(),
                       ["2026-11-01", "2026-12-24", "2026-12-25", "2026-12-26"])

        let again = try BackupService.importData(Data(json.utf8), into: context, replaceExisting: false)
        XCTAssertEqual(again.holidays, 0)
        XCTAssertEqual(again.events, 0)

        let exported = try JSONDecoder().decode(BackupFile.self, from: BackupService.exportData(from: context))
        XCTAssertEqual(exported.events?.first?.location, "Hall A")
    }

    func testReportCSVEscapesAndExcludesHolidays() throws {
        let context = ModelContext(try makeContainer())
        let subject = Subject(name: "Maths \"A\"")
        context.insert(subject)
        for (date, status) in [("2026-10-26", AttendanceStatus.present), ("2026-10-27", .absent)] {
            let s = AttendanceSession(sessionDate: date, startTime: "09:00", endTime: "10:00", expectedUnitCount: 1)
            context.insert(s)
            s.subject = subject
            let u = AttendanceUnit(unitIndex: 0, status: status)
            context.insert(u)
            u.session = s
        }
        let holiday = Holiday(date: "2026-10-27", title: "Diwali")
        context.insert(holiday)
        try context.save()

        let reports = ReportBuilder.build(subjects: [subject], holidays: [holiday], events: [],
                                          semester: SemesterRange(enabled: false, start: "", end: ""), newestFirst: false)
        XCTAssertEqual(reports.first?.summary.percentage ?? 0, 100, accuracy: 0.001, "The holiday absence doesn't count.")
        XCTAssertEqual(reports.first?.rows.last?.label, "Holiday (Diwali)")

        let csv = ReportBuilder.csv(reports, singleSubject: true)
        XCTAssertTrue(csv.contains("\"SUBJECT: Maths \"\"A\"\" [Lecture]\""))
        XCTAssertTrue(csv.contains("\"Holiday: Diwali (Not counted)\""))
    }

    @MainActor
    func testSuppressedClassSwitchesToDatedRemindersWithoutTheSuppressedDate() throws {
        let now = try makeDate("2026-10-26").addingTimeInterval(6 * 3600) // Monday 06:00
        let context = ModelContext(try makeContainer())
        let subject = Subject(name: "Chemistry")
        context.insert(subject)
        let entry = TimetableEntry()
        entry.dayOfWeek = 1
        entry.startTime = "09:00"
        context.insert(entry)
        entry.subject = subject

        let normal = ReminderService.classReminders(from: [entry], isSuppressed: { _, _ in false }, now: now)
        XCTAssertEqual(normal.weekly.count, 1)
        XCTAssertTrue(normal.dated.isEmpty)

        let holiday = ReminderService.classReminders(from: [entry], isSuppressed: { _, iso in iso == "2026-11-02" }, now: now)
        XCTAssertTrue(holiday.weekly.isEmpty)
        XCTAssertEqual(holiday.dated.map { DateUtils.isoString($0.fireDate) }, ["2026-10-26", "2026-11-09", "2026-11-16"])
    }

    func testRecordsFollowTheirClassToItsSubject() throws {
        let context = ModelContext(try makeContainer())
        let umbrella = Subject(name: "VCP-II")
        let lab = Subject(name: "VCP-II VSR Lab")
        context.insert(umbrella)
        context.insert(lab)
        let entry = TimetableEntry()
        context.insert(entry)
        entry.subject = lab
        let stray = AttendanceSession(sessionDate: "2026-10-26", startTime: "09:00", endTime: "10:00", expectedUnitCount: 1)
        stray.timetableEntryID = entry.id
        context.insert(stray)
        stray.subject = umbrella
        let extra = AttendanceSession(sessionDate: "2026-10-27", startTime: "09:00", endTime: "10:00", expectedUnitCount: 1)
        context.insert(extra)
        extra.subject = umbrella
        try context.save()

        XCTAssertEqual(try TimetableEntry.syncSessionSubjects(in: context), 1)
        XCTAssertEqual(stray.subject?.id, lab.id)
        XCTAssertEqual(extra.subject?.id, umbrella.id, "Extra classes have no timetable class and stay put.")
        XCTAssertEqual(try TimetableEntry.syncSessionSubjects(in: context), 0)
    }

    func testCourseCollectsItsSubjectsOnly() {
        let subjects = ["VCP-II VSR Lab", "vcp-ii Gynae", "VCP-II", "VCP-III Lab", "VSR", "VSR Lab"].map(Subject.init(name:))
        XCTAssertEqual(Subject.course("VCP-II", in: subjects).map(\.name), ["VCP-II VSR Lab", "vcp-ii Gynae", "VCP-II"])
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            Subject.self,
            TimetableEntry.self,
            AttendanceSession.self,
            AttendanceUnit.self,
            Holiday.self,
            Assignment.self,
            AttendedEvent.self
        ])
        let configuration = ModelConfiguration(
            "AttendSmartlyTests",
            schema: schema,
            isStoredInMemoryOnly: true
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func makeDate(_ iso: String) throws -> Date {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return try XCTUnwrap(formatter.date(from: iso))
    }
}

// MARK: - GPS auto-attendance window (port of the Android AutoAttendanceWindowHelper)

extension AttendSmartlyTests {
    private func window(
        _ start: String = "09:00", _ end: String = "10:00",
        from ws: String? = nil, to we: String? = nil,
        required: Int? = nil, dwell: Int = 5, timing: CheckTiming = .fullClass
    ) throws -> CheckWindow {
        try XCTUnwrap(AutoAttendanceWindow.resolve(
            classStart: start, classEnd: end, windowStart: ws, windowEnd: we,
            requiredMinutes: required, defaultDwellMinutes: dwell, defaultTiming: timing
        ))
    }

    func testCheckWindowDefaultsToTheFullClass() throws {
        let w = try window()
        XCTAssertEqual([w.start, w.end], ["09:00", "10:00"])
        XCTAssertFalse(w.hasCustomWindow)
        XCTAssertEqual(w.requiredMinutes, 5)
        XCTAssertEqual(w.effectiveRequiredSeconds, 300)
        XCTAssertEqual(w.completionGraceSeconds, 60)
        XCTAssertNil(AutoAttendanceWindow.resolve(
            classStart: "nine", classEnd: "10:00", windowStart: nil, windowEnd: nil,
            requiredMinutes: nil, defaultDwellMinutes: 5
        ))
    }

    func testPresetWindowsSitAtStartMiddleAndEnd() {
        func preset(_ timing: CheckTiming, _ minutes: Int) -> [String]? {
            AutoAttendanceWindow.presetWindow(classStart: "09:00", classEnd: "10:00", timing: timing, durationMinutes: minutes)
                .map { [$0.start, $0.end] }
        }
        XCTAssertEqual(preset(.startOfClass, 10), ["09:00", "09:10"])
        XCTAssertEqual(preset(.midClass, 10), ["09:25", "09:35"])
        XCTAssertEqual(preset(.midClass, 15), ["09:23", "09:38"])
        XCTAssertEqual(preset(.endOfClass, 10), ["09:50", "10:00"])
        XCTAssertEqual(preset(.endOfClass, 500), ["09:00", "10:00"], "Duration is capped at the class length.")
        XCTAssertNil(preset(.fullClass, 10))
    }

    func testDefaultTimingAppliesWhenTheClassHasNoWindowAndFullDwellGetsAFixMargin() throws {
        let w = try window(dwell: 10, timing: .midClass)
        XCTAssertEqual([w.start, w.end], ["09:25", "09:35"])
        XCTAssertTrue(w.hasCustomWindow)
        XCTAssertEqual(w.requiredMinutes, 10)
        // Staying the whole 10-minute window allows 60 s of GPS latency.
        XCTAssertEqual(w.effectiveRequiredSeconds, 540)
        XCTAssertEqual(w.completionGraceSeconds, 90)
    }

    func testRequiredMinutesAreClampedToTheWindow() throws {
        let w = try window(from: "09:00", to: "09:10", required: 30)
        XCTAssertEqual(w.requiredMinutes, 10)
        XCTAssertEqual(w.effectiveRequiredSeconds, 540)

        let tiny = try window(from: "09:00", to: "09:01", required: 1)
        XCTAssertEqual(tiny.effectiveRequiredSeconds, 51)
    }

    func testWindowOutsideTheClassFallsBackToTheFullClass() throws {
        let w = try window(from: "08:00", to: "08:30", required: 5)
        XCTAssertEqual([w.start, w.end], ["09:00", "10:00"])
        XCTAssertFalse(w.hasCustomWindow)
    }

    func testIsWithinCheckWindowAllowsGraceOnlyForADwellUnderWay() throws {
        let w = try window()
        func at(_ h: Int, _ m: Int, _ s: Int = 0, seen: Bool = false) -> Bool {
            AutoAttendanceWindow.isWithin(nowSeconds: h * 3600 + m * 60 + s, window: w, hasFirstSeen: seen)
        }
        XCTAssertFalse(at(8, 59, 59))
        XCTAssertTrue(at(9, 0))
        XCTAssertTrue(at(10, 0))
        XCTAssertFalse(at(10, 0, 30))
        XCTAssertTrue(at(10, 0, 30, seen: true))
        XCTAssertFalse(at(10, 1, 1, seen: true))
    }

    func testOvernightClassWindowCrossesMidnight() throws {
        let preset = try XCTUnwrap(AutoAttendanceWindow.presetWindow(
            classStart: "23:30", classEnd: "00:30", timing: .endOfClass, durationMinutes: 10
        ))
        XCTAssertEqual([preset.start, preset.end], ["00:20", "00:30"])
        let w = try window("23:30", "00:30", from: preset.start, to: preset.end, required: 10)
        XCTAssertEqual([w.startMinute, w.endMinute], [1460, 1470])
        XCTAssertTrue(AutoAttendanceWindow.isWithin(nowSeconds: 25 * 60, window: w, hasFirstSeen: false))
        XCTAssertFalse(AutoAttendanceWindow.isWithin(nowSeconds: 23 * 3600 + 40 * 60, window: w, hasFirstSeen: false))
    }

    func testDetectTimingRecognisesPresets() {
        func detect(_ ws: String?, _ we: String?) -> CheckTiming {
            AutoAttendanceWindow.detectTiming(classStart: "09:00", classEnd: "10:00", windowStart: ws, windowEnd: we)
        }
        XCTAssertEqual(detect(nil, nil), .fullClass)
        XCTAssertEqual(detect("09:00", "10:00"), .fullClass)
        XCTAssertEqual(detect("09:00", "09:15"), .startOfClass)
        XCTAssertEqual(detect("09:25", "09:35"), .midClass)
        XCTAssertEqual(detect("09:50", "10:00"), .endOfClass)
        XCTAssertEqual(detect("09:05", "09:20"), .custom)
    }

    func testBackupKeepsClassroomLocationAndAutoMarked() throws {
        let context = ModelContext(try makeContainer())
        let json = """
        {"subjects":[{"id":1,"name":"Physics","latitude":28.5,"longitude":77.2,"locationRadiusMeters":25}],
         "timetableEntries":[{"id":1,"subjectId":1,"dayOfWeek":1,"startTime":"09:00","endTime":"10:00",
                              "latitude":95,"longitude":77.2,"locationRadiusMeters":9000,
                              "autoMarkWindowStart":"9:25","autoMarkWindowEnd":"09:35","autoMarkRequiredMinutes":10}],
         "sessions":[{"id":1,"subjectId":1,"timetableEntryId":1,"sessionDate":"2026-12-07","autoMarked":true}]}
        """
        _ = try BackupService.importData(Data(json.utf8), into: context, replaceExisting: false)
        let exported = try JSONDecoder().decode(BackupFile.self, from: BackupService.exportData(from: context))
        let subject = try XCTUnwrap(exported.subjects?.first)
        XCTAssertEqual(subject.latitude, 28.5)
        XCTAssertEqual(subject.locationRadiusMeters, 25)
        let entry = try XCTUnwrap(exported.timetableEntries?.first)
        XCTAssertNil(entry.latitude, "Out-of-range coordinates are dropped.")
        XCTAssertEqual(entry.locationRadiusMeters, 50, "Out-of-range radius falls back to 50 m.")
        XCTAssertEqual(entry.autoMarkWindowStart, "09:25")
        XCTAssertEqual(entry.autoMarkRequiredMinutes, 10)
        XCTAssertEqual(exported.sessions?.first?.autoMarked, true)
    }
}
