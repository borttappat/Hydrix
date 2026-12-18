# Helix Editor - User Configuration
#
# Framework (Hydrix theming/programs/helix.nix) handles:
#   - Dynamic wal-blended `base16_subtle` theme (updated on hx launch & wal changes)
#   - Writable ~/.config/helix/config.toml activation
{lib, ...}: {
  hydrix.graphical.helix = {
    enable = lib.mkDefault true;
    # package = lib.mkDefault pkgs.evil-helix;  # Optional Vim-keys fork (DEFAULT: pkgs.helix)

    configText = lib.mkDefault ''
      theme = "base16_subtle"

      [editor]
      mouse = true
      auto-save = true
      line-number = "relative"
      cursorline = true
      cursorcolumn = true
      bufferline = "multiple"

      [editor.cursor-shape]
      insert = "bar"
      normal = "block"
      select = "underline"

      [editor.soft-wrap]
      enable = true
      wrap-indicator = "↩ "

      [editor.whitespace.render]
      space = "all"
      tab = "all"
      newline = "none"

      [editor.whitespace.characters]
      space = " "
      nbsp = " "
      tab = "→"
      newline = " "

      [editor.statusline]
      left = [ "mode", "spinner", "file-name", "read-only-indicator", "file-modification-indicator" ]
      center = [ ]
      right = [ "diagnostics", "selections", "register", "position", "file-encoding" ]
      mode.normal = "NORMAL"
      mode.insert = "INSERT"
      mode.select = "SELECT"

      [editor.lsp]
      display-inlay-hints = true

      [editor.indent-guides]
      render = true
      character = "╎"
      skip-levels = 1

      [editor.file-picker]
      hidden = false

      [keys.normal]
      ins = "insert_mode"
      esc = ["collapse_selection", "keep_primary_selection"]
      space.c = "toggle_comments"

      # Keep y/p on Helix's internal register (not system clipboard): in microVMs,
      # wl-copy maps a temporary Wayland surface on every yank/delete, stealing focus.
      # Use Space+y / Space+p explicitly when copying across apps.

      space.x = ":toggle whitespace.render all none"

      C-j = ["extend_to_line_bounds", "delete_selection", "paste_after"]
      C-k = ["extend_to_line_bounds", "delete_selection", "move_line_up", "paste_before"]

      S-A-down = ["normal_mode", "extend_to_line_bounds", "yank", "open_below", "replace_with_yanked", "collapse_selection"]
      S-A-up = ["normal_mode", "extend_to_line_bounds", "yank", "open_above", "replace_with_yanked", "collapse_selection"]

      S-space = ["half_page_up"]

      space."." = "file_picker_in_current_buffer_directory"

      [keys.insert]
      ins = "normal_mode"

      S-A-down = ["normal_mode", "extend_to_line_bounds", "yank", "open_below", "replace_with_yanked", "collapse_selection"]
      S-A-up = ["normal_mode", "extend_to_line_bounds", "yank", "open_above", "replace_with_yanked", "collapse_selection"]
    '';
  };
}
