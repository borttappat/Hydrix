# Alacritty Terminal - User Configuration
#
# The framework handles: DPI font size, window opacity, color import,
# VM color inheritance, and keyboard bindings.
# Set cursor and selection preferences here.
#
# Framework defaults:
#   cursor.shape           = "Underline"  (Block | Underline | Beam)
#   cursor.blinking        = "Always"     (Never | Off | On | Always)
#   cursor.thickness       = 0.35
#   cursor.unfocusedHollow = false
#   cursor.blinkTimeout    = 0            (0 = never stop blinking)
#   cursor.blinkInterval   = 500
#   selection.saveToClipboard = false
#   vmCtrlVPaste           = true         (VMs: Ctrl+V pastes via Alacritty)
#
# Opacity is set via hydrix.graphical.ui.opacity.overlay in graphical.nix.
#
# Keyboard-only navigation (vi mode, jump and copy hints, Ctrl+Shift font size keys,
# `:` in vi mode or `vikeys` for the key list) comes from Hydrix:
# hydrix.graphical.alacritty.keyboardNav, on by default.

{ lib, ... }:

{
  # ── Cursor ────────────────────────────────────────────────────────────────
  hydrix.graphical.alacritty.cursor.shape         = lib.mkDefault "Underline";
  hydrix.graphical.alacritty.cursor.blinking      = lib.mkDefault "Always";
  hydrix.graphical.alacritty.cursor.thickness     = lib.mkDefault 0.35;
  hydrix.graphical.alacritty.cursor.blinkTimeout  = lib.mkDefault 0;
  hydrix.graphical.alacritty.cursor.blinkInterval = lib.mkDefault 500;

  # ── Selection ──────────────────────────────────────────────────────────────
  hydrix.graphical.alacritty.selection.saveToClipboard = lib.mkDefault false;

  # ── Paste ─────────────────────────────────────────────────────────────────
  # In VMs, Ctrl+V pastes through Alacritty instead of fish's wl-paste, which
  # maps a blank window there. Off: Ctrl+V reaches programs (vim block select).
  # hydrix.graphical.alacritty.vmCtrlVPaste = lib.mkDefault true;
}
