import SwiftUI
import Charts
import AVKit
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        TabView(selection: $model.selectedTab) {
            GarageNavigation { DashboardView() }.tabItem { Label("Dashboard", systemImage: "gauge.with.dots.needle.50percent") }.tag(0)
            GarageNavigation { DiagnosticsView() }.tabItem { Label("Diagnostics", systemImage: "stethoscope") }.tag(1)
            GarageNavigation { SoundsView() }.tabItem { Label("Sounds", systemImage: "speaker.wave.3") }.tag(2)
            GarageNavigation { PhysicsView() }.tabItem { Label("Physics", systemImage: "chart.xyaxis.line") }.tag(3)
            GarageNavigation { GarageView() }.tabItem { Label("Garage", systemImage: "car.side") }.tag(4)
        }.tint(.orange)
    }
}

private struct GarageNavigation<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 16, *) {
            NavigationStack(root: content)
        } else {
            NavigationView(content: content).navigationViewStyle(.stack)
        }
    }
}

private struct ParameterValueRow: View {
    let title: String
    let value: String

    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        if #available(iOS 16, *) {
            LabeledContent(title, value: value)
        } else {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                Spacer(minLength: 12)
                Text(value).foregroundStyle(.secondary)
            }
        }
    }
}

struct SourceBadge: View {
    let quality: DataQuality
    var body: some View { Text(quality.rawValue.uppercased()).font(.caption2.bold()).padding(.horizontal, 7).padding(.vertical, 3).background(color.opacity(0.18), in: Capsule()).foregroundStyle(color) }
    var color: Color { switch quality { case .measured: .green; case .calculated: .blue; case .estimated: .orange; case .simulated: .purple; case .unavailable: .secondary } }
}

struct DashboardView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text(model.connectionState.rawValue).font(.subheadline).foregroundStyle(.secondary)

                if model.snapshot.readings[.rpm] != nil || model.snapshot.readings[.speed] != nil {
                    HStack(spacing: 16) {
                        if let rpm = model.snapshot.readings[.rpm] { GaugeCard(reading: rpm, limit: 6500) }
                        if let speed = model.snapshot.readings[.speed] { GaugeCard(reading: speed, limit: 200) }
                    }
                }

                LazyVStack(spacing: 8) {
                    ForEach(SensorID.allCases.filter { $0 != .rpm && $0 != .speed }, id: \.self) { id in
                        if let reading = model.snapshot.readings[id] {
                            let pid = StandardPIDs.definitions.first { $0.id == id }?.pid
                            dashboardRow(id.title, value: reading.formattedValue) {
                                SensorDetailView(id: id, pid: pid)
                            }
                        }
                    }
                    ForEach(model.snapshot.rawPIDReplies.keys.sorted(), id: \.self) { pid in
                        if let reply = model.snapshot.rawPIDReplies[pid]?.first,
                           StandardPIDs.definition(mode: 1, pid: pid).map({ model.snapshot.readings[$0.id] == nil }) ?? true {
                            dashboardRow(pid.obdLabel, value: reply.hexadecimal) {
                                List { RawPIDSection(pid: pid) }.navigationTitle(pid.obdLabel)
                            }
                        }
                    }
                }

                NavigationLink("Browse supported OBD-II parameters",
                               destination: SensorExplorerView())
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Dad's Garage")
        .toolbar {
            if let rpm = model.snapshot.readings[.rpm] {
                Text(rpm.value > 0 ? "ENGINE ON" : "ENGINE OFF")
                    .font(.caption.bold())
                    .foregroundStyle(rpm.value > 0 ? .green : .secondary)
            }
        }
    }

    private func dashboardRow<Destination: View>(_ title: String, value: String,
                                                  @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink(destination: destination()) {
            ParameterValueRow(title, value: value)
                .lineLimit(1)
                .padding(12)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}

private struct GaugeCard: View {
    let reading: SensorReading
    let limit: Double

    var body: some View {
        VStack {
            if #available(iOS 16, *) {
                Gauge(value: min(limit, max(0, reading.value)), in: 0...limit) {
                    Text(reading.id.title)
                } currentValueLabel: {
                    Text(reading.value, format: .number.precision(.fractionLength(0)))
                        .font(.title.bold().monospacedDigit())
                }
                .gaugeStyle(.accessoryCircular)
                .tint(Gradient(colors: [.green, .orange, .red]))
                .scaleEffect(1.35)
                .padding(24)
            } else {
                Text(reading.id.title).font(.caption)
                Text(reading.value, format: .number.precision(.fractionLength(0)))
                    .font(.title.bold().monospacedDigit())
                ProgressView(value: min(limit, max(0, reading.value)), total: limit)
            }
            Text(reading.unit).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }
}

private extension SensorReading {
    var formattedValue: String { String(format: "%.1f %@", value, unit) }
}

private extension Array where Element == UInt8 {
    var hexadecimal: String { map { String(format: "%02X", Int($0)) }.joined(separator: " ") }
}

struct SensorExplorerView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if model.snapshot.supportedPIDs.isEmpty {
                Label(model.connectionState.rawValue, systemImage: "sensor")
                    .foregroundStyle(.secondary)
                    .padding()
            } else {
                List {
                    if !model.snapshot.discoveryComplete {
                        Text(model.connectionState == .discovering
                             ? "Checking for more parameters…"
                             : "The vehicle did not return its full list of parameters.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.snapshot.supportedPIDs.sorted(), id: \.self) { pid in
                        if let definition = StandardPIDs.definition(mode: 1, pid: pid) {
                            sensorLink(definition.id, pid: pid)
                        } else {
                            NavigationLink {
                                List { RawPIDSection(pid: pid) }.navigationTitle(pid.obdLabel)
                            } label: {
                                ParameterValueRow(pid.obdLabel, value: readingStatus(pid))
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Sensor Explorer")
    }

    private func sensorLink(_ id: SensorID, pid: UInt8?) -> some View {
        NavigationLink {
            SensorDetailView(id: id, pid: pid)
        } label: {
            let value = model.snapshot.readings[id]?.formattedValue
            ParameterValueRow(id.title, value: value ?? pid.map(readingStatus) ?? "Waiting for data")
        }
    }

    private func readingStatus(_ pid: UInt8) -> String {
        if model.snapshot.rawPIDReplies[pid] != nil { return "Raw data available" }
        return model.snapshot.unavailablePIDs.contains(pid) ? "No data returned" : "Waiting for data"
    }
}

struct SensorDetailView: View {
    @EnvironmentObject private var model: AppModel
    let id: SensorID
    let pid: UInt8?

    var body: some View {
        List {
            if let reading = model.snapshot.readings[id] {
                Section {
                    Text("\(reading.value, specifier: "%.2f") \(reading.unit)")
                        .font(.largeTitle.bold().monospacedDigit())
                    SourceBadge(quality: reading.quality)
                    SensorHistoryPlot(readings: model.history[id] ?? [], unit: reading.unit, color: .orange)
                        .frame(height: 260)
                    ParameterValueRow("Source", value: reading.source)
                    if reading.updateHz > 0 {
                        ParameterValueRow("Update rate", value: String(format: "%.1f Hz", reading.updateHz))
                    }
                }
            }
            if let pid { RawPIDSection(pid: pid) }
        }
        .navigationTitle(id.title)
    }
}

private struct SensorHistoryPlot: View {
    let readings: [SensorReading]
    let unit: String
    let color: Color

    var body: some View {
        if #available(iOS 16, *) {
            Chart(readings) { reading in
                LineMark(x: .value("Time", reading.timestamp), y: .value("Reading", reading.value))
                    .foregroundStyle(color)
            }
            .chartYAxisLabel(unit)
        } else if let newest = readings.last, let earliest = readings.first, readings.count > 1,
                  let low = readings.map(\.value).min(), let high = readings.map(\.value).max() {
            let duration = max(0.001, newest.timestamp.timeIntervalSince(earliest.timestamp))
            let span = max(0.001, high - low)
            VStack(alignment: .leading, spacing: 4) {
                Text(high, format: .number.precision(.fractionLength(1)))
                    .font(.caption.monospacedDigit())
                Canvas { context, size in
                    var line = Path()
                    for (index, reading) in readings.enumerated() {
                        let point = CGPoint(x: size.width * reading.timestamp.timeIntervalSince(earliest.timestamp) / duration,
                                            y: size.height * (0.95 - 0.9 * (reading.value - low) / span))
                        if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
                    }
                    context.stroke(line, with: .color(color), lineWidth: 2)
                }
                HStack {
                    Text(low, format: .number.precision(.fractionLength(1)))
                    Text(unit)
                    Spacer()
                    Text("Last \(duration, specifier: "%.0f") s")
                }
                .font(.caption.monospacedDigit())
            }
            .foregroundStyle(.secondary)
        } else {
            Text("Waiting for more readings").foregroundStyle(.secondary)
        }
    }
}

private struct RawPIDSection: View {
    @EnvironmentObject private var model: AppModel
    let pid: UInt8

    var body: some View {
        Section {
            if let replies = model.snapshot.rawPIDReplies[pid] {
                ForEach(Array(replies.enumerated()), id: \.offset) { entry in
                    Text(entry.element.hexadecimal)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                }
            } else {
                Text(model.snapshot.unavailablePIDs.contains(pid) ? "No data returned" : "Waiting for data")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("\(pid.obdLabel) raw response")
        }
    }
}

private extension UInt8 {
    var obdLabel: String {
        if self == 0x01 { return "Monitor status (01 01)" }
        return String(format: "PID 01 %02X", Int(self))
    }
}

struct DiagnosticsView: View {
    @EnvironmentObject private var model: AppModel

    @State private var lookupCode = ""

    var body: some View {
        List {
            Section("Status") {
                let light = model.snapshot.checkEngineLightReported
                    ? (model.snapshot.checkEngineLight ? "On" : "Off") : "Unavailable"
                ParameterValueRow("Check engine light", value: light)
                ParameterValueRow("Connection", value: model.connectionState.rawValue)
            }

            Section("Stored trouble codes") {
                Button {
                    model.bluetooth.scanStoredCodes()
                } label: {
                    Label("Read stored codes", systemImage: "arrow.clockwise")
                }
                .disabled(model.connectionState != .connected || model.codeScan == .reading)

                switch model.codeScan {
                case .idle:
                    if model.connectionState != .connected {
                        Text("Connect to the truck to read its codes.").foregroundStyle(.secondary)
                    }
                case .reading:
                    ProgressView("Reading stored codes")
                case .results(let codes):
                    if codes.isEmpty { Text("No stored codes reported") }
                    ForEach(codes.compactMap(TroubleCode.init), id: \.self) { code in
                        NavigationLink {
                            TroubleCodeDetailView(code: code)
                        } label: {
                            TroubleCodeLabel(code: code)
                        }
                    }
                case .noResponse:
                    Text("The truck didn’t return stored codes. Check that the ignition is on and try again.")
                        .foregroundStyle(.secondary)
                }
            }
            Section("Look up a code") {
                TextField("OBD-II code", text: $lookupCode, prompt: Text("P0301"))
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                if let code = TroubleCode(lookupCode) {
                    NavigationLink {
                        TroubleCodeDetailView(code: code)
                    } label: {
                        TroubleCodeLabel(code: code)
                    }
                } else if !lookupCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Enter a five-character code such as P0301.").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Diagnostics")
    }

}

private struct TroubleCodeLabel: View {
    let code: TroubleCode

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(code.value).font(.headline.monospaced())
            Text(code.interpretation?.title ?? code.system)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

private struct TroubleCodeDetailView: View {
    let code: TroubleCode

    var body: some View {
        List {
            if let interpretation = code.interpretation {
                Section("What the vehicle detected") {
                    Text(interpretation.title).font(.headline)
                    Text(interpretation.meaning)
                }
                Section("Checks that can narrow it down") {
                    ForEach(interpretation.checks, id: \.self) { check in Text(check) }
                }
            } else {
                Section(code.system) {
                    Text("Look up \(code.value) in the service information for the vehicle’s year, make, model, and engine.")
                }
            }
        }
        .textSelection(.enabled)
        .navigationTitle(code.value)
    }
}

struct SoundsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingImporter = false
    @State private var soundError: String?

    var body: some View {
        Form {
            Section("Playback") {
                Toggle("Master mute", isOn: $model.masterMute)
                Toggle("Parked", isOn: $model.isParked)
                Toggle("Driving sound effects", isOn: $model.drivingSounds)
                ParameterValueRow("Automatic sounds", value: model.automaticSoundStatus)
                if let event = model.lastAutomaticEvent, let date = model.lastAutomaticEventAt {
                    ParameterValueRow("Last automatic sound", value: "\(event.title) • \(date.formatted(date: .omitted, time: .standard))")
                }
            }

            Section("Engine sound") {
                Toggle("Engine tone", isOn: $model.engineToneEnabled)
                if model.engineToneEnabled {
                    Picker("Engine", selection: $model.selectedEngineProfile) {
                        ForEach(EngineProfile.profiles) { Text($0.name).tag($0) }
                    }
                    WaveformView(rpm: model.snapshot.readings[.rpm]?.value ?? 0,
                                 cylinders: model.selectedEngineProfile.cylinders)
                }
                ParameterValueRow("Audio output", value: model.audio.outputName)
                RoutePicker().frame(height: 44)
            }

            Section("Personal sounds") {
                Button {
                    showingImporter = true
                } label: {
                    Label("Import WAV, MP3, M4A, or AIFF", systemImage: "square.and.arrow.down")
                }
                if let soundError { Text(soundError).font(.caption).foregroundStyle(.red) }
                ForEach(model.importedSounds) { sound in
                    Label(sound.name, systemImage: "waveform")
                        .swipeActions {
                            Button(role: .destructive) {
                                do {
                                    try model.removeSound(sound)
                                    soundError = nil
                                } catch {
                                    soundError = error.localizedDescription
                                }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }

            Section("Event mappings") {
                ForEach($model.eventRules) { $rule in
                    DisclosureGroup {
                        Picker("Assigned sound", selection: $rule.assignedSound) {
                            Text("None").tag("")
                            ForEach(model.availableSoundNames, id: \.self) { Text($0).tag($0) }
                        }
                        ParameterValueRow(rule.event.thresholdLabel, value: String(format: "%.0f %@", rule.threshold, rule.event.thresholdUnit))
                        Slider(value: $rule.threshold, in: rule.event.thresholdRange)
                        ParameterValueRow("Volume", value: String(format: "%.0f%%", rule.volume * 100))
                        Slider(value: $rule.volume, in: 0...1)
                        ParameterValueRow("Pitch", value: String(format: "%+.0f semitones", rule.pitch))
                        Slider(value: $rule.pitch, in: -12...12, step: 1)
                        ParameterValueRow("Cooldown", value: String(format: "%.0fs", rule.cooldown))
                        Slider(value: $rule.cooldown, in: 0...60, step: 1)
                        Button {
                            model.preview(rule)
                        } label: {
                            Label("Preview", systemImage: "play.fill")
                        }
                        .disabled(model.masterMute || rule.assignedSound.isEmpty)
                    } label: {
                        Toggle(isOn: $rule.enabled) {
                            VStack(alignment: .leading) {
                                Text(rule.event.title)
                                Text(rule.assignedSound.isEmpty ? "No sound" : rule.assignedSound)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Sounds")
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.wav, .mp3, .mpeg4Audio, .aiff, .audio],
                      allowsMultipleSelection: true) { result in
            do {
                for url in try result.get() { try model.importSound(from: url) }
                soundError = nil
            } catch {
                soundError = error.localizedDescription
            }
        }
    }
}

struct WaveformView: View { let rpm: Double; let cylinders: Int; var body: some View { Canvas { context, size in var path = Path(); let cycles = max(1, rpm / 600); for x in stride(from: 0.0, through: size.width, by: 2) { let y = size.height / 2 + sin(x / size.width * cycles * .pi * 2) * size.height * 0.32; x == 0 ? path.move(to: .init(x: x, y: y)) : path.addLine(to: .init(x: x, y: y)) }; context.stroke(path, with: .color(.orange), lineWidth: 2) }.frame(height: 90).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 10)).accessibilityLabel("Synthesized engine waveform") } }
struct RoutePicker: UIViewRepresentable { func makeUIView(context: Context) -> AVRoutePickerView { let v = AVRoutePickerView(); v.tintColor = .systemOrange; return v }; func updateUIView(_ uiView: AVRoutePickerView, context: Context) {} }

struct PhysicsView: View {
    @EnvironmentObject private var model: AppModel; @State private var mass = 2130.0
    var body: some View { ScrollView { VStack(spacing: 18) { Text("Classroom Lab").font(.title.bold()); SensorHistoryPlot(readings: model.history[.speed] ?? [], unit: "km/h", color: .green).frame(height: 220); HStack { Text("Vehicle mass"); TextField("kg", value: $mass, format: .number).textFieldStyle(.roundedBorder).keyboardType(.decimalPad); Text("kg") }; let speed = model.snapshot.readings[.speed]?.value ?? 0; ParameterValueRow("Estimated kinetic energy", value: String(format: "%.1f kJ", TripCSV.kineticEnergyJoules(massKilograms: mass, speedKilometersPerHour: speed) / 1000)); Text("Calculated for teaching; not a certified measurement.").font(.caption).foregroundStyle(.secondary) }.padding() }.navigationTitle("Physics") }
}

struct GarageView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View { Form { Section("Default vehicle") { Text("2001–2002 Toyota Tundra").font(.headline); ParameterValueRow("Engine", value: "4.7L 2UZ-FE V8"); ParameterValueRow("Protocol", value: "ISO 9141-2 / auto-detect"); ParameterValueRow("Mass", value: "2,130 kg (editable)") }; Section("OBD adapter") { Button("Find OBD adapter") { model.bluetooth.scan() }; if model.connectionState == .connected { Button("Disconnect") { Task { await model.bluetooth.stop() } } }; Text(model.connectionState.rawValue).foregroundStyle(.secondary) }; Section("Appearance") { Toggle("Dark graphite theme", isOn: $model.darkMode) }; Section { Text("Built for Dad.").font(.headline).frame(maxWidth: .infinity) } }.navigationTitle("Garage") }
}

extension SensorID { var title: String { rawValue.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized } }
extension VehicleEvent { var title: String { rawValue.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized } }
extension VehicleEvent {
    var thresholdLabel: String { switch self { case .engineStarted, .engineStopped: "State change"; case .revving: "RPM rise rate"; case .acceleration: "Acceleration"; case .deceleration: "Hard braking"; case .speedCrossing: "Speed crossing"; case .throttleChange: "Throttle change rate"; case .extendedIdle: "Idle duration" } }
    var thresholdUnit: String { switch self { case .engineStarted, .engineStopped: ""; case .revving: "rpm/s"; case .acceleration, .deceleration: "km/h/s"; case .speedCrossing: "km/h"; case .throttleChange: "%/s"; case .extendedIdle: "s" } }
    var thresholdRange: ClosedRange<Double> { switch self { case .engineStarted, .engineStopped: 0...1; case .revving: 100...4_000; case .acceleration, .deceleration: 1...30; case .speedCrossing: 5...180; case .throttleChange: 5...200; case .extendedIdle: 5...120 } }
}

