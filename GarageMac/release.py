#!/usr/bin/env python3
"""Publish one local GarageMac preview, then promote that exact revision."""

import os
import sys
import json
import time
import fcntl
import ctypes
import plistlib
import tempfile
import subprocess
from pathlib import Path


HERE = Path(__file__).resolve().parent


def output(*args, cwd=HERE):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def git(*args, cwd=HERE):
    return output("git", *args, cwd=cwd)


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def clean(tree, revision):
    require(
        git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=tree) == str(COMMON),
        "Preview belongs to another repository.",
    )
    require(
        git("rev-parse", "HEAD", cwd=tree) == revision and not git("status", "--porcelain", cwd=tree),
        f"Changed checkout at {tree}. Commit intended edits and preview again.",
    )


def check_bundle(app, revision, dev):
    subprocess.run(["codesign", "--verify", "--strict", app], check=True)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(
        info["CFBundleIdentifier"] == ("com.sesh11.GarageMac.dev" if dev else "com.sesh11.GarageMac")
        and info["CFBundleExecutable"] == ("GarageDev" if dev else "Garage")
        and info["GarageRevision"] == revision,
        "Wrong bundle identity or revision. Preview again.",
    )
    return info["CFBundleShortVersionString"]


def exchange(new, target):
    # macOS RENAME_SWAP keeps the live path intact even if installation fails.
    if not target.exists():
        new.rename(target)
        return
    require(not target.is_symlink() and target.is_dir(), f"Unexpected target: {target}")
    if ctypes.CDLL(None, use_errno=True).renamex_np(os.fsencode(new), os.fsencode(target), 2):
        raise OSError(ctypes.get_errno(), "Could not exchange application bundles")


def preview():
    revision = git("rev-parse", "HEAD")
    clean(HERE, revision)
    subprocess.run(["git", "merge-base", "--is-ancestor", "develop-1.4", revision], check=True)
    # Close the previous offline preview only. Production hosts the requesting chat.
    if subprocess.run(["pgrep", "-x", "GarageDev"], stdout=subprocess.DEVNULL).returncode == 0:
        subprocess.run(["osascript", "-e", 'tell application id "com.sesh11.GarageMac.dev" to quit'], check=True)
        for _ in range(50):
            if subprocess.run(["pgrep", "-x", "GarageDev"], stdout=subprocess.DEVNULL).returncode:
                break
            time.sleep(0.2)
        else:
            raise SystemExit("Previous Garage Dev is still open.")
    app = Path(output("./build.sh"))
    check_bundle(app, revision, True)
    clean(HERE, revision)
    subprocess.run(["open", app], check=True)
    tmp = RECORD.with_suffix(".tmp")
    tmp.write_text(json.dumps({"tree": str(HERE), "revision": revision}))
    tmp.replace(RECORD)
    print(f"Garage Dev opened from {HERE} at {revision}")


def promote():
    require(RECORD.exists(), "No recorded preview. Run ./release.py preview in the feature worktree.")
    selected = json.loads(RECORD.read_text())
    tree, revision = Path(selected["tree"]), selected["revision"]
    dev = tree / "build/Garage Dev.app"
    clean(tree, revision)
    version = check_bundle(dev, revision, True)
    base = git("rev-parse", "develop-1.4")
    main = git("rev-parse", "main")
    require(git("branch", "--show-current", cwd=ROOT) == "develop-1.4", "Restore the development checkout first.")
    clean(ROOT, base)
    require(
        "branch refs/heads/main" not in git("worktree", "list", "--porcelain").splitlines(),
        "Main is checked out elsewhere. Leave that checkout intact and inspect it.",
    )
    for previous in (base, main):
        subprocess.run(["git", "merge-base", "--is-ancestor", previous, revision], cwd=ROOT, check=True)
    for script in ("./test.sh", "./test-window.sh"):
        subprocess.run([script], cwd=tree, check=True)
    app = Path(output("./build.sh", "production", cwd=tree))
    require(check_bundle(app, revision, False) == version, "Version mismatch.")
    for resource in ("engine", "garage_mac.py"):
        rel = Path("Contents/Resources") / resource
        subprocess.run(["diff", "-qr", dev / rel, app / rel], check=True)
    clean(tree, revision)
    clean(ROOT, base)
    target = BUILD / "Garage.app"
    backup = Path(tempfile.mkdtemp(prefix="release-", dir=BUILD))
    previous = backup / "Garage.previous"
    incoming = backup / "Garage.next"
    subprocess.run(["ditto", app, incoming], check=True)
    check_bundle(incoming, revision, False)
    subprocess.run(["git", "merge", "--ff-only", revision], cwd=ROOT, check=True)
    require(git("rev-parse", "HEAD", cwd=ROOT) == revision, "Development branch moved.")
    subprocess.run(
        ["git", "update-ref", "-m", "Promote Garage Dev", "refs/heads/main", revision, main], cwd=ROOT, check=True
    )
    exchange(incoming, target)
    if incoming.exists():
        incoming.rename(previous)
        print(f"Previous app saved at {previous}")
    check_bundle(target, revision, False)
    (BUILD / "restart-revision").write_text(revision)
    print(f"Installed Garage {version} at {target} ({revision}). Garage 1.4 restarts after active turns finish.")


if __name__ == "__main__":
    require(sys.argv[1:] in (["preview"], ["promote"]), "Usage: ./release.py preview|promote")
    COMMON = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir"))
    ROOT = COMMON.parent / git("rev-parse", "--show-prefix")
    BUILD = ROOT / "build"
    BUILD.mkdir(exist_ok=True)
    RECORD = BUILD / "preview.json"
    with (BUILD / "release.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        (preview if sys.argv[1] == "preview" else promote)()
