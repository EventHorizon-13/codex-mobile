#!/usr/bin/env python3
"""Local-only binary smoke check. Requires Python 3.11+ and websockets 15+."""
import asyncio
import base64
import subprocess
import hashlib
import json
import os
from pathlib import Path
import secrets
import socket
import sys
import tempfile


def fake_app_server():
    # Commands and events are synthetic. No model, tool or network access.
    def send(obj):
        print(json.dumps(obj), flush=True)

    assert "CODEX_MOBILE_CHAT_CONFIG" not in os.environ
    assert "CODEX_MOBILE_LOCAL_TOKEN" in os.environ
    assert not any("dummy-provider-token" in arg for arg in sys.argv)
    for line in sys.stdin:
        message = json.loads(line)
        method = message.get("method", "")
        assert not method.startswith("mobile/")
        if method == "initialize":
            send({"id": message["id"], "result": {"userAgent": f"mock-{os.getpid()}"}})
        elif method == "turn/start":
            turn = {"id": "t", "status": "inProgress"}
            send({"id": message["id"], "result": {"turn": turn}})
            send({"method": "turn/started", "params": {"threadId": "a", "turn": turn}})
            send({"id": 800, "method": "item/commandExecution/requestApproval", "params": {}})
        elif message.get("id") == 800:
            assert message["result"]["decision"] == "decline"
            send({"method": "turn/completed", "params": {"turn": {"id": "t", "status": "completed"}}})
        elif method != "initialized":
            send({"id": message["id"], "error": {"code": -32601, "message": "unsupported"}})


async def smoke(binary):
    from websockets.asyncio.client import connect
    from websockets.exceptions import InvalidStatus

    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        owner = secrets.token_hex(32)
        project = root / "project"
        project.mkdir()
        subprocess.run(["git", "init", "-q", str(project)], check=True)
        (project / "sample.txt").write_text("fixture")
        credentials = root / "owner.sha256"
        credentials.write_text("sha256:" + hashlib.sha256(owner.encode()).hexdigest())
        credentials.chmod(0o600)
        (root / "devices").mkdir(mode=0o700)
        # Never promote pre-upgrade, delegated device tokens to owner credentials.
        old = secrets.token_hex(32)
        old_hash = hashlib.sha256(old.encode()).hexdigest()
        old_id = old_hash[:24]
        old_record = root / "devices" / f"{old_id}.json"
        old_record.write_text(json.dumps(dict(id=old_id, name="Pre-upgrade", createdAt=1, hash=old_hash)))
        old_record.chmod(0o600)
        config = root / "chat.json"
        config.write_text(json.dumps({"models": ["fixture"], "api_key": "dummy-provider-token",
                                      "endpoint": "https://example.invalid/v1/chat/completions"}))
        config.chmod(0o600)
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        env = dict(PATH=os.environ["PATH"], HOME=directory, CODEX_HOME=directory,
                   CODEX_MOBILE_CHAT_CONFIG=str(config), CODEX_MOBILE_DEVICE_DIR=str(root / "devices"),
                   CODEX_MOBILE_SETTINGS="1", CODEX_MOBILE_SETTINGS_WRITE="1",
                   CODEX_MOBILE_WORKSPACE=str(project), CODEX_MOBILE_ATTACHMENTS="1", CODEX_MOBILE_IDLE_SECONDS="1")
        proc = await asyncio.create_subprocess_exec(binary, str(credentials), str(port),
                                                    str(Path(__file__).resolve()), cwd=root,
                                                    stderr=asyncio.subprocess.PIPE, env=env)
        try:
            assert b"listening" in await proc.stderr.readline()

            def sample(stage, mock_pid=None):
                if not sys.platform.startswith("linux") or not os.environ.get("CM_MEASURE"):
                    return
                def rss(pid):
                    fields = (Path("/proc") / str(pid) / "status").read_text().splitlines()
                    return int(next(line for line in fields if line.startswith("VmRSS:")).split()[1])
                own = rss(proc.pid)
                child = rss(mock_pid) if mock_pid and (Path("/proc") / mock_pid).exists() else 0
                print(f"{stage}: bridge={own} KiB, bridge+mock={own+child} KiB")
            sample("startup")

            def session(token):
                return connect(f"ws://127.0.0.1:{port}/codex", additional_headers={
                    "Authorization": "Bearer " + token}, proxy=None, open_timeout=3)

            async def rpc(ws, method, **values):
                await ws.send(json.dumps({"method": method, "params": values, "id": "1"}))
                reply = json.loads(await ws.recv())
                assert reply["id"] == "1"
                return reply

            async def init(ws):
                response = await rpc(ws, "initialize")
                await ws.send(json.dumps({"method": "initialized"}))
                return response["result"]["userAgent"]

            for rejected in (old, secrets.token_hex(32)):
                try:
                    async with session(rejected):
                        raise AssertionError("non-owner token accepted")
                except InvalidStatus as exc:
                    assert exc.response.status_code == 401
            async with session(owner) as ws:
                assert "error" in await rpc(ws, "mobile/capabilities")
                original = await init(ws)
                caps = (await rpc(ws, "mobile/capabilities"))["result"]
                assert caps["ownerOnly"] is True and caps["accounts"] is False
                assert caps["devices"] and caps["chatModels"] == ["fixture"]
                assert caps["workspace"] and not caps["gitWrite"]
                assert caps["attachments"] is True
                blob = bytes(range(256)) * 1025
                digest = hashlib.sha256(blob).hexdigest()
                handle = (await rpc(ws, "mobile/attachments/begin", name="预算.xlsx",
                                    size=len(blob), sha256=digest))["result"]
                for offset in range(0, len(blob), handle["chunkSize"]):
                    block = blob[offset:offset + handle["chunkSize"]]
                    ack = await rpc(ws, "mobile/attachments/chunk", id=handle["id"], offset=offset,
                                    data=base64.b64encode(block).decode())
                    assert ack["result"]["offset"] == offset + len(block)
                finish = (await rpc(ws, "mobile/attachments/finish", id=handle["id"]))["result"]
                saved = Path(finish["path"])
                assert saved.parent == project / ".codex-mobile-attachments"
                assert saved.read_bytes() == blob and finish["sha256"] == digest
                assert "error" in await rpc(ws, "mobile/attachments/finish", id=handle["id"])
                files = await rpc(ws, "mobile/files/list", cwd=str(project))
                assert files["result"]["entries"][0]["fileName"] == "sample.txt"
                assert "error" in await rpc(ws, "mobile/files/read", cwd=str(root), path="chat.json")
                git = await rpc(ws, "mobile/git/status", cwd=str(project))
                assert git["result"]["untracked"][0]["path"] == "sample.txt"
                assert "error" in await rpc(ws, "mobile/git/stage", cwd=str(project), path="sample.txt")
                if sys.platform.startswith("linux"):
                    assert caps["settingsWrite"]
                    target = dict(file="config.toml", scope="global")
                    revision = (await rpc(ws, "mobile/config/read", **target))["result"]["revision"]
                    for value in ("first", "second"):
                        result = await rpc(ws, "mobile/config/write", **target,
                                           revision=revision, content=f"model = '{value}'", confirmed=True)
                        revision = result["result"]["revision"]
                    result = await rpc(ws, "mobile/config/restore", **target, revision=revision, confirmed=True)
                    assert "first" in result["result"]["content"]
                    skill = await rpc(ws, "mobile/skills/install", name="fixture", confirmed=True,
                                      content="---\nname: fixture\ndescription: Demo\n---\nExample")
                    result = await rpc(ws, "mobile/skills/uninstall", name="fixture", confirmed=True,
                                       revision=skill["result"]["revision"])
                    assert "result" in result
                assert "error" in await rpc(ws, "mobile/devices/create", name="Old client", confirmed=True)
                assert (await rpc(ws, "mobile/devices/revoke", id=old_id, confirmed=True))["result"]["revoked"]
                device = (await rpc(ws, "mobile/devices/create", name="Test phone", confirmed=True, ownerAccess=True))["result"]
                assert (await rpc(ws, "turn/start"))["result"]["turn"]["id"] == "t"
                assert json.loads(await ws.recv())["method"] == "turn/started"
                assert json.loads(await ws.recv())["id"] == 800
            await asyncio.sleep(1.3)
            sample("detached approval pending", original.split("-")[1])
            async with session(device["token"]) as ws:
                assert await init(ws) == original
                assert json.loads(await ws.recv())["id"] == 800
                assert (await rpc(ws, "mobile/capabilities"))["result"] == caps
                devices = (await rpc(ws, "mobile/devices/list"))["result"]["devices"]
                assert len(devices) == 1 and devices[0]["current"] and devices[0]["id"] == device["id"]
                assert "error" in await rpc(ws, "mobile/devices/revoke", id=device["id"], confirmed=True)
                if sys.platform.startswith("linux"):
                    assert "result" in await rpc(ws, "mobile/config/read", file="config.toml", scope="global")
                await ws.send(json.dumps({"id": 800, "result": {"decision": "decline"}}))
                assert json.loads(await ws.recv())["method"] == "turn/completed"
            await asyncio.sleep(1.4)
            sample("idle child reclaimed", original.split("-")[1])
            async with session(owner) as ws:
                assert await init(ws) != original
                result = await rpc(ws, "mobile/devices/revoke", **{"id": device["id"], "confirmed": True})
                assert result["result"]["revoked"]
            try:
                async with session(device["token"]):
                    raise AssertionError("revoked token accepted")
            except InvalidStatus as exc:
                assert exc.response.status_code == 401
        finally:
            if proc.returncode is None:
                proc.terminate()
            logs = (await proc.communicate())[1]
            assert owner.encode() not in logs and b"dummy-provider-token" not in logs
            if "device" in locals():
                assert device["token"].encode() not in logs
        print("PASS: authenticated WebSocket, local RPC, scoped project files/Git, settings/skills (Linux), device lifecycle, live approval recovery and idle recycle")


if __name__ == "__main__":
    if sys.argv[1] == "app-server":
        fake_app_server()
    else:
        async def check():
            await asyncio.wait_for(smoke(str(Path(sys.argv[1]).resolve())), timeout=20)
        asyncio.run(check())
