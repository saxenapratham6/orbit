import SwiftUI
import AppKit

struct FilesView: View {
    @EnvironmentObject var state: PanelState
    @State private var targetMB = "2"
    @State private var working: String?
    @State private var results: [(URL, String)] = []
    @State private var errorText: String?

    private var files: [URL] { state.droppedFiles }
    private var kinds: Set<FileKind> { Set(files.map(FileTools.kind)) }
    private var singleKind: FileKind? { kinds.count == 1 ? kinds.first : nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                dropZone
                if !files.isEmpty { actions }
                if let working {
                    HStack { ProgressView().controlSize(.small); Text(working).font(.caption).foregroundStyle(Color.dim) }
                }
                if let errorText {
                    Text(errorText).font(.caption).foregroundStyle(.red)
                }
                if !results.isEmpty { resultList }
            }
            .padding(14)
            .reportsFitHeight()
        }
    }

    private var dropZone: some View {
        Button(action: pick) {
            VStack(spacing: 6) {
                Image(systemName: files.isEmpty ? "tray.and.arrow.down" : "doc.on.doc").font(.system(size: 26))
                    .foregroundStyle(Tab.files.tint)
                if files.isEmpty {
                    Text("Drop files on Orbit, or click to choose").font(.system(size: 12, weight: .medium))
                    Text("Zip · Extract · Convert · Shrink to size").font(.caption2).foregroundStyle(Color.dim)
                } else {
                    Text(files.count == 1 ? files[0].lastPathComponent : "\(files.count) files")
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(FileTools.format(files.map(FileTools.fileSize).reduce(0, +))).font(.caption2).foregroundStyle(Color.dim)
                }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 18)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).foregroundStyle(Tab.files.tint.opacity(0.5)))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var actions: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Package").font(.caption.weight(.semibold)).foregroundStyle(Color.dim)
                HStack {
                    PillButton(title: "Zip", icon: "doc.zipper", tint: Tab.files.tint) { go("Zipping") { [try FileTools.zip(files)] } }
                    if kinds == [.archive] {
                        PillButton(title: "Extract", icon: "arrow.up.bin", tint: Tab.files.tint) { go("Extracting") { try files.map(FileTools.extract) } }
                    }
                    if files.count > 1 && kinds == [.pdf] {
                        PillButton(title: "Merge PDFs", icon: "doc.on.doc", tint: Tab.files.tint) { go("Merging") { [try FileTools.mergePDFs(files)] } }
                    }
                    if files.count > 1 && kinds == [.image] {
                        PillButton(title: "Images → PDF", icon: "doc.richtext", tint: Tab.files.tint) { go("Building PDF") { [try FileTools.imagesToPDF(files)] } }
                    }
                }
            }
        }
        if let kind = singleKind, !FileTools.targets(for: kind).isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Convert to").font(.caption.weight(.semibold)).foregroundStyle(Color.dim)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                        ForEach(FileTools.targets(for: kind), id: \.self) { ext in
                            Button(ext.uppercased()) { go("Converting to \(ext.uppercased())") { try files.map { try FileTools.convert($0, to: ext) } } }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .padding(.vertical, 6).frame(maxWidth: .infinity)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08)))
                        }
                    }
                }
            }
        }
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Shrink under").font(.caption.weight(.semibold)).foregroundStyle(Color.dim)
                HStack {
                    TextField("MB", text: $targetMB).textFieldStyle(.roundedBorder).frame(width: 60)
                    Text("MB").foregroundStyle(Color.dim)
                    ForEach(["1", "5", "10", "25"], id: \.self) { mb in
                        Button(mb) { targetMB = mb }.buttonStyle(.plain).font(.caption)
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(Capsule().fill(Color.white.opacity(targetMB == mb ? 0.2 : 0.06)))
                    }
                    Spacer()
                    Button("Shrink") { shrink() }.buttonStyle(.borderedProminent).tint(Tab.files.tint).controlSize(.small)
                }
            }
        }
    }

    private var resultList: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("Done").font(.caption.weight(.semibold)).foregroundStyle(Color.dim)
                ForEach(Array(results.enumerated()), id: \.offset) { _, r in
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.0.lastPathComponent).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                            Text(r.1).font(.caption2).foregroundStyle(Color.dim).lineLimit(2)
                        }
                        Spacer()
                        Button { NSWorkspace.shared.activateFileViewerSelecting([r.0]) } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.plain).help("Show in Finder")
                    }
                    .onDrag { NSItemProvider(object: r.0 as NSURL) }
                }
            }
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { state.droppedFiles = panel.urls; results = []; errorText = nil }
    }

    private func shrink() {
        guard let mb = Double(targetMB.replacingOccurrences(of: ",", with: ".")), mb > 0 else { errorText = "Enter a size in MB."; return }
        let limit = Int(mb * 1_000_000)
        working = "Shrinking"
        errorText = nil
        let input = files
        Task.detached {
            var out: [(URL, String)] = []
            var err: String?
            for f in input {
                do {
                    let (u, note) = try FileTools.shrink(f, maxBytes: limit)
                    out.append((u, "\(FileTools.format(FileTools.fileSize(f))) → \(FileTools.format(FileTools.fileSize(u)))" + (note.map { " · \($0)" } ?? "")))
                } catch { err = "\(f.lastPathComponent): \(error.localizedDescription)" }
            }
            let done = out, failure = err
            await MainActor.run { results = done + results; errorText = failure; working = nil }
        }
    }

    private func go(_ label: String, _ work: @escaping () throws -> [URL]) {
        working = label
        errorText = nil
        Task.detached {
            do {
                let urls = try work()
                let rows = urls.map { ($0, FileTools.format(FileTools.fileSize($0))) }
                await MainActor.run { results = rows + results; working = nil }
            } catch {
                await MainActor.run { errorText = error.localizedDescription; working = nil }
            }
        }
    }
}
