<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Parallax icon">
</p>

<h1 align="center">Parallax</h1>

<p align="center">
  <b>A dual-pane file manager for macOS</b><br>
  In the spirit of Directory Opus and Path Finder, built natively with SwiftUI and AppKit.
</p>

<p align="center">
  <a href="https://github.com/matthewdeluxe/Parallax/releases/latest"><b>Download</b></a> ·
  <a href="#features">Features</a> ·
  <a href="#keyboard">Keyboard</a> ·
  <a href="#build-from-source">Build</a>
</p>

Product page: [apps.mjsparadigm.com/parallax](https://apps.mjsparadigm.com/parallax/)

![Parallax with a website folder in list view on the left and photos in icon view on the right](docs/screenshots/dual-pane.png)

Parallax puts two folders side by side, each with its own tabs, so moving and comparing files takes one keystroke instead of two Finder windows. It browses SFTP, WebDAV and S3 servers and zip archives the same way it browses your disk, and it keeps a terminal one shortcut away.

## Install

1. Download `Parallax.dmg` from the [latest release](https://github.com/matthewdeluxe/Parallax/releases/latest) and open it. (`Parallax.zip` has the same app, if you prefer.)
2. Drag **Parallax** onto the **Applications** folder in the window that opens, then eject the disk image.
3. Open it. Parallax is signed, but with the project's own certificate rather than an Apple Developer ID, so macOS warns the first time:
   - **macOS 14:** right-click the app, choose **Open**, then click **Open** again.
   - **macOS 15 and later:** open it once and dismiss the warning, then go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway**.
   - Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/Parallax.app`

You only do this once. Parallax then keeps itself up to date (see [Updates](#updates)), and because every release is signed with the same certificate, macOS remembers the folders and Full Disk Access you've allowed it.

Requires macOS 14 Sonoma or later on a Mac with Apple silicon.

### Updates

Parallax checks GitHub for a new release once a day and offers to install it. Turn on **Download and install updates in the background** in Settings › General to have updates install when you quit, or choose **Parallax › Check for Updates…** at any time. Each update is checked against Parallax's signing key before it's installed, so a tampered download is refused.

## Features

### Two panes, many tabs
- Single, side-by-side or stacked panes, each with its own tabs and history; Tab switches panes
- Function-key bar: F2 Rename · F3 Quick Look · F4 Edit · F5 Copy to other pane · F6 Move · F7 New Folder · F8 Trash · F9 Terminal
- Breadcrumb path bar: click to jump, drop files onto a crumb, double-click to type a path (⇧⌘G)
- Live filter per pane with wildcards (`*.jpg`), and Flat View to see every file in subfolders, which turns the filter into a recursive search
- List view with sortable, customizable columns; icon view with Quick Look thumbnails and a size slider
- Compare Folders, Swap Panes, Same Folder in Other Pane, folder sizes

### Files
- Background copy and move with byte-by-byte progress (moves to another drive included), Replace / Keep Both / Skip on conflicts (Replace is undoable and never loses the old item if something fails), and Cancel that stops in the middle of a big file
- One item that fails doesn't stop the rest, its error stays on screen until you dismiss it, and quitting while files are still being copied or moved asks first
- Rename in place: F2 (or Return in the Finder preset) turns the name into a text field, with the name selected and the extension left alone
- Undo (⌘Z) and redo (⇧⌘Z) for trash, move, rename, copy, new folder and compress, plus an undo history (⌥⌘Z) to step back to any point
- Batch rename with a live preview: find and replace (with regex), prefix and suffix, numbering, case
- Inspector (⌘I): preview, image dimensions and EXIF, media duration, "where from", permissions, tags
- Command palette (⌘K): fuzzy search across every command, favourite, recent folder, server and workspace
- Drag to select, as in Finder: in a list, drag from any column but the icon and name, or from empty space; ⌘ toggles selection and ⇧ adds to it. Drag an icon, a name or a selected row to move files
- Finder tags, cut / copy / paste, Open With, Show Package Contents, Compress, Reveal in Finder
- Sidebar with editable Favorites, volumes with capacity bars and eject, Recents and a folder tree

### Servers: SFTP, WebDAV and S3

<img src="docs/screenshots/settings-connections.png" width="440" align="right" alt="Connections settings listing an SFTP, a WebDAV and an S3 server">

- Save SFTP, WebDAV and Amazon S3 servers (or S3-compatible ones such as Cloudflare R2, MinIO, Backblaze B2 and Wasabi). Passwords and keys stay in your Keychain
- Browse a server in any pane like a local folder; tabs, filter, Flat View and Compare Folders all work
- Copy, move, drag and paste between your Mac and a server, or from one server to another
- Transfer queue with speed, time left, pause, resume, cancel and retry
- Open or edit a remote file and every save is uploaded back automatically. If someone changed it on the server meanwhile, your edits are saved next to it as “name (my edits)” instead of overwriting theirs
- Synchronize Folders, one way or two way, with a preview of every new, changed and deleted item (see below)
- S3 links that expire after an hour, a day or a week; SFTP key sign-in (Ed25519, RSA); host keys are checked on every connection: a new server shows its key fingerprint to confirm (or is trusted silently if `~/.ssh/known_hosts` lists it, hashed entries included), and a changed key asks again with a warning

<br clear="right">

### Zip archives, terminal drawer and workspaces

![Browsing inside Brand Kit.zip on the left, with the terminal drawer open below in the archive's folder](docs/screenshots/zip-and-terminal.png)

- **Zip archives open like folders.** Double-click a .zip to browse it, copy things out, or add, rename and delete inside it. Each change writes a complete new archive before replacing the old one, so an interrupted change can't damage your zip. Hold ⌥ to use Archive Utility instead.
- **Terminal drawer (⌃`).** Your own shell, under the panes, in the folder you're looking at. It follows you as you browse and waits while a command is running.
- **Workspaces (⌃⌘S).** Save the whole window, including layout, every tab in both panes and view modes, as something like "Photo workflow", and bring it back with ⌃⌘1–9.

### Power tools

![Disk Usage showing a project folder as a treemap: footage, photos, archives and audio as coloured tiles, with the largest items listed on the right](docs/screenshots/disk-usage.png)

- **Search (⇧⌘F).** Search names and contents with Spotlight, in this folder or the whole Mac, filtered by kind and date. Results open in a tab that works like any folder: sort, filter, Quick Look, copy, drag. For drives Spotlight doesn't index, switch to a folder scan.
- **Disk Usage (⌥⌘U).** A treemap of what's using space, coloured by kind. Click a folder to zoom in, see the largest items, and move what you don't need to the Trash.
- **Find Duplicates.** Compares files by content (size, then a SHA-256 of the whole file), groups the copies, and lets you mark all but the newest or oldest. One copy is always kept.
- **Checksums.** The Inspector shows MD5, SHA-1 and SHA-256 for any file and tells you whether it matches a checksum on the clipboard.
- **Linked panes (⇧⌘L).** Step into a folder or up a level in one pane, and the other pane does the same. Handy for comparing two copies of a project.
- **Custom commands.** Add your own shell commands in Settings › Commands, or start from examples such as Resize Images or Copy as Markdown Links. They show up in the Tools menu, the Actions button, the right-click menu and the command palette, and run in the background or in the terminal drawer.

<img src="docs/screenshots/duplicates.png" width="560" alt="Find Duplicates listing four sets of identical files">

### Polish: git, text editing, history and two-way sync

![Website repository in the left pane with a Git column showing modified, untracked and ignored files, and draft.md being renamed in place](docs/screenshots/git-and-rename.png)

- **Git status column.** Inside a git repository, list view gains a Git column: **M** modified, **A** added, **?** untracked, **D** deleted, **U** conflict, with a filled badge when the change is staged. Folders get a dot when something inside them changed, ignored items are dimmed, and the status bar shows the branch, commits ahead and behind, and how many files changed. Staging or committing in a terminal updates it straight away.
- **Edit text in the Inspector.** Text files, code, Makefiles and `.env`-style files preview as text. Click **Edit**, change it, press ⌘S. Unsaved edits are kept if you click away, and saving keeps the file's tags and permissions.
- **Undo history (⌥⌘Z).** Every rename, move, copy, new item and trash, newest first. Undo or redo back to any point; undone steps stay listed until you do something new.
- **Two-way sync.** Choose *Two way* in Synchronize Folders. The first time, items missing on either side are copied over and nothing is deleted. Parallax remembers what both folders looked like, so next time a file deleted on one side is deleted on the other, and a file changed on both sides is flagged as a conflict (the newer copy wins unless you flip the arrow). `.git` folders are skipped unless you ask for them.

<img src="docs/screenshots/two-way-sync.png" width="560" alt="Two-way sync preview between Website and Website Backup, with arrows showing which way each file will be copied">
<img src="docs/screenshots/undo-history.png" width="380" alt="Undo history popover with one undone rename above the current point">

### Settings

<img src="docs/screenshots/settings-appearance.png" width="440" align="right" alt="Appearance settings">

Nine tabs: General (including updates), Appearance (theme, accent colour, row size, date style), Panes & Lists, File Operations, Connections, Workspaces, Commands, Keyboard and Advanced. Export, import or reset all settings from Advanced.

<br clear="right">

## Keyboard

Pick a starting point in Settings › Keyboard, then rebind any command. Conflicts are flagged as you type.

| Preset | Feels like |
| --- | --- |
| Directory Opus | F2–F9 for file operations, Return to open, Delete for the parent folder, Space for Quick Look |
| Commander | Norton / Total Commander style: F5 copy, F6 move, ⇧F6 rename, F7 new folder, F8 trash, Space for folder size |
| Finder | macOS habits: Return renames, ⌘↓ opens, ⌘⌫ trash, Space for Quick Look |

A few shortcuts that work everywhere: ⌘K command palette · ⌘I inspector · ⇧⌘G go to folder · ⇧⌘. hidden files · ⌃` terminal drawer · ⌃⌘S save workspace · ⌃⌘K add server · ⇧⌘F search · ⌥⌘U disk usage · ⇧⌘L link panes · ⇧⌘Z redo · ⌥⌘Z undo history.

## Build from source

```bash
git clone https://github.com/matthewdeluxe/Parallax.git
cd Parallax
./build.sh
open build/Parallax.app
```

Works with Xcode or just the Command Line Tools (Swift 6). With Command Line Tools only, the script builds against the macOS 26 SDK. A build made without the release certificate is signed ad hoc and doesn't install updates itself.

### Tests

```bash
scripts/test.sh       # unit tests (Swift Testing)
scripts/selftest.sh   # end-to-end self-tests in the real app
scripts/server_selftest.sh   # the server round trip against local SFTP, WebDAV and S3 servers (Python 3.10+)
```

Every push and pull request runs all three on GitHub Actions and builds the app. The local servers are real implementations (asyncssh, WsgiDAV and moto, pinned in `scripts/fakes-requirements.txt`), so no accounts are needed.

### Developer self-tests

Each runs the real app code end to end, prints PASS / FAIL lines and quits:

| Variable | Tests |
| --- | --- |
| `PARALLAX_ZIP_SELFTEST=1` | Zip listing, extracting, adding, renaming and deleting, checked with `unzip -t` |
| `PARALLAX_WORKSPACE_SELFTEST=1` | Saving and restoring workspaces |
| `PARALLAX_TERMINAL_SELFTEST=1` | Terminal drawer following the pane |
| `PARALLAX_TOOLS_SELFTEST=1` | Search, disk usage, treemap layout, duplicates, checksums, linked panes and custom commands |
| `PARALLAX_POLISH_SELFTEST=1` | Undo and redo history, inline rename, git status (needs git), the text editor and two-way sync |
| `PARALLAX_DRAGSELECT_SELFTEST=1` | Drag to select in list and icon views, with real mouse events |
| `PARALLAX_REMOTE_SELFTEST="sftp\|host\|port\|user\|pass\|/\|0"` | A full round trip against a server (sftp, webdav or s3) |

```bash
PARALLAX_ZIP_SELFTEST=1 .build/debug/Parallax
```

### Making a release

One-time setup, on the Mac you release from:

```bash
scripts/release-setup.sh
```

This makes the update signing key and the code-signing certificate and keeps them in `~/Library/Application Support/Parallax Release`. **Back that folder up somewhere safe.** Without the key, no installed copy will accept another update; without the certificate, the next version loses the folder permissions people have granted.

For each release, raise `VERSION` and `BUILD` in `build.sh`, then:

```bash
scripts/release.sh --publish
```

It builds and signs the app, zips it, signs the zip for Sparkle, writes `appcast.xml`, makes `Parallax.dmg` with `scripts/make_dmg.sh`, and creates the GitHub release with all three attached. Sparkle updates use the zip; the DMG is for first installs. `make_dmg.sh` also works on its own after `./build.sh`; it installs [dmgbuild](https://github.com/dmgbuild/dmgbuild) (pinned and hash-checked) into `build/` the first time. The background's source is `Design/DMG/background.html`. Without `--publish` it stops before uploading and prints the command.

## License

Parallax is released under the [MIT License](LICENSE). The open-source projects it uses are listed in [Acknowledgements.md](Acknowledgements.md), which also ships inside the app (Help › Acknowledgements).

## Acknowledgements

- [Citadel](https://github.com/orlandos-nl/Citadel) for SFTP (a patched copy lives in `Vendor/Citadel`; see `PATCHES.md`)
- [SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) (via [a fork](https://github.com/Wellz26/swift-nio-ssh) that Citadel uses), [SwiftNIO](https://github.com/apple/swift-nio) and [Swift Crypto](https://github.com/apple/swift-crypto)
- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) for the terminal drawer
- [Sparkle](https://sparkle-project.org) for updates
