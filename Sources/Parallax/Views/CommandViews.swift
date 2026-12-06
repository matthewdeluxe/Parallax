import SwiftUI
import AppKit

struct CommandsSettings: View {
    @Environment(AppModel.self) private var app
    @State private var store = CommandStore.shared
    @State private var editing: CustomCommand?
    @State private var isNew = false

    var body: some View {
        Form {
            Section {
                if store.all.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "terminal").font(.title).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No commands yet").font(.headline)
                            Text("Add your own shell commands to the Tools menu, the Actions button, the right-click menu and the command palette.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }
                ForEach(store.all) { c in
                    HStack(spacing: 10) {
                        Image(systemName: c.symbol).foregroundStyle(.tint).frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.name)
                            Text(c.script.replacingOccurrences(of: "\n", with: " ⏎ "))
                                .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        }
                        Spacer()
                        Text(c.mode == .terminal ? "Terminal" : "Background").font(.caption).foregroundStyle(.tertiary)
                        Toggle("Enabled", isOn: Binding(get: { c.enabled }, set: { v in var x = c; x.enabled = v; store.upsert(x) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        Button("Edit…") { isNew = false; editing = c }.controlSize(.small)
                    }
                    .contextMenu {
                        Button("Run Now") { app.run(c) }
                        Button("Duplicate") { var x = c; x.id = UUID(); x.name += " copy"; store.upsert(x) }
                        Button("Delete", role: .destructive) { store.all.removeAll { $0.id == c.id } }
                    }
                }
                .onMove { store.all.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                HStack {
                    Text("Custom Commands")
                    Spacer()
                    Menu("Add Example") {
                        ForEach(CustomCommand.examples, id: \.name) { e in
                            Button { var x = e; x.id = UUID(); store.upsert(x) } label: { Label(e.name, systemImage: e.symbol) }
                        }
                    }
                    .fixedSize().controlSize(.small)
                    Button("New Command…") {
                        isNew = true
                        editing = CustomCommand(name: "", script: "")
                    }
                    .controlSize(.small)
                }
            } footer: {
                Text(CustomCommand.help).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { c in
            CommandEditor(command: c, isNew: isNew) { store.upsert($0) } onDelete: { store.all.removeAll { $0.id == c.id } }
        }
    }
}

struct CommandEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var command: CustomCommand
    let isNew: Bool
    let onSave: (CustomCommand) -> Void
    let onDelete: () -> Void

    private static let symbols = ["terminal", "gearshape.2", "hammer", "wand.and.stars", "bolt", "photo", "film", "music.note",
                                  "doc.text", "number", "link", "arrow.triangle.branch", "shippingbox", "archivebox",
                                  "paperplane", "tag", "checkmark.seal", "chevron.left.forwardslash.chevron.right"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "New Command" : "Edit Command").font(.headline)
            Form {
                TextField("Name", text: $command.name, prompt: Text("Resize Images"))
                Picker("Icon", selection: $command.symbol) {
                    ForEach(Self.symbols, id: \.self) { s in Label(s, systemImage: s).labelStyle(.iconOnly).tag(s) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Script")
                    TextEditor(text: $command.script)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 110)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                        .autocorrectionDisabled()
                    Text(CustomCommand.help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Picker("Run", selection: $command.mode) {
                    ForEach(CustomCommand.Mode.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Run once for each selected item", isOn: $command.eachFile)
                if command.mode == .background {
                    Toggle("Show what it prints when it finishes", isOn: $command.showOutput)
                    Toggle("Refresh the panes afterwards", isOn: $command.refresh)
                }
            }
            .formStyle(.grouped)
            HStack {
                if !isNew { Button("Delete", role: .destructive) { onDelete(); dismiss() } }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { onSave(command); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(command.name.trimmingCharacters(in: .whitespaces).isEmpty || command.script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

struct CommandOutputView: View {
    @Environment(\.dismiss) private var dismiss
    let output: CommandOutput

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: output.status == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(output.status == 0 ? .green : .orange)
                Text(output.name).font(.headline)
                if output.status != 0 { Text("exit status \(output.status)").foregroundStyle(.secondary) }
                Spacer()
            }
            ScrollView {
                Text(output.text.isEmpty ? "(no output)" : output.text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
            HStack {
                Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(output.text, forType: .string) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 620, height: 420)
    }
}
