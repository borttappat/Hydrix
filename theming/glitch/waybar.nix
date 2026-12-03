# hydrix.glitch.waybar: waybar's pills glitch like the workspace burst, in pure GTK
# CSS keyframes. The module that writes the bar uses `tools.waybar`:
#
# - wrapBars BARS: the bars with every custom module wrapped so a pill glitches as
#   it appears and glitches out as it disappears. The bars unchanged when off.
# - pills BARS: the CSS ids of every pill in the bars ("hyprland/workspaces" is
#   #workspaces, "custom/cpu" #custom-cpu), custom/sep left out.
# - css { pills, shadowCss, opacity } BURSTS: the keyframes and rules, with or
#   without the bursts (`hydrix-glitch off` keeps the fades). When off, only the
#   battery's plain alert flash (`battery-glitch-wal0-flash`, the bar's below-5%
#   animation; -wal0- lets hypr-apply-colors restart it in new colors).
# - bursts: which of the two the stylesheet starts with.
#
# Setting `hydrix.glitch.waybar.style` (the stylesheet as a function of BURSTS)
# adds the `hydrix-glitch on|off` switch between the two.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.glitch;
  w = cfg.waybar;
  enabled = cfg.enable && w.enable;
  inherit (cfg) frameMs;

  # Every pill glitches as it appears and glitches out as it disappears. A hidden
  # GTK widget does not recompute its style, so a pill that comes back with the
  # classes it had keeps its old style and starts no animation; this wrapper adds
  # pop-a or pop-b, alternating at each appearance, so an appearance always changes
  # it. Waybar hides a pill as soon as its text is empty, so a disappearance first
  # shows the last text with class pop-out (the out burst, ending transparent) and
  # only passes the empty line on pillOutMs later; a line with text in the
  # meantime brings the pill back with a new appearance. Takes a module's plain or
  # JSON lines. pillOutMs: the out burst (6 frames) plus one frame.
  pillOutMs = toString (7 * frameMs);
  appearJson = pkgs.writeShellScript "waybar-appear" ''
    out_us=$(( ${pillOutMs} * 1000 ))
    shown=0 parity=b obj= pending= deadline=
    emit() { ${pkgs.jq}/bin/jq -c --arg c "$1" '.class += [$c]' <<< "$obj"; }
    while :; do
      if [ -n "$deadline" ]; then
        left=$(( deadline - ''${EPOCHREALTIME/./} ))
        rc=142
        if (( left > 0 )); then
          IFS= read -r -t "$((left / 1000000)).$(printf '%06d' $((left % 1000000)))" line
          rc=$?
        fi
        if (( rc != 0 )); then
          printf '%s\n' "$pending"
          shown=0 deadline=
          (( rc > 128 )) && continue
          exit 0
        fi
      else
        IFS= read -r line || exit 0
      fi
      r=$(${pkgs.jq}/bin/jq -rR '
        (try fromjson catch null) as $j
        | (if ($j | type) == "object" then $j else {text: .} end)
        | .class = (.class // [] | if type == "string" then (if . == "" then [] else [.] end) else . end)
        | "\(if (.text // "") != "" then 1 else 0 end) \(tojson)"
      ' <<< "$line")
      o=''${r#* }
      if [ "''${r%% *}" = 1 ]; then
        if [ "$shown" = 0 ] || [ -n "$deadline" ]; then
          [ "$parity" = a ] && parity=b || parity=a
        fi
        obj=$o shown=1 deadline=
        emit "pop-$parity"
      elif [ "$shown" = 1 ] && (( out_us > 0 )); then
        pending=$o
        if [ -z "$deadline" ]; then
          deadline=$(( ''${EPOCHREALTIME/./} + out_us ))
          emit pop-out
        fi
      else
        shown=0
        printf '%s\n' "$o"
      fi
    done
  '';
  # Interval modules run as a loop instead (one JSON line per run, a raw run's
  # lines as text, tooltip and class like waybar reads them), so the wrapper above
  # stays alive between runs to hold a disappearance back.
  pollJson = pkgs.writeShellScript "waybar-poll" ''
    # $1: seconds between runs, $2: json or raw, $3: the module's command line
    while :; do
      out=$(eval "$3")
      if [ "$2" = json ]; then
        printf '%s\n' "''${out%%$'\n'*}"
      else
        ${pkgs.jq}/bin/jq -cRs '
          split("\n") as $l
          | {text: ($l[0] // "")}
            + (if ($l[1] // "") != "" then {tooltip: $l[1]} else {} end)
            + (if ($l[2] // "") != "" then {class: $l[2]} else {} end)
        ' <<< "$out"
      fi
      sleep "$1"
    done
  '';
  withAppear = bar:
    bar
    // lib.mapAttrs (name: m: let
      polled = (m.interval or "once") != "once";
      exec =
        if polled
        then "${pollJson} ${toString m.interval} ${m."return-type" or "raw"} ${lib.escapeShellArg m.exec}"
        else m.exec;
    in
      builtins.removeAttrs m (lib.optional polled "interval")
      // lib.optionalAttrs polled {"restart-interval" = 5;}
      // {
        exec = "${exec} | ${appearJson}";
        "return-type" = "json";
      })
    (lib.filterAttrs (name: m: lib.hasPrefix "custom/" name && name != "custom/sep" && m ? exec) bar);

  # Waybar's widget names: custom/NAME is custom-NAME, any other TYPE/NAME is NAME.
  pills = bars:
    lib.unique (map (m:
        if lib.hasPrefix "custom/" m
        then "custom-${lib.removePrefix "custom/" m}"
        else lib.last (lib.splitString "/" m))
      (lib.filter (m: m != "custom/sep")
        (lib.concatMap (bar: bar."modules-left" or [] ++ bar."modules-center" or [] ++ bar."modules-right" or []) bars)));

  # Glitch bursts on the pills, after the workspace indicator's: 6 frames of
  # hydrix.glitch.frameMs on its burst curve, hard cuts between them. GTK CSS cannot
  # move pixels, so a frame is the
  # text's color4/color2 ghosts, the pill's along its inside edges (inset: ghosts
  # outside the pill were left behind when GTK did not repaint around it), scanlines
  # and a flicker. A pill bursts when it gains a state class (a threshold or state
  # change), when it drops one, on hover and when the mouse leaves it; the battery
  # below 5% flashes with a burst at every switch.
  # GTK starts an animation only when the `animation` value changes, so each trigger
  # has its own copy of the keyframes: pill-glitch-base (every pill's own: plays on
  # dropping a state, on leaving hover, and once at waybar start), pill-glitch (a
  # state class) and pill-glitch-hover. While in a state a pill also bursts at
  # random-looking gaps (idleIntervalMs +- idleJitterMs, drawn at build time): a
  # looping pill-glitch-idle-N of idleBursts bursts, idleVariants variants spread
  # over the pills, each pill's loop starting after its own drawn delay.
  # No idle loops with waybar.idle off.
  # css false (hydrix.glitch.bursts, `hydrix-glitch off`): the same
  # animations with clean frames, so a disappearance still fades; no idle loops.
  glitchCss = {
    pills,
    shadowCss,
    opacity,
  }: on: let
    # (strength, text ghost px, pill ghost px, direction, y jitter px, opacity)
    frames = [
      [1.0 3 4 1 (-1) 0.85]
      [0.45 1 2 (-1) 0 1.0]
      [0.85 3 3 (-1) 1 0.8]
      [0.85 2 3 1 0 0.95]
      [0.3 1 1 1 0 1.0]
      [0.12 1 0 (-1) 0 1.0]
    ];
    px = n: "${toString n}px";
    # `m` scales every offset: 1 for a pill, strong for a filled one.
    body = m: f:
      if !on
      then clean
      else let
        k = builtins.elemAt f 0;
        g = m * builtins.elemAt f 1;
        G = m * builtins.elemAt f 2;
        d = builtins.elemAt f 3;
        y = m * builtins.elemAt f 4;
        a = toString (0.8 * k);
        scan = toString (0.45 * k);
      in
        "text-shadow: ${px (-d * g)} ${px y} alpha(@color4, 0.8), ${px (d * g)} ${px (-y)} alpha(@color2, 0.8); "
        + "box-shadow: inset ${px (d * G)} 0 0 0 alpha(@color4, ${a}), inset ${px (-d * G)} 0 0 0 alpha(@color2, ${a}), ${shadowCss}; "
        + "background-image: repeating-linear-gradient(to bottom, alpha(black, ${scan}) 0px, alpha(black, ${scan}) 1px, transparent 1px, transparent 2px); "
        + "opacity: ${toString (builtins.elemAt f 5)};";
    clean = "text-shadow: none; box-shadow: ${shadowCss}; background-image: none; opacity: 1;";
    # One burst from `start` % of an animation `totalMs` long; `extra` holds
    # properties every frame keeps (the battery flash's colors). A frame holds
    # until 97% of its time, then cuts to the next (a fixed % would eat into
    # the frames of a long animation).
    burstWith = m: start: totalMs: extra: let
      step = 100.0 * frameMs / totalMs;
    in
      lib.concatImapStrings (i: f: let
        a = start + (i - 1) * step;
      in ''
        ${toString a}% { ${body m f}${extra} }
        ${toString (a + step * 0.97)}% { ${body m f}${extra} }
      '')
      frames;
    burst = burstWith 1;
    # Filled pills (a full color fill over a threshold) burst larger.
    inherit (w) strong fills classes idleIntervalMs idleJitterMs;
    burstMs = builtins.length frames * frameMs;
    burstEnd = start: totalMs: start + 100.0 * burstMs / totalMs;
    normal = " background-color: alpha(@background, ${opacity}); color: @foreground;";
    alert = " background-color: @alert; color: @background;";
    onceWith = m: name: ''
      @keyframes ${name} {
      ${burstWith m 0.0 burstMs ""}
        100% { ${clean} }
      }
    '';
    once = onceWith 1;
    # A disappearance (pop-out, appearJson): the burst backwards, fading with
    # each frame, transparent at the end; the pill stays so until waybar hides it.
    outKeyframes = let
      n = builtins.length frames;
      step = 100.0 / n;
    in ''
      @keyframes pill-glitch-out {
      ${lib.concatImapStrings (i: f: let
        a = (i - 1) * step;
        op = toString (builtins.elemAt f 5 * (n - i + 1) / n);
      in ''
        ${toString a}% { ${body 1 f} opacity: ${op}; }
        ${toString (a + step * 0.97)}% { ${body 1 f} opacity: ${op}; }
      '') (lib.reverseList frames)}
        100% { ${clean} opacity: 0; }
      }
    '';
    animateName = name: "${name} ${toString burstMs}ms linear 1";
    animate = name: "animation: ${animateName name};";
    # While in a state: bursts at random gaps of idleIntervalMs +- idleJitterMs.
    # CSS draws no random numbers, so each of idleVariants loops idleBursts gaps drawn
    # here (sha256 of the variant and the burst number), and each pill starts its loop
    # after its own drawn delay: a pill repeats itself only after about a minute.
    idleVariants = 8;
    idleBursts = 6;
    # GTK computes an animation's colors when it starts and keeps it while its name
    # stays in the list, so an endless loop would keep the palette it started with.
    # hypr-apply-colors flips -wal0- and -wal1- in style.css on every colorscheme
    # change: the new names start fresh loops in the new colors.
    idleOn = on && w.idle;
    idleName = "pill-glitch-idle-wal0";
    idleStrongName = "pill-glitch-idle-strong-wal0";
    rand = seed: let
      hex = c: lib.lists.findFirstIndex (x: x == c) 0 (lib.stringToCharacters "0123456789abcdef");
      digits = lib.stringToCharacters (builtins.substring 0 6 (builtins.hashString "sha256" seed));
    in
      lib.foldl' (a: c: a * 16 + hex c) 0 digits / 16777216.0;
    drawGap = seed: idleIntervalMs - idleJitterMs + 2 * idleJitterMs * rand seed;
    sum = lib.foldl' builtins.add 0;
    # Bursts at h + the gaps before them, h half the last gap: the cycle's last
    # burst and the next cycle's first are the last gap apart, like any two.
    idle =
      lib.genList (v: let
        gaps = lib.genList (i: drawGap "waybar-idle-${toString v}-${toString i}") idleBursts;
        h = lib.last gaps / 2;
        total = builtins.floor (sum gaps);
      in {
        inherit total;
        starts = lib.genList (i: 100.0 * (h + sum (lib.take i gaps)) / total) idleBursts;
      })
      idleVariants;
    idleKeyframes = m: prefix: i: v: let
      totalMs = v.total;
      inherit (v) starts;
    in ''
      @keyframes ${prefix}-${toString i} {
        0% { ${clean} }
      ${lib.concatMapStrings (st: ''
            ${toString (st - 0.01)}% { ${clean} }
          ${burstWith m (st * 1.0) totalMs ""}
            ${toString (burstEnd (st * 1.0) totalMs)}% { ${clean} }
        '')
        starts}
        100% { ${clean} }
      }
    '';
    # The state's burst, then the pill's idle loop (variant by its place in `pills`)
    # after 1 s plus a drawn delay of up to one interval.
    # Filled states take the strong keyframes. With an appearance class (pop-a/b,
    # appearJson) the rule keeps that pop burst in the list, so gaining or dropping
    # a state while shown adds a new name (a burst) and an appearance changes it.
    # GTK keeps an animation whose name stays in the list, so only new ones play.
    stateRule = n: p: let
      v = lib.mod n idleVariants;
      delay = 1000 + builtins.floor (idleIntervalMs * rand "waybar-delay-${p}");
      states = map (c: "${p}.${c}") classes;
      rule = strongOnes: sels: let
        entry = "${
          if strongOnes
          then "pill-glitch-strong"
          else "pill-glitch"
        } ${toString burstMs}ms linear 1";
        loop = "${
          if strongOnes
          then idleStrongName
          else idleName
        }-${toString v} ${toString (builtins.elemAt idle v).total}ms linear ${toString delay}ms infinite";
      in
        lib.optionalString (sels != []) (''
            ${lib.concatMapStringsSep ",\n" (x: "#${x}") sels} {
              animation: ${entry}${lib.optionalString idleOn ", ${loop}"};
            }
          ''
          + lib.concatMapStrings (x: ''
            ${lib.concatMapStringsSep ",\n" (sel: "#${sel}.pop-${x}") sels} {
              animation: pill-glitch-pop-${x} ${toString burstMs}ms linear 1, ${entry}${lib.optionalString idleOn ", ${loop}"};
            }
          '') ["a" "b"]);
    in
      rule false (lib.subtractLists fills states)
      + rule true (lib.intersectLists fills states);
  in
    # Off: no bursts, the battery below 5% only alternates.
    if !enabled
    then ''
      @keyframes battery-glitch-wal0-flash {
        0% { ${normal} }
        49.9% { ${normal} }
        50% { ${alert} }
        99.9% { ${alert} }
        100% { ${normal} }
      }
    ''
    else ''
      ${once "pill-glitch-base"}
      ${once "pill-glitch"}
      ${once "pill-glitch-hover"}
      ${onceWith strong "pill-glitch-strong"}
      ${once "pill-glitch-pop-a"}
      ${once "pill-glitch-pop-b"}
      ${lib.optionalString idleOn (lib.concatImapStrings (i: v: idleKeyframes 1 idleName (i - 1) v) idle)}
      ${lib.optionalString idleOn (lib.concatImapStrings (i: v: idleKeyframes strong idleStrongName (i - 1) v) idle)}

      /* 2 s: normal half, alert half, each opening with the burst */
      @keyframes battery-glitch-wal0-flash {
      ${burst 0.0 2000 normal}
        ${toString (burstEnd 0.0 2000)}% { ${clean}${normal} }
        49.9% { ${clean}${normal} }
      ${burst 50.0 2000 alert}
        ${toString (burstEnd 50.0 2000)}% { ${clean}${alert} }
        99.9% { ${clean}${alert} }
        100% { ${clean}${normal} }
      }

      ${lib.concatMapStringsSep ",\n" (p: "#${p}") pills} {
        ${animate "pill-glitch-base"}
      }

      /* An appearance: the pop burst, with the base one kept so dropping a state still bursts */
      ${lib.concatMapStrings (x: ''
        ${lib.concatMapStringsSep ",\n" (p: "#${p}.pop-${x}") pills} {
          animation: pill-glitch-pop-${x} ${toString burstMs}ms linear 1, ${animateName "pill-glitch-base"};
        }
      '') ["a" "b"]}

      ${lib.concatImapStrings (i: p: stateRule (i - 1) p) pills}

      /* After the state rules: hover matches their specificity, so it wins while hovered */
      ${lib.concatMapStringsSep ",\n" (p: "#${p}:hover, #${p}.pop-a:hover, #${p}.pop-b:hover") pills} {
        ${animate "pill-glitch-hover"}
      }

      /* Last: a disappearance wins over states, hover and the battery flash */
      ${outKeyframes}
      ${lib.concatMapStringsSep ",\n" (p:
        lib.concatMapStringsSep ", " (c: "#${p}${c}.pop-out")
        ([""] ++ map (c: ".${c}") (classes ++ ["flashing"])))
      pills} {
        opacity: 0;
        ${animate "pill-glitch-out"}
      }
    '';

  # hydrix-glitch on|off: the stylesheet with or without bursts, until the next
  # activation writes the declared one again (reload_style_on_change applies it).
  glitchToggle = let
    on = pkgs.writeText "waybar-style-glitch.css" (w.style true);
    off = pkgs.writeText "waybar-style-clean.css" (w.style false);
  in
    pkgs.writeShellScript "waybar-glitch-toggle" ''
      f="$HOME/.config/waybar/style.css"
      [ -d "''${f%/*}" ] || exit 0
      [ -L "$f" ] && rm -f "$f"
      if [ "$1" = on ]; then src=${on}; else src=${off}; fi
      cat "$src" > "$f"
    '';
in {
  config = lib.mkMerge [
    # Always there: the bar module calls these whether the glitch is on or not.
    {
      hydrix.glitch.tools.waybar = {
        inherit pills;
        wrapBars = bars:
          if enabled
          then map withAppear bars
          else bars;
        css = glitchCss;
        bursts = enabled && cfg.bursts;
      };
    }
    (lib.mkIf (enabled && w.style != null) {
      hydrix.glitch.onToggle = ["${glitchToggle}"];
    })
  ];
}
