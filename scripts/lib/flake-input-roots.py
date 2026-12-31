"""GC roots for the flake inputs a host has fetched, and the ones an offline host lacks.

An isolated host evaluates offline, so a garbage collection must not take an input source
it cannot download again. Rooting every input in flake.lock would force fetching inputs
evaluation never touches (a git input only one option uses, a test-only dependency), so
this roots only those already in the store: each locked input's store path follows from
its narHash (fixed-output, recursive sha256, name "source").

Nix serves a locked flake input from the store with no network, but not a source fetched
inside the config (builtins.fetchTree, builtins.getFlake): that needs Nix's per-user fetch
cache, so a fresh or isolated host cannot evaluate it. Keep every pinned source a flake input.

usage: flake-input-roots.py [--store-root <dir>] <nix bin dir> <flake.lock> <roots dir>
       flake-input-roots.py --list-fetch <nix bin dir> <flake.lock>
       flake-input-roots.py --print-paths [--store-root <dir>] <nix bin dir> <flake.lock>

--list-fetch prints, one per line, the locked github inputs whose source is not in the store,
as "tree=<ref>" (the supply VM's FETCH). Other kinds are skipped: a build that needs one fails
with its own download error. The roots directory then holds exactly one link per fetched
input of this lock file; links for inputs the lock no longer has are removed, so their old
sources become collectable after an update.
"""
import json
import os
import re
import subprocess
import sys
import urllib.parse

NAME = re.compile(r"^[A-Za-z0-9_.-]+$")
SRI = re.compile(r"^sha256-[A-Za-z0-9+/]{43}=$")
STORE_PATH = re.compile(r"^/nix/store/[0-9a-z]{32}-source$")
GITHUB_REF = re.compile(r"^github:[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/[0-9a-f]{40}$")


def run(nix_bin, *args):
    out = subprocess.run([os.path.join(nix_bin, args[0]), *args[1:]],
                         check=True, capture_output=True, text=True).stdout
    return out.split()


def locked_inputs(lock_file):
    """input name -> (narHash, github ref or None) for every locked input that is downloaded."""
    with open(lock_file) as f:
        lock = json.load(f)
    root = lock.get("root")
    out = {}
    for name, node in lock.get("nodes", {}).items():
        locked = node.get("locked") or {}
        nar = locked.get("narHash")
        # A path input is read from the local filesystem: nothing to download or root.
        if name == root or not nar or not SRI.match(nar) or not NAME.match(name) or locked.get("type") == "path":
            continue
        base = ""
        if locked.get("type") == "github" and locked.get("owner") and locked.get("repo"):
            base = f"github:{locked['owner']}/{locked['repo']}/{locked.get('rev', '')}"
        ref = f"{base}?narHash={urllib.parse.quote(nar, safe='')}" if GITHUB_REF.match(base) else None
        out[name] = (nar, ref)
    return out


def store_paths(nix_bin, wanted, store_root=""):
    """name -> store path, for the narHashes already fetched into the store."""
    paths = {}
    if not wanted:
        return paths
    names = list(wanted)
    hashes = run(nix_bin, "nix", "--extra-experimental-features", "nix-command",
                 "hash", "convert", "--hash-algo", "sha256", "--to", "nix32",
                 *[wanted[n] for n in names])
    root_prefix = store_root.rstrip("/")
    for name, h in zip(names, hashes):
        path = run(nix_bin, "nix-store", "--print-fixed-path", "--recursive",
                   "sha256", h, "source")[0]
        check_path = root_prefix + path if root_prefix else path
        if STORE_PATH.match(path) and os.path.isdir(check_path) and not os.path.islink(check_path):
            paths[name] = path
    return paths


def list_fetch(nix_bin, lock_file):
    inputs = locked_inputs(lock_file)
    have = store_paths(nix_bin, {name: nar for name, (nar, _) in inputs.items()})
    listed = set()
    for name, (_, ref) in sorted(inputs.items()):
        if name in have or ref is None:
            continue
        line = f"tree={ref}"
        if line not in listed:
            listed.add(line)
            print(line)


def main():
    args = sys.argv[1:]
    if args[:1] == ["--list-fetch"]:
        list_fetch(*args[1:3])
        return

    print_paths = False
    store_root = ""
    while args and args[0].startswith("--"):
        opt = args.pop(0)
        if opt == "--print-paths":
            print_paths = True
        elif opt == "--store-root":
            store_root = args.pop(0)
        else:
            raise SystemExit(f"unknown option: {opt}")

    nix_bin, lock_file = args[:2]
    inputs = locked_inputs(lock_file)
    paths = store_paths(nix_bin, {name: nar for name, (nar, _) in inputs.items()}, store_root=store_root)

    if print_paths:
        for name in sorted(paths):
            print(f"{name}\t{paths[name]}")
        return

    roots = args[2]
    os.makedirs(roots, mode=0o755, exist_ok=True)
    for entry in os.listdir(roots):
        link = os.path.join(roots, entry)
        if entry not in paths and os.path.islink(link):
            os.unlink(link)
    for name, path in paths.items():
        link = os.path.join(roots, name)
        if os.path.islink(link) and os.readlink(link) == path:
            continue
        tmp = link + ".tmp"
        if os.path.lexists(tmp):
            os.unlink(tmp)
        os.symlink(path, tmp)
        os.replace(tmp, link)
    print(f"{len(paths)} of {len(inputs)} flake inputs rooted (the rest are not fetched)")


if __name__ == "__main__":
    main()
