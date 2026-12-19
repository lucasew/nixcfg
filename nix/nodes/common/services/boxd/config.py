#!/usr/bin/env python3
"""Render boxd configs/certs for this node from Tailscale discovery + sops env."""

import base64
import json
import os
import subprocess
import sys
import time
from pathlib import Path

ROLE_ORDER = ["control", "worker", "proxy"]
RAFT_PORTS = {"worker": 7000, "proxy": 7001, "dns": 7002}
OUT = Path(os.environ.get("BOXD_CONFIG_DIR", "/run/boxd-config"))
SECRETS_FILE = Path(os.environ.get("BOXD_SECRETS_FILE", "/run/secrets/boxd"))
NODE_CIDR = "100.64.0.0/10"


def die(msg):
    print(f"boxd-config: {msg}", file=sys.stderr)
    raise SystemExit(1)


def jstr(value):
    return json.dumps(value)


def read_env(path):
    if not path.is_file():
        die(f"missing secrets file {path}")
    values = {}
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        values[key.strip()] = value
    return values


def wait_tailscale(nodes):
    deadline = time.time() + 240
    last = "tailscale status unavailable"
    while time.time() < deadline:
        try:
            raw = subprocess.check_output(
                ["tailscale", "status", "--json"],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=10,
            )
            status = json.loads(raw)
        except Exception as exc:  # noqa: BLE001
            last = str(exc)
            time.sleep(2)
            continue
        backend = status.get("BackendState")
        if backend and backend != "Running":
            last = f"tailscale backend={backend}"
            time.sleep(2)
            continue
        suffix = (
            status.get("MagicDNSSuffix")
            or (status.get("CurrentTailnet") or {}).get("MagicDNSSuffix")
            or ""
        ).rstrip(".")
        devices = []
        if isinstance(status.get("Self"), dict):
            devices.append(status["Self"])
        peers = status.get("Peer") or {}
        if isinstance(peers, dict):
            devices.extend(peers.values())
        ips = {}
        for dev in devices:
            if not isinstance(dev, dict):
                continue
            name = (dev.get("HostName") or "").strip().lower()
            dns = (dev.get("DNSName") or "").strip().rstrip(".").lower()
            if not name and dns:
                name = dns.split(".")[0]
            v4 = [ip for ip in (dev.get("TailscaleIPs") or []) if ":" not in ip]
            if name and v4:
                ips[name] = v4[0]
                if dns:
                    ips[dns] = v4[0]
        missing = [n for n in nodes if n.lower() not in ips]
        if suffix and not missing:
            return suffix, ips
        last = f"tailscale missing suffix/nodes (missing={missing})"
        time.sleep(2)
    die(f"timed out waiting for Tailscale discovery: {last}")


def fmt_entries(entries):
    body = "".join(f"    {{ id = {i}, addr = {jstr(addr)} }},\n" for i, addr in entries)
    return "[\n" + body + "]"


def main():
    if len(sys.argv) != 2:
        die("usage: boxd-config.py <topology.json>")
    topology = json.loads(Path(sys.argv[1]).read_text())
    nodes = {name.lower(): list(roles) for name, roles in topology["nodes"].items()}
    self_name = topology["self"].lower()
    if self_name not in nodes:
        die(f"self node {self_name!r} is not in topology")
    my_roles = nodes[self_name]
    pool = topology.get("pool", "10.120.0.0/16")
    octets = pool.split("/")[0].split(".")
    pool_prefix = f"{octets[0]}.{octets[1]}"
    gateway = f"{pool_prefix}.0.1"

    suffix, ips = wait_tailscale(nodes)
    self_ip = ips[self_name]

    ids = {}
    next_id = 1
    for role in ROLE_ORDER:
        for name in sorted(nodes):
            if role in nodes[name]:
                ids[f"{name}/{role}"] = next_id
                next_id += 1

    def node_id(name, role):
        return ids[f"{name}/{role}"]

    control_nodes = sorted(
        (n for n in nodes if "control" in nodes[n]),
        key=lambda n: node_id(n, "control"),
    )
    proxy_nodes = sorted(
        (n for n in nodes if "proxy" in nodes[n]),
        key=lambda n: node_id(n, "proxy"),
    )
    if not control_nodes:
        die("topology has no control node")
    control_peers = [
        (node_id(n, "control"), f"{ips[n]}:7000") for n in control_nodes
    ]

    learners = []
    for role in ("worker", "proxy", "dns"):
        for name in sorted(n for n in nodes if role in nodes[n]):
            learners.append((node_id(name, role), f"{ips[name]}:{RAFT_PORTS[role]}"))

    def worker_host_ip(name):
        return f"{pool_prefix}.0.{10 + node_id(name, 'worker')}"

    def proxy_host_ip(name):
        return f"{pool_prefix}.0.{254 - proxy_nodes.index(name)}"

    secrets = read_env(SECRETS_FILE)
    required = (
        "BOXD_SECRETS_KEK",
        "BOXD_JWT_SECRET",
        "BOXD_LOCAL_CA_PEM_B64",
        "BOXD_LOCAL_CA_KEY_B64",
        "BOXD_EGRESS_CA_PEM_B64",
        "BOXD_EGRESS_CA_KEY_B64",
        "BOXD_PROXY_HOST_KEY_B64",
    )
    missing_secrets = [k for k in required if not secrets.get(k)]
    if missing_secrets:
        die(f"secrets file missing {', '.join(missing_secrets)}")

    OUT.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(OUT, 0o700)

    def write(name, text, mode=0o600):
        path = OUT / name
        path.write_text(text)
        os.chmod(path, mode)

    def cluster_lines():
        lines = ["[cluster]"]
        lines.append(f"peers = {fmt_entries(control_peers)}")
        lines.append(f"learners = {fmt_entries(learners)}")
        return lines

    if "control" in my_roles:
        write("local-ca.pem", base64.b64decode(secrets["BOXD_LOCAL_CA_PEM_B64"]).decode())
        write("local-ca.key", base64.b64decode(secrets["BOXD_LOCAL_CA_KEY_B64"]).decode())
        lines = [
            "# GENERATED by nixcfg services.boxd — do not edit.",
            f"node_id = {node_id(self_name, 'control')}",
            f"zone = {jstr(suffix)}",
            "self_hosted = true",
            f"secrets_kek = {jstr(secrets['BOXD_SECRETS_KEK'])}",
            "",
            *cluster_lines(),
            "",
            "[vrack]",
            'interface = "tailscale0"',
            f"subnet = {jstr(NODE_CIDR)}",
            "",
            "[storage]",
            'raft_dir = "/var/lib/boxd/control/raft"',
            'state_db = "/var/lib/boxd/control/state.db"',
            "",
            "[network]",
            "vni_range_start = 100",
            "vni_range_end = 10000",
            "",
            "[control]",
            'socket_path = "/run/boxd/control.sock"',
            "",
            "[acme]",
            "renewal_days = 10",
            "",
            "[acme.local_ca]",
            f'cert_path = "{OUT}/local-ca.pem"',
            f'key_path = "{OUT}/local-ca.key"',
            "",
            "[billing]",
            "credits_signup = false",
            "cardless_signup = true",
            "",
            "[telemetry]",
            'cloud = "metal"',
            'region = ""',
        ]
        write("control.toml", "\n".join(lines) + "\n")

    if "proxy" in my_roles:
        write("proxy_host_ed25519", base64.b64decode(secrets["BOXD_PROXY_HOST_KEY_B64"]).decode())
        lines = [
            "# GENERATED by nixcfg services.boxd — do not edit.",
            f"node_id = {node_id(self_name, 'proxy')}",
            f"zone = {jstr(suffix)}",
            "self_hosted = true",
            f"secrets_kek = {jstr(secrets['BOXD_SECRETS_KEK'])}",
            "",
            *cluster_lines(),
            "",
            "[vrack]",
            'interface = "tailscale0"',
            f"subnet = {jstr(NODE_CIDR)}",
            "",
            "[storage]",
            'raft_dir = "/var/lib/boxd/proxy/raft"',
            'state_db = "/var/lib/boxd/proxy/state.db"',
            "",
            "[network]",
            "vni_range_start = 100",
            "vni_range_end = 10000",
            f"bridge_subnet = {jstr(pool)}",
            'mode = "routed"',
            "",
            "[network.routed]",
            f"host_ip = {jstr(proxy_host_ip(self_name))}",
            f"underlay_ip = {jstr(self_ip)}",
            "",
            "[proxy]",
            'public_interface = "tailscale0"',
            f"public_ips = [{jstr(self_ip)}]",
            f"public_host = {jstr(f'{self_name}.{suffix}')}",
            "ip_pool = []",
            "ssh_port = 2222",
            "http_port = 80",
            "https_port = 443",
            "api_port = 9443",
            f'host_key = "{OUT}/proxy_host_ed25519"',
            "internal_services = []",
            "",
            "[api]",
            f"jwt_secret = {jstr(secrets['BOXD_JWT_SECRET'])}",
        ]
        write("proxy.toml", "\n".join(lines) + "\n")

    if "worker" in my_roles:
        egress_pem = base64.b64decode(secrets["BOXD_EGRESS_CA_PEM_B64"]).decode()
        egress_key = base64.b64decode(secrets["BOXD_EGRESS_CA_KEY_B64"]).decode()
        lines = [
            "# GENERATED by nixcfg services.boxd — do not edit.",
            f"node_id = {node_id(self_name, 'worker')}",
            f"zone = {jstr(suffix)}",
            "self_hosted = true",
            f"secrets_kek = {jstr(secrets['BOXD_SECRETS_KEK'])}",
            f"egress_ca_cert = {jstr(egress_pem)}",
            f"egress_ca_key = {jstr(egress_key)}",
            "",
            *cluster_lines(),
            "",
            "[vrack]",
            'interface = "tailscale0"',
            f"subnet = {jstr(NODE_CIDR)}",
            "",
            "[storage]",
            'raft_dir = "/var/lib/boxd/worker/raft"',
            'state_db = "/var/lib/boxd/worker/state.db"',
            "",
            "[network]",
            "vni_range_start = 100",
            "vni_range_end = 10000",
            f"bridge_subnet = {jstr(pool)}",
            'mode = "routed"',
            "guest_mtu = 1280",
            "",
            "[network.routed]",
            f"host_ip = {jstr(worker_host_ip(self_name))}",
            f"underlay_ip = {jstr(self_ip)}",
            "",
            "[paths]",
            'run_dir = "/run/boxd"',
            'data_dir = "/mnt/boxd-data"',
            'log_dir = "/var/log/boxd"',
            "",
            "[worker]",
            'cgroup_root = "/sys/fs/cgroup/boxd"',
            "warm_slots = 1",
            "",
            "[api]",
            f"jwt_secret = {jstr(secrets['BOXD_JWT_SECRET'])}",
        ]
        write("worker.toml", "\n".join(lines) + "\n")
        args = ["--routed", "--subnet", pool, "--gateway", gateway]
        for pname in proxy_nodes:
            args.extend(["--proxy", proxy_host_ip(pname)])
        write("guest-fw-args", " ".join(args) + "\n")
        if proxy_nodes:
            first_proxy = proxy_nodes[0]
            write("wait-for", f"{ips[first_proxy]} 9443\n")
            write("api-url", f"https://{first_proxy}.{suffix}:9443\n")
        else:
            write("wait-for", f"{ips[control_nodes[0]]} 7100\n")
            write("api-url", f"https://{control_nodes[0]}.{suffix}:7100\n")


if __name__ == "__main__":
    main()
