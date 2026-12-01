"""Replay the 1 Dec 2026 routed Antigravity reconnect of a turned-off account against Core.

Order of events seen on prod: the callback is accepted (200), the sidecar adopts the
credential into the account's own file and keeps it disabled, the user clicks Submit a
second time (409: callback already consumed), and Core polls the sidecar's status.
Core must finish the sign-in, keep the account turned off, say so, and stop polling.
A sidecar that cannot confirm the credential ends the session once, as a stored failure.
"""
from contextlib import ExitStack, closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import secrets
import socket
import sqlite3
import sys
import tempfile
import threading
import time
from urllib.parse import urlsplit
from uuid import uuid4

from test_native_owner_core import core, request

CALLS = "/api/ai/providers/cli-proxy-login"
NAME = "antigravity-turned-off@fixture.invalid.json"
EMAIL = "turned-off@fixture.invalid"


def replay(binary):
    seen = []
    sidecar_state = {"callbacks": 0, "adopt_as": NAME}
    directory_box = {}

    class Sidecar(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def respond(self):
            size = int(self.headers.get("Content-Length", 0))
            body = json.loads(self.rfile.read(size)) if size else None
            seen.append((self.command, self.path, body))
            path = urlsplit(self.path).path
            code, result = 200, {"status": "ok"}
            if path == "/v8/management/oauth/auth-url":
                result = dict(url="https://fixture.invalid/consent", state="state-" + body["name"],
                              target_auth_id=body["name"])
            elif path == "/v8/management/oauth/callback":
                sidecar_state["callbacks"] += 1
                if sidecar_state["callbacks"] > 1:
                    code, result = 409, {"error": "callback already received"}
                else:
                    # The sidecar exchanges the code and rewrites the target file; it keeps
                    # the account's `disabled` flag and routing restriction as they were.
                    target = directory_box["dir"] / NAME
                    saved = json.loads(target.read_text())
                    target.write_text(json.dumps({**saved, "access_token": "fixture-after"}))
            elif path == "/v8/management/oauth/status":
                if sidecar_state["callbacks"] == 0:
                    result = {"status": "wait"}
                else:
                    result = dict(status="ok", auth_id=sidecar_state["adopt_as"], adopted=True)
            elif path == "/v0/management/auth-files/status" and body:
                target = directory_box["dir"] / body["name"]
                if target.exists():
                    target.write_text(json.dumps({**json.loads(target.read_text()), "disabled": body["disabled"]}))
            wire = json.dumps(result).encode()
            self.send_response(code)
            self.send_header("Content-Length", str(len(wire)))
            self.end_headers()
            self.wfile.write(wire)

        do_GET = do_POST = do_DELETE = do_PATCH = respond

    with tempfile.TemporaryDirectory() as temp, ExitStack() as stack:
        sidecar = stack.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), Sidecar))
        thread = threading.Thread(target=sidecar.serve_forever)
        thread.start()
        stack.callback(thread.join)
        stack.callback(sidecar.shutdown)
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        directory = Path(temp) / "auth"
        directory.mkdir()
        directory_box["dir"] = directory
        (directory / NAME).write_text(json.dumps(dict(
            type="antigravity", access_token="fixture-before", email=EMAIL, disabled=True,
            excluded_models=["*"])))
        password = secrets.token_hex(24)
        env = dict(PATH=os.defpath, HOME=temp, WORKING_DIR=temp, PORT=str(port), HOST="127.0.0.1",
                   DEV_MODE="false", JWT_SECRET=secrets.token_hex(32), DASHBOARD_PASSWORD=password,
                   CLI_PROXY_AUTH_DIR=str(directory), CLI_PROXY_MANAGEMENT_KEY="fixture-only",
                   CLAUDE_CODE_PROXY_BASE_URL=f"http://127.0.0.1:{sidecar.server_port}")
        account = str(uuid4())
        state_dir = Path(temp) / ".sandboxed-sh"
        with core(binary, env):
            code, raw = request(port, "", "POST", "/api/auth/login", dict(username="admin", password=password))
            assert code == 200, code
            token = json.loads(raw)["token"]
            with closing(sqlite3.connect(state_dir / "missions.db")) as db:
                db.execute(
                    "INSERT INTO ai_providers(id,provider_type,name,enabled,api_key,cli_proxy_auth_file,account_email) "
                    "VALUES(?,'antigravity','Antigravity (turned off)',0,'cli-proxy-managed',?,?)",
                    (account, NAME, EMAIL))
                db.execute("INSERT INTO account_vpn_routes(account_id,country,generation) VALUES(?,'',3)", (account,))
                db.commit()

                def start():
                    code, raw = request(port, token, "POST", CALLS, dict(provider="antigravity", provider_id=account))
                    assert code == 200, (code, raw)
                    return json.loads(raw)["session_id"]

                def poll(sid):
                    code, raw = request(port, token, "GET", f"{CALLS}/{sid}")
                    assert code == 200, (code, raw)
                    return json.loads(raw)

                def callback(sid, state):
                    url = f"http://localhost:51121/oauth-callback?state={state}&code=fixture-code"
                    code, raw = request(port, token, "POST", f"{CALLS}/{sid}/callback", dict(url=url))
                    assert code == 200, (code, raw)
                    return json.loads(raw)

                def status_calls():
                    return sum(1 for _, p, _ in seen if p.startswith("/v8/management/oauth/status"))

                sid = start()
                assert ("POST", "/v8/management/oauth/auth-url",
                        {"provider": "antigravity", "name": NAME}) in seen, seen
                assert poll(sid)["status"] == "pending"

                first = callback(sid, "state-" + NAME)
                assert first["status"] == "completing", first
                # Second click on Submit: the sidecar answers 409 because it already has the code.
                again = callback(sid, "state-" + NAME)
                assert again["status"] == "completing" and "already submitted" in again["message"], again
                assert ("POST", "/v8/management/oauth/callback") in [(m, p) for m, p, _ in seen[-1:]], seen[-1:]

                done = poll(sid)
                assert done["status"] == "completed", done
                assert "turned off" in (done["message"] or ""), done
                # Terminal: later polls and duplicate callbacks neither reopen it nor ask the sidecar.
                calls = status_calls()
                assert poll(sid) == done
                assert callback(sid, "state-" + NAME)["status"] == "completed"
                assert status_calls() == calls, "polling a completed session must not reach the sidecar"
                assert db.execute("SELECT enabled FROM ai_providers WHERE id=?", (account,)).fetchone() == (0,)
                assert db.execute("SELECT count(*) FROM provider_audit_log WHERE action='login_complete' AND provider_id=?",
                                  (account,)).fetchone() == (1,)
                assert json.loads((directory / NAME).read_text())["disabled"] is True

                # A sidecar that reports a different credential fails the session once and for all.
                sidecar_state.update(callbacks=0, adopt_as="someone-else.json")
                sid = start()
                assert callback(sid, "state-" + NAME)["status"] == "completing"
                failed = poll(sid)
                assert failed["status"] == "failed" and "could not confirm" in failed["message"], failed
                calls = status_calls()
                assert poll(sid) == failed
                assert status_calls() == calls, "a stored failure must stop polling the sidecar"

                # Turning a never-probed account on must put it in the bulk usage snapshot by
                # itself: clients read the cached snapshot and need not probe Antigravity rows.
                other_name, other = "antigravity-second@fixture.invalid.json", str(uuid4())
                (directory / other_name).write_text(json.dumps(dict(
                    type="antigravity", access_token="fixture-second", email="second@fixture.invalid", disabled=True)))
                db.execute(
                    "INSERT INTO ai_providers(id,provider_type,name,enabled,api_key,cli_proxy_auth_file,account_email) "
                    "VALUES(?,'antigravity','Antigravity (second)',0,'cli-proxy-managed',?,'second@fixture.invalid')",
                    (other, other_name))
                db.commit()

                def cached_entries():
                    code, raw = request(port, token, "GET", "/api/ai/providers/usage?cached_only=true")
                    assert code == 200, (code, raw)
                    return json.loads(raw)["entries"]

                assert other not in cached_entries()
                code, raw = request(port, token, "PUT", f"/api/ai/providers/{other}", dict(enabled=True))
                assert code == 200, (code, raw)
                for _ in range(300):
                    if other in cached_entries():
                        break
                    time.sleep(.1)
                else:
                    raise AssertionError("enabling the account did not probe its usage")
                print("Routed reconnect of a turned-off account completed; duplicate callback 409 kept it in progress; enabling probed usage; "
                      "terminal states stored.")


if __name__ == "__main__":
    replay(str(Path(sys.argv[1]).resolve()))
