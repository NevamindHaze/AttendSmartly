import SwiftUI
import SwiftData
import UniformTypeIdentifiers

// MARK: - Report data (port of the Android SubjectReportHelper)

struct ReportRow: Identifiable {
    let session: AttendanceSession
    let statuses: [AttendanceStatus]
    let event: AttendedEvent?
    let holidayTitle: String?

    var id: UUID { session.id }

    func count(_ status: AttendanceStatus) -> Int { statuses.filter { $0 == status }.count }

    /// The status a filter matches against: all units agreeing wins, otherwise the most telling one.
    var primary: AttendanceStatus {
        if holidayTitle != nil { return .cancelled }
        if let only = statuses.first, statuses.allSatisfy({ $0 == only }) { return only }
        for status in [AttendanceStatus.present, .eventAttended, .absent, .bunked, .cancelled] where count(status) > 0 {
            return status
        }
        return .unmarked
    }

    var label: String {
        if let holidayTitle { return "Holiday (\(holidayTitle))" }
        if session.isRescheduledAway { return "Rescheduled Away" }
        if let only = statuses.first, statuses.allSatisfy({ $0 == only }) {
            return only == .eventAttended ? "Event Attended" : only.label
        }
        let parts: [(AttendanceStatus, String)] = [
            (.present, "Present"), (.absent, "Absent"), (.bunked, "Bunked"),
            (.eventAttended, "Event"), (.cancelled, "Cancelled"), (.unmarked, "Unmarked")
        ]
        let text = parts.compactMap { count($0.0) > 0 ? "\(count($0.0)) \($0.1)" : nil }
        return "Partial (\(text.joined(separator: ", ")))"
    }
}

struct SubjectReport: Identifiable {
    let subject: Subject
    let summary: AttendanceSummary
    let rows: [ReportRow]
    var id: UUID { subject.id }
}

enum ReportBuilder {
    static func build(
        subjects: [Subject],
        holidays: [Holiday],
        events: [AttendedEvent],
        semester: SemesterRange,
        subjectID: UUID? = nil,
        newestFirst: Bool = true
    ) -> [SubjectReport] {
        let holidayByDate = Dictionary(holidays.map { ($0.date, $0.title) }, uniquingKeysWith: { first, _ in first })
        let eventsByDate = Dictionary(grouping: events, by: \.date)

        return subjects
            .filter { subjectID == nil ? (!$0.isArchived || !$0.sessions.isEmpty) : $0.id == subjectID }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { subject in
                let sessions = subject.sessions
                    .filter { semester.includes($0.sessionDate) }
                    .sorted { newestFirst
                        ? ($0.sessionDate, $0.startTime) > ($1.sessionDate, $1.startTime)
                        : ($0.sessionDate, $0.startTime) < ($1.sessionDate, $1.startTime) }
                let rows = sessions.map { session in
                    let count = max(1, session.expectedUnitCount, session.units.count)
                    return ReportRow(
                        session: session,
                        statuses: (0..<count).map { i in session.units.first { $0.unitIndex == i }?.status ?? .unmarked },
                        event: EventOverlap.firstOverlapping(session.startTime, session.endTime,
                                                             in: eventsByDate[session.sessionDate] ?? []),
                        holidayTitle: holidayByDate[session.sessionDate]
                    )
                }
                // Holiday dates count neither for nor against attendance.
                let statuses = rows.filter { $0.holidayTitle == nil }.flatMap(\.statuses)
                return SubjectReport(
                    subject: subject,
                    summary: AttendanceCalculator.summary(statuses: statuses, target: subject.targetPercentage),
                    rows: rows
                )
            }
    }

    // MARK: CSV (same layout as the Android exportDetailedReportToCsv)

    static func cell(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    static func csv(_ reports: [SubjectReport], singleSubject: Bool, today: Date = Date()) -> String {
        let percent = { (v: Double, digits: Int) in String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), v) }
        let scope: String = {
            guard singleSubject, let s = reports.first?.subject else { return "All Subjects" }
            return s.code.isEmpty ? s.name : "\(s.name) (\(s.code))"
        }()

        var out = "\(cell("AttendSmartly - Detailed Subject Attendance Report"))\n"
        out += "\(cell("Generated On")),\(cell(DateUtils.isoString(today)))\n"
        out += "\(cell("Scope")),\(cell(scope))\n\n"

        if reports.isEmpty {
            out += "\(cell("No subjects or attendance records found for the selected filter."))\n"
            return out
        }

        if reports.count > 1 {
            out += "\(cell("SUBJECT SUMMARY"))\n"
            out += "Subject Name,Subject Code,Subject Type,Conducted Units,Present Units,Absent Units,Cancelled Units,Event Attended Units,Current Attendance %,Target %,Status\n"
            for r in reports {
                let s = r.summary
                out += [cell(r.subject.name), cell(r.subject.code), cell(r.subject.type),
                        "\(s.conducted)", "\(s.present)", "\(s.absent)", "\(s.cancelled)", "\(s.eventAttended)",
                        "\(percent(s.percentage, 2))%", "\(percent(r.subject.targetPercentage, 0))%", cell(s.message)]
                    .joined(separator: ",") + "\n"
            }
            out += "\n"
        }

        let dayName = DateFormatter()
        dayName.locale = Locale(identifier: "en_US_POSIX")
        dayName.dateFormat = "EEEE"

        for r in reports {
            let s = r.summary
            var header = "SUBJECT: \(r.subject.name)"
            if !r.subject.code.isEmpty { header += " (\(r.subject.code))" }
            header += " [\(r.subject.type)]"
            out += "\(cell(header))\n"
            out += [cell("Summary"), cell("Conducted: \(s.conducted)"), cell("Present: \(s.present)"),
                    cell("Absent: \(s.absent)"), cell("Cancelled: \(s.cancelled)"),
                    cell("Event Attended: \(s.eventAttended)"), cell("Attendance: \(percent(s.percentage, 2))%"),
                    cell("Target: \(percent(r.subject.targetPercentage, 0))%")].joined(separator: ",") + "\n"
            out += "Date,Day,Start Time,End Time,Attendance Status,Unit Breakdown,Present Units,Absent Units,Bunked Units,Cancelled Units,Event Attended Units,Unmarked Units,Event / Notes,Rescheduled Info\n"

            if r.rows.isEmpty {
                out += "\(cell("No sessions recorded yet"))\n"
            }
            for row in r.rows {
                let session = row.session
                let day = DateUtils.date(fromISO: session.sessionDate).map { dayName.string(from: $0) } ?? ""
                let breakdown = row.statuses.enumerated()
                    .map { "Unit \($0.offset + 1): \($0.element == .eventAttended ? "Event Attended" : $0.element.label)" }
                    .joined(separator: " | ")
                var notes: [String] = []
                if let h = row.holidayTitle { notes.append("Holiday: \(h) (Not counted)") }
                if let e = row.event {
                    notes.append((["Event: \(e.title)", e.location, e.organizer].filter { !$0.isEmpty }).joined(separator: " - "))
                }
                let isRescheduleNote = session.isRescheduled && session.notes.hasPrefix("Rescheduled")
                let note = session.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                if !note.isEmpty && !isRescheduleNote && note != row.event.map({ "Event: \($0.title)" }) {
                    notes.append(note)
                }
                let held = row.holidayTitle != nil
                out += [
                    cell(session.sessionDate), cell(day),
                    cell(DateUtils.displayTime(session.startTime)), cell(DateUtils.displayTime(session.endTime)),
                    cell(row.label), cell(breakdown),
                    "\(held ? 0 : row.count(.present))", "\(held ? 0 : row.count(.absent))",
                    "\(held ? 0 : row.count(.bunked))", "\(held ? row.statuses.count : row.count(.cancelled))",
                    "\(held ? 0 : row.count(.eventAttended))", "\(held ? 0 : row.count(.unmarked))",
                    cell(notes.joined(separator: " | ")), cell(isRescheduleNote ? session.notes : "")
                ].joined(separator: ",") + "\n"
            }
            out += "\n"
        }
        return out
    }
}

/// A CSV the share sheet can save to Files or send.
struct CSVExport: Transferable {
    let text: String
    let fileName: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { Data($0.text.utf8) }
            .suggestedFileName { $0.fileName }
    }

    static func report(subjects: [Subject], holidays: [Holiday], events: [AttendedEvent],
                       semester: SemesterRange, subjectID: UUID? = nil) -> CSVExport {
        let reports = ReportBuilder.build(subjects: subjects, holidays: holidays, events: events,
                                          semester: semester, subjectID: subjectID, newestFirst: false)
        let name = subjectID.flatMap { id in subjects.first { $0.id == id }?.name } ?? "All_Subjects"
        let safe = name.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "_")
        return CSVExport(
            text: ReportBuilder.csv(reports, singleSubject: subjectID != nil),
            fileName: "AttendSmartly_Report_\(safe)_\(DateUtils.isoString(Date())).csv"
        )
    }
}

// MARK: - Screen (Analytics > Report)

struct ReportView: View {
    @Query private var subjects: [Subject]
    @Query private var holidays: [Holiday]
    @Query private var events: [AttendedEvent]

    @AppStorage(PrefKey.semesterEnabled) private var semesterEnabled = false
    @AppStorage(PrefKey.semesterStart) private var semesterStart = ""
    @AppStorage(PrefKey.semesterEnd) private var semesterEnd = ""

    @State private var subjectID: UUID?
    @State private var filter: StatusFilter = .all
    @State private var expanded = Set<UUID>()

    enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "All", present = "Present", absent = "Absent", cancelled = "Cancelled",
             event = "Event", unmarked = "Unmarked"
        var id: String { rawValue }

        func matches(_ row: ReportRow) -> Bool {
            switch self {
            case .all: return true
            case .present: return row.primary == .present
            case .absent: return row.primary == .absent || row.primary == .bunked
            case .cancelled: return row.primary == .cancelled
            case .event: return row.primary == .eventAttended
            case .unmarked: return row.primary == .unmarked
            }
        }
    }

    private var semester: SemesterRange {
        SemesterRange(enabled: semesterEnabled, start: semesterStart, end: semesterEnd)
    }

    var body: some View {
        let reports = ReportBuilder.build(subjects: subjects, holidays: holidays, events: events,
                                          semester: semester, subjectID: subjectID)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Menu {
                        Picker("Subject", selection: $subjectID) {
                            Text("All subjects").tag(UUID?.none)
                            ForEach(subjects.filter { !$0.isArchived || !$0.sessions.isEmpty }
                                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
                                Text($0.name).tag(Optional($0.id))
                            }
                        }
                    } label: {
                        TilePill(text: subjects.first { $0.id == subjectID }?.name ?? "All subjects", symbol: "book.closed")
                    }
                    Menu {
                        Picker("Status", selection: $filter) {
                            ForEach(StatusFilter.allCases) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        TilePill(text: filter == .all ? "Any status" : filter.rawValue, symbol: "line.3.horizontal.decrease")
                    }
                    Spacer()
                }

                if reports.isEmpty {
                    EmptyStateView(symbol: "doc.text", title: "No records yet",
                                   message: "Mark some classes and they'll be listed here by date.")
                        .tile(Pastel.surface)
                }
                ForEach(reports) { report in
                    subjectCard(report)
                }
            }
            .padding()
        }
        .background(Pastel.background)
        .navigationTitle("Report")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(
                    item: CSVExport.report(subjects: subjects, holidays: holidays, events: events,
                                           semester: semester, subjectID: subjectID),
                    preview: SharePreview("Attendance report (CSV)")
                ) {
                    Label("Export CSV", systemImage: "square.and.arrow.up")
                }
            }
        }
    }

    private func subjectCard(_ report: SubjectReport) -> some View {
        let s = report.summary
        let rows = report.rows.filter(filter.matches)
        let isOpen = expanded.contains(report.id)
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy) {
                    if isOpen { expanded.remove(report.id) } else { expanded.insert(report.id) }
                }
            } label: {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(report.subject.name)
                            .font(.system(.headline, design: .rounded).weight(.bold))
                        Text("\(s.present) present · \(s.absent) absent · \(s.cancelled) cancelled"
                             + (s.eventAttended > 0 ? " · \(s.eventAttended) event" : ""))
                            .font(.caption)
                            .opacity(0.7)
                    }
                    Spacer()
                    Text(s.conducted > 0 ? "\(Int(s.percentage.rounded()))%" : "–")
                        .font(.system(.title3, design: .rounded).weight(.heavy))
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.bold))
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                        .padding(.top, 6)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isOpen ? "Hides the dates" : "Shows every date")

            if isOpen {
                if rows.isEmpty {
                    Text(report.rows.isEmpty ? "No sessions recorded yet." : "No dates match this filter.")
                        .font(.subheadline)
                        .opacity(0.7)
                }
                ForEach(rows) { row in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(DateUtils.prettyDate(row.session.sessionDate)).font(.subheadline.weight(.semibold))
                            Text("\(DateUtils.displayTime(row.session.startTime)) – \(DateUtils.displayTime(row.session.endTime))")
                                .font(.caption)
                                .opacity(0.7)
                            if let event = row.event {
                                Label(event.title, systemImage: "star.fill").font(.caption).opacity(0.8)
                            }
                        }
                        Spacer()
                        Text(row.label)
                            .font(.caption.weight(.bold))
                            .multilineTextAlignment(.trailing)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(row.primary == .unmarked ? Pastel.surface.opacity(0.7) : row.primary.tint, in: Capsule())
                            .foregroundStyle(row.primary == .unmarked ? Pastel.ink : Color.white)
                    }
                    .padding(12)
                    .background(Pastel.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                ShareLink(
                    item: CSVExport.report(subjects: subjects, holidays: holidays, events: events,
                                           semester: semester, subjectID: report.id),
                    preview: SharePreview("\(report.subject.name) report (CSV)")
                ) {
                    Label("Export \(report.subject.name)", systemImage: "square.and.arrow.up")
                        .font(.footnote.weight(.semibold))
                }
            }
        }
        .foregroundStyle(Pastel.ink)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile(Pastel.subject(report.subject.colorValue), radius: 28)
    }
}
