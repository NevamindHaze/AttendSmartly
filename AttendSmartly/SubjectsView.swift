import SwiftUI
import SwiftData

struct SubjectsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Subject.name) private var subjects: [Subject]

    @State private var showingArchived = false
    @State private var formSubject: Subject?
    @State private var showingForm = false
    @State private var subjectToDelete: Subject?
    @State private var detailSubject: Subject?
    @State private var errorText: String?

    @AppStorage(PrefKey.semesterEnabled) private var semesterEnabled = false
    @AppStorage(PrefKey.semesterStart) private var semesterStart = ""
    @AppStorage(PrefKey.semesterEnd) private var semesterEnd = ""

    private var semester: SemesterRange {
        SemesterRange(enabled: semesterEnabled, start: semesterStart, end: semesterEnd)
    }

    private var visible: [Subject] {
        subjects.filter { $0.isArchived == showingArchived }
    }

    private func statuses(_ subject: Subject) -> [AttendanceStatus] {
        subject.sessions
            .filter { semester.includes($0.sessionDate) }
            .flatMap { $0.units.map { $0.status } }
    }

    var body: some View {
        NavigationStack {
            Group {
                if visible.isEmpty {
                    emptyState
                } else {
                    List {
                        if !showingArchived {
                            ForEach(Subject.courseGroups(visible), id: \.name) { course in
                                SubjectRow(
                                    title: "\(course.name) combined",
                                    meta: "\(course.subjects.count) subjects",
                                    statuses: course.subjects.flatMap { statuses($0) },
                                    // The strictest goal among the subjects, so the combined figure never looks safer than it is.
                                    target: course.subjects.map(\.targetPercentage).max() ?? 75
                                )
                                .pastelRow(Pastel.subject(course.subjects[0].colorValue))
                            }
                        }
                        ForEach(visible) { subject in
                            Button {
                                detailSubject = subject
                            } label: {
                                SubjectRow(
                                    title: subject.name,
                                    meta: [subject.code, subject.type, subject.teacherName].filter { !$0.isEmpty }.joined(separator: "  "),
                                    statuses: statuses(subject),
                                    target: subject.targetPercentage
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Edit", systemImage: "pencil") {
                                    formSubject = subject
                                }
                                Button(subject.isArchived ? "Unarchive" : "Archive",
                                       systemImage: subject.isArchived ? "tray.and.arrow.up" : "archivebox") {
                                    toggleArchive(subject)
                                }
                            }
                            .pastelRow(Pastel.subject(subject.colorValue))
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    subjectToDelete = subject
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    toggleArchive(subject)
                                } label: {
                                    Label(
                                        subject.isArchived ? "Unarchive" : "Archive",
                                        systemImage: subject.isArchived ? "tray.and.arrow.up" : "archivebox"
                                    )
                                }
                                .tint(.orange)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Pastel.background)
            .navigationTitle(showingArchived ? "Archived" : "Subjects")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingArchived.toggle() } label: {
                        Label(showingArchived ? "Active" : "Archived",
                              systemImage: showingArchived ? "books.vertical" : "archivebox")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingForm = true
                    } label: {
                        Label("Add Subject", systemImage: "plus")
                    }
                }
            }
            .navigationDestination(item: $detailSubject) { subject in
                SubjectDetailView(subject: subject)
            }
            // An item sheet hands the form the tapped subject; an isPresented sheet could
            // open before the selection arrived and show a blank "New Subject" form.
            .sheet(isPresented: $showingForm) { SubjectFormView(subject: nil) }
            .sheet(item: $formSubject) { SubjectFormView(subject: $0) }
            .alert("Delete subject?", isPresented: Binding(
                get: { subjectToDelete != nil },
                set: { if !$0 { subjectToDelete = nil } }
            )) {
                Button("Delete", role: .destructive) {
                    if let s = subjectToDelete { delete(s) }
                    subjectToDelete = nil
                }
                Button("Cancel", role: .cancel) { subjectToDelete = nil }
            } message: {
                Text("This also deletes its timetable entries and all attendance records for it.")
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

    private var emptyState: some View {
        EmptyStateView(
            symbol: showingArchived ? "archivebox" : "books.vertical",
            title: showingArchived ? "No archived subjects" : "No subjects yet",
            message: showingArchived
                ? "Subjects you archive will appear here."
                : "Add a subject, or import your Android backup from Settings on the Home tab."
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func toggleArchive(_ subject: Subject) {
        subject.isArchived.toggle()
        save()
    }

    private func delete(_ subject: Subject) {
        context.delete(subject)
        save()
    }

    private func save() {
        do { try context.save() } catch { errorText = error.localizedDescription }
    }
}

private struct SubjectRow: View {
    let title: String
    let meta: String
    let statuses: [AttendanceStatus]
    let target: Double

    var body: some View {
        let summary = AttendanceCalculator.summary(statuses: statuses, target: target)
        let hasData = summary.conducted > 0
        let progress = hasData ? min(max(summary.percentage, 0), 100) / 100 : 0

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(.headline, design: .rounded).weight(.bold))
                        .foregroundStyle(Pastel.ink)
                        .lineLimit(2)
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Pastel.ink.opacity(0.65))
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(hasData ? "\(Int(summary.percentage.rounded()))%" : "–")
                        .font(.system(size: 30, weight: .heavy, design: .rounded))
                        .foregroundStyle(Pastel.ink)
                        .monospacedDigit()
                    if hasData {
                        Circle()
                            .fill(attendanceTint(summary))
                            .frame(width: 10, height: 10)
                            .overlay(Circle().strokeBorder(Pastel.surface, lineWidth: 1.5))
                            .accessibilityLabel(attendanceLabel(summary))
                    }
                }
            }

            if hasData {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Pastel.ink.opacity(0.12))
                        Capsule()
                            .fill(Pastel.ink.opacity(0.85))
                            .frame(width: max(8, geo.size.width * progress))
                        Capsule()
                            .fill(Pastel.surface)
                            .frame(width: 3, height: 16)
                            .offset(x: geo.size.width * min(max(summary.target, 0), 100) / 100 - 1.5)
                    }
                }
                .frame(height: 9)
            }

            Text(summary.message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Pastel.ink.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
        }
        .contentShape(Rectangle())
    }
}

struct SubjectFormView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    let subject: Subject?
    /// Called with the subject after a successful save.
    var onSave: ((Subject) -> Void)? = nil

    @State private var name: String
    @State private var code: String
    @State private var type: String
    @State private var teacher: String
    @State private var room: String
    @State private var target: Double
    @State private var units: Int
    @State private var colorValue: Int
    @State private var notes: String
    @State private var latitude: Double?
    @State private var longitude: Double?
    @State private var radius: Int
    @State private var errorText: String?

    private static let types = ["Lecture", "Lab", "Tutorial", "Seminar", "Other"]
    private static let palette: [Int] = [
        0xFF2196F3, 0xFF4CAF50, 0xFFE91E63, 0xFFFF9800,
        0xFF9C27B0, 0xFF009688, 0xFFF44336, 0xFF607D8B
    ]

    init(subject: Subject?, onSave: ((Subject) -> Void)? = nil) {
        self.subject = subject
        self.onSave = onSave
        _name = State(initialValue: subject?.name ?? "")
        _code = State(initialValue: subject?.code ?? "")
        _type = State(initialValue: subject?.type ?? "Lecture")
        _teacher = State(initialValue: subject?.teacherName ?? "")
        _room = State(initialValue: subject?.room ?? "")
        _target = State(initialValue: subject?.targetPercentage ?? 75)
        _units = State(initialValue: subject?.defaultAttendanceUnits ?? 1)
        _colorValue = State(initialValue: subject?.colorValue ?? 0xFF4CAF50)
        _notes = State(initialValue: subject?.notes ?? "")
        _latitude = State(initialValue: subject?.latitude)
        _longitude = State(initialValue: subject?.longitude)
        _radius = State(initialValue: subject?.locationRadiusMeters ?? ClassroomRadius.fallback)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Subject") {
                    TextField("Name", text: $name)
                        .submitLabel(.done)
                    TextField("Code (optional)", text: $code)
                    Picker("Type", selection: $type) {
                        ForEach(Self.types, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Teacher (optional)", text: $teacher)
                    TextField("Room (optional)", text: $room)
                }

                Section("Attendance") {
                    VStack(alignment: .leading) {
                        Text("Target: \(Int(target))%")
                        Slider(value: $target, in: 50...100, step: 1)
                    }
                    Stepper("Units per class: \(units)", value: $units, in: 1...6)
                }

                ClassroomLocationSection(
                    title: "Classroom location",
                    footer: "Used to mark you present automatically when GPS auto-attendance is on in Settings. A class can set its own room in the timetable.",
                    latitude: $latitude, longitude: $longitude, radius: $radius
                )

                Section("Colour") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 8), spacing: 12) {
                        ForEach(Self.palette, id: \.self) { value in
                            Circle()
                                .fill(Color(argb: value))
                                .frame(width: 28, height: 28)
                                .overlay(Circle().stroke(Color.primary, lineWidth: colorValue == value ? 3 : 0))
                                .onTapGesture { colorValue = value }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Notes") {
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                }
            }
            .navigationTitle(subject == nil ? "New Subject" : "Edit Subject")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
                        )
                    }
                }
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

    private func save() {
        let target_ = subject ?? Subject(name: name)
        target_.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        target_.code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        target_.type = type
        target_.teacherName = teacher.trimmingCharacters(in: .whitespacesAndNewlines)
        target_.room = room.trimmingCharacters(in: .whitespacesAndNewlines)
        target_.targetPercentage = target
        target_.defaultAttendanceUnits = units
        target_.colorValue = colorValue
        target_.notes = notes
        target_.latitude = latitude
        target_.longitude = longitude
        target_.locationRadiusMeters = ClassroomRadius.clamp(radius)
        if subject == nil { context.insert(target_) }
        do {
            try context.save()
            onSave?(target_)
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
