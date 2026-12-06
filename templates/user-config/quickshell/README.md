# QuickShell UI Templates

This directory contains editable copies of Hydrix's default QuickShell QML files
(bar, dashboard, launcher, notification center, and floating popups).

## Using Local Overrides

1. Uncomment `overrideDir = ../quickshell;` in `modules/quickshell.nix`.
2. Edit any `.qml` file here (or delete files you do not need to customize; Hydrix
   falls back to its built-in copies for anything absent).
3. Preview changes live without rebuilding:

```bash
hydrix-qs-help --live ~/hydrix-config/quickshell/help.qml
hydrix-qs-bar-preview --swap --live ~/hydrix-config/quickshell/bar.qml
hydrix-qs-todo --live ~/hydrix-config/quickshell/todo.qml
```

4. Rebuild when satisfied so the edited QML is baked into your system.
