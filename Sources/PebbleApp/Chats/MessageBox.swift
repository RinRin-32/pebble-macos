import PebbleKit
import SwiftUI
import UniformTypeIdentifiers

/// Where the person types. macOS has no such element for chats.
struct MessageBox: View {
    @Bindable var chats: Chats
    let hint: String
    var live: LiveChat?
    @State private var picksFiles = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(chats.draft.files) { file in
                HStack {
                    Label(file.name.showingHidden, systemImage: file.type.hasPrefix("image/") ? "photo" : "doc")
                        .lineLimit(1)
                    Button("Remove \(file.name.showingHidden)", systemImage: "xmark.circle.fill") {
                        chats.draft.files.removeAll { $0.id == file.id }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            TextField(hint, text: $chats.draft.text, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...10).focused($isFocused)
                .onSubmit(send)
                .onKeyPress(keys: [.return]) { press in
                    guard press.modifiers.contains(.shift),
                        let field = NSApp.keyWindow?.firstResponder as? NSTextView, !field.hasMarkedText()
                    else { return .ignored }
                    field.insertNewlineIgnoringFieldEditor(nil)
                    return .handled
                }
            if let problem = chats.draft.problem { Warning(text: problem).font(.callout) }
            if chats.draft.isSending, live?.chat.sending == nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Sending…").font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Add files", systemImage: "plus") { picksFiles = true }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                Spacer()
                if isBusy, chats.draft.isEmpty {
                    Button(live?.chat.isStopping == true ? "Stop now" : "Stop", systemImage: "stop.circle.fill") {
                        Task { await chats.stop() }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).font(.title)
                } else {
                    Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                        .labelStyle(.iconOnly).buttonStyle(.borderless).font(.title)
                        .disabled(!canSend)
                }
            }
        }
        .padding(14)
        .background(.background, in: .rect(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.separator) }
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { add(urls) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            add(urls.filter(\.isFileURL))
            return true
        }
        .onAppear { isFocused = true }
    }

    private var isBusy: Bool { live?.chat.isBusy == true }
    private var canSend: Bool { chats.draft.canBeSent && live?.chat.hasLoaded != false }
    private func send() { if canSend { Task { await chats.send() } } }

    private func add(_ urls: [URL]) {
        for url in urls {
            let isOpen = url.startAccessingSecurityScopedResource()
            defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
            do {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                try chats.draft.add(url.lastPathComponent, size: size) { try Data(contentsOf: url) }
            } catch {
                chats.draft.problem = "\(url.lastPathComponent) could not be read."
            }
        }
    }
}
