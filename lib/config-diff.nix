# `hydrix diff`: every hydrix.* option the config's own files define, the value it gets, and
# the value it would get without that file (Hydrix's default, or another layer's). Applied
# to a nixosConfiguration with `nix eval --apply`; root is the config flake's store path.
root: system: let
  lib = system.pkgs.lib;
  try = v: let
    r = builtins.tryEval v;
  in
    if r.success
    then r.value
    else null;
  mine = f: lib.hasPrefix "${root}/" f;
  rel = lib.removePrefix "${root}/";

  # Password hashes and tokens never print.
  hidden = name: builtins.match ".*([Pp]assword|[Hh]ash|[Tt]oken).*" name != null;

  # A printable, JSON-safe form: packages by name, functions marked, depth and length capped.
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

  # Options declared by Hydrix; the config's own options have no Hydrix default to compare.
  leaves = lib.filter (opt: !(lib.any mine (try opt.declarations or []))) (
    lib.collect lib.isOption system.options.hydrix
  );
  userSet = lib.concatMap (opt: let
    files = try (lib.filter mine opt.files);
  in
    map (f: {inherit opt f;}) (
      if files == null
      then []
      else files
    ))
  leaves;

  # The system without one file's definitions. Disabling a module also drops what it
  # imports, so those come back in its place.
  args =
    system._module.args
    // system._module.specialArgs
    // {
      inherit lib;
      inherit (system) config options;
    };
  importsOf = f: let
    m = import f;
    r = builtins.tryEval ((
        if lib.isFunction m
        then m (builtins.intersectAttrs (lib.functionArgs m) args)
        else m
      ).imports or [
      ]);
  in
    if r.success
    then r.value
    else [];
  without = lib.genAttrs (lib.unique (map (e: e.f) userSet)) (f:
    system.extendModules {
      modules = [
        {
          disabledModules = [f];
          imports = importsOf f;
        }
      ];
    });

  entry = {
    opt,
    f,
  }: let
    value = lib.attrByPath opt.loc null system.config;
    base = builtins.tryEval (
      if lib.hasAttrByPath opt.loc without.${f}.options
      then lib.attrByPath opt.loc null without.${f}.config
      else throw "option gone"
    );
    secret = hidden (lib.last opt.loc);
    v =
      if secret
      then "<redacted>"
      else show 3 value;
    b =
      if secret
      then "<redacted>"
      else show 3 base.value;
    same = try (value == base.value);
    asSet = l: map builtins.toJSON l;
  in
    {
      option = lib.showOption opt.loc;
      file = rel f;
      value = v;
    }
    // (
      if !base.success || b == "<error>"
      then {status = "unknown";}
      else
        {
          status =
            if same == true
            then "redundant"
            else "differs";
          default = b;
        }
        // lib.optionalAttrs (builtins.isList v && builtins.isList b) {
          added = lib.filter (x: !(builtins.elem (builtins.toJSON x) (asSet b))) v;
          removed = lib.filter (x: !(builtins.elem (builtins.toJSON x) (asSet v))) b;
        }
    );
in
  map entry userSet
