# dmgbuild settings for Parallax.dmg. scripts/make_dmg.sh passes the app with -D app=PATH.
# The icon positions match Design/DMG/background.png (660×400 points).
import os.path

application = defines["app"]
appname = os.path.basename(application)

format = "ULFO"  # lzfse, macOS 10.11+
filesystem = "HFS+"
files = [application]
symlinks = {"Applications": "/Applications"}
hide_extensions = [appname]
icon = os.path.join(application, "Contents", "Resources", "AppIcon.icns")

background = "Design/DMG/background.png"  # dmgbuild combines it with background@2x.png
window_rect = ((200, 120), (660, 432))  # Finder counts the ~32 pt title bar, so the content area is 660×400
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 128
text_size = 13
icon_locations = {appname: (165, 190), "Applications": (495, 190)}
