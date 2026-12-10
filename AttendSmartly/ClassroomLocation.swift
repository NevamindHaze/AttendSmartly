import SwiftUI
import MapKit

/// Classroom location and radius for a Form (port of the Android location picker and RadiusSelector).
struct ClassroomLocationSection: View {
    let title: String
    let footer: String
    @Binding var latitude: Double?
    @Binding var longitude: Double?
    @Binding var radius: Int

    @State private var custom: Bool
    @State private var customText: String
    @State private var locating = false
    @State private var problem: String?

    init(title: String, footer: String, latitude: Binding<Double?>, longitude: Binding<Double?>, radius: Binding<Int>) {
        self.title = title
        self.footer = footer
        _latitude = latitude
        _longitude = longitude
        _radius = radius
        _custom = State(initialValue: !ClassroomRadius.presets.contains(radius.wrappedValue))
        _customText = State(initialValue: String(radius.wrappedValue))
    }

    /// 0 stands for "Custom".
    private var radiusChoice: Binding<Int> {
        Binding(
            get: { custom ? 0 : radius },
            set: { value in
                custom = value == 0
                if value == 0 { customText = String(radius) } else { radius = value }
            }
        )
    }

    var body: some View {
        Section {
            if let lat = latitude, let lng = longitude {
                let center = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                let span = Double(radius) * 4 + 80
                Map(initialPosition: .region(MKCoordinateRegion(center: center, latitudinalMeters: span, longitudinalMeters: span))) {
                    MapCircle(center: center, radius: Double(radius))
                        .foregroundStyle(DashboardPalette.green.opacity(0.22))
                        .stroke(DashboardPalette.green, lineWidth: 2)
                    Marker("Classroom", systemImage: "graduationcap.fill", coordinate: center)
                        .tint(DashboardPalette.green)
                }
                .id("\(lat),\(lng),\(radius)")
                .frame(height: 160)
                .listRowInsets(EdgeInsets())
                .allowsHitTesting(false)
                .accessibilityLabel("Map of the classroom with a \(radius) metre circle")

                Picker("Radius", selection: radiusChoice) {
                    ForEach(ClassroomRadius.presets, id: \.self) { Text("\($0) m").tag($0) }
                    Text("Custom").tag(0)
                }
                if custom {
                    TextField("Metres (1–5000)", text: $customText)
                        .keyboardType(.numberPad)
                        .onChange(of: customText) { _, text in
                            if let value = Int(text), ClassroomRadius.range.contains(value) { radius = value }
                        }
                }
            }
            Button {
                Task { await useCurrentLocation() }
            } label: {
                Label(
                    locating ? "Finding you…" : (latitude == nil ? "Use current location" : "Move to current location"),
                    systemImage: "location.fill"
                )
            }
            .disabled(locating)
            if latitude != nil {
                Button("Remove location", role: .destructive) {
                    latitude = nil
                    longitude = nil
                }
            }
        } header: {
            Text(title)
        } footer: {
            Text(problem ?? (customIsInvalid ? "Enter a radius from 1 to 5000 m." : footer))
        }
    }

    private var customIsInvalid: Bool {
        custom && !(Int(customText).map { ClassroomRadius.range.contains($0) } ?? false)
    }

    private func useCurrentLocation() async {
        locating = true
        problem = nil
        defer { locating = false }
        guard let fix = await AutoAttendance.shared.currentLocation() else {
            problem = "Couldn't get your location. Check that AttendSmartly may use it in Settings > Privacy > Location Services."
            return
        }
        latitude = fix.coordinate.latitude
        longitude = fix.coordinate.longitude
        if fix.horizontalAccuracy > Double(radius) {
            problem = "Your location is only accurate to about \(Int(fix.horizontalAccuracy)) m. Try again by a window, or pick a bigger radius."
        }
    }
}

/// When during a class to check, and how long to stay (per-class override of the Settings default).
struct CheckTimingSection: View {
    let classStart: String
    let classEnd: String
    /// nil follows Settings.
    @Binding var timing: CheckTiming?
    @Binding var dwellMinutes: Int

    private var classMinutes: Int {
        guard let s = EventOverlap.minutes(classStart), let e = EventOverlap.minutes(classEnd), e > s else { return 60 }
        return e - s
    }

    var body: some View {
        Section {
            Picker("Check during", selection: $timing) {
                Text("Default (Settings)").tag(CheckTiming?.none)
                ForEach(CheckTiming.presets) { Text($0.label).tag(Optional($0)) }
                if timing == .custom { Text("Custom (from backup)").tag(Optional(CheckTiming.custom)) }
            }
            if timing != nil {
                Stepper("Stay at least \(min(dwellMinutes, classMinutes)) min", value: $dwellMinutes, in: 1...max(1, classMinutes))
                if let timing, let window = AutoAttendanceWindow.presetWindow(
                    classStart: classStart, classEnd: classEnd, timing: timing, durationMinutes: dwellMinutes
                ), timing != .custom {
                    LabeledContent("Checks", value: "\(DateUtils.displayTime(window.start)) – \(DateUtils.displayTime(window.end))")
                }
            }
        } header: {
            Text("Auto-attendance timing")
        } footer: {
            Text("You're marked Present once you've been inside the classroom radius this long during the chosen part of the class.")
        }
    }
}

/// Settings > GPS auto-attendance (port of the Android auto-attendance preferences).
struct AutoAttendanceSettingsSection: View {
    @ObservedObject private var auto = AutoAttendance.shared
    @AppStorage(PrefKey.autoAttendanceEnabled) private var enabled = false
    @AppStorage(PrefKey.autoAttendanceDwellMinutes) private var dwell = 5
    @AppStorage(PrefKey.autoAttendanceCheckTiming) private var timing = CheckTiming.fullClass.rawValue

    var body: some View {
        Section {
            Toggle("Mark me present by location", isOn: $enabled)
                .onChange(of: enabled) { _, on in
                    if on { auto.requestAlways() }
                    auto.refresh()
                }
            if enabled {
                LabeledContent("Location access", value: auto.permissionSummary)
                if auto.authorization != .authorizedAlways {
                    Button("Allow “Always” in Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
                Picker("Check during", selection: $timing) {
                    ForEach(CheckTiming.presets) { Text($0.label).tag($0.rawValue) }
                }
                Stepper("Stay at least \(dwell) min", value: $dwell, in: 1...60)
                    .onChange(of: dwell) { _, _ in auto.refresh() }
            }
        } header: {
            Text("GPS auto-attendance")
        } footer: {
            Text("Give a subject or class a classroom location, and AttendSmartly marks it Present once you've stayed inside the radius long enough, as long as it's still unmarked, not a holiday and not covered by an event. It needs “Always” location access to work with the app closed. iOS watches at most \(AutoAttendance.maxRegions) classrooms at once, so the ones with the soonest classes come first.")
        }
    }
}
