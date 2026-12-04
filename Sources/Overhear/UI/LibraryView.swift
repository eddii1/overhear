import AVFoundation
import SwiftUI

/// All meetings: a list by day on the left, the selected transcript on the right.
struct LibraryView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var store: MeetingStore
    @Binding var selection: String?
    @State private var query = ""
    @State private var searchText: [String: String] = [:]

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.meetings) { meeting in
                            MeetingRow(meeting: meeting, progress: controller.progress[meeting.id])
                                .tag(meeting.id)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $query, placement: .sidebar, prompt: "Search titles and transcripts")
            .onChange(of: query) { _, newValue in
                if !newValue.isEmpty && searchText.isEmpty { loadSearchText() }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 400)
            .overlay {
                if !query.isEmpty && filtered.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .toolbar {
                ToolbarItem {
                    Button {
                        controller.toggleRecording()
                    } label: {
                        Label(controller.recording == nil ? "Record" : "Stop",
                              systemImage: controller.recording == nil ? "record.circle" : "stop.circle.fill")
                    }
                    .foregroundStyle(controller.recording == nil ? Color.primary : Color.red)
                    .help(controller.recording == nil ? "Start recording (⌃⌥⌘R)" : "Stop recording (⌃⌥⌘R)")
                }
                ToolbarItem {
                    Button {
                        controller.showSettings?()
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .help("Settings (⌘,)")
                }
            }
        } detail: {
            Group {
                if let id = selection, let meeting = store.meeting(id) {
                    MeetingDetail(controller: controller, meeting: meeting)
                        .id(id)
                } else if store.meetings.isEmpty {
                    ContentUnavailableView {
                        Label("No meetings yet", systemImage: "waveform")
                    } description: {
                        Text("Overhear waits in the menu bar and offers to record when a call app starts using your microphone. Or press ⌃⌥⌘R.")
                    } actions: {
                        Button("Start Recording") { controller.toggleRecording() }
                            .buttonStyle(.borderedProminent)
                        Button("Settings…") { controller.showSettings?() }
                            .buttonStyle(.link)
                    }
                } else {
                    ContentUnavailableView("Select a meeting", systemImage: "text.bubble")
                }
            }
        }
        .frame(minWidth: 820, minHeight: 520)
    }

    private struct DaySection {
        var title: String
        var meetings: [Meeting]
    }

    private var filtered: [Meeting] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return store.meetings }
        return store.meetings.filter {
            $0.title.lowercased().contains(q)
                || ($0.app ?? "").lowercased().contains(q)
                || (searchText[$0.id] ?? "").contains(q)
        }
    }

    private var sections: [DaySection] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.startedAt) }
        return groups.keys.sorted(by: >).map { day in
            DaySection(title: Self.dayTitle(day), meetings: groups[day]!.sorted { $0.startedAt > $1.startedAt })
        }
    }

    static func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return (calendar.isDate(day, equalTo: Date(), toGranularity: .year)
            ? Formatters.longDayThisYear : Formatters.longDay).string(from: day)
    }

    private func loadSearchText() {
        let files = store.files
        let ids = store.meetings.map(\.id)
        Task.detached(priority: .userInitiated) {
            var texts: [String: String] = [:]
            for id in ids { texts[id] = files.markdown(id)?.lowercased() ?? "" }
            let loaded = texts
            await MainActor.run { searchText = loaded }
        }
    }
}

struct MeetingRow: View {
    var meeting: Meeting
    var progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(meeting.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                StatusBadge(status: meeting.status, progress: progress)
            }
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        var parts = [Formatters.time.string(from: meeting.startedAt)]
        if let d = meeting.duration { parts.append(Formatters.minutes(d)) }
        if let app = meeting.app, !meeting.title.contains(app) { parts.append(app) }
        return parts.joined(separator: " · ")
    }
}

struct StatusBadge: View {
    var status: MeetingStatus
    var progress: Double?

    var body: some View {
        switch status {
        case .recording:
            badge("REC", .red)
        case .queued:
            badge("Waiting", .secondary)
        case .transcribing:
            badge(progress.map { "\(Int($0 * 100))%" } ?? "Transcribing", .blue)
        case .failed:
            badge("Failed", .orange)
        case .done:
            EmptyView()
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().strokeBorder(color.opacity(0.5), lineWidth: 0.5))
    }
}

// MARK: - Detail

private struct MeetingDetail: View {
    @ObservedObject var controller: AppController
    var meeting: Meeting
    @State private var title = ""
    @State private var turns: [Turn] = []
    @State private var loaded = false
    @State private var confirmDelete = false
    @State private var copied = false
    @State private var editingTitle = false
    @FocusState private var titleFocused: Bool
    @StateObject private var player = MeetingPlayer()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 12)
            Divider()
            transcript
        }
        .onAppear {
            title = meeting.title
            loadTranscript()
            player.load(meeting: meeting, files: controller.store.files)
        }
        .onChange(of: meeting.status) { _, status in
            if status == .done { loadTranscript() }
        }
        .onChange(of: meeting.title) { _, newTitle in
            if !editingTitle { title = newTitle }
        }
        .onDisappear {
            commitTitle()
            player.stop()
        }
        .navigationTitle(meeting.title)
        .toolbar(removing: .title)
        .toolbar {
            if #available(macOS 26, *) {
                ToolbarSpacer(.flexible)
            }
            ToolbarItemGroup {
                Button {
                    copyTranscript()
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(turns.isEmpty)
                .help("Copy the transcript as Markdown")
                Button {
                    controller.exportNow(meeting.id)
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .disabled(meeting.status != .done)
                .help(meeting.status == .done
                    ? "Save transcript.md to \((controller.settings.exportFolder as NSString).abbreviatingWithTildeInPath)"
                    : "Available when the transcript is ready")
                Menu {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([controller.store.files.folder(meeting.id)])
                    }
                    Button("Transcribe Again") { controller.retranscribe(meeting.id) }
                        .disabled(meeting.status == .recording || meeting.status == .transcribing)
                    Divider()
                    Button("Move to Trash…", role: .destructive) { confirmDelete = true }
                        .disabled(meeting.status == .recording)
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .help("More")
            }
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
        .confirmationDialog("Move this meeting to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) { controller.store.delete(meeting.id) }
        } message: {
            Text("The audio and transcript go to the Trash, where you can still restore them.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Plain text until clicked: an always-editable field can take keyboard focus
            // when the window opens, and stray typing would then rename the meeting.
            Group {
                if editingTitle {
                    TextField("Title", text: $title)
                        .textFieldStyle(.plain)
                        .focused($titleFocused)
                        .onAppear { titleFocused = true }
                        .onSubmit { commitTitle() }
                        .onChange(of: titleFocused) { _, focused in if !focused { commitTitle() } }
                        .onExitCommand {
                            title = meeting.title
                            editingTitle = false
                        }
                } else {
                    Text(meeting.title)
                        .lineLimit(1)
                        .contentShape(Rectangle())
                        .onTapGesture { beginRename() }
                        .help("Click to rename")
                }
            }
            .font(.system(size: 20, weight: .semibold))
            Text(info)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            statusLine
            HStack(spacing: 8) {
                Button {
                    player.toggle()
                } label: {
                    Label(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                }
                .disabled(!player.hasAudio)
                if player.hasAudio {
                    Text("\(TranscriptFormatter.timestamp(player.currentTime)) / \(TranscriptFormatter.timestamp(player.duration))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder private var statusLine: some View {
        switch meeting.status {
        case .recording:
            HStack(spacing: 8) {
                Label("Recording", systemImage: "record.circle.fill").foregroundStyle(.red)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(StatusItemController.elapsed(since: meeting.startedAt)).monospacedDigit()
                }
                Button("Stop") { controller.stopRecording() }.controlSize(.small)
            }
            .font(.system(size: 12))
        case .queued:
            Label("Waiting to be transcribed", systemImage: "clock").foregroundStyle(.secondary).font(.system(size: 12))
        case .transcribing:
            HStack(spacing: 8) {
                Group {
                    if controller.modelStatus == nil, let progress = controller.progress[meeting.id] {
                        ProgressView(value: progress)
                    } else {
                        ProgressView()
                    }
                }
                .progressViewStyle(.linear)
                .frame(width: 160)
                Text(controller.modelStatus ?? "Transcribing on this Mac")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        case .failed:
            let message = Label(meeting.error ?? "Transcription failed", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .font(.system(size: 12))
                .lineLimit(2)
                .textSelection(.enabled)
                .help(meeting.error ?? "")
            let buttons = HStack(spacing: 8) {
                Button("Try Again") { controller.retranscribe(meeting.id) }
                if controller.settings.engineID != EngineChoice.parakeetID {
                    Button("Settings…") { controller.showSettings?() }
                }
            }
            .controlSize(.small)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { message; buttons }
                VStack(alignment: .leading, spacing: 6) { message; buttons }
            }
        case .done:
            EmptyView()
        }
    }

    private var info: String {
        var s = Formatters.longDayTime.string(from: meeting.startedAt)
        if let end = meeting.endedAt {
            s += "-\(Formatters.time.string(from: end)) · \(Formatters.minutes(end.timeIntervalSince(meeting.startedAt)))"
        }
        if let app = meeting.app { s += " · \(app)" }
        return s
    }

    @ViewBuilder private var transcript: some View {
        if !loaded {
            Spacer()
        } else if turns.isEmpty {
            ContentUnavailableView(
                meeting.status == .done ? "No speech found" : "No transcript yet",
                systemImage: "text.bubble",
                description: Text(meeting.status == .done ? "The recording seems to be silent." : "It appears here when transcription finishes."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(turns.enumerated()), id: \.offset) { _, turn in
                        TurnRow(turn: turn,
                                name: turn.role == .mic ? controller.settings.myName : controller.settings.othersName,
                                nameWidth: nameWidth,
                                active: player.isPlaying && player.currentTime >= turn.start && player.currentTime < turn.end + 1) {
                            player.play(from: turn.start)
                        }
                    }
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func loadTranscript() {
        let files = controller.store.files
        let id = meeting.id
        Task.detached(priority: .userInitiated) {
            let segments = files.loadTranscript(id)?.segments ?? []
            let turns = TranscriptFormatter.turns(from: segments)
            await MainActor.run {
                self.turns = turns
                self.loaded = true
            }
        }
    }

    private func copyTranscript() {
        let text = controller.store.files.markdown(meeting.id) ?? ""
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
    }

    private func beginRename() {
        title = meeting.title
        editingTitle = true
    }

    private func commitTitle() {
        guard editingTitle else { return }
        editingTitle = false
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            title = meeting.title
            return
        }
        if trimmed != meeting.title { controller.rename(meeting.id, to: trimmed) }
    }

    /// Wide enough for the longer speaker name, so names are never clipped.
    private var nameWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let widest = [controller.settings.myName, controller.settings.othersName]
            .map { ($0 as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 40
        return min(max(ceil(widest) + 4, 40), 120)
    }
}

private struct TurnRow: View {
    var turn: Turn
    var name: String
    var nameWidth: CGFloat
    var active: Bool
    var seek: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button(action: seek) {
                Text(TranscriptFormatter.timestamp(turn.start))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Play from here")
            .frame(width: 52, alignment: .leading)
            Text(name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(turn.role == .mic ? Color.blue : Color.orange)
                .frame(width: nameWidth, alignment: .leading)
                .lineLimit(1)
            Text(turn.text)
                .font(.system(size: 13))
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(active ? Color.accentColor.opacity(0.08) : .clear))
    }
}

/// Plays a meeting's audio files together (mic and call stay in sync because
/// they share one timeline).
@MainActor
final class MeetingPlayer: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private var players: [AVAudioPlayer] = []
    private var timer: Timer?

    var hasAudio: Bool { !players.isEmpty }

    func load(meeting: Meeting, files: MeetingFiles) {
        let urls = Set(meeting.audio.map(\.file)).sorted().map { files.url(meeting.id, $0) }
        players = urls.compactMap { try? AVAudioPlayer(contentsOf: $0) }
        players.forEach { $0.prepareToPlay() }
        duration = players.map(\.duration).max() ?? 0
    }

    func toggle() {
        isPlaying ? pause() : play(from: currentTime >= duration ? 0 : currentTime)
    }

    func play(from time: Double) {
        guard let first = players.first else { return }
        let start = first.deviceCurrentTime + 0.05
        for p in players {
            p.currentTime = min(time, p.duration)
            p.play(atTime: start)
        }
        isPlaying = true
        currentTime = time
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentTime = self.players.map(\.currentTime).max() ?? 0
                if !self.players.contains(where: \.isPlaying) { self.pause() }
            }
        }
    }

    func pause() {
        players.forEach { $0.pause() }
        isPlaying = false
        timer?.invalidate()
        timer = nil
    }

    func stop() {
        pause()
        players = []
    }
}
