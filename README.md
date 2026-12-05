# Parallax

A dual-pane file manager for macOS (14+), inspired by Directory Opus and Path Finder. Native SwiftUI + AppKit.

## Build

```bash
./build.sh
open build/Parallax.app
```

`build/Parallax.app` can be dragged into /Applications. Works with Command Line Tools only; uses the macOS 26 SDK when full Xcode isn't installed.

## Highlights

- Single, side-by-side or stacked dual panes, each with its own tabs and history (Tab switches panes)
- Function-key bar: F2 Rename · F3 Quick Look · F4 Open · F5 Copy → other pane · F6 Move · F7 New Folder · F8 Trash (Delete on servers) · F9 Terminal (SSH on SFTP servers)
- Breadcrumb path bar (click to jump, drop files onto a crumb, double-click to type a path, ⇧⌘G)
- Per-pane live filter with wildcards (`*.jpg`), Flat View (all files in subfolders; with the filter it acts as a recursive search)
- List view with sortable, customizable columns, plus an icon view with Quick Look thumbnails and a size slider
- Inspector (⌘I): live preview, image EXIF/dimensions, media duration, "where from", permissions, tags
- Command palette (⌘K): fuzzy search across every command, favorites, recent and sub-folders, paths
- Batch rename with live preview and conflict detection (find/replace + regex, prefix/suffix, sequences, case)
- Background copy/move with a progress HUD, conflict prompt (Replace/Keep Both/Skip), cancel
- Undo (⌘Z) for trash, move, rename, copy, new folder and compress
- Folder size calculation, Compare Folders, Swap Panes, Same Folder in Other Pane
- Sidebar: editable Favorites (drag folders in), volumes with capacity bars and eject, Recents, lazy folder tree
- Finder tags, cut/copy/paste files, Open With, Show Package Contents, Compress to ZIP, Reveal in Finder
- Auto-refresh on disk changes; restores tabs between launches
- Settings (⌘,) with eight tabs: General (startup folders, folder opening), Appearance (theme, accent colour, row size, date style), Panes & Lists (default view, columns, clutter hiding), File Operations (conflict and drag defaults, trash confirmation, sounds), Connections (servers, simultaneous transfers, edit uploads, S3 link expiry, host keys), Workspaces, Keyboard and Advanced (terminal and editor apps, terminal drawer, Full Disk Access status, export/import/reset)
- Keyboard presets — Directory Opus, Commander and Finder — with every command rebindable, conflict detection and search
- Edit in Text Editor (F4 / ⌘E) opens files in your chosen editor

### Servers (SFTP, WebDAV, S3)

- Save SFTP, WebDAV and Amazon S3 (or R2, MinIO, B2, Wasabi) servers; passwords and secret keys live in the Keychain
- Browse a server in any pane like a local folder: tabs, filter, Flat View, folder sizes, Compare Folders all work
- Copy, move, drag and paste between your Mac and a server, or server to server
- Transfer queue in the toolbar: live speed and time left, pause, resume, cancel and retry (retry skips files already done), adjustable concurrency
- Open or Edit a remote file: Parallax downloads a working copy and uploads every save back automatically
- Synchronize Folders: one-way sync between panes with a preview of every new, changed and deleted item, each switchable
- S3 Copy Link makes a presigned URL (1 hour, 1 day or 7 days); SFTP key authentication (Ed25519, RSA); host keys are trusted on first use and changes are blocked
- SFTP uses a patched copy of [Citadel](https://github.com/orlandos-nl/Citadel) in `Vendor/Citadel` (see `PATCHES.md`)

### Zip archives

- Double-click a .zip to browse it like a folder (hold ⌥ to use Archive Utility instead, or turn it off in Panes & Lists)
- Copy, drag or extract items out; copy items in, rename, make folders and delete inside the archive
- Every change writes a complete new archive and swaps it in, so an interrupted change never damages the zip; adding files is an append (instant clone on APFS)
- Reads archives from Finder, Info-ZIP and others, including Zip64; already-compressed files (photos, video) are stored rather than re-compressed

### Workspaces

- Save the window — layout, every tab in both panes, view modes, inspector and terminal — as a named workspace (⌃⌘S)
- Open one from the Workspaces menu (⌃⌘1–9) or the command palette; manage them in Settings › Workspaces
- Folders that have since moved are skipped, with a note saying how many

### Terminal drawer

- ⌃` opens your login shell in a drawer under the panes, in the active pane's folder
- It follows the pane as you browse (switch off with Follow Pane); while a program runs it waits and catches up when it finishes
- Show in Pane opens the terminal's current folder in the active pane; drag the top edge to resize
- Built on [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) 1.11 (the last release that builds without the Metal toolchain)

