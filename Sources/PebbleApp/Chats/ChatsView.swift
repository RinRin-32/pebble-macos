import PebbleKit
import SwiftUI

/// The window with the native chats.
struct ChatsView: View {
    @Bindable var chats: Chats
    /// Pebble's page, for what is not native yet.
    let webPage: () -> NSView
    let openSettings: () -> Void
    @State private var search = ""

    var body: some View {
        Group {
            if chats.showsWebPage {
                WebPageWithWayBack(page: webPage) { chats.showsWebPage = false }
            } else {
                switch chats.signIn {
                case .checking: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .out: SignInView(chats: chats, openSettings: openSettings)
                case .done: split
                }
            }
        }
        .tint(.moss)
        .frame(minWidth: 640, minHeight: 420)
        .task { await chats.followLogin() }
        .onChange(of: chats.userID) { search = "" }
    }

    private var split: some View {
        NavigationSplitView {
            SideMenu(chats: chats, search: $search, openSettings: openSettings)
                .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 360)
        } detail: {
            Group {
                if let live = chats.live {
                    ConversationView(chats: chats, live: live)
                        .id(live.id)
                        .navigationTitle(chats.shown?.shownTitle ?? "New chat")
                        .navigationSubtitle(live.chat.model ?? "")
                } else {
                    StartPage(chats: chats).navigationTitle("New chat").navigationSubtitle("")
                }
            }
            // Otherwise a long warning makes it higher than the window.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Search chats")
        .task(id: chats.userID) { await chats.list.run() }
    }
}

private struct SideMenu: View {
    @Bindable var chats: Chats
    @Binding var search: String
    let openSettings: () -> Void

    var body: some View {
        List(selection: shown) {
            Label("New chat", systemImage: "square.and.pencil").tag(Chats.Place.new).listItemTint(.monochrome)
            ForEach(ChatSection.sections(pinned: chats.list.pinned, recent: chats.list.recent, search: search)) {
                section in
                Section(section.title) {
                    ForEach(section.chats) { chat in
                        row(chat).tag(Chats.Place.chat(chat.id)).listItemTint(.monochrome)
                            .contextMenu {
                                let isPinned = section.title == "Pinned"
                                Button(isPinned ? "Unpin" : "Pin") { Task { await chats.pin(chat, !isPinned) } }
                            }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                if case .lost = chats.list.connection {
                    Label("No connection. Trying again…", systemImage: "wifi.slash")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Menu {
                    Button("Settings…", action: openSettings)
                    Button("Open the web page") { chats.showsWebPage = true }
                    Divider()
                    Button("Log out") { Task { await chats.signOut() } }
                } label: {
                    Label(chats.name ?? "Account", systemImage: "person.crop.circle")
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A click beside the entries changes nothing.
    private var shown: Binding<Chats.Place?> {
        Binding(get: { chats.place }, set: { if let new = $0 { chats.place = new } })
    }

    private func row(_ chat: ListedChat) -> some View {
        HStack(spacing: 6) {
            Label(chat.shownTitle, systemImage: chat.symbol).lineLimit(1)
            Spacer(minLength: 0)
            switch chat.activity {
            case .attention: Text("Asks").font(.caption.bold()).foregroundStyle(Color.chatOrange)
            case .thinking, .running: ProgressView().controlSize(.mini).accessibilityLabel("Working")
            case .error: Image(systemName: "exclamationmark.triangle").accessibilityLabel("Error")
            case .idle, nil: EmptyView()
            }
        }
    }
}

private struct StartPage: View {
    @Bindable var chats: Chats

    var body: some View {
        VStack(spacing: 20) {
            Text("What can I help with?").font(.largeTitle.bold())
            Picker("Start as", selection: $chats.mode) {
                ForEach(StartMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .tint(chats.mode == .chat ? .chatFill : .mossFill)
            MessageBox(chats: chats, hint: chats.mode.hint)
            StartMenus(chats: chats)
            if chats.choices.mayNeverAsk {
                Warning(text: "This pebble may not ask before it acts. If a new chat does not ask, nothing is sent.")
                    .font(.callout)
            }
        }
        .tint(chats.mode == .chat ? .chatOrange : .moss)
        .frame(maxWidth: 680).padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct WebPageWithWayBack: View {
    struct Page: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
    let page: () -> NSView
    let goBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Chats", systemImage: "chevron.left", action: goBack)
                Spacer()
                Text("This is pebble's web page.").foregroundStyle(.secondary)
            }
            .padding(10)
            Divider()
            Page(view: page())
        }
        .navigationTitle("pebble").navigationSubtitle("")
    }
}

private struct SignInView: View {
    let chats: Chats
    let openSettings: () -> Void
    @State private var options: SignInOptions?
    @State private var name = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var isBusy = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Log in to pebble").font(.title2.bold())
            Text(chats.client.address.host).font(.callout.monospaced()).foregroundStyle(.secondary)
            if options?.needsSetup == true {
                Text("This pebble is new. Set it up on the web page first.").foregroundStyle(.secondary)
            } else if options?.password != false {
                VStack(spacing: 8) {
                    TextField("Name", text: $name).textContentType(.username)
                    SecureField("Password", text: $password).textContentType(.password).onSubmit(signIn)
                }
                .textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                Button("Log in", action: signIn).keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).tint(.mossFill)
                    .disabled(isBusy || name.isEmpty || password.isEmpty)
            }
            if let problem { Text(problem).foregroundStyle(.red).multilineTextAlignment(.center) }
            if let sso = options?.singleSignOn {
                Text("\(sso) works only on the web page for now.").foregroundStyle(.secondary)
            }
            HStack {
                Button("Settings…", action: openSettings)
                Button("Open the web page") { chats.showsWebPage = true }
            }
            .buttonStyle(.borderless).foregroundStyle(.tint)
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("pebble").navigationSubtitle("")
        .task {
            do { options = try await chats.client.signInOptions() } catch { problem = Words.problem(error) }
        }
    }

    private func signIn() {
        guard !isBusy, !name.isEmpty, !password.isEmpty else { return }
        (isBusy, problem) = (true, nil)
        Task {
            do { try await chats.client.signIn(username: name, password: password) } catch {
                problem = Words.problem(error)
            }
            password = ""
            await chats.readLogin()
            isBusy = false
        }
    }
}

extension Color {
    static let chatOrange = Color(
        nsColor: NSColor(name: nil) { look in
            look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 255 / 255, green: 138 / 255, blue: 76 / 255, alpha: 1)
                : NSColor(srgbRed: 191 / 255, green: 80 / 255, blue: 0, alpha: 1)
        })
}
