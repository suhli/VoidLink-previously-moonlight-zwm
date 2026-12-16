//
//  DiagnosticsLogViewerView.swift
//  VoidLink
//
//  Live & historical log viewer, event detail inspector, and marker timeline UI.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import SwiftUI
import UIKit

@available(iOS 14.0, tvOS 14.0, *)
final class DiagnosticsLogViewerViewModel: ObservableObject {
    @Published var filteredEvents: [LogEvent] = []
    @Published var isPaused: Bool = false
    @Published var minimumLevel: DiagnosticsLogLevel = .trace
    @Published var selectedGroup: String = "all"
    @Published var sessionFilter: String = ""
    @Published var searchQuery: String = ""
    @Published var totalBuffered: Int = 0
    @Published var droppedLowPriority: UInt64 = 0
    @Published var droppedOverflow: UInt64 = 0
    @Published var availableSessions: [String] = []

    private var allLoadedEvents: [LogEvent] = []
    private var lastLoadedEventId: UInt64 = 0
    private let filterQueue = DispatchQueue(label: "com.voidlink.diagnostics.viewer.filter", qos: .userInitiated)
    private var observer: NSObjectProtocol?
    private var filterGeneration: UInt64 = 0
    private let fixedSourceEvents: [LogEvent]?
    private var isVisible: Bool = false

    init(fixedSourceEvents: [LogEvent]? = nil) {
        self.fixedSourceEvents = fixedSourceEvents
        reloadEvents()
    }

    deinit {
        stopObserving()
    }

    func setVisible(_ visible: Bool) {
        isVisible = visible
        if visible {
            startObservingIfNeeded()
            if !isPaused {
                loadIncrementalUpdates()
            }
        } else {
            stopObserving()
        }
    }

    private func startObservingIfNeeded() {
        guard fixedSourceEvents == nil, observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: AppLogger.eventsDidUpdateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isVisible, !self.isPaused else { return }
            self.loadIncrementalUpdates()
        }
    }

    private func stopObserving() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    func loadIncrementalUpdates() {
        guard fixedSourceEvents == nil else { return }
        let stats = AppLogger.shared.runtimeStats()
        totalBuffered = stats.bufferedCount
        droppedLowPriority = stats.droppedLowPriorityCount
        droppedOverflow = stats.droppedOverflowCount

        if lastLoadedEventId == 0 || allLoadedEvents.isEmpty {
            reloadEvents()
            return
        }
        let delta = AppLogger.shared.events(afterId: lastLoadedEventId)
        guard !delta.isEmpty else { return }
        allLoadedEvents.append(contentsOf: delta)
        if allLoadedEvents.count > 2000 {
            allLoadedEvents.removeFirst(allLoadedEvents.count - 2000)
        }
        lastLoadedEventId = allLoadedEvents.last?.id ?? lastLoadedEventId
        availableSessions = Array(Set(allLoadedEvents.compactMap(\.sessionId))).sorted()
        applyFilters()
    }

    func reloadEvents() {
        let stats = AppLogger.shared.runtimeStats()
        totalBuffered = stats.bufferedCount
        droppedLowPriority = stats.droppedLowPriorityCount
        droppedOverflow = stats.droppedOverflowCount

        let source = fixedSourceEvents ?? AppLogger.shared.recentEvents(limit: 2000)
        allLoadedEvents = source
        lastLoadedEventId = source.last?.id ?? 0
        let sessions = Array(Set(source.compactMap(\.sessionId))).sorted()
        availableSessions = sessions
        applyFilters()
    }

    func applyFilters() {
        filterGeneration &+= 1
        let gen = filterGeneration
        let events = allLoadedEvents
        let minLvl = minimumLevel
        let group = selectedGroup
        let session = sessionFilter
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        filterQueue.async { [weak self] in
            let filtered = events.filter { ev in
                if ev.level.rawValue < minLvl.rawValue { return false }
                if group != "all" {
                    if ev.category != group && !ev.category.hasPrefix(group + ".") {
                        return false
                    }
                }
                if !session.isEmpty && ev.sessionId != session {
                    return false
                }
                if !query.isEmpty {
                    let hay = "\(ev.category) \(ev.event) \(ev.message) \(ev.operationId ?? "")".lowercased()
                    if !hay.contains(query) {
                        if let fields = ev.fields {
                            let matchField = fields.contains { k, v in
                                k.lowercased().contains(query) || v.stringDescription.lowercased().contains(query)
                            }
                            if !matchField { return false }
                        } else {
                            return false
                        }
                    }
                }
                return true
            }
            DispatchQueue.main.async {
                guard let self, self.filterGeneration == gen else { return }
                self.filteredEvents = filtered
            }
        }
    }

    func formattedFilteredText() -> String {
        filteredEvents.map { $0.formattedReadableLine() }.joined(separator: "\n")
    }
}

@available(iOS 14.0, tvOS 14.0, *)
struct DiagnosticsLogViewerView: View {
    @StateObject private var viewModel: DiagnosticsLogViewerViewModel
    let title: String

    @SwiftUI.State private var selectedEvent: LogEvent?
    @SwiftUI.State private var copiedFiltered = false

    init(title: String? = nil, fixedEvents: [LogEvent]? = nil) {
        self.title = title ?? DiagnosticsStrings.localized("diagnostics.viewer.title", fallback: "Live Log Viewer")
        _viewModel = StateObject(wrappedValue: DiagnosticsLogViewerViewModel(fixedSourceEvents: fixedEvents))
    }

    var body: some View {
        VStack(spacing: 0) {
            filterHeader
            Divider()
            statusBanner
            Divider()
            if viewModel.filteredEvents.isEmpty {
                Spacer()
                Text(DiagnosticsStrings.localized("diagnostics.viewer.empty", fallback: "No log events match the current filter."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding()
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(viewModel.filteredEvents) { event in
                                Button(action: { selectedEvent = event }) {
                                    LogEventRowView(event: event)
                                }
                                .buttonStyle(PlainButtonStyle())
                                .id(event.id)
                                Divider()
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: viewModel.filteredEvents.last?.id) { lastId in
                        if !viewModel.isPaused, let lastId {
                            proxy.scrollTo(lastId, anchor: .bottom)
                        }
                    }
                }
            }
        }
        .aboutInlineNavigationTitle(title)
        .onAppear { viewModel.setVisible(true) }
        .onDisappear { viewModel.setVisible(false) }
        .sheet(item: $selectedEvent) { event in
            DiagnosticsLogDetailView(event: event)
        }
    }

    private var filterHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField(
                    DiagnosticsStrings.localized("diagnostics.viewer.searchPlaceholder", fallback: "Search event, category, message..."),
                    text: Binding(
                        get: { viewModel.searchQuery },
                        set: {
                            viewModel.searchQuery = $0
                            viewModel.applyFilters()
                        }
                    )
                )
#if !os(tvOS)
                .textFieldStyle(RoundedBorderTextFieldStyle())
#endif

                Button(action: {
                    viewModel.isPaused.toggle()
                    if !viewModel.isPaused {
                        viewModel.reloadEvents()
                    }
                }) {
                    Image(systemName: viewModel.isPaused ? "play.fill" : "pause.fill")
                        .padding(8)
                        .background(viewModel.isPaused ? Color.orange.opacity(0.2) : Color.secondary.opacity(0.15))
                        .foregroundColor(viewModel.isPaused ? .orange : .primary)
                        .cornerRadius(8)
                }

                if AboutClipboard.isSupported {
                    Button(action: {
                        AboutClipboard.copy(viewModel.formattedFilteredText())
                        copiedFiltered = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedFiltered = false
                        }
                    }) {
                        Image(systemName: copiedFiltered ? "checkmark" : "doc.on.doc")
                            .padding(8)
                            .background(Color.secondary.opacity(0.15))
                            .cornerRadius(8)
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
#if os(tvOS)
                    Picker("Min", selection: Binding(
                        get: { viewModel.minimumLevel },
                        set: {
                            viewModel.minimumLevel = $0
                            viewModel.applyFilters()
                        }
                    )) {
                        ForEach(DiagnosticsLogLevel.allCases, id: \.self) { level in
                            Text(level.name).tag(level)
                        }
                    }
                    Picker("Module", selection: Binding(
                        get: { viewModel.selectedGroup },
                        set: {
                            viewModel.selectedGroup = $0
                            viewModel.applyFilters()
                        }
                    )) {
                        Text("All").tag("all")
                        ForEach(LogCategoryRegistry.groups) { group in
                            Text(group.displayName).tag(group.id)
                        }
                    }
#else
                    Menu {
                        ForEach(DiagnosticsLogLevel.allCases, id: \.self) { level in
                            Button(level.name) {
                                viewModel.minimumLevel = level
                                viewModel.applyFilters()
                            }
                        }
                    } label: {
                        AboutBadgeView(text: "Min: \(viewModel.minimumLevel.name)", tint: .blue)
                    }

                    Menu {
                        Button("All Modules") {
                            viewModel.selectedGroup = "all"
                            viewModel.applyFilters()
                        }
                        ForEach(LogCategoryRegistry.groups) { group in
                            Button(group.displayName) {
                                viewModel.selectedGroup = group.id
                                viewModel.applyFilters()
                            }
                        }
                    } label: {
                        AboutBadgeView(text: "Module: \(viewModel.selectedGroup)", tint: .purple)
                    }

                    if !viewModel.availableSessions.isEmpty {
                        Menu {
                            Button("All Sessions") {
                                viewModel.sessionFilter = ""
                                viewModel.applyFilters()
                            }
                            ForEach(viewModel.availableSessions, id: \.self) { sid in
                                Button(sid) {
                                    viewModel.sessionFilter = sid
                                    viewModel.applyFilters()
                                }
                            }
                        } label: {
                            AboutBadgeView(
                                text: viewModel.sessionFilter.isEmpty ? "Session: All" : viewModel.sessionFilter,
                                tint: .green
                            )
                        }
                    }
#endif
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var statusBanner: some View {
        HStack {
            Text("\(viewModel.filteredEvents.count) / \(viewModel.totalBuffered)")
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.secondary)
            if viewModel.isPaused {
                AboutBadgeView(text: DiagnosticsStrings.localized("diagnostics.viewer.paused", fallback: "Paused (Recording continues)"), tint: .orange)
            }
            Spacer()
            if (viewModel.droppedLowPriority + viewModel.droppedOverflow) > 0 {
                Text("Drop: \(viewModel.droppedLowPriority)/\(viewModel.droppedOverflow)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.orange)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct LogEventRowView: View {
    let event: LogEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                AboutBadgeView(text: event.level.shortName, tint: levelColor(event.level))
                Text(event.category)
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(shortTime(event.timestamp))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            Text(event.message)
                .font(.system(.footnote, design: .monospaced))
                .foregroundColor(.primary)
                .lineLimit(3)
            HStack(spacing: 8) {
                Text(event.event)
                    .font(.caption2)
                    .foregroundColor(.accentColor)
                    .lineLimit(1)
                if let op = event.operationId {
                    Text(op)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func levelColor(_ level: DiagnosticsLogLevel) -> Color {
        switch level {
        case .trace: return .gray
        case .debug: return .blue
        case .info: return .green
        case .warn: return .orange
        case .error: return .red
        }
    }

    private func shortTime(_ iso: String) -> String {
        if let tIndex = iso.firstIndex(of: "T") {
            return String(iso[iso.index(after: tIndex)...].prefix(12))
        }
        return iso
    }
}

// MARK: - Event Detail Modal

@available(iOS 14.0, tvOS 14.0, *)
struct DiagnosticsLogDetailView: View {
    let event: LogEvent
    @Environment(\.presentationMode) private var presentationMode

    init(event: LogEvent) {
        self.event = event
    }

    var body: some View {
        AboutNavigationContainer {
            List {
                Section(header: Text(DiagnosticsStrings.localized("diagnostics.detail.summary", fallback: "Event Summary"))) {
                    CopyableInfoRow(label: "Timestamp (UTC)", value: event.timestamp, monospaced: true)
                    CopyableInfoRow(label: "Level", value: event.level.name, monospaced: true)
                    CopyableInfoRow(label: "Category", value: event.category, monospaced: true)
                    CopyableInfoRow(label: "Event ID", value: event.event, monospaced: true)
                    CopyableInfoRow(label: "Message", value: event.message, monospaced: true)
                    CopyableInfoRow(label: "Monotonic (ms)", value: "\(event.monotonicMs)", monospaced: true)
                    CopyableInfoRow(label: "App Instance", value: event.appInstanceId, monospaced: true)
                    if let sid = event.sessionId {
                        CopyableInfoRow(label: "Stream Session", value: sid, monospaced: true)
                    }
                    if let op = event.operationId {
                        CopyableInfoRow(label: "Operation ID", value: op, monospaced: true)
                    }
                    if let thread = event.thread {
                        CopyableInfoRow(label: "Thread", value: thread, monospaced: true)
                    }
                    if let file = event.sourceFile {
                        let lineSuffix = event.sourceLine.map { ":\($0)" } ?? ""
                        CopyableInfoRow(label: "Source", value: "\(file)\(lineSuffix)", monospaced: true)
                    }
                }

                if let fields = event.fields, !fields.isEmpty {
                    Section(header: Text(DiagnosticsStrings.localized("diagnostics.detail.fields", fallback: "Structured Fields"))) {
                        ForEach(fields.keys.sorted(), id: \.self) { key in
                            if let value = fields[key] {
                                CopyableInfoRow(label: key, value: value.stringDescription, monospaced: true)
                            }
                        }
                    }
                }

                if AboutClipboard.isSupported {
                    Section {
                        Button(DiagnosticsStrings.localized("diagnostics.detail.copyLine", fallback: "Copy Formatted Event")) {
                            AboutClipboard.copy(event.formattedReadableLine())
                        }
                    }
                }
            }
            .aboutListStyle()
            .aboutInlineNavigationTitle(DiagnosticsStrings.localized("diagnostics.detail.title", fallback: "Log Event Detail"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(DiagnosticsStrings.localized("diagnostics.done", fallback: "Done")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Historical Files View

@available(iOS 14.0, tvOS 14.0, *)
struct DiagnosticsHistoryView: View {
    let onShareArchive: (URL) -> Void

    @SwiftUI.State private var files: [StoredLogFileInfo] = []
    @SwiftUI.State private var loadedEvents: [LogEvent]?
    @SwiftUI.State private var selectedFileName: String = ""
    @SwiftUI.State private var showViewer = false

    init(onShareArchive: @escaping (URL) -> Void) {
        self.onShareArchive = onShareArchive
    }

    var body: some View {
        List {
            if files.isEmpty {
                Text(DiagnosticsStrings.localized("diagnostics.history.empty", fallback: "No persisted log files found."))
                    .foregroundColor(.secondary)
            } else {
                ForEach(files) { file in
                    Button(action: { openFile(file) }) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name)
                                    .font(.system(.subheadline, design: .monospaced))
                                    .foregroundColor(.primary)
                                Text(ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .onDelete(perform: deleteFiles)
            }
        }
        .aboutListStyle()
        .aboutInlineNavigationTitle(DiagnosticsStrings.localized("diagnostics.history.title", fallback: "Historical Log Files"))
        .onAppear(perform: refresh)
        .sheet(isPresented: $showViewer) {
            AboutNavigationContainer {
                DiagnosticsLogViewerView(title: selectedFileName, fixedEvents: loadedEvents ?? [])
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(DiagnosticsStrings.localized("diagnostics.done", fallback: "Done")) {
                                showViewer = false
                            }
                        }
                    }
            }
        }
    }

    private func refresh() {
        DispatchQueue.global(qos: .utility).async {
            let list = AppLogger.shared.storage.listLogFiles()
            DispatchQueue.main.async {
                self.files = list
            }
        }
    }

    private func openFile(_ file: StoredLogFileInfo) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = AppLogger.shared.storage.readEvents(from: file.url, limit: 5000)
            DispatchQueue.main.async {
                self.selectedFileName = file.name
                self.loadedEvents = result.events
                self.showViewer = true
            }
        }
    }

    private func deleteFiles(at offsets: IndexSet) {
        let targets = offsets.map { files[$0] }
        DispatchQueue.global(qos: .utility).async {
            for item in targets {
                AppLogger.shared.storage.deleteLogFile(item.url)
            }
            let updated = AppLogger.shared.storage.listLogFiles()
            DispatchQueue.main.async {
                self.files = updated
            }
        }
    }
}

// MARK: - Diagnostic Markers View

@available(iOS 14.0, tvOS 14.0, *)
struct DiagnosticsMarkersView: View {
    @ObservedObject var viewModel: DiagnosticsSettingsViewModel
    @SwiftUI.State private var customNote: String = ""
    @SwiftUI.State private var markers: [DiagnosticMarker] = []

    init(viewModel: DiagnosticsSettingsViewModel) {
        self._viewModel = ObservedObject(wrappedValue: viewModel)
    }

    private let presets: [(String, String)] = [
        ("repro_start", "Start Reproduction"),
        ("touch_anomaly", "Touch Anomaly Here"),
        ("stutter", "Stutter / Frame Drop Here"),
        ("stuck_key", "Stuck Key / Unreleased Input"),
        ("ui_issue", "UI Anomaly Here"),
        ("repro_end", "End Reproduction"),
    ]

    var body: some View {
        List {
            Section(header: Text(DiagnosticsStrings.localized("diagnostics.markers.addPreset", fallback: "Add Quick Marker"))) {
                ForEach(presets, id: \.0) { preset in
                    Button(action: {
                        viewModel.addMarker(kind: preset.0, label: preset.1, note: nil)
                        markers = AppLogger.shared.allMarkers().reversed()
                    }) {
                        Label(preset.1, systemImage: "bookmark.fill")
                    }
                }
            }

            Section(header: Text(DiagnosticsStrings.localized("diagnostics.markers.customHeader", fallback: "Add Custom Note"))) {
                HStack {
                    TextField(DiagnosticsStrings.localized("diagnostics.markers.notePlaceholder", fallback: "Describe what happened..."), text: $customNote)
                    Button(DiagnosticsStrings.localized("diagnostics.markers.add", fallback: "Add")) {
                        let trimmed = customNote.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        viewModel.addMarker(kind: "custom", label: "Custom Note", note: trimmed)
                        customNote = ""
                        markers = AppLogger.shared.allMarkers().reversed()
                    }
                    .disabled(customNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section(header: Text(DiagnosticsStrings.localized("diagnostics.markers.timeline", fallback: "Recorded Markers"))) {
                if markers.isEmpty {
                    Text(DiagnosticsStrings.localized("diagnostics.markers.empty", fallback: "No markers recorded in this session."))
                        .foregroundColor(.secondary)
                } else {
                    ForEach(markers) { marker in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                AboutBadgeView(text: marker.label, tint: .purple)
                                Spacer()
                                Text(marker.timestamp)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                            if let note = marker.note, !note.isEmpty {
                                Text(note)
                                    .font(.subheadline)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .aboutListStyle()
        .aboutInlineNavigationTitle(DiagnosticsStrings.localized("diagnostics.markers.title", fallback: "Diagnostic Markers"))
        .onAppear {
            markers = AppLogger.shared.allMarkers().reversed()
        }
    }
}
