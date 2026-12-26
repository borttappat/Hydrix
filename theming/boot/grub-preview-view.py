# Shows the hydrix-grub-preview screenshot fullscreen; any key or click closes it.
import sys

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import Gio, Gtk  # noqa: E402


def activate(app):
    win = Gtk.ApplicationWindow(application=app, title="hydrix-grub-preview")
    picture = Gtk.Picture.new_for_filename(sys.argv[1])
    picture.set_content_fit(Gtk.ContentFit.CONTAIN)
    win.set_child(picture)
    keys = Gtk.EventControllerKey()
    keys.connect("key-pressed", lambda *_: app.quit() or True)
    win.add_controller(keys)
    click = Gtk.GestureClick()
    click.connect("pressed", lambda *_: app.quit())
    win.add_controller(click)
    win.fullscreen()
    win.present()


app = Gtk.Application(application_id="org.hydrix.GrubPreview", flags=Gio.ApplicationFlags.NON_UNIQUE)
app.connect("activate", activate)
sys.exit(app.run([sys.argv[0]]))
