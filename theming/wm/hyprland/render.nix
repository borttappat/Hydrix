# One Hyprland config model, two renderers: hyprlang (`.conf`, Hyprland up to 0.56) and
# Lua (Hyprland 0.57+, which reads nothing else). Both are rendered from the same data,
# so switching formats never drifts. Pure functions; plans/hyprland-lua.md in
# hydrix-config has the reasoning.
#
# Model (every field optional):
#   preamble    { conf; lua; }       raw text at the top (variables, sourced files)
#   settings    nested attrs         hl.config({...}) / `section { key = value }`;
#                                    a key with a dot ("col.active_border") is one hyprlang
#                                    key and a nested Lua table
#   env         [ { name; value; } ]
#   monitors    [ { output; mode ? "preferred"; position ? "auto"; scale ? "1"; } ]
#   curves      { name = [ x1 y1 x2 y2 ]; }
#   animations  [ { leaf; enabled ? true; speed; curve ? "default"; style ? null; } ]
#   execOnce    [ "cmd" ]
#   binds       [ bind ]
#   submaps     { name = [ bind ]; }
#   windowRules [ { match = { class = "^(x)$"; }; <effect> = value; } ]
#   layerRules  same, matching on `namespace`
#   plugins     [ "/path/to/plugin.so" ]
#   raw         { conf; lua; }       raw text at the end
#
# A bind: { mods ? []; key; dispatch; locked ? false; repeating ? false; mouse ? false;
# release ? false; replace ? false; }; `replace` drops every other bind on its combo. `dispatch` is one dispatcher by its Lua name, with its argument:
#   { exec = "cmd"; }                          exec, cmd
#   { focus = { workspace = 3; }; }            workspace, 3
#   { focus = { direction = "left"; }; }       movefocus, l
#   { "window.move" = { workspace = 3; }; }    movetoworkspace, 3 (follow = false: ...silent)
#   { "window.move" = { direction = "up"; }; } movewindow, u
#   { "window.resize" = { x = 10; y = 0; relative = true; }; }   resizeactive, 10 0
#   { "window.resize" = {}; }                  resizewindow (a mouse bind)
#   { "window.drag" = {}; }                    movewindow (a mouse bind)
#   { "window.close" = {}; }                   killactive
#   { "window.fullscreen" = { mode = "maximized"; }; }           fullscreen, 1
#   { "window.float" = {}; }                   togglefloating
#   { "window.cycle_next" = {}; }              cyclenext
#   { "workspace.toggle_special" = "name"; }   togglespecialworkspace, name
#   { submap = "resize"; }                     submap, resize
#   { layout = "togglesplit"; }                layoutmsg, togglesplit
#   { exit = {}; }                             exit
#   { raw = { conf = "hy3:makegroup, v"; lua = "hl.plugin.hy3.make_group(...)"; }; }
# Any other name is an evaluation error, never silent output.
#
# Values: bool, int, float and string render as themselves (a Lua string is quoted);
# `mkRaw { conf; lua; }` passes text through, `mkGradient { colors; angle ? null; }` is a
# border gradient.
{lib}: let
  inherit (lib) concatStrings concatStringsSep concatMapStrings mapAttrsToList optionalString;

  isRaw = v: builtins.isAttrs v && (v._type or null) == "hyprRaw";
  mkRaw = {
    conf,
    lua,
  }: {
    _type = "hyprRaw";
    inherit conf lua;
  };
  mkGradient = {
    colors,
    angle ? null,
  }:
    mkRaw {
      conf = concatStringsSep " " (colors ++ lib.optional (angle != null) "${toString angle}deg");
      lua = "{ colors = { ${concatMapStrings (c: "${luaStr c}, ") colors}}${optionalString (angle != null) ", angle = ${toString angle}"} }";
    };

  luaStr = s: "\"" + lib.replaceStrings ["\\" "\"" "\n"] ["\\\\" "\\\"" "\\n"] s + "\"";
  luaKey = k:
    if builtins.match "[A-Za-z_][A-Za-z0-9_]*" k != null
    then k
    else "[${luaStr k}]";

  # ── Values ──────────────────────────────────────────────────────────────────
  confVal = v:
    if isRaw v
    then v.conf
    else if builtins.isBool v
    then
      (
        if v
        then "true"
        else "false"
      )
    else if builtins.isString v
    then v
    else if builtins.isInt v || builtins.isFloat v
    then toString v
    else throw "hyprland render: no hyprlang form for ${builtins.typeOf v}";

  # A rule effect's hyprlang value: booleans are 1 / 0 there.
  confRuleVal = v:
    if builtins.isBool v
    then
      (
        if v
        then "1"
        else "0"
      )
    else confVal v;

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
  # hyprlang: nested attrsets are sections, dotted names stay one key.
  confSection = indent: attrs:
    concatStrings (mapAttrsToList (k: v:
      if builtins.isAttrs v && !isRaw v
      then "${indent}${k} {\n${confSection "${indent}  " v}${indent}}\n"
      else "${indent}${k} = ${confVal v}\n")
    attrs);

  # Lua: dotted names become nested tables.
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
  dirLetter = d:
    {
      left = "l";
      right = "r";
      up = "u";
      down = "d";
    }
    .${
      d
    }
    or (throw "hyprland render: direction ${d}");

  wsArg = w: toString w;

  one = dispatch: let
    names = builtins.attrNames dispatch;
  in
    if builtins.length names != 1
    then throw "hyprland render: a bind needs exactly one dispatcher, got [${concatStringsSep " " names}]"
    else {
      name = builtins.head names;
      arg = dispatch.${builtins.head names};
    };

  confDispatch = dispatch: let
    inherit (one dispatch) name arg;
    a = arg;
  in
    if name == "exec"
    then "exec, ${a}"
    else if name == "focus" && a ? workspace
    then "workspace, ${wsArg a.workspace}"
    else if name == "focus" && a ? direction
    then "movefocus, ${dirLetter a.direction}"
    else if name == "window.move" && a ? workspace
    then
      (
        if (a.follow or true)
        then "movetoworkspace, ${wsArg a.workspace}"
        else "movetoworkspacesilent, ${wsArg a.workspace}"
      )
    else if name == "window.move" && a ? direction
    then "movewindow, ${dirLetter a.direction}"
    else if name == "window.resize" && a ? x
    then
      (
        if (a.relative or false)
        then "resizeactive, ${toString a.x} ${toString a.y}"
        else "resizeactive, exact ${toString a.x} ${toString a.y}"
      )
    else if name == "window.resize"
    then "resizewindow"
    else if name == "window.drag"
    then "movewindow"
    else if name == "window.close"
    then "killactive"
    else if name == "window.fullscreen"
    then
      (
        if (a.mode or null) == "maximized"
        then "fullscreen, 1"
        else if (a.mode or null) == "fullscreen"
        then "fullscreen, 0"
        else "fullscreen"
      )
    else if name == "window.float"
    then "togglefloating"
    else if name == "window.cycle_next"
    then "cyclenext"
    else if name == "workspace.toggle_special"
    then "togglespecialworkspace, ${a}"
    else if name == "submap"
    then "submap, ${a}"
    else if name == "layout"
    then "layoutmsg, ${a}"
    else if name == "exit"
    then "exit"
    else if name == "raw"
    then a.conf
    else throw "hyprland render: unknown dispatcher ${name}";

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
    then arg.lua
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
  confBind = b: let
    flags = concatStrings (lib.filter (x: x != "") [
      (optionalString (b.locked or false) "l")
      (optionalString (b.release or false) "r")
      (optionalString (b.repeating or false) "e")
      (optionalString (b.mouse or false) "m")
    ]);
  in "bind${flags} = ${concatStringsSep " " (b.mods or [])}, ${b.key}, ${confDispatch b.dispatch}\n";

  luaBind = indent: b: let
    opts = lib.filterAttrs (_: v: v) {
      locked = b.locked or false;
      release = b.release or false;
      repeating = b.repeating or false;
      mouse = b.mouse or false;
    };
  in "${indent}hl.bind(${luaStr (combo b)}, ${luaDispatch b.dispatch}${optionalString (opts != {}) ", ${luaTable opts}"})\n";

  # ── Rules ───────────────────────────────────────────────────────────────────
  # hyprlang: one line per effect, all of the rule's matches on each.
  confRules = keyword: rules:
    concatMapStrings (r: let
      matches = concatStrings (mapAttrsToList (k: v: ", match:${k} ${confRuleVal v}") r.match);
      effects = removeAttrs r ["match"];
    in
      concatStrings (mapAttrsToList (k: v: "${keyword} = ${k} ${confRuleVal v}${matches}\n") effects))
    rules;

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

  renderConf = m: let
    s = field m "settings" {};
  in
    concatStrings [
      (field m "preamble" {conf = "";}).conf
      (concatMapStrings (p: "plugin = ${p}\n") (field m "plugins" []))
      (concatMapStrings (e: "env = ${e.name},${e.value}\n") (field m "env" []))
      (concatMapStrings (mon: "monitor = ${mon.output},${mon.mode or "preferred"},${mon.position or "auto"},${toString (mon.scale or "1")}\n") (field m "monitors" []))
      (confSection "" s)
      (optionalString ((field m "curves" {}) != {} || (field m "animations" []) != []) (concatStrings [
        "animations {\n"
        (concatStrings (mapAttrsToList (n: p: "  bezier = ${n}, ${concatMapStringsSep ", " toString p}\n") (field m "curves" {})))
        (concatMapStrings (a: "  animation = ${a.leaf}, ${
          if (a.enabled or true)
          then "1"
          else "0"
        }, ${toString a.speed}, ${a.curve or "default"}${optionalString ((a.style or null) != null) ", ${a.style}"}\n") (field m "animations" []))
        "}\n"
      ]))
      (concatMapStrings (c: "exec-once = ${c}\n") (field m "execOnce" []))
      (concatMapStrings confBind (liveBinds m))
      (concatStrings (mapAttrsToList (n: bs: "submap = ${n}\n${concatMapStrings confBind bs}submap = reset\n") (field m "submaps" {})))
      (confRules "windowrule" (field m "windowRules" []))
      (confRules "layerrule" (field m "layerRules" []))
      (field m "raw" {conf = "";}).conf
    ];

  concatMapStringsSep = sep: f: xs: concatStringsSep sep (map f xs);

  renderLua = m: let
    s = undot (field m "settings" {});
  in
    concatStrings [
      (field m "preamble" {lua = "";}).lua
      (concatMapStrings (p: "hl.plugin.load(${luaStr p})\n") (field m "plugins" []))
      (concatMapStrings (e: "hl.env(${luaStr e.name}, ${luaStr e.value})\n") (field m "env" []))
      (concatMapStrings (mon: "hl.monitor(${luaTable {
        inherit (mon) output;
        mode = mon.mode or "preferred";
        position = mon.position or "auto";
        scale = toString (mon.scale or "1");
      }})\n") (field m "monitors" []))
      (optionalString (s != {}) "hl.config({\n${luaSettings "  " s}})\n")
      (concatStrings (mapAttrsToList (n: p: let
        x = builtins.elemAt p;
      in "hl.curve(${luaStr n}, { type = \"bezier\", points = { { ${toString (x 0)}, ${toString (x 1)} }, { ${toString (x 2)}, ${toString (x 3)} } } })\n")
      (field m "curves" {})))
      (concatMapStrings (a: "hl.animation(${luaTable ({
          inherit (a) leaf speed;
          enabled = a.enabled or true;
          bezier = a.curve or "default";
        }
        // lib.optionalAttrs ((a.style or null) != null) {inherit (a) style;})})\n") (field m "animations" []))
      (optionalString ((field m "execOnce" []) != []) (concatStrings [
        "hl.on(\"hyprland.start\", function()\n"
        (concatMapStrings (c: "  hl.exec_cmd(${luaStr c})\n") (field m "execOnce" []))
        "end)\n"
      ]))
      (concatMapStrings (luaBind "") (liveBinds m))
      (concatStrings (mapAttrsToList (n: bs: "hl.define_submap(${luaStr n}, function()\n${concatMapStrings (luaBind "  ") bs}end)\n") (field m "submaps" {})))
      (luaRules "hl.window_rule" (field m "windowRules" []))
      (luaRules "hl.layer_rule" (field m "layerRules" []))
      (field m "raw" {lua = "";}).lua
    ];
in {
  inherit mkRaw mkGradient renderConf renderLua luaStr;
}
