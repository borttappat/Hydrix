# `hydrix update`: what one evaluation of a system looks like, so two of them (the current
# lock and the new one) can be compared. Applied to a nixosConfiguration with
# `nix eval --apply`; root is the config flake's store path. Every hydrix.* option Hydrix
# declares (its value and whether the config sets it), the warnings, the failing assertions,
# the installed package versions and the news ids.
root: system: let
  lib = system.pkgs.lib;
  cfg = system.config;
  tryOr = d: v: let
    r = builtins.tryEval v;
  in
    if r.success
    then r.value
    else d;
  try = tryOr null;
  mine = f: lib.hasPrefix "${root}/" f;
  hidden = name: builtins.match ".*([Pp]assword|[Hh]ash|[Tt]oken).*" name != null;

  # A printable, JSON-safe form, as in config-diff.nix.
  show = depth: v: let
    r = builtins.tryEval (
      if lib.isDerivation v
      then "<${v.name or "package"}>"
      else if lib.isFunction v
      then "<function>"
      else if builtins.isPath v
      then toString v
      else if builtins.isList v
      then
        if depth == 0
        then "[${toString (builtins.length v)} items]"
        else map (show (depth - 1)) v
      else if builtins.isAttrs v
      then
        if depth == 0
        then "{${toString (builtins.length (builtins.attrNames v))} attrs}"
        else
          lib.mapAttrs (n: x:
            if hidden n
            then "<redacted>"
            else show (depth - 1) x)
          v
      else v
    );
  in
    if r.success
    then builtins.deepSeq r.value r.value
    else "<error>";

  # Hidden options left out: they include the aliases of renamed options, which warn on read.
  leaves =
    lib.filter (opt: !(opt.internal or false) && (opt.visible or true) != false && !(lib.any mine (tryOr [] opt.declarations)))
    (lib.collect lib.isOption system.options.hydrix);
  options = builtins.listToAttrs (map (opt: {
      name = lib.showOption opt.loc;
      value = {
        set = (try (lib.any mine opt.files)) == true;
        value =
          if hidden (lib.last opt.loc)
          then "<redacted>"
          else show 2 (lib.attrByPath opt.loc null cfg);
      };
    })
    leaves);

  # name -> version, for the system's packages and each home-manager user's.
  versions = ps:
    builtins.listToAttrs (lib.concatMap (p: let
      r = builtins.tryEval (
        if lib.isDerivation p
        then let
          parsed = builtins.parseDrvName p.name;
        in [
          {
            name = p.pname or parsed.name;
            value = p.version or parsed.version;
          }
        ]
        else []
      );
    in
      if r.success
      then builtins.deepSeq r.value r.value
      else [])
    ps);
  hmPackages = lib.concatMap (u: tryOr [] u.home.packages) (
    builtins.attrValues (tryOr {} (cfg.home-manager.users or {}))
  );
  packages = versions (tryOr [] cfg.environment.systemPackages ++ hmPackages);

  newsJson = try cfg.environment.etc."hydrix/news.json".text;
in {
  inherit options packages;
  warnings = tryOr [] (map toString cfg.warnings);
  assertions = tryOr [] (map (a: a.message) (lib.filter (a: !a.assertion) cfg.assertions));
  news =
    if newsJson == null
    then null
    else builtins.fromJSON newsJson;
}
