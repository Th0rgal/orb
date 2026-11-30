#!/usr/bin/env python3
"""Two approved fixture leases, one real worker broker and a disposable WG peer."""
import base64
import hashlib
import http.server
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import uuid


def run(*args, data=None):
    return subprocess.run(args, input=data, check=True, text=True,
                          stdout=subprocess.PIPE).stdout.strip()


def keypair():
    private = run("wg", "genkey")
    return private, run("wg", "pubkey", data=private)


def call(path, payload):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(15)
        sock.connect(str(path))
        sock.sendall(json.dumps(payload).encode() + b"\n")
        sock.shutdown(socket.SHUT_WR)
        return json.load(sock.makefile("rb"))


def main(binary):
    # Fail before changing any networking if accidentally run on a live host.
    interfaces = json.loads(run("ip", "-j", "link", "show"))
    if [row["ifname"] for row in interfaces] != ["lo"] or os.readlink(
            "/proc/self/ns/net") == os.readlink("/proc/1/ns/net"):
        raise SystemExit("Run inside a new empty network namespace")
    run("ip", "link", "set", "lo", "up")
    binary = str(Path(binary).resolve())
    leases = {}

    class Core(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            lease = leases.get(req["request_id"])
            allowed = (self.path == "/api/mac-tether/verify-lease" and lease and
                       req["mission_id"] == lease["mission_id"] and
                       req["lease_token"] == lease["lease_token"])
            reply = json.dumps({"allowed": bool(allowed), "bunker_state": 0,
                                "tether": lease if allowed else {}}).encode()
            self.send_response(200 if allowed else 403)
            self.send_header("Content-Length", str(len(reply)))
            self.end_headers()
            self.wfile.write(reply)

    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Core) as core, \
            tempfile.TemporaryDirectory() as temp:
        threading.Thread(target=core.serve_forever, daemon=True).start()
        work = Path(temp)
        sock = work / "privd.sock"
        env = dict(PATH=os.environ["PATH"], HOME=str(work), ORB_MAC_TETHER_RUN_DIR=str(work / "journal"),
                   ORB_PRIVD_AUDIT_LOG=str(work / "audit"), ORB_NODE_NAME="fixture",
                   ORB_CORE_API_URL=f"http://127.0.0.1:{core.server_port}")

        def start():
            p = subprocess.Popen([binary, "--socket", str(sock)], env=env)
            for _ in range(200):
                if p.poll() is not None:
                    raise RuntimeError("broker exited")
                try:
                    if call(sock, {"action": "ping"}).get("ok"):
                        return p
                except OSError:
                    time.sleep(.05)
            p.kill()
            p.wait()
            raise RuntimeError("broker startup timeout")

        with subprocess.Popen(["unshare", "--net", "sleep", "120"]) as laptop:
            broker = None
            try:
                for _ in range(200):
                    if os.readlink(f"/proc/{laptop.pid}/ns/net") != os.readlink("/proc/self/ns/net"):
                        break
                    time.sleep(.01)
                else:
                    raise RuntimeError("laptop namespace did not start")
                peer = ["nsenter", "-n", "-t", str(laptop.pid)]
                # WireGuard's UDP socket remains in its birth namespace after
                # moving the link, so all test handshakes stay on test loopback.
                try:
                    run("ip", "link", "add", "hub", "type", "wireguard")
                except subprocess.CalledProcessError:
                    # A kernel without the WireGuard link type cannot exercise the routes at
                    # all. CI opts into a visible skip; anywhere else this is a failure.
                    if os.environ.get("ORB_TETHER_TEST_ALLOW_SKIP") == "1":
                        print("SKIP kernel has no WireGuard link type; lease routing not exercised")
                        return
                    raise
                run("ip", "link", "set", "hub", "netns", str(laptop.pid))
                hubkey, hubpub = keypair()
                hk = work / "hub.key"
                hk.write_text(hubkey)
                run(*peer, "wg", "set", "hub", "listen-port", "31991", "private-key", str(hk))
                run(*peer, "ip", "addr", "add", "10.88.200.1/24", "dev", "hub")
                run(*peer, "ip", "link", "set", "hub", "up")
                broker = start()

                def lease(host, ttl=300):
                    ident = str(uuid.uuid4())
                    key, pub = keypair()
                    psk = base64.b64encode(os.urandom(32)).decode()
                    ip = f"10.88.200.{host}"
                    leases[ident] = dict(id=ident, mission_id=str(uuid.uuid4()),
                        overlay_ip=ip, mac_wg_pubkey=hubpub, agent_wg_pubkey=pub,
                        effective_scope="sandbox_ssh", expires_at=int(time.time()) + ttl,
                        mac_direct_endpoint="127.0.0.1:31991", lease_token="tether1." + ident)
                    pf = work / "peer.psk"
                    pf.write_text(psk)
                    run(*peer, "wg", "set", "hub", "peer", pub, "preshared-key", str(pf),
                        "allowed-ips", ip + "/32")
                    up = dict(action="mac_tether_up_v2", request_id=ident,
                              mission_id=leases[ident]["mission_id"], lease_token="tether1." + ident,
                              wg_private_key=key, psk_b64=psk)
                    proof = hashlib.sha256(f"orb-tether-release-v2:{ident}:{key}".encode()).hexdigest()
                    return up, dict(action="mac_tether_down_v2", request_id=ident, release_proof=proof)

                def activate(req):
                    result = call(sock, req)
                    assert result.get("ok"), result.get("stderr")
                    return result["interface"]

                def reachable(ip, iface):
                    route = json.loads(run("ip", "-j", "route", "get", "10.88.200.1", "from", ip))[0]
                    assert route["dev"] == iface
                    run("ping", "-q", "-c1", "-W3", "-I", ip, "10.88.200.1")
                    run(*peer, "ping", "-q", "-c1", "-W3", ip)

                # A legacy lease keeps its original main-table route throughout rollout.
                run("ip", "link", "add", "wg-macmesh0", "type", "wireguard")
                run("ip", "addr", "add", "10.88.200.10/32", "dev", "wg-macmesh0")
                run("ip", "link", "set", "wg-macmesh0", "up")
                run("ip", "route", "add", "10.88.200.1/32", "dev", "wg-macmesh0")
                a, stop_a = lease(11)
                b, stop_b = lease(12)
                alink, blink = activate(a), activate(b)
                assert alink != blink and activate(a) == alink
                reachable("10.88.200.11", alink)
                reachable("10.88.200.12", blink)
                assert not call(sock, dict(stop_b, release_proof=stop_a["release_proof"]))["ok"]
                assert call(sock, stop_a)["ok"]
                c, _ = lease(11, ttl=15)
                clink = activate(c)
                assert call(sock, stop_a)["ok"]
                reachable("10.88.200.11", clink)
                reachable("10.88.200.12", blink)
                broker.terminate()
                broker.wait()
                broker = start()
                deadline = time.monotonic() + 22
                while time.monotonic() < deadline:
                    if not any(row["ifname"] == clink for row in json.loads(run("ip", "-j", "link"))):
                        break
                    time.sleep(.2)
                else:
                    raise RuntimeError("restart did not expire the original journaled lease")
                reachable("10.88.200.12", blink)
                assert call(sock, stop_b)["ok"]
                assert run("ip", "-4", "rule", "show", "priority", "18200") == ""
                assert json.loads(run("ip", "-j", "route", "get", "10.88.200.1"))[0]["dev"] == "wg-macmesh0"
                assert not call(sock, dict(b, action="mac_tether_up"))["ok"]
            finally:
                if broker is not None:
                    broker.terminate()
                    broker.wait()
                laptop.terminate()
                core.shutdown()
    print("PASS two lease routes in both directions, bound release, address reuse and broker restart")


if __name__ == "__main__":
    main(sys.argv[1])
