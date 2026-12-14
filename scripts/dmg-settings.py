# dmgbuild settings for Orbit's DMG window. Called by make-dmg.sh with -D app=... -D background=...
# Icon positions are icon centres in points and must match scripts/dmg-background.swift.

app = defines["app"]  # noqa: F821 (provided by dmgbuild)
background = defines["background"]  # noqa: F821

files = [app]
symlinks = {"Applications": "/Applications"}

format = "UDZO"
filesystem = "HFS+"

window_rect = ((200, 120), (640, 400))
default_view = "icon-view"
show_toolbar = False
show_status_bar = False
show_pathbar = False
show_sidebar = False
show_tab_view = False

icon_size = 128
text_size = 13
icon_locations = {
    "Orbit.app": (170, 180),
    "Applications": (470, 180),
}
