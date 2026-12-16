#!/usr/bin/env python3
"""Exercise opt-in subnet routing through real Linux TUN and nftables namespaces."""
import argparse
import importlib.util
import json
import os
import secrets
import shutil
import subprocess
import sys
from pathlib import Path

import linux_tun_relay as relay_fixture

SUBNET = "192.168.50.0/24"
LAN_IP = "192.168.50.2"
HTTP_PORT = 18090
FIXTURE = importlib.util.spec_from_file_location("parallel_netns", Path(__file__).with_name("linux-netns.py"))
lab_module = importlib.util.module_from_spec(FIXTURE)
FIXTURE.loader.exec_module(lab_module)

APP = """
import http.server, sys
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        data = (sys.argv[1] + ' ' + self.client_address[0]).encode()
        self.send_response(200)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)
http.server.HTTPServer(('192.168.50.2', 18090), Handler).serve_forever()
"""

def attach_private_host(lab):
    """The NAS has neither an overlay device nor a return route to it."""
    run = lab_module.run
    name = lab.ns("lan")
    run(["ip", "netns", "add", name])
    lab.namespaces.append(name)
    left, right = lab.prefix + "l", lab.prefix + "r"
    run(["ip", "link", "add", left, "type", "veth", "peer", "name", right])
    lab.links += [left, right]
    run(["ip", "link", "set", left, "netns", lab.ns("b")])
    run(["ip", "link", "set", right, "netns", name])
    for ns, original, address in [("b", left, "192.168.50.1/24"), ("lan", right, f"{LAN_IP}/24")]:
        lab.cmd(ns, ["ip", "link", "set", "lo", "up"])
        lab.cmd(ns, ["ip", "link", "set", original, "name", "lan0"])
        lab.cmd(ns, ["ip", "addr", "add", address, "dev", "lan0"])
        lab.cmd(ns, ["ip", "link", "set", "lan0", "up"])
    lab.cmd("b", ["sysctl", "-qw", "net.ipv4.ip_forward=1"])
    marker = secrets.token_hex(16)
    lab.spawn("lan", "private-host", [sys.executable, "-c", APP, marker])
    lab.wait("private service", lambda: "ready" if lab.cmd(
        "lan", ["ss", "-Hlnt", f"sport = :{HTTP_PORT}"]).stdout else None, 10)
    return marker

def start_daemon(lab, label, token, role, extra):
    directory = lab.root / label
    directory.mkdir()
    config = directory / "config.json"
    interface = "p2sub" + label
    port = 41001
    command = [
        str(lab.args.daemon), "--config", str(config), "--network", "default",
        "--control", "http://127.0.0.1:18080", "--interface", interface,
        "--diagnostics-bind", f"127.0.0.1:{port}", "--device-name", label,
        "--udp-bind", "0.0.0.0:0", "--stun", "", "--heartbeat-interval", "1",
        "--managed", *extra,
    ]
    lab.cmd(label, [*command, "--init"])
    settings = json.loads(config.read_text())
    settings["network"]["subnet"] = role
    settings["relay"]["allow_insecure_plaintext"] = lab.args.path == "relay"
    with config.open("w") as stream:
        json.dump(settings, stream)
    proc = lab.spawn(label, label, [*command, "--token-stdin"], token=token)
    lab.daemons[label] = dict(process=proc, namespace=label, directory=directory, port=port, instance=1, room={"id": "default"})
    return proc

def subnet_state(lab, label, state):
    status = lab.status(label)
    return status if status.get("subnet_routing", {}).get("state") == state else None

def one_http(lab, label, *, check=True):
    return lab.cmd(label, ["curl", "--noproxy", "*", "--fail", "--silent", "--show-error",
                           "--max-time", "8", f"http://{LAN_IP}:{HTTP_PORT}/"], check=check, timeout=10)

def proves_path(status, gateway, path):
    peer = next((p for p in status.get("peers", []) if p["node_id"] == gateway), {})
    if path == "direct":
        return peer.get("online") is True and peer.get("active_path") == "direct"
    return (peer.get("online") is True and
            (peer.get("current_path_selection") or {}).get("path") == "relay" and
            (peer.get("current_path_selection") or {}).get("reason_code") == "path_direct_disabled")

def exercise(lab):
    info = json.loads(lab_module.run([str(lab.args.daemon), "--build-info"]).stdout)
    if info.get("git_commit") != lab.args.head:
        raise RuntimeError("daemon binary does not match checked-out revision")
    lab.setup()
    marker = attach_private_host(lab)
    if lab.args.path == "relay":
        relay_fixture.start(lab, lab.evidence)
    else:
        lab.spawn("control", "control", [str(lab.args.control)], env={
            "PORT": "8080", "DB_PATH": str(lab.root / "control.db"), "JWT_SECRET": secrets.token_hex(32),
        })
    lab.wait("control", lambda: lab.http("control", "/health"), 20)
    # Keep cleartext credentials on a numeric loopback as required by the client.
    # The fixture forwards only inside the disposable isolated bridge.
    for label in ("a", "b", "c"):
        lab.spawn(label, f"control-loopback-{label}", [
            "socat", "TCP-LISTEN:18080,bind=127.0.0.1,reuseaddr,fork", "TCP:192.0.2.2:8080",
        ])
        lab.wait(f"{label} loopback", lambda label=label: lab.http(label, "/health", port=18080), 10)
    token = {}
    for name in ("owner", "other"):
        token[name] = lab.http("control", "/api/v1/register", method="POST", body={
            "email": name + "@subnet.example", "password": secrets.token_urlsafe(24),
        })["token"]
    flags = ["--relay-only"] if lab.args.path == "relay" else ["--prefer-direct"]
    gateway = start_daemon(lab, "b", token["owner"], {
        "role": "gateway", "prefix": SUBNET, "lan_interface": "lan0",
    }, flags)
    gate = lab.wait("gateway lease and kernel NAT ready", lambda: subnet_state(lab, "b", "active"))
    selected = {"role": "client", "prefix": SUBNET, "gateway_device_id": gate["node_id"]}
    start_daemon(lab, "a", token["owner"], selected, flags)
    start_daemon(lab, "c", token["other"], selected, flags)
    lab.wait("same-account subnet ready", lambda: subnet_state(lab, "a", "active"))
    lab.wait("selected tunnel path", lambda: proves_path(lab.status("a"), gate["node_id"], lab.args.path))
    if one_http(lab, "a").stdout != marker + " 192.168.50.1":
        raise RuntimeError("response did not come from the private host via gateway SNAT")
    lab.wait("other account remains out of the route", lambda: subnet_state(lab, "c", "stale"), 25)
    if one_http(lab, "c", check=False).returncode == 0:
        raise RuntimeError("other account reached the private host")
    lab.cmd("a", ["ip", "link", "add", "overlap0", "type", "dummy"])
    lab.cmd("a", ["ip", "link", "set", "overlap0", "up"])
    lab.cmd("a", ["ip", "addr", "add", "192.168.50.99/24", "dev", "overlap0"])
    lab.wait("local subnet conflict visible", lambda: subnet_state(lab, "a", "conflict"))
    if "dev overlap0" not in lab.cmd("a", ["ip", "route", "get", LAN_IP]).stdout:
        raise RuntimeError("subnet route still overrides newly connected local network")
    lab.cmd("a", ["ip", "link", "delete", "overlap0"])
    lab.wait("route restored without local conflict", lambda: subnet_state(lab, "a", "active"))
    gateway.terminate()
    gateway.wait(timeout=15)
    lab.wait("gateway shutdown retires active selection", lambda: subnet_state(lab, "a", "stale"), 38)
    if one_http(lab, "a", check=False).returncode == 0:
        raise RuntimeError("traffic reached the private host after gateway stopped")
    return {"path": lab.args.path, "snat": True, "cross_account_denied": True,
            "local_route_preserved": True, "gateway_stop_retires_route": True}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("daemon", "control", "relay", "relay-keygen"):
        parser.add_argument("--" + name, type=lambda value: Path(value).resolve(), required=True)
    parser.add_argument("--path", choices=("direct", "relay"), required=True)
    parser.add_argument("--head", required=True)
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    if os.geteuid() != 0 or not Path("/dev/net/tun").exists() or any(
        shutil.which(tool) is None for tool in ("ip", "nft", "curl", "socat", "ss", "sysctl")
    ):
        parser.error("native subnet CI needs root, TUN, and namespace tools")
    args.debug_dir = None
    args.relay_application = "tcp"
    lab = lab_module.Lab(args)
    report = {"source_commit": args.head, "path": args.path, "passed": False}
    try:
        report["checks"] = exercise(lab)
        report["passed"] = True
    except (OSError, RuntimeError, subprocess.SubprocessError, ValueError) as error:
        report["error"] = lab_module.redact_text(str(error))
        report["last_predicate"] = lab.last_predicate
        for file in ("a.console", "b.console", "c.console", "control.console", "relay.console"):
            path = lab.root / file
            if path.is_file():
                print(file, lab_module.redact_text(path.read_text(errors="replace")[-12000:]), file=sys.stderr)
        print(report["error"], file=sys.stderr)
    finally:
        try:
            lab.close()
        except (OSError, subprocess.SubprocessError) as error:
            report["passed"] = False
            report["cleanup_error"] = lab_module.redact_text(str(error))
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(report, indent=2) + "\n")
    return 0 if report["passed"] else 1

if __name__ == "__main__":
    sys.exit(main())
