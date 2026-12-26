# Hyprland Lua config renderer (Hyprland 0.57+). Pure functions over the structured
# hydrix.hyprland.config model.
#
# Model (every field optional):
#   preamble    string               raw Lua at the top (requires, variables)
#   settings    nested attrs         hl.config({...}); a key with a dot ("col.active_border")
#                                    expands to nested Lua tables
#   env         [ { name; value; } ]
#   monitors    [ { output; mode ? "preferred"; position ? "auto"; scale ? "1"; } ]
#   curves      { name = [ x1 y1 x2 y2 ]; }
#   animations  [ { leaf; enabled ? true; speed; curve ? "default"; style ? null; } ], exact
#               duplicates dropped (as for windowRules)
#   execOnce    [ "cmd" ]
#   binds       [ bind ]
#   submaps     { name = [ bind ]; }
#   windowRules [ { match = { class = "^(x)$"; }; <effect> = value; } ]
#   layerRules  same, matching on `namespace`
#   plugins     [ "/path/to/plugin.so" ]
#   raw         string               raw Lua at the end
#
# A bind: { mods ? []; key; dispatch; locked ? false; repeating ? false; mouse ? false;
# release ? false; replace ? false; }; `replace` drops every other bind on its combo.
# `dispatch` is one dispatcher by its Lua name, with its argument:
#   { exec = "cmd"; }
#   { focus = { workspace = 3; }; }
#   { focus = { direction = "left"; }; }
#   { "window.move" = { workspace = 3; follow = false; }; }
#   { "window.move" = { direction = "up"; }; }
#   { "window.resize" = { x = 10; y = 0; relative = true; }; }
#   { "window.resize" = {}; }
#   { "window.drag" = {}; }
#   { "window.close" = {}; }
#   { "window.fullscreen" = { mode = "maximized"; }; }
#   { "window.float" = {}; }
#   { "window.cycle_next" = {}; }
#   { "workspace.toggle_special" = "name"; }
#   { submap = "resize"; }
#   { layout = "togglesplit"; }
#   { exit = {}; }
#   { raw = "function() hl.dispatch(\"hy3:makegroup\", \"v\") end"; }
# Any other name is an evaluation error, never silent output. `{ action = "<name>"; }`
# (hydrix.hyprland.actions) is resolved to `exec` by hyprland.nix before rendering.
#
# Values: bool, int, float, string, list and attrset render as Lua literals;
# `mkRaw "expr"` emits a raw Lua expression, `mkGradient { colors; angle ? null; }` is a
# border gradient table.
{lib}: let
  inherit (lib) concatStrings concatStringsSep concatMapStrings mapAttrsToList optionalString;

  isRaw = v: builtins.isAttrs v && (v._type or null) == "hyprRaw";
  mkRaw = lua: {
    _type = "hyprRaw";
    inherit lua;
  };
  mkGradient = {
    colors,
    angle ? null,
  }:
    mkRaw "{ colors = { ${concatMapStrings (c: "${luaStr c}, ") colors}}${optionalString (angle != null) ", angle = ${toString angle}"} }";

  luaStr = s: "\"" + lib.replaceStrings ["\\" "\"" "\n"] ["\\\\" "\\\"" "\\n"] s + "\"";
  luaKey = k:
    if builtins.match "[A-Za-z_][A-Za-z0-9_]*" k != null
    then k
    else "[${luaStr k}]";

  # ── Values ──────────────────────────────────────────────────────────────────
  luaVal = v:
    if isRaw v
    then v.lua
    else if builtins.isBool v
    then
      (
        if v
        then "true"
        else "false"
      )
    else if builtins.isString v
    then luaStr v
    else if builtins.isInt v || builtins.isFloat v
    then toString v
    else if builtins.isList v
    then "{ ${concatMapStrings (x: "${luaVal x}, ") v}}"
    else if builtins.isAttrs v
    then luaTable v
    else throw "hyprland render: no Lua form for ${builtins.typeOf v}";

  luaTable = attrs:
    if attrs == {}
    then "{}"
    else "{ ${concatStringsSep ", " (mapAttrsToList (k: v: "${luaKey k} = ${luaVal v}") attrs)} }";

  # ── Settings ────────────────────────────────────────────────────────────────
  # Dotted names ("col.active_border") expand to nested Lua tables.
  undot = attrs:
    lib.foldl' lib.recursiveUpdate {} (mapAttrsToList (k: v: let
      path = lib.splitString "." k;
      v' =
        if builtins.isAttrs v && !isRaw v
        then undot v
        else v;
    in
      lib.setAttrByPath path v')
    attrs);

  luaSettings = indent: attrs:
    concatStrings (mapAttrsToList (k: v:
      if builtins.isAttrs v && !isRaw v
      then "${indent}${luaKey k} = {\n${luaSettings "${indent}  " v}${indent}},\n"
      else "${indent}${luaKey k} = ${luaVal v},\n")
    attrs);

  # ── Dispatchers ─────────────────────────────────────────────────────────────
  one = dispatch: let
    names = builtins.attrNames dispatch;
  in
    if builtins.length names != 1
    then throw "hyprland render: a bind needs exactly one dispatcher, got [${concatStringsSep " " names}]"
    else {
      name = builtins.head names;
      arg = dispatch.${builtins.head names};
    };

  luaDispatch = dispatch: let
    inherit (one dispatch) name arg;
    known = [
      "focus"
      "window.move"
      "window.resize"
      "window.drag"
      "window.close"
      "window.fullscreen"
      "window.float"
      "window.cycle_next"
      "exit"
    ];
  in
    if name == "exec"
    then "hl.dsp.exec_cmd(${luaStr arg})"
    else if name == "raw"
    then arg
    else if builtins.elem name ["workspace.toggle_special" "submap" "layout"]
    then "hl.dsp.${name}(${luaStr arg})"
    else if builtins.elem name known
    then "hl.dsp.${name}(${
      if arg == {}
      then ""
      else luaTable arg
    })"
    else throw "hyprland render: unknown dispatcher ${name}";

  # ── Binds ───────────────────────────────────────────────────────────────────
  luaBind = indent: b: let
    opts = lib.filterAttrs (_: v: v) {
      locked = b.locked or false;
      release = b.release or false;
      repeating = b.repeating or false;
      mouse = b.mouse or false;
    };
  in "${indent}hl.bind(${luaStr (combo b)}, ${luaDispatch b.dispatch}${optionalString (opts != {}) ", ${luaTable opts}"})\n";

  # ── Rules ───────────────────────────────────────────────────────────────────
  luaRules = fn: rules:
    concatMapStrings (r: "${fn}(${luaTable r})\n") rules;

  # ── Whole files ─────────────────────────────────────────────────────────────
  field = m: n: d: m.${n} or d;

  combo = b: concatStringsSep " + " ((b.mods or []) ++ [b.key]);
  liveBinds = m: let
    binds = field m "binds" [];
    replaced = map combo (lib.filter (b: b.replace or false) binds);
  in
    lib.filter (b: (b.replace or false) || !(builtins.elem (combo b) replaced)) binds;

  # Hyprland reads the config once before it loads the plugins, so plugin.<name>.*
  # keys are unknown on that pass and flash the config error bar. Each plugin's
  # block is applied only once one of its own options exists; the pass after the
  # plugins load applies it.
  leafPath = v:
    if builtins.isAttrs v && !isRaw v && v != {}
    then let
      k = builtins.head (builtins.attrNames v);
    in
      [k] ++ leafPath v.${k}
    else [];
  luaPluginSettings = plugins:
    concatStrings (mapAttrsToList (n: v:
      concatStrings [
        "if hl.get_config(${luaStr (concatStringsSep "." (["plugin" n] ++ leafPath v))}) ~= nil then\n"
        "  hl.config({\n"
        "    plugin = {\n"
        "      ${luaKey n} = {\n"
        (luaSettings "        " v)
        "      },\n"
        "    },\n"
        "  })\n"
        "end\n"
      ])
    plugins);

  renderLua = m: let
    all = undot (field m "settings" {});
    s = removeAttrs all ["plugin"];
    plugins = all.plugin or {};
  in
    concatStrings [
      (field m "preamble" "")
      (concatMapStrings (p: "hl.plugin.load(${luaStr p})\n") (field m "plugins" []))
      (concatMapStrings (e: "hl.env(${luaStr e.name}, ${luaStr e.value})\n") (field m "env" []))
      (concatMapStrings (mon: "hl.monitor(${luaTable {
        inherit (mon) output;
        mode = mon.mode or "preferred";
        position = mon.position or "auto";
        scale = toString (mon.scale or "1");
      }})\n") (field m "monitors" []))
      (optionalString (s != {}) "hl.config({\n${luaSettings "  " s}})\n")
      (luaPluginSettings plugins)
      (concatStrings (mapAttrsToList (n: p: let
        x = builtins.elemAt p;
      in "hl.curve(${luaStr n}, { type = \"bezier\", points = { { ${toString (x 0)}, ${toString (x 1)} }, { ${toString (x 2)}, ${toString (x 3)} } } })\n")
      (field m "curves" {})))
      (concatMapStrings (a: "hl.animation(${luaTable ({
          inherit (a) leaf speed;
          enabled = a.enabled or true;
          bezier = a.curve or "default";
        }
        // lib.optionalAttrs ((a.style or null) != null) {inherit (a) style;})})\n") (lib.unique (field m "animations" [])))
      (optionalString ((field m "execOnce" []) != []) (concatStrings [
        "hl.on(\"hyprland.start\", function()\n"
        (concatMapStrings (c: "  hl.exec_cmd(${luaStr c})\n") (field m "execOnce" []))
        "end)\n"
      ]))
      (concatMapStrings (luaBind "") (liveBinds m))
      (concatStrings (mapAttrsToList (n: bs: "hl.define_submap(${luaStr n}, function()\n${concatMapStrings (luaBind "  ") bs}end)\n") (field m "submaps" {})))
      (luaRules "hl.window_rule" (lib.unique (field m "windowRules" [])))
      (luaRules "hl.layer_rule" (field m "layerRules" []))
      (field m "raw" "")
    ];
in {
  inherit mkRaw mkGradient renderLua luaStr;
}
