"""Resolve the boot font (GRUB, Plymouth) from a font package.

Usage:
  boot-font.py scan <family> <out> <package> [<fallback-family> <fallback-package>]
  boot-font.py files <family> <out> <regular> <bold>

scan lists every face in <package>/share/fonts with fc-scan and picks the roman
(upright) face of <family> closest to Regular, and its Bold: a bold face of the
same family, else a family named "<family> Bold" or "<family>Bold" (fonts that
ship bold as its own family), else the regular face again. When <family> has no
scalable face in the package, the fallback family and package are scanned
instead. files uses the two given files.

Either way the chosen faces are written to <out>/share/fonts/truetype as
boot-Regular.ttf and boot-Bold.ttf, renamed to family <family> with Regular and
Bold styles: grub-mkfont names a font "<family> Regular|Bold <size>" from the
file's family and its bold flag, and the theme asks for exactly those names.
<out>/share/hydrix/boot-font.txt records what was picked and why.
"""

import os
import subprocess
import sys

from fontTools.ttLib import TTFont

REGULAR, BOLD = 80, 200  # fontconfig weights
FIELDS = ["file", "index", "family", "style", "weight", "slant", "width", "scalable", "variable"]
EXTS = (".ttf", ".otf", ".ttc", ".otc")
OVERRIDE = """\
Set the boot font by hand (machines/<serial>.nix or layers/hosts.nix). Find the
files and the family embedded in them with
  fc-scan --format '%{family}\\t%{style}\\t%{file}\\n' <package>/share/fonts
then:
  hydrix.grub.theme = {
    fontPackage = pkgs.<package>;
    fontName = "<family>";
    fontFileNames = {
      regular = "<Family>-Regular.ttf";  # relative to share/fonts/truetype,
      bold = "<Family>-Bold.ttf";        # e.g. "../opentype/<Family>-Bold.otf"
    };
  };
Plymouth follows hydrix.grub.theme; set the same keys under hydrix.plymouth to
give it a font of its own.
"""


def norm(s):
    return "".join(c for c in s.casefold() if c.isalnum())


def scan(package):
    files = []
    for root, _, names in os.walk(os.path.join(package, "share", "fonts")):
        files += [os.path.join(root, n) for n in sorted(names) if n.lower().endswith(EXTS)]
    faces = []
    fmt = "\t".join("%{" + f + "}" for f in FIELDS) + "\n"
    for path in files:
        out = subprocess.run(["fc-scan", "--format", fmt, path], capture_output=True, text=True).stdout
        for line in out.splitlines():
            v = dict(zip(FIELDS, line.split("\t")))
            if len(v) != len(FIELDS) or v["scalable"] != "True":
                continue
            # Weight, slant and width can be ranges on variable faces ("[0 210]").
            num = lambda k, d: float(v[k]) if v[k].replace(".", "", 1).isdigit() else d
            faces.append({
                "file": v["file"],
                "index": int(v["index"] or 0),
                "families": [f for f in v["family"].split(",") if f],
                "style": v["style"].split(",")[0],
                "weight": num("weight", REGULAR),
                "slant": num("slant", 0),
                "width": num("width", 100),
                "variable": v["variable"] == "True",
            })
    return faces


def best(faces, weight):
    # Upright, normal width, nearest weight; a static face beats a named instance
    # of a variable font, which beats the variable font's default; TrueType
    # outlines beat CFF when a package ships both.
    roman = [f for f in faces if f["slant"] == 0] or faces
    return min(roman, key=lambda f: (
        abs(f["width"] - 100), abs(f["weight"] - weight), f["variable"] and f["index"] < 0x10000,
        f["variable"], not f["file"].lower().endswith((".ttf", ".ttc")), f["file"], f["index"]))


def pick(faces, family):
    own = [f for f in faces if family.casefold() in (x.casefold() for x in f["families"])]
    if not own:
        return None
    regular = best(own, REGULAR)
    bold = [f for f in own if f["weight"] >= 180]
    if bold:
        return regular, best(bold, BOLD), "a bold face of the family"
    sibling = [f for f in faces if any(norm(x) == norm(family) + "bold" for x in f["families"])]
    if sibling:
        return regular, best(sibling, regular["weight"]), f"its own family ({sibling[0]['families'][0]})"
    return regular, regular, "none found, the regular face again"


def load(face):
    font = TTFont(face["file"], fontNumber=face["index"] & 0xFFFF)
    instance = face["index"] >> 16
    if "fvar" in font:
        from fontTools.varLib import instancer
        fvar = font["fvar"]
        coords = (fvar.instances[instance - 1].coordinates if 0 < instance <= len(fvar.instances)
                  else {a.axisTag: a.defaultValue for a in fvar.axes})
        font = instancer.instantiateVariableFont(font, coords)
    return font


def write(face, family, style, path):
    font = load(face)
    bold = style == "Bold"
    names = {1: family, 2: style, 3: f"{family}-{style}", 4: f"{family} {style}",
             6: f"{family}-{style}".replace(" ", "")}
    table = font["name"]
    table.names = [r for r in table.names if r.nameID not in (1, 2, 3, 4, 6, 16, 17, 21, 22)]
    for nid, s in names.items():
        table.setName(s, nid, 3, 1, 0x409)
        table.setName(s, nid, 1, 0, 0)
    os2 = font["OS/2"]
    os2.usWeightClass = 700 if bold else 400
    os2.fsSelection = (os2.fsSelection & ~0b1100001) | (1 << 5 if bold else 1 << 6)
    font["head"].macStyle = 1 if bold else 0
    font.save(path)


def describe(face):
    return f"{face['file']} (face {face['index']}: {face['families'][0]} {face['style']})"


def main():
    mode, family, out = sys.argv[1:4]
    lines = [f"Boot font for GRUB and Plymouth: family \"{family}\""]
    if mode == "files":
        regular, bold = [{"file": p, "index": 0, "families": [os.path.basename(p)], "style": ""}
                         for p in sys.argv[4:6]]
        for p in sys.argv[4:6]:
            if not os.path.isfile(p):
                sys.exit(f"hydrix boot font: {p} does not exist (hydrix.grub.theme.fontFileNames)")
        lines.append("Source: fontFileNames, set by hand")
        how = "fontFileNames.bold"
    else:
        package, rest = sys.argv[4], sys.argv[5:]
        lines.append(f"Source: fc-scan of {package}")
        found = pick(scan(package), family)
        if found is None and rest:
            msg = (f"hydrix boot font: no scalable \"{family}\" in {package}, "
                   f"using \"{rest[0]}\" from {rest[1]}")
            print(msg, file=sys.stderr)
            lines += [f"Fallback: no scalable face of \"{family}\" in that package, so",
                      f"  \"{rest[0]}\" from {rest[1]} is used, renamed to \"{family}\""]
            found = pick(scan(rest[1]), rest[0])
        if found is None:
            sys.exit(f"hydrix boot font: no scalable \"{family}\" found.\n\n{OVERRIDE}")
        regular, bold, how = found
    dest = os.path.join(out, "share", "fonts", "truetype")
    os.makedirs(dest)
    write(regular, family, "Regular", os.path.join(dest, "boot-Regular.ttf"))
    write(bold, family, "Bold", os.path.join(dest, "boot-Bold.ttf"))
    lines += [f"Regular: {describe(regular)}", f"Bold: {describe(bold)}", f"  bold from {how}",
              "", "Both are copies renamed to the family above, so GRUB's theme and Plymouth",
              "find them by that name.", "", OVERRIDE]
    os.makedirs(os.path.join(out, "share", "hydrix"))
    with open(os.path.join(out, "share", "hydrix", "boot-font.txt"), "w") as f:
        f.write("\n".join(lines))


main()
