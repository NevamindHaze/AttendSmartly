import SwiftUI
import SwiftData

// MARK: - Overlap rules (port of the Android EventOverlapHelper)

enum EventOverlap {
    /// "HH:mm" -> minutes since midnight, or nil when malformed.
    static func minutes(_ hhmm: String) -> Int? {
        let parts = hhmm.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]),
              (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }

    static func isValidWindow(_ start: String, _ end: String) -> Bool {
        guard let s = minutes(start), let e = minutes(end) else { return false }
        return e > s
    }

    static func overlaps(classStart: String, classEnd: String, eventStart: String, eventEnd: String) -> Bool {
        guard let cs = minutes(classStart), let ceRaw = minutes(classEnd),
              let es = minutes(eventStart), let ee = minutes(eventEnd), ee > es else { return false }
        let ce = ceRaw > cs ? ceRaw : cs + 1
        return cs < ee && es < ce
    }

    static func firstOverlapping(_ start: String, _ end: String, in events: [AttendedEvent]) -> AttendedEvent? {
        events.first { overlaps(classStart: start, classEnd: end, eventStart: $0.startTime, eventEnd: $0.endTime) }
    }
}

// MARK: - Marking classes (port of AttendSmartlyRepository.recordEventAndMarkClasses / deleteEvent)

enum EventService {
    struct Window: Equatable {
        var date: String
        var start: String
        var end: String
        var title: String
    }

    /// Marks every class overlapping `event` as Event Attended. Units already marked
    /// Present/Absent/etc. are kept unless `overrideMarks`. When an edit moved the event
    /// (`previous` differs in date or time), classes it no longer covers are reverted.
    /// Returns how many classes are now marked for the event.
    @discardableResult
    static func apply(_ event: AttendedEvent, previous: Window?, overrideMarks: Bool, in context: ModelContext) throws -> Int {
        if let previous, previous.date != event.date || previous.start != event.startTime || previous.end != event.endTime {
            try revert(previous, excluding: nil, in: context)
        } else if let previous, previous.title != event.title {
            for session in try sessionsOn(event.date, in: context) where session.notes == "Event: \(previous.title)" {
                session.notes = "Event: \(event.title)"
            }
        }
        guard EventOverlap.isValidWindow(event.startTime, event.endTime),
              let day = DateUtils.date(fromISO: event.date) else {
            try context.save()
            return 0
        }

        let sessions = try sessionsOn(event.date, in: context)
        let entries = try context.fetch(FetchDescriptor<TimetableEntry>())
        var matched = Set<UUID>()
        var count = 0

        for entry in entries where DateUtils.isScheduled(entry, on: day) {
            guard let subject = entry.subject else { continue }
            let existing = sessions.first { $0.timetableEntryID == entry.id }
            if subject.isArchived && existing == nil { continue }
            if let existing { matched.insert(existing.id) }
            if existing?.isRescheduledAway == true { continue }
            guard EventOverlap.overlaps(classStart: entry.startTime, classEnd: entry.endTime,
                                        eventStart: event.startTime, eventEnd: event.endTime) else { continue }
            if mark(existing, subject: subject, entryID: entry.id, date: event.date,
                    start: entry.startTime, end: entry.endTime, units: entry.attendanceUnitCount,
                    title: event.title, overrideMarks: overrideMarks, in: context) {
                count += 1
            }
        }

        // Extra classes and classes rescheduled onto this date.
        for session in sessions where !matched.contains(session.id) {
            if session.isRescheduledAway { continue }
            if session.timetableEntryID != nil && !session.isRescheduled { continue }
            guard let subject = session.subject,
                  EventOverlap.overlaps(classStart: session.startTime, classEnd: session.endTime,
                                        eventStart: event.startTime, eventEnd: event.endTime) else { continue }
            if mark(session, subject: subject, entryID: session.timetableEntryID, date: event.date,
                    start: session.startTime, end: session.endTime, units: session.expectedUnitCount,
                    title: event.title, overrideMarks: overrideMarks, in: context) {
                count += 1
            }
        }

        try context.save()
        return count
    }

    /// Deletes an event and puts its untouched Event Attended units back to Unmarked.
    static func delete(_ event: AttendedEvent, in context: ModelContext) throws {
        let window = Window(date: event.date, start: event.startTime, end: event.endTime, title: event.title)
        try revert(window, excluding: event.id, in: context)
        context.delete(event)
        try context.save()
    }

    private static func sessionsOn(_ date: String, in context: ModelContext) throws -> [AttendanceSession] {
        try context.fetch(FetchDescriptor<AttendanceSession>(predicate: #Predicate<AttendanceSession> { $0.sessionDate == date }))
    }

    private static func mark(
        _ existing: AttendanceSession?, subject: Subject, entryID: UUID?, date: String,
        start: String, end: String, units: Int, title: String, overrideMarks: Bool,
        in context: ModelContext
    ) -> Bool {
        let note = "Event: \(title)"
        let session: AttendanceSession
        if let existing {
            session = existing
        } else {
            session = AttendanceSession(sessionDate: date, startTime: start, endTime: end, expectedUnitCount: units)
            session.timetableEntryID = entryID
            session.notes = note
            context.insert(session)
            session.subject = subject
        }

        // Units are created lazily, so a missing index counts as Unmarked.
        let existingUnits = session.units
        var changed = false
        for index in 0..<max(1, session.expectedUnitCount, existingUnits.count) {
            if let unit = existingUnits.first(where: { $0.unitIndex == index }) {
                let update = overrideMarks ? unit.status != .eventAttended : unit.status == .unmarked
                guard update else { continue }
                unit.status = .eventAttended
                unit.markedAt = Date()
            } else {
                let unit = AttendanceUnit(unitIndex: index, status: .eventAttended)
                context.insert(unit)
                unit.session = session
            }
            changed = true
        }
        if changed && session.notes.isEmpty { session.notes = note }
        return changed || existingUnits.allSatisfy { $0.status == .eventAttended }
    }

    private static func revert(_ old: Window, excluding removedID: UUID?, in context: ModelContext) throws {
        let date = old.date
        let remaining = try context.fetch(FetchDescriptor<AttendedEvent>(predicate: #Predicate<AttendedEvent> { $0.date == date }))
            .filter { $0.id != removedID }
        for session in try sessionsOn(date, in: context) {
            guard EventOverlap.overlaps(classStart: session.startTime, classEnd: session.endTime,
                                        eventStart: old.start, eventEnd: old.end),
                  EventOverlap.firstOverlapping(session.startTime, session.endTime, in: remaining) == nil else { continue }
            let eventUnits = session.units.filter { $0.status == .eventAttended }
            guard !eventUnits.isEmpty else { continue }
            for unit in eventUnits {
                unit.status = .unmarked
                unit.markedAt = Date()
            }
            if session.notes == "Event: \(old.title)" { session.notes = "" }
        }
    }
}

// MARK: - Editor

struct EventEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var entries: [TimetableEntry]
    @Query private var sessions: [AttendanceSession]

    private let event: AttendedEvent?

    @State private var title: String
    @State private var date: Date
    @State private var start: Date
    @State private var end: Date
    @State private var location: String
    @State private var organizer: String
    @State private var notes: String
    @State private var overrideMarks = false
    @State private var confirmDelete = false
    @State private var errorText: String?

    /// Edits `event`, or logs a new one prefilled with the given date and times.
    init(event: AttendedEvent? = nil, date: Date = Date(), start: String = "09:00", end: String = "17:00") {
        self.event = event
        _title = State(initialValue: event?.title ?? "")
        _date = State(initialValue: event.flatMap { DateUtils.date(fromISO: $0.date) } ?? date)
        _start = State(initialValue: DateUtils.time(from: event?.startTime ?? start))
        _end = State(initialValue: DateUtils.time(from: event?.endTime ?? end))
        _location = State(initialValue: event?.location ?? "")
        _organizer = State(initialValue: event?.organizer ?? "")
        _notes = State(initialValue: event?.notes ?? "")
    }

    private var startText: String { DateUtils.hhmm(start) }
    private var endText: String { DateUtils.hhmm(end) }
    private var validWindow: Bool { EventOverlap.isValidWindow(startText, endText) }

    /// Names of the classes this event would mark, for the preview section.
    private var affected: [String] {
        let iso = DateUtils.isoString(date)
        var names: [(String, String)] = []
        var matched = Set<UUID>()
        let daySessions = sessions.filter { $0.sessionDate == iso }
        for entry in entries where DateUtils.isScheduled(entry, on: date) {
            guard let subject = entry.subject else { continue }
            let existing = daySessions.first { $0.timetableEntryID == entry.id }
            if let existing { matched.insert(existing.id) }
            if (subject.isArchived && existing == nil) || existing?.isRescheduledAway == true { continue }
            if EventOverlap.overlaps(classStart: entry.startTime, classEnd: entry.endTime, eventStart: startText, eventEnd: endText) {
                names.append((entry.startTime, subject.name))
            }
        }
        for session in daySessions where !matched.contains(session.id) && !session.isRescheduledAway {
            if session.timetableEntryID != nil && !session.isRescheduled { continue }
            if let subject = session.subject,
               EventOverlap.overlaps(classStart: session.startTime, classEnd: session.endTime, eventStart: startText, eventEnd: endText) {
                names.append((session.startTime, subject.name))
            }
        }
        return names.sorted { $0.0 < $1.0 }.map { "\(DateUtils.displayTime($0.0))  \($0.1)" }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Event name (e.g. Tech Fest)", text: $title)
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                    DatePicker("Starts", selection: $start, displayedComponents: .hourAndMinute)
                    DatePicker("Ends", selection: $end, displayedComponents: .hourAndMinute)
                    HStack(spacing: 8) {
                        preset("Full day", "00:00", "23:59")
                        preset("Morning", "09:00", "13:00")
                        preset("Afternoon", "13:00", "17:00")
                    }
                } footer: {
                    if !validWindow { Text("The event has to end after it starts.") }
                }

                Section("Details") {
                    TextField("Venue", text: $location)
                    TextField("Organizer or department", text: $organizer)
                    TextField("Notes", text: $notes, axis: .vertical)
                }

                Section {
                    if affected.isEmpty {
                        Text("No classes overlap this time.").foregroundStyle(.secondary)
                    } else {
                        ForEach(affected, id: \.self) { Text($0) }
                    }
                    Toggle("Overwrite classes already marked", isOn: $overrideMarks)
                } header: {
                    Text("Classes marked Event Attended")
                } footer: {
                    Text("Event Attended classes don't count for or against your attendance. Turn on overwrite to replace Present, Absent or Cancelled marks too.")
                }

                if event != nil {
                    Section {
                        Button("Delete event", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Pastel.background)
            .navigationTitle(event == nil ? "Log Event" : "Edit Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !validWindow)
                }
            }
            .confirmationDialog("Delete this event?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { remove() }
            } message: {
                Text("Classes it marked go back to Unmarked, unless you changed them yourself.")
            }
            .alert("Couldn't save", isPresented: Binding(
                get: { errorText != nil },
                set: { if !$0 { errorText = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorText ?? "")
            }
        }
    }

    private func preset(_ label: String, _ from: String, _ to: String) -> some View {
        Button(label) {
            start = DateUtils.time(from: from)
            end = DateUtils.time(from: to)
        }
        .buttonStyle(.bordered)
        .font(.caption.weight(.semibold))
        .tint(Pastel.ink)
    }

    private func save() {
        let target: AttendedEvent
        var previous: EventService.Window?
        if let event {
            previous = .init(date: event.date, start: event.startTime, end: event.endTime, title: event.title)
            target = event
        } else {
            target = AttendedEvent(date: "", title: "", startTime: "", endTime: "")
            context.insert(target)
        }
        target.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        target.date = DateUtils.isoString(date)
        target.startTime = startText
        target.endTime = endText
        target.location = location.trimmingCharacters(in: .whitespacesAndNewlines)
        target.organizer = organizer.trimmingCharacters(in: .whitespacesAndNewlines)
        target.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try EventService.apply(target, previous: previous, overrideMarks: overrideMarks, in: context)
            dismiss()
        } catch {
            // Drop the unsaved edits so a later save elsewhere can't store a half-applied event.
            context.rollback()
            errorText = error.localizedDescription
        }
    }

    private func remove() {
        guard let event else { return }
        do {
            try EventService.delete(event, in: context)
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - List (Settings > Your data > Events)

struct EventsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \AttendedEvent.date, order: .reverse) private var events: [AttendedEvent]
    @State private var editing: AttendedEvent?
    @State private var showAdd = false
    @State private var errorText: String?

    var body: some View {
        Group {
            if events.isEmpty {
                EmptyStateView(
                    symbol: "star",
                    title: "No events",
                    message: "Log a fest, hackathon or OD event and the classes it overlaps are marked Event Attended."
                )
                .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(events) { event in
                        Button { editing = event } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.title).font(.headline)
                                Text("\(DateUtils.prettyDate(event.date)) · \(DateUtils.displayTime(event.startTime)) – \(DateUtils.displayTime(event.endTime))")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                let detail = [event.location, event.organizer].filter { !$0.isEmpty }.joined(separator: " · ")
                                if !detail.isEmpty {
                                    Text(detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    .onDelete { offsets in
                        do {
                            for event in offsets.map({ events[$0] }) { try EventService.delete(event, in: context) }
                        } catch {
                            errorText = error.localizedDescription
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Pastel.background)
        .navigationTitle("Events")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAdd = true } label: { Label("Log event", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $showAdd) { EventEditorView() }
        .sheet(item: $editing) { EventEditorView(event: $0) }
        .alert("Couldn't save", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }
}
