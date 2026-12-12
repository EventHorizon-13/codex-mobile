#!/usr/bin/python3 -I
"""Private stdio fixture plus non-root client for account_uids.sh; no real Codex."""
import base64
import http.client
import json
import os
from pathlib import Path
import sys
import time

ROOT = Path("/tmp/cm-uid-check")
HOST = "127.0.0.1"
PORT = 45162


def require(condition, label):
    if not condition:
        raise RuntimeError(label)


def mock():
    home = Path(os.environ["HOME"])
    identity = home.name
    require(identity in ("alice", "bob") and home == ROOT / identity, "wrong test home")
    require(Path.cwd() == home / "project", "wrong worker cwd")
    require(Path(os.environ["CODEX_HOME"]) == home / "codex", "wrong history root")
    require(os.geteuid() == home.stat().st_uid != 0, "wrong child identity")
    require((home / "codex/.mobile-identity").is_file(), "worker was not bound")
    # Store real per-UID fixture histories outside the file browsing root.
    local = home / "codex" / "synthetic-thread"
    local.write_text("only-" + identity)
    for raw in sys.stdin:
        frame = json.loads(raw)
        method = frame.get("method")
        if method == "initialized":
            continue
        response = {"id": frame["id"]}
        if method == "initialize":
            result = {"userAgent": "fixture", "testUid": os.geteuid(), "home": str(home)}
        elif method == "thread/list":
            require(frame["params"]["cwd"] == str(home / "project"), "workspace not pinned")
            result = {"data": [{"id": identity, "cwd": str(Path.cwd()), "preview": local.read_text()},
                               {"id": "elsewhere", "cwd": str(home / "other"), "preview": "out of scope"}]}
        elif method == "thread/read":
            target = frame["params"]["threadId"]
            if target == "elsewhere":
                # Same UID, wrong project. A missing cwd check must not leak it
                # or forward a resume carrying a replacement in-scope cwd.
                response["result"] = {"thread": {"id": target, "cwd": str(home / "other"),
                                                 "preview": "out of scope"}}
                print(json.dumps(response), flush=True)
                continue
            require(target in ("alice", "bob"), "bad synthetic thread")
            # No mock authorization shortcut: an attempted cross-read must
            # actually reach the kernel and fail with PermissionError.
            try:
                text = (ROOT / target / "codex" / "synthetic-thread").read_text()
            except PermissionError:
                response["error"] = {"code": -32099, "message": "fixture_os_denied"}
            else:
                result = {"thread": {"id": target, "cwd": str(Path.cwd()), "preview": text}}
        elif method in ("thread/resume", "thread/turns/list"):
            require(frame["params"]["threadId"] == identity, "out-of-scope operation reached Codex")
            if method == "thread/resume":
                require(identity == "alice" and frame["params"]["cwd"] == str(Path.cwd()),
                        "invalid resume")
                result = {"thread": {"id": identity, "cwd": str(Path.cwd()), "preview": local.read_text()}}
            else:
                result = {"data": [{"id": "turn-" + identity}]}
        else:
            raise RuntimeError("unexpected method reached the synthetic Codex process")
        if "error" not in response:
            response["result"] = result
        print(json.dumps(response), flush=True)


def account(operation, body=None, token=None, expected=200):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    for attempt in range(50):
        connection = http.client.HTTPConnection(HOST, PORT, timeout=4)
        try:
            connection.connect()
        except ConnectionRefusedError:
            if operation != "login" or attempt == 49:
                raise
            time.sleep(0.05)
            continue
        try:
            connection.request("POST", "/account/" + operation, json.dumps(body or {}), headers)
            response = connection.getresponse()
            require(response.status == expected, "unexpected status on " + operation)
            require(response.getheader("Cache-Control") == "no-store", "cacheable credential reply")
            return json.loads(response.read(8192))
        finally:
            connection.close()
    raise RuntimeError("account broker not ready")


def call(ws, method, **params):
    ws.send(json.dumps({"id": 8, "method": method, "params": params}))
    response = json.loads(ws.recv(timeout=4))
    require(response.get("id") == 8, "wrong routed response ID")
    return response


def check():
    from websockets.exceptions import ConnectionClosed, InvalidStatus
    from websockets.sync.client import connect

    identities = {"alice": int(sys.argv[2]), "bob": int(sys.argv[3])}
    require(os.getuid() not in (0, *identities.values()), "client must not be a worker")
    require(identities["alice"] != identities["bob"], "shared test UID")
    logins = {}
    for name in identities:
        login = account("login", {"username": name, "password": "ci-example-only-" + name,
                                  "deviceName": "fixture-phone"})
        require(login["username"] == name, "wrong identity")
        require(login["workspace"] == str(ROOT / name / "project"), "wrong account workspace")
        logins[name] = login
    require(logins["alice"]["accountId"] != logins["bob"]["accountId"], "shared account")
    require(logins["bob"]["group"] == "viewer", "unexpected default permissions")

    def session(name):
        return connect(f"ws://{HOST}:{PORT}/codex", proxy=None, open_timeout=4, close_timeout=2,
                       additional_headers={"Authorization": "Bearer " + logins[name]["token"]})

    with session("alice") as alice, session("bob") as bob:
        sockets = {"alice": alice, "bob": bob}
        for name, ws in sockets.items():
            hello = call(ws, "initialize")["result"]
            require(hello["testUid"] == identities[name], "Codex child ran under the wrong UID")
            require(hello["home"] == str(ROOT / name), "mixed HOME")
            ws.send(json.dumps({"method": "initialized", "params": {}}))
            caps = call(ws, "mobile/capabilities")["result"]
            require(caps["accounts"] and caps["accountId"] == logins[name]["accountId"],
                    "gateway context mismatched worker")
            own = call(ws, "thread/list")["result"]["data"]
            require(own == [{"id": name, "cwd": logins[name]["workspace"], "preview": "only-" + name}], "mixed session list")
            entry = call(ws, "thread/read", threadId=name)["result"]["thread"]
            require(entry == own[0], "cannot read own history")
            page = call(ws, "thread/turns/list", threadId=name, itemsView="full")
            require(page["result"]["data"] == [{"id": "turn-" + name}], "wrong turn history")
            for method in ("thread/read", "thread/turns/list", "thread/resume"):
                denied = call(ws, method, threadId="elsewhere")
                require(denied["error"]["message"] == "forbidden", "same UID, wrong cwd accepted")
            if name == "alice":
                reopened = call(ws, "thread/resume", threadId=name, excludeTurns=True)
                require(reopened["result"]["thread"] == own[0], "cannot resume own thread")
            read = call(ws, "mobile/files/read", cwd=logins[name]["workspace"], path="note")
            content = base64.b64decode(read["result"]["dataBase64"]).decode().strip()
            require(content == "fixture-" + name, "wrong own file")
        for name, target in [("alice", "bob"), ("bob", "alice")]:
            ws = sockets[name]
            denied = call(ws, "thread/read", threadId=target)
            require(denied["error"]["code"] == -32099 and "fixture_os_denied" not in str(denied), "kernel did not isolate users")
            out_of_scope = call(ws, "mobile/files/read", cwd=logins[target]["workspace"], path="note")
            require(out_of_scope["error"]["message"] == "forbidden", "wrong workspace accepted")
        require(call(bob, "thread/start")["error"]["message"] == "forbidden", "viewer could write")
        first = logins["alice"]
        second = logins["bob"]
        account("revoke", {"id": first["deviceId"], "confirmed": True}, second["token"], 403)
        account("revoke", {"id": first["deviceId"], "confirmed": True}, first["token"])
        try:
            alice.recv(timeout=5)
        except ConnectionClosed:
            pass
        else:
            raise RuntimeError("live session survived device revocation")
        account("me", {}, first["token"], 401)
        try:
            with session("alice"):
                raise RuntimeError("revoked socket was accepted")
        except InvalidStatus as error:
            require(error.response.status_code == 401, "unexpected reconnect rejection")
        require(account("me", {}, second["token"])["username"] == "bob", "wrong device was revoked")
        require(call(bob, "thread/read", threadId="bob")["result"]["thread"]["preview"] == "only-bob",
                "unrelated live worker was interrupted")
    print("PASS: real UID separation, private histories, file authorization and live device revocation")


if __name__ == "__main__":
    require(os.geteuid() != 0, "refusing a privileged mock or client")
    if sys.argv[1] == "app-server":
        mock()
    elif sys.argv[1] == "check":
        check()
    else:
        raise SystemExit("CI harness only")
