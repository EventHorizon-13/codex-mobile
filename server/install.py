#!/usr/bin/env python3
"""Offline, per-user installer. No downloads, service restarts or config rewrites."""
import argparse
import contextlib
import datetime
import fcntl
import hashlib
import os
from pathlib import Path
import platform
import re
import shutil
import stat
import subprocess
import sys
import tempfile

NAME = "codex-mobile-server"


def fail(message):
    raise SystemExit(message)


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as stream:
        for part in iter(lambda: stream.read(1048576), b""):
            checksum.update(part)
    return checksum.hexdigest()


def version(path):
    info = subprocess.run([str(path), "--version"], check=True, capture_output=True,
                          timeout=8, text=True).stdout.strip().split()
    machine = {"arm64": "aarch64", "amd64": "x86_64"}.get(platform.machine().lower(),
                                                            platform.machine().lower())
    system = "macos" if sys.platform == "darwin" else sys.platform
    if (len(info) != 5 or info[0] != NAME or info[2:4] != [system, machine]
            or info[-1] != "protocol=1"):
        fail("Wrong executable, architecture or Bridge protocol. No changes made.")
    return " ".join(info)


def require_private(path, regular=False):
    attrs = path.lstat()
    valid = stat.S_ISREG(attrs.st_mode) if regular else stat.S_ISDIR(attrs.st_mode)
    if not valid or attrs.st_uid != os.getuid() or attrs.st_mode & 0o077:
        fail(f"Expected private service-owned {'file' if regular else 'directory'}: {path}")


def backup_configs(directory):
    home = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex"))
    if not home.exists():
        return
    if not home.is_absolute() or home.is_symlink() or not home.is_dir():
        fail("Expected an absolute, non-symlink Codex home.")
    for name in ["config.toml", "AGENTS.md"]:
        src = home / name
        if not src.exists() and not src.is_symlink():
            continue
        attrs = src.lstat()
        if not stat.S_ISREG(attrs.st_mode) or attrs.st_uid != os.getuid():
            fail("Refusing to back up an untrusted configuration")
        shutil.copyfile(src, directory / name)
        (directory / name).chmod(0o600)


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=Path.home() / ".local/lib/codex-mobile")
    commands = parser.add_subparsers(dest="command", required=True)
    install = commands.add_parser("install", help="Install or update a verified local artifact")
    install.add_argument("artifact", type=Path)
    install.add_argument("sha256", help="Digest obtained through a trusted channel")
    install.add_argument("--confirm", action="store_true", help="Confirm replacement of an existing install")
    rollback = commands.add_parser("rollback")
    rollback.add_argument("snapshot", help="Snapshot ID printed by install")
    rollback.add_argument("--confirm", action="store_true", required=True)
    commands.add_parser("status")
    args = parser.parse_args()
    if os.getuid() == 0 or sys.platform not in {"linux", "darwin"}:
        fail("Run as a non-root service user on Linux or macOS.")
    os.umask(0o077)
    prefix = args.prefix.absolute()
    current = prefix / NAME
    if args.command == "status" and not prefix.exists():
        print("Not installed")
        return
    prefix.mkdir(parents=True, exist_ok=True, mode=0o700)
    require_private(prefix)
    if args.command == "status":
        if not current.exists():
            print("Not installed")
            return
        require_private(current, regular=True)
        print(version(current), digest(current))
        return
    if (current.exists() or current.is_symlink()) and not args.confirm:
        fail("Check running tasks, stop the idle service, then pass --confirm to update.")
    if args.command == "install":
        candidate, expected = args.artifact, args.sha256.lower()
    else:
        if not re.fullmatch(r"snapshot-[0-9]{20}", args.snapshot):
            fail("Invalid snapshot ID")
        directory = prefix / args.snapshot
        require_private(directory)
        candidate = directory / NAME
        require_private(candidate, regular=True)
        require_private(directory / "sha256", regular=True)
        expected = (directory / "sha256").read_text().strip()
    if not candidate.is_file() or candidate.is_symlink():
        fail("Expected a regular, local binary.")
    if not re.fullmatch(r"[a-f0-9]{64}", expected):
        fail("Invalid SHA-256")
    with contextlib.ExitStack() as stack:
        guard = stack.enter_context((prefix / ".deploy.lock").open("a+"))
        fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if current.exists() or current.is_symlink():
            if not args.confirm:
                fail("An installation appeared during preparation. Confirm again.")
            require_private(current, regular=True)
            handle = stack.enter_context(current.open("rb"))
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                fail("Bridge is running: finish outstanding work and stop the idle service first.")
        with tempfile.TemporaryDirectory(dir=prefix) as staging:
            staged = Path(staging) / NAME
            shutil.copyfile(candidate, staged)
            if digest(staged) != expected:
                fail("SHA-256 mismatch. No executable replaced.")
            staged.chmod(0o700)
            new_version = version(staged)
            codex = shutil.which("codex")
            if not codex:
                fail("Add the intended Codex CLI to PATH before installation.")
            cli = subprocess.run([codex, "--version"], check=True, timeout=10, capture_output=True, text=True)
            print("Codex:", cli.stdout.strip().splitlines()[0])
            if current.exists():
                snapshot = prefix / datetime.datetime.now(datetime.timezone.utc).strftime("snapshot-%Y%m%d%H%M%S%f")
                snapshot.mkdir(mode=0o700)
                shutil.copyfile(current, snapshot / NAME)
                (snapshot / NAME).chmod(0o700)
                (snapshot / "sha256").write_text(digest(snapshot / NAME))
                backup_configs(snapshot)
                print("Rollback snapshot:", snapshot.name)
            with staged.open("rb") as f:
                os.fsync(f.fileno())
            os.replace(staged, current)
            print("Installed:", new_version, "at", current)
            print("Start manually. Existing settings and session history have not been overwritten.")


if __name__ == "__main__":
    try:
        run()
    except (OSError, subprocess.SubprocessError) as exc:
        fail(f"Installation failed: {exc}")
