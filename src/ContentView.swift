import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class AppViewModel: ObservableObject {
    @Published var jobs: [ConversionJob] = []
    @Published var settings = ConversionSettings()
    @Published var isProcessing = false
    @Published var isDropTargeted = false
    @Published var selectedLogJob: ConversionJob?
    @Published var bannerMessage: String?

    let kindle = KindleDeviceManager()

    init() {
        kindle.refresh()
    }

    var keepPdfAsPdf: Bool {
        get { settings.pdfOutputFormat == .pdf6 }
        set {
            if newValue {
                settings.pdfOutputFormat = .pdf6
            } else {
                settings.pdfOutputFormat = (settings.epubFormat == .mobi) ? .mobi : .azw3
            }
        }
    }

    var bookFormat: EpubOutputFormat {
        get { settings.epubFormat }
        set {
            settings.epubFormat = newValue
            if settings.pdfOutputFormat != .pdf6 {
                settings.pdfOutputFormat = (newValue == .mobi) ? .mobi : .azw3
            }
        }
    }

    func addFiles(_ urls: [URL]) {
        let existing = Set(jobs.map { $0.inputURL })
        var added = 0
        for url in urls {
            let kind = InputKind.detect(url: url)
            guard kind != .unsupported, !existing.contains(url) else { continue }
            jobs.append(ConversionJob(inputURL: url, kind: kind))
            added += 1
        }
        if added == 0 && !urls.isEmpty {
            bannerMessage = "Only .epub and .pdf files are supported."
        } else {
            bannerMessage = nil
        }
    }

    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "epub") ?? .data,
            .pdf
        ]
        if panel.runModal() == .OK {
            addFiles(panel.urls)
        }
    }

    func pickCustomOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            settings.customOutputDir = url
            settings.saveNextToSource = false
        }
    }

    func convertAll(sendAfter: Bool) {
        guard !isProcessing else { return }
        isProcessing = true
        bannerMessage = nil

        Task {
            for index in jobs.indices {
                if case .converted = jobs[index].status {
                    if sendAfter {
                        await sendJob(at: index)
                    }
                    continue
                }
                if case .sent = jobs[index].status {
                    continue
                }

                jobs[index].status = .converting
                let currentJob = jobs[index]
                let currentSettings = settings

                do {
                    let result = try await ToolRunner.convert(job: currentJob, settings: currentSettings)
                    jobs[index].outputURL = result.outputURL
                    jobs[index].log = result.log
                    jobs[index].status = .converted(result.outputURL)

                    if sendAfter || settings.autoSendToKindle {
                        await sendJob(at: index)
                    }
                } catch {
                    ToolRunner.appendLog("ERROR (\(currentJob.fileName)): \(error.localizedDescription)")
                    jobs[index].status = .failed(error.localizedDescription)
                    jobs[index].log = error.localizedDescription
                    bannerMessage = error.localizedDescription
                }
            }
            isProcessing = false
        }
    }

    func sendJob(at index: Int) async {
        guard jobs.indices.contains(index), let outURL = jobs[index].outputURL else { return }
        do {
            let destName = try await kindle.sendFile(outURL, deleteLocalAfterSend: settings.deleteLocalAfterSend)
            jobs[index].status = .sent(destName)
            if settings.deleteLocalAfterSend {
                jobs[index].outputURL = nil
            }
        } catch {
            bannerMessage = error.localizedDescription
        }
    }

    func removeJob(_ job: ConversionJob) {
        jobs.removeAll { $0.id == job.id }
    }

    func clearCompleted() {
        jobs.removeAll { $0.status.isDone }
    }
}

struct ContentView: View {
    @StateObject private var vm = AppViewModel()

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            HStack(spacing: 0) {
                VStack(spacing: 12) {
                    dropZone
                    jobList
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                rightPanel
                    .frame(width: 240)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
            }

            Divider()
            footerBar
        }
        .frame(minWidth: 700, minHeight: 440)
        .sheet(item: $vm.selectedLogJob) { job in
            LogSheet(job: job)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "books.vertical.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)

            Text("ConvertToKindle Lite")
                .font(.headline)

            Spacer()

            kindlePill

            Button {
                vm.kindle.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var kindlePill: some View {
        switch vm.kindle.state {
        case .disconnected:
            Label("No Kindle", systemImage: "cable.connector.slash")
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.15))
                .clipShape(Capsule())

        case .usbMounted(_, _, let name, let free):
            HStack(spacing: 4) {
                Label("\(name) (\(free))", systemImage: "externaldrive.connected.to.line.below.fill")
                    .font(.caption)
                Button {
                    vm.kindle.ejectKindle()
                } label: {
                    Image(systemName: "eject.fill")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.green.opacity(0.18))
            .foregroundStyle(.green)
            .clipShape(Capsule())

        case .mtpDetected(let name, let hasMtp):
            Button {
                if !hasMtp {
                    vm.kindle.openSendToKindleOrOpenMTP()
                }
            } label: {
                Label(hasMtp ? "\(name) (MTP)" : "\(name) (MTP App)", systemImage: "ipad.and.iphone")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.orange.opacity(0.18))
            .foregroundStyle(.orange)
            .clipShape(Capsule())
        }
    }

    private var dropZone: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.doc.fill")
                .font(.title3)
                .foregroundStyle(vm.isDropTargeted ? Color.accentColor : .secondary)
            Text("Drop EPUB or PDF files")
                .font(.subheadline)
            Spacer()
            Button("Add Files…") {
                vm.openFilePicker()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    vm.isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6])
                )
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(vm.isDropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $vm.isDropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url {
                        DispatchQueue.main.async {
                            vm.addFiles([url])
                        }
                    }
                }
            }
            return true
        }
    }

    private var jobList: some View {
        Group {
            if vm.jobs.isEmpty {
                VStack {
                    Spacer()
                    Text("No files")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(vm.jobs.enumerated()), id: \.element.id) { index, job in
                        HStack(spacing: 10) {
                            Image(systemName: job.kind == .epub ? "book.closed.fill" : "doc.richtext.fill")
                                .foregroundStyle(job.kind == .epub ? .blue : .red)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(job.fileName)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(job.kind.rawValue.uppercased())
                                        .font(.caption2.bold())
                                        .foregroundStyle(.secondary)
                                    if !job.fileSizeText.isEmpty {
                                        Text(job.fileSizeText)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text("• \(job.status.badgeText)")
                                        .font(.caption2)
                                        .foregroundStyle(statusColor(for: job.status))
                                }
                                if case .failed(let reason) = job.status {
                                    Text(reason)
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                        .lineLimit(2)
                                }
                            }

                            Spacer()

                            if case .converted(let outURL) = job.status {
                                if vm.kindle.state.isConnected {
                                    Button("Send") {
                                        Task { await vm.sendJob(at: index) }
                                    }
                                    .controlSize(.small)
                                }
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([outURL])
                                } label: {
                                    Image(systemName: "folder")
                                }
                                .buttonStyle(.borderless)
                            }

                            if !job.log.isEmpty {
                                Button {
                                    vm.selectedLogJob = job
                                } label: {
                                    Image(systemName: "doc.text")
                                }
                                .buttonStyle(.borderless)
                            }

                            Button {
                                vm.removeJob(job)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .disabled(vm.isProcessing)
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func statusColor(for status: JobStatus) -> Color {
        switch status {
        case .queued: return .secondary
        case .converting: return .orange
        case .converted: return .blue
        case .sent: return .green
        case .failed: return .red
        }
    }

    private var rightPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("Kindle Format") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("", selection: $vm.bookFormat) {
                        Text("AZW3").tag(EpubOutputFormat.azw3)
                        Text("MOBI").tag(EpubOutputFormat.mobi)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .disabled(vm.keepPdfAsPdf)

                    Toggle("Keep PDFs as 6\" PDF", isOn: $vm.keepPdfAsPdf)

                    if vm.keepPdfAsPdf {
                        Picker("Page Fit", selection: $vm.settings.pdfMode) {
                            ForEach(PdfReflowMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                    }
                }
                .padding(6)
            }

            GroupBox("Saving & Device") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Auto-send to Kindle", isOn: $vm.settings.autoSendToKindle)
                    Toggle("Delete copy after sending", isOn: $vm.settings.deleteLocalAfterSend)
                    Toggle("Save in same folder", isOn: $vm.settings.saveNextToSource)

                    if !vm.settings.saveNextToSource {
                        HStack {
                            Text(vm.settings.customOutputDir?.lastPathComponent ?? "Choose folder…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button("Choose…") {
                                vm.pickCustomOutputFolder()
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .padding(6)
            }

            Spacer()
        }
        .padding(12)
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if let msg = vm.bannerMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            } else {
                Text("\(vm.jobs.count) file(s)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Clear Done") {
                vm.clearCompleted()
            }
            .disabled(vm.isProcessing || !vm.jobs.contains { $0.status.isDone })

            Button("Convert") {
                vm.convertAll(sendAfter: false)
            }
            .disabled(vm.isProcessing || vm.jobs.isEmpty)

            Button("Convert & Send") {
                vm.convertAll(sendAfter: true)
            }
            .buttonStyle(.borderedProminent)
            .disabled(vm.isProcessing || vm.jobs.isEmpty || !vm.kindle.state.isConnected)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct LogSheet: View {
    let job: ConversionJob
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(job.fileName)
                .font(.headline)
            ScrollView {
                Text(job.log)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(height: 240)
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 520)
    }
}
