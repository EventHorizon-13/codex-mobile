#!/usr/bin/env python3
"""Validate deployment safety against a temporary installation and dummy CLI."""
import hashlib
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import tempfile

tool = Path(__file__).resolve().parents[2] / "install.py"
binary = Path(sys.argv[1]).resolve()
digest = hashlib.sha256(binary.read_bytes()).hexdigest()
with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    bin_dir = root / "install"
    installed = bin_dir / "codex-mobile-server"
    cli = root / "codex"
    cli.write_text("#!/bin/sh\necho 'codex-cli fixture'\n")
    cli.chmod(0o700)
    config = root / "config.toml"
    config.write_text("model = 'fixture'")
    environment = {"HOME": work, "CODEX_HOME": work, "PATH": work + os.pathsep + os.environ["PATH"]}

    def execute(*args, success=True):
        result = subprocess.run([sys.executable, str(tool), "--prefix", str(bin_dir), *map(str, args)],
                                capture_output=True, env=environment, text=True, timeout=20)
        assert (result.returncode == 0) == success, result.stderr
        return result

    assert "mismatch" in execute("install", binary, "0" * 64, success=False).stderr
    assert not installed.exists()
    execute("install", binary, digest)
    assert digest in execute("status").stdout
    assert "--confirm" in execute("install", binary, digest, success=False).stderr
    token = root / "token"
    token.write_text(secrets.token_hex(32))
    token.chmod(0o600)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    proc = subprocess.Popen([str(installed), str(token), str(port)], env=environment, stderr=subprocess.PIPE)
    try:
        assert b"listening" in proc.stderr.readline()
        assert "running" in execute("install", binary, digest, "--confirm", success=False).stderr
    finally:
        proc.terminate()
        proc.wait(timeout=8)
    execute("install", binary, digest, "--confirm")
    snapshot = next(bin_dir.glob("snapshot-*"))
    assert (snapshot / "config.toml").read_text() == config.read_text()
    config.write_text("model = 'newer'")
    execute("rollback", snapshot.name, "--confirm")
    assert config.read_text() == "model = 'newer'"
    assert digest in execute("status").stdout
    print("PASS: digest, explicit update, active lock, config snapshot, rollback without config loss")
