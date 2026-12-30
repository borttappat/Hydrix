# The QML files each QuickShell module is built from, as paths under ./qml. Each module's
# .nix builds its QML directory from exactly these (./qml-dir.nix), and its component
# (`hydrix fork quickshell-<module>`, ../../lib/components.nix) holds exactly these, so a fork
# of one module never changes another. Shared files (Theme.qml, the glitch effects) are listed
# by every module that uses them: a module's fork owns its own copy.
{
  bar = [
    "Theme.qml"
    "RowGlitch.qml"
    "PanelGlitch.qml"
    "HistoryGraph.qml"
    "bar.qml"
    "bar/BarPill.qml"
    "bar/BarData.qml"
    "bar/BarView.qml"
    "bar/BarDropdown.qml"
    "bar/MenuHeader.qml"
    "bar/MenuButton.qml"
    "bar/menus/ShardsMenu.qml"
    "bar/menus/ResourceMenu.qml"
    "bar/menus/AudioMenu.qml"
    "bar/menus/PowerMenu.qml"
    "bar/menus/StorageMenu.qml"
    "bar/menus/NetMenu.qml"
  ];
  dashboard = [
    "shell.qml"
    "Theme.qml"
    "DataStore.qml"
    "RowGlitch.qml"
    "PanelGlitch.qml"
    "DashBlock.qml"
    "HistoryGraph.qml"
    "DashboardView.qml"
    "todo.qml"
  ];
  launcher = [
    "Theme.qml"
    "PanelGlitch.qml"
    "PopupShell.qml"
    "launcher.qml"
  ];
  notifications = [
    "Theme.qml"
    "PanelGlitch.qml"
    "notifications.qml"
    "notifications/NotifyCard.qml"
    "notifications/NotifyPanel.qml"
  ];
  popups = [
    "Theme.qml"
    "PanelGlitch.qml"
    "PopupShell.qml"
    "help.qml"
    "bluetooth.qml"
    "audio.qml"
    "wallpaper.qml"
    "vault.qml"
    "vms.qml"
    "files.qml"
    "power.qml"
  ];
}
