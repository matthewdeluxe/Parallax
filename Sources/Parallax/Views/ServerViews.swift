import SwiftUI
import AppKit

// MARK: - Server editor

/// Add or edit a saved server. Used from the sidebar and from Settings › Connections.
struct ServerEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var server: RemoteServer
    let isNew: Bool
    var onSave: (RemoteServer) -> Void = { _ in }

    @State private var password = ""
    @State private var testing = false
    @State private var testResult: (ok: Bool, text: String)?

    init(server: RemoteServer, isNew: Bool, onSave: @escaping (RemoteServer) -> Void = { _ in }) {
        _server = State(initialValue: server)
        self.isNew = isNew
        self.onSave = onSave
        _password = State(initialValue: isNew ? "" : (Keychain.get(server.id) ?? ""))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ServerBadge(kind: server.kind, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isNew ? "New Server" : server.displayName).font(.title3.weight(.semibold))
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20)

            Form {
                Picker("Protocol", selection: $server.kind) {
                    ForEach(RemoteKind.allCases) { k in Text(k.title).tag(k) }
                }
                .pickerStyle(.segmented)
                .onChange(of: server.kind) { old, new in
                    if server.port == old.defaultPort || server.port == 0 { server.port = new.defaultPort }
                    if new == .sftp { server.useTLS = true }
                    testResult = nil
                }

                TextField("Name", text: $server.name, prompt: Text(server.host.isEmpty ? "My Server" : server.host))
                TextField(server.kind == .s3 ? "Endpoint" : "Server", text: $server.host,
                          prompt: Text(hostPrompt))
                TextField("Port", value: $server.port, format: .number.grouping(.never))
                if server.kind != .sftp {
                    Toggle("Use HTTPS", isOn: $server.useTLS)
                        .onChange(of: server.useTLS) { _, tls in
                            if server.port == 443 && !tls { server.port = 80 }
                            if server.port == 80 && tls { server.port = 443 }
                        }
                }
                if server.kind == .s3 {
                    TextField("Region", text: $server.region, prompt: Text("us-east-1"))
                }
                TextField(server.kind.userLabel, text: $server.user)
                SecureField(server.kind == .sftp && !server.keyPath.isEmpty ? "Key passphrase" : server.kind.passwordLabel, text: $password)
                if server.kind == .sftp {
                    LabeledContent("Private key") {
                        HStack {
                            Text(server.keyPath.isEmpty ? "None (use password)" : (server.keyPath as NSString).abbreviatingWithTildeInPath)
                                .foregroundStyle(server.keyPath.isEmpty ? .secondary : .primary)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if !server.keyPath.isEmpty { Button("Clear") { server.keyPath = "" } }
                            Button("Choose…") { chooseKey() }
                        }
                    }
                }
                TextField(server.kind == .s3 ? "Open bucket" : "Open folder", text: $server.initialPath,
                          prompt: Text(server.kind == .s3 ? "/my-bucket" : "/"))

                if let r = testResult {
                    Label(r.text, systemImage: r.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(r.ok ? .green : .orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            HStack {
                Button {
                    test()
                } label: {
                    HStack(spacing: 6) {
                        if testing { ProgressView().controlSize(.small) }
                        Text("Test Connection")
                    }
                }
                .disabled(testing || server.host.isEmpty && server.kind != .s3)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Server" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(server.host.isEmpty && server.kind != .s3)
            }
            .padding(20)
        }
        .frame(width: 520)
    }

    private var subtitle: String {
        switch server.kind {
        case .sftp: "Secure file transfer over SSH"
        case .webdav: "Web folders, Nextcloud, ownCloud, NAS boxes"
        case .s3: "Amazon S3, Cloudflare R2, MinIO, Backblaze B2, Wasabi"
        }
    }

    private var hostPrompt: String {
        switch server.kind {
        case .sftp: "example.com"
        case .webdav: "dav.example.com"
        case .s3: "Leave empty for AWS, or e.g. <account>.r2.cloudflarestorage.com"
        }
    }

    private func chooseKey() {
        let p = NSOpenPanel()
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        p.showsHiddenFiles = true
        p.message = "Choose an OpenSSH private key (Ed25519 or RSA)."
        if p.runModal() == .OK, let u = p.url { server.keyPath = u.path }
    }

    private func normalized() -> RemoteServer {
        var s = server
        s.host = s.host.trimmingCharacters(in: .whitespaces)
        s.user = s.user.trimmingCharacters(in: .whitespaces)
        s.initialPath = RemoteURL.normalize(s.initialPath)
        if s.port <= 0 { s.port = s.kind.defaultPort }
        return s
    }

    private func test() {
        testing = true
        testResult = nil
        let s = normalized(), secret = password
        Task {
            do {
                try await RemoteManager.test(s, secret: secret)
                testResult = (true, "Connected to \(s.kind == .s3 && s.host.isEmpty ? "Amazon S3" : s.host).")
            } catch {
                testResult = (false, error.localizedDescription)
            }
            testing = false
        }
    }

    private func save() {
        let s = normalized()
        guard ServerStore.shared.save(s, password: password) else {
            testResult = (false, "The server was saved, but the Keychain wouldn’t store its password. Check Keychain Access and try again.")
            return
        }
        Task { await RemoteManager.shared.disconnect(s.id) }
        onSave(s)
        dismiss()
    }
}

/// Coloured protocol badge.
struct ServerBadge: View {
    let kind: RemoteKind
    var size: CGFloat = 18

    private var colors: [Color] {
        switch kind {
        case .sftp: [Color(red: 0.20, green: 0.55, blue: 0.95), Color(red: 0.10, green: 0.35, blue: 0.80)]
        case .webdav: [Color(red: 0.20, green: 0.75, blue: 0.55), Color(red: 0.05, green: 0.55, blue: 0.45)]
        case .s3: [Color(red: 0.98, green: 0.62, blue: 0.20), Color(red: 0.90, green: 0.40, blue: 0.10)]
        }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: kind.symbol)
                    .font(.system(size: size * 0.52, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

// MARK: - Settings › Connections

struct ConnectionsSettings: View {
    @State private var store = ServerStore.shared
    @AppStorage(Pref.transferConcurrency) private var concurrency = 3
    @AppStorage(Pref.linkExpiry) private var expiry = LinkExpiry.day.rawValue
    @AppStorage(Pref.autoUploadEdits) private var autoUpload = true
    @AppStorage(Pref.restoreRemoteTabs) private var restoreRemote = false
    @State private var editing: RemoteServer?
    @State private var editingIsNew = false
    @State private var confirmRemove: RemoteServer?
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                if store.servers.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "network").font(.title).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No servers yet").font(.headline)
                            Text("Add an SFTP, WebDAV or S3 server to browse it in a pane like any folder.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }
                ForEach(store.servers) { s in
                    HStack(spacing: 10) {
                        ServerBadge(kind: s.kind, size: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.displayName)
                            Text(s.publicAddress(s.initialPath)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("Edit…") { editingIsNew = false; editing = s }
                        Button { confirmRemove = s } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Remove server")
                    }
                }
                .onMove { store.move(from: $0, to: $1) }
                HStack {
                    Spacer()
                    Button("Add Server…") { editingIsNew = true; editing = RemoteServer() }
                }
            } header: {
                Text("Servers")
            } footer: {
                Caption("Passwords and secret keys are kept in your login Keychain.")
            }

            Section("Transfers") {
                Stepper(value: $concurrency, in: 1...8) {
                    LabeledContent("Simultaneous transfers", value: "\(concurrency)")
                }
                Caption("More transfers at once can be faster on fast connections; fewer is gentler on slow servers.")
            }

            Section("Editing remote files") {
                Toggle("Upload changes automatically when a remote file is saved", isOn: $autoUpload)
                Caption("Open or Edit on a remote file downloads a working copy. While it’s open, every save is sent back to the server.")
            }

            Section("Sharing") {
                OptionPicker<LinkExpiry>(title: "S3 links expire after", raw: $expiry, style: .menu)
                Caption("Copy Link on an S3 file makes a signed web address anyone can open until it expires.")
            }

            Section("Security") {
                Toggle("Reopen server tabs when Parallax starts", isOn: $restoreRemote)
                HStack {
                    Caption("SFTP asks you to check a server’s key fingerprint the first time, unless ~/.ssh/known_hosts already lists it. A changed key always asks again.")
                    Spacer()
                    Button("Forget Host Keys") {
                        UserDefaults.standard.removeObject(forKey: HostKeys.defaultsKey)
                        message = "Host keys forgotten. Each server asks again on its next connection, unless known_hosts lists it."
                    }
                }
                if let message { Caption(message) }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { s in
            ServerEditor(server: s, isNew: editingIsNew)
        }
        .confirmationDialog("Remove “\(confirmRemove?.displayName ?? "")”?", isPresented: Binding(
            get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } })
        ) {
            Button("Remove Server", role: .destructive) {
                if let s = confirmRemove { AppModel.current?.removeServer(s) }
                confirmRemove = nil
            }
        } message: {
            Text("Its saved password is removed from the Keychain. Files on the server aren’t touched.")
        }
    }
}

// MARK: - Sidebar

struct ServerSidebarRow: View {
    @Environment(AppModel.self) private var app
    let server: RemoteServer
    @State private var manager = RemoteManager.shared

    var body: some View {
        HStack(spacing: 8) {
            ServerBadge(kind: server.kind, size: 18)
            Text(server.displayName).lineLimit(1)
            Spacer(minLength: 4)
            switch manager.status[server.id] {
            case .connecting: ProgressView().controlSize(.mini)
            case .connected:
                Button {
                    Task { await app.disconnect(server) }
                } label: {
                    Image(systemName: "eject.fill").font(.caption2)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Disconnect")
            case .failed(let why):
                Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange).help(why)
            case nil: EmptyView()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in app.handleDrop(urls, into: server.startURL) }
        .contextMenu {
            Button("Open") { app.go(to: server.startURL) }
            Button("Open in New Tab") { app.activePane.newTab(url: server.startURL) }
            if app.isDual { Button("Open in Other Pane") { app.otherTab.navigate(to: server.startURL) } }
            Divider()
            Button("Edit Server…") { app.editServer(server) }
            Button("Copy Address") { app.copyString(server.publicAddress(server.initialPath), toast: "Copied address") }
            if manager.isConnected(server.id) {
                Button("Disconnect") { Task { await app.disconnect(server) } }
            }
            Divider()
            Button("Remove Server…") { app.serverToRemove = server }
        }
    }
}

/// Server editor sheet and remove confirmation for the main window.
struct ServerSheets: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        @Bindable var app = app
        content
            .sheet(item: $app.serverEditor) { req in
                ServerEditor(server: req.server, isNew: req.isNew) { saved in
                    if req.isNew { app.connect(saved) }
                }
            }
            .sheet(item: $app.syncRequest) { SyncSheet(request: $0) }
            .confirmationDialog(
                "Remove “\(app.serverToRemove?.displayName ?? "")”?",
                isPresented: Binding(get: { app.serverToRemove != nil }, set: { if !$0 { app.serverToRemove = nil } }),
                presenting: app.serverToRemove
            ) { s in
                Button("Remove Server", role: .destructive) { app.removeServer(s) }
            } message: { _ in
                Text("Its saved password is removed from the Keychain. Files on the server aren’t touched.")
            }
    }
}
