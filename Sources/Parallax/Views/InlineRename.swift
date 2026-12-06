import SwiftUI
import AppKit

extension AppModel {
    /// Starts renaming an item: in place in the list or icon view, or in a sheet when that's turned off.
    func beginRename(_ item: FileItem) {
        // Folders listed from disk carry a trailing slash, so match by path.
        let path = item.url.standardizedFileURL.path
        if Pref.bool(Pref.inlineRename),
           let listed = activeTab.visible.first(where: { $0.url == item.url || ($0.url.isFileURL && $0.url.standardizedFileURL.path == path) }) {
            activeTab.setSelection([listed.url])
            renaming = listed.url
        } else {
            renameTarget = item
        }
    }
}

/// The name field shown in place of an item's name while renaming it.
/// Return commits, Escape cancels, clicking away commits (as in Finder).
struct InlineRenameField: View {
    @Environment(AppModel.self) private var app
    let item: FileItem
    var fontSize: CGFloat = 13
    var centered = false
    @State private var name = ""
    @State private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $name)
            .textFieldStyle(.plain)
            .font(.system(size: fontSize))
            .multilineTextAlignment(centered ? .center : .leading)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor, lineWidth: 1.5))
            .foregroundStyle(Color.primary)
            .focused($focused)
            .onSubmit { commit() }
            .onExitCommand { finish(nil) }
            .onChange(of: focused) { was, now in if was && !now { commit() } }
            .onAppear {
                name = item.name
                // The table finishes its own focus handling first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    focused = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { selectBaseName() }
                }
            }
    }

    /// Selects the name without its extension, like Finder.
    private func selectBaseName() {
        guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
        let base = item.isDirectory || item.ext.isEmpty ? item.name : (item.name as NSString).deletingPathExtension
        tv.setSelectedRange(NSRange(location: 0, length: (base as NSString).length))
    }

    private func commit() {
        guard !finished else { return }
        if name == item.name || name.trimmingCharacters(in: .whitespaces).isEmpty { finish(nil); return }
        finish(app.rename(item, to: name))
    }

    private func finish(_ error: String?) {
        guard !finished else { return }
        finished = true
        if let error { app.showToast(error, symbol: "exclamationmark.triangle.fill") }
        if app.renaming == item.url { app.renaming = nil }
        app.refocusToken += 1
    }
}
