import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Reading and saving small text files for the Inspector's editor.
enum TextFile {
    static let maxSize = 2_000_000

    /// Text files Parallax can show and edit: plain text, code, config files, and extensionless files that read as UTF-8.
    static func isEditable(_ item: FileItem) -> Bool {
        guard !item.isDirectory, !item.isRemote, !item.isPackage, item.size <= maxSize else { return false }
        if let t = UTType(filenameExtension: item.ext.lowercased()), !item.ext.isEmpty {
            if t.conforms(to: .rtf) || t.conforms(to: .rtfd) || t.conforms(to: .pdf) { return false }
            if t.conforms(to: .text) || t.conforms(to: .sourceCode) || t.conforms(to: .json) || t.conforms(to: .xml)
                || t.conforms(to: .yaml) || t.conforms(to: .commaSeparatedText) || t.conforms(to: .propertyList) && looksLikeText(item.url) {
                return true
            }
            // Extensions the system doesn't know (.env, .toml, .conf…) count if the contents are text.
            if t.isDynamic { return looksLikeText(item.url) }
            return false
        }
        return looksLikeText(item.url)
    }

    /// The first few KB are valid UTF-8 with no NUL bytes.
    static func looksLikeText(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let d = (try? h.read(upToCount: 4096)) ?? Data()
        if d.isEmpty { return true }
        if d.contains(0) { return false }
        // A multi-byte character may be cut off at the end.
        for cut in 0...3 where d.count > cut {
            if String(data: d.dropLast(cut), encoding: .utf8) != nil { return true }
        }
        return false
    }

    static func read(_ url: URL) throws -> (String, String.Encoding) {
        let d = try Data(contentsOf: url)
        if let s = String(data: d, encoding: .utf8) { return (s, .utf8) }
        if let s = String(data: d, encoding: .utf16) , d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) { return (s, .utf16) }
        if let s = String(data: d, encoding: .macOSRoman) { return (s, .macOSRoman) }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }

    /// Saves through a temporary file and swaps it in, keeping the file's tags, permissions and other metadata.
    static func write(_ text: String, encoding: String.Encoding, to url: URL) throws {
        guard let data = text.data(using: encoding) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        let fm = FileManager.default
        let tmpDir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        let tmp = tmpDir.appendingPathComponent(url.lastPathComponent)
        try data.write(to: tmp)
        _ = try fm.replaceItemAt(url, withItemAt: tmp, backupItemName: nil, options: [])
        try? fm.removeItem(at: tmpDir)
    }
}

/// A monospaced text view that can switch between reading and editing.
struct CodeTextView: NSViewRepresentable {
    @Binding var text: String
    let editable: Bool
    var fontSize: CGFloat = 11.5
    /// Bumped to move keyboard focus into the text.
    var focusToken = 0

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.delegate = context.coordinator
        tv.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        tv.textContainerInset = NSSize(width: 6, height: 8)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        for off in [\NSTextView.isAutomaticQuoteSubstitutionEnabled, \.isAutomaticDashSubstitutionEnabled, \.isAutomaticTextReplacementEnabled,
                    \.isAutomaticSpellingCorrectionEnabled, \.isContinuousSpellCheckingEnabled, \.isAutomaticLinkDetectionEnabled] {
            tv[keyPath: off] = false
        }
        tv.string = text
        tv.isEditable = editable
        tv.isSelectable = true
        scroll.drawsBackground = false
        tv.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let tv = scroll.documentView as! NSTextView
        context.coordinator.parent = self
        if tv.string != text {
            let sel = tv.selectedRanges
            tv.string = text
            tv.selectedRanges = sel.filter { $0.rangeValue.upperBound <= (text as NSString).length }
        }
        if tv.isEditable != editable { tv.isEditable = editable }
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeTextView
        var focusToken: Int
        init(_ p: CodeTextView) { parent = p; focusToken = p.focusToken }
        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}

/// The Inspector's preview for text files: read it, or click Edit to change and save it in place.
/// Unsaved changes are kept while Parallax is open, even if you select something else.
struct TextPreview: View {
    @Environment(AppModel.self) private var app
    let item: FileItem
    @State private var text = ""
    @State private var original = ""
    @State private var encoding: String.Encoding = .utf8
    @State private var editing = false
    @State private var tall = false
    @State private var error: String?
    @State private var focusToken = 0

    private var dirty: Bool { text != original }
    private var lines: Int { text.isEmpty ? 0 : text.reduce(into: 1) { n, c in if c == "\n" { n += 1 } } - (text.hasSuffix("\n") ? 1 : 0) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: editing ? "pencil" : "doc.plaintext").foregroundStyle(editing ? Color.accentColor : .secondary)
                Text(dirty ? "Edited" : "\(lines.formatted()) line\(lines == 1 ? "" : "s")")
                    .foregroundStyle(dirty ? Color.orange : .secondary)
                Spacer()
                if editing {
                    Button("Revert") { text = original; editing = false; app.textDrafts[item.url] = nil }
                        .disabled(!dirty)
                    Button("Save") { save() }
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(!dirty)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Edit") { editing = true; focusToken += 1 }
                        .disabled(error != nil)
                }
                Button { withAnimation(.snappy) { tall.toggle() } } label: {
                    Image(systemName: tall ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.borderless)
                .help(tall ? "Shrink" : "Expand")
            }
            .font(.system(size: 11))
            .controlSize(.small)
            .padding(.horizontal, 8)
            .frame(height: 28)
            Divider()
            if let error {
                Text(error).font(.caption).foregroundStyle(.secondary).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CodeTextView(text: $text, editable: editing, focusToken: focusToken)
            }
        }
        .frame(height: tall || editing ? 460 : 230)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(editing ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08)))
        .task(id: item.modified) { load() }
        .onChange(of: text) { _, t in
            // Keep unsaved work if the selection moves away.
            if editing { app.textDrafts[item.url] = t == original ? nil : t }
        }
    }

    private func load() {
        do {
            let (s, enc) = try TextFile.read(item.url)
            original = s
            encoding = enc
            error = nil
            if let draft = app.textDrafts[item.url] {
                text = draft
                editing = true
            } else if !editing || !dirty {
                text = s
            }
        } catch {
            self.error = "Can’t show this file as text."
        }
    }

    private func save() {
        do {
            try TextFile.write(text, encoding: encoding, to: item.url)
            original = text
            app.textDrafts[item.url] = nil
            editing = false
            app.showToast("Saved “\(item.name)”", symbol: "checkmark.circle.fill")
            app.activeTab.reload()
        } catch {
            app.showToast("Couldn’t save: \(error.localizedDescription)", symbol: "exclamationmark.triangle.fill")
        }
    }
}
