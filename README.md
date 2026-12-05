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
- Function-key bar: F2 Rename · F3 Quick Look · F4 Open · F5 Copy → other pane · F6 Move · F7 New Folder · F8 Trash · F9 Terminal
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
- Settings (⌘,) with six tabs: General (startup folders, folder opening), Appearance (theme, accent colour, row size, date style), Panes & Lists (default view, columns, clutter hiding), File Operations (conflict and drag defaults, trash confirmation, sounds), Keyboard and Advanced (terminal and editor apps, Full Disk Access status, export/import/reset)
- Keyboard presets — Directory Opus, Commander and Finder — with every command rebindable, conflict detection and search
- Edit in Text Editor (F4 / ⌘E) opens files in your chosen editor

