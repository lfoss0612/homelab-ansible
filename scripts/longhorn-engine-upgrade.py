#!/usr/bin/env python3
"""Move Longhorn volumes to a new engine image with the live engine upgrade, one volume at a time.

Run by playbooks/longhorn-engine-upgrade.yml on the control plane (ansible.builtin.script), with the
RKE2 kubectl and admin kubeconfig. Same logic as homelab-gitops scripts/longhorn-engine-upgrade.sh,
which needs a writable kubeconfig on the desktop; this one runs through the cockpit wrapper.

Plan only unless --apply. Per attached volume, before: attached, robustness healthy, every engine and
replica on the old image. Then the engineUpgrade action (Longhorn API through the API server's
service proxy), then wait until the engine and every replica run the new image, every replica is RW
and the volume is healthy again. Volumes in yugabytedb go last and are gated: yb-admin must list an
ALIVE tablet server before and after each one. Any failed check stops the run (exit 1) and leaves
that volume as it is. Detached volumes just get the new image set (takes effect on the next attach).
Degraded or otherwise unhealthy attached volumes are skipped and listed.

Usage: longhorn-engine-upgrade.py KUBECTL [--image TAG] [--volume NAME ...] [--timeout S] [--apply]
"""
import argparse
import json
import subprocess
import sys
import tempfile
import time

NS = "longhorn-system"
PROXY = f"/api/v1/namespaces/{NS}/services/longhorn-backend:9500/proxy/v1"
YB_GATE = ["exec", "-n", "yugabytedb", "yb-tserver-0", "-c", "yb-tserver", "--",
           "yb-admin", "-master_addresses", "yb-masters:7100", "list_all_tablet_servers"]


def kc(kubectl, *args, check=True):
    p = subprocess.run([kubectl, *args], capture_output=True, text=True)
    if check and p.returncode != 0:
        sys.exit(f"error: kubectl {' '.join(args)}: {p.stderr.strip()}")
    return p


def kjson(kubectl, *args):
    return json.loads(kc(kubectl, *args, "-o", "json").stdout)


def yb_gate(kubectl, label):
    p = kc(kubectl, *YB_GATE, check=False)
    ok = p.returncode == 0 and "ALIVE" in p.stdout
    print(f"    gate (yugabytedb) {label}: {'ok' if ok else 'FAILED'}")
    return ok


def unsettled(kubectl, name, img):
    v = kjson(kubectl, "get", "volumes.longhorn.io", "-n", NS, name)
    rob = v["status"].get("robustness")
    if rob != "healthy":
        return f"robustness is {rob}"
    engines = kjson(kubectl, "get", "engines.longhorn.io", "-n", NS, "-l", f"longhornvolume={name}")["items"]
    replicas = kjson(kubectl, "get", "replicas.longhorn.io", "-n", NS, "-l", f"longhornvolume={name}")["items"]
    if not all(e["status"].get("currentImage") == img for e in engines):
        return "engine not on the new image yet"
    if not all(r["status"].get("currentImage") == img for r in replicas):
        return "a replica is not on the new image yet"
    if not all(m == "RW" for e in engines for m in (e["status"].get("replicaModeMap") or {}).values()):
        return "an engine replica is not RW"
    return ""


def engine_upgrade(kubectl, name, img):
    with tempfile.NamedTemporaryFile("w", suffix=".json") as f:
        json.dump({"image": img}, f)
        f.flush()
        kc(kubectl, "create", "--raw", f"{PROXY}/volumes/{name}?action=engineUpgrade", "-f", f.name)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("kubectl")
    ap.add_argument("--image", default="")
    ap.add_argument("--volume", action="append", default=[])
    ap.add_argument("--timeout", type=int, default=180)
    ap.add_argument("--apply", action="store_true")
    a = ap.parse_args()
    k = a.kubectl

    images = kjson(k, "get", "engineimages.longhorn.io", "-n", NS)["items"]
    target = a.image
    if not target:
        deployed = sorted((i for i in images if i["status"].get("state") == "deployed"),
                          key=lambda i: i["metadata"]["creationTimestamp"])
        if not deployed:
            sys.exit("error: no deployed engine image found")
        target = deployed[-1]["spec"]["image"]
    if "/" not in target:
        target = f"docker.io/longhornio/longhorn-engine:{target}"
    state = next((i["status"].get("state") for i in images if i["spec"]["image"] == target), None)
    if state != "deployed":
        sys.exit(f"error: engine image {target} is not deployed (state: {state or 'absent'}). "
                 "Bump the Longhorn chart first and wait for it.")
    print(f"Target engine image: {target}")
    print("Engine images: " + ", ".join(
        f"{i['spec']['image'].rsplit(':', 1)[-1]}={i['status'].get('state')}/refs {i['status'].get('refCount', '?')}"
        for i in images))

    plan = []
    for v in kjson(k, "get", "volumes.longhorn.io", "-n", NS)["items"]:
        st, spec, md = v["status"], v["spec"], v["metadata"]
        if spec.get("image") == target and st.get("currentImage") == target:
            continue
        if a.volume and md["name"] not in a.volume:
            continue
        ks = st.get("kubernetesStatus") or {}
        plan.append({"name": md["name"], "ns": ks.get("namespace") or "-", "pvc": ks.get("pvcName") or "-",
                     "state": st.get("state"), "rob": st.get("robustness"),
                     "from": (st.get("currentImage") or spec.get("image") or "").rsplit(":", 1)[-1],
                     "gb": round((st.get("actualSize") or 0) / 1e9, 1)})
    missing = [n for n in a.volume if n not in {p["name"] for p in plan}]
    if missing:
        print(f"Not in the plan (unknown or already on the target): {', '.join(missing)}")
    if not plan:
        print(f"Every selected volume is already on {target}. Nothing to do.")
        return 0
    plan.sort(key=lambda p: (p["ns"] == "yugabytedb", p["state"] != "attached", p["gb"], p["ns"], p["name"]))
    print(f"\n{'VOLUME':42} {'NAMESPACE':26} {'PVC':30} {'STATE':9} {'HEALTH':9} {'GB':>7} FROM")
    for p in plan:
        print(f"{p['name']:42} {p['ns']:26} {p['pvc'][:30]:30} {p['state']:9} {p['rob']:9} {p['gb']:>7} {p['from']}")
    print()
    if not a.apply:
        print("Dry run. Apply with -e k8s_engine_go=true (try -e k8s_engine_volume=<one> first).")
        return 0

    done, skipped = 0, []
    for p in plan:
        name = p["name"]
        print(f"== {name} ({p['ns']}/{p['pvc']}, {p['state']}, {p['rob']})", flush=True)
        if p["state"] == "detached":
            engine_upgrade(k, name, target)
            print("    detached: image set, takes effect on the next attach")
            done += 1
            continue
        if p["state"] != "attached" or p["rob"] != "healthy":
            print(f"    SKIPPED: {p['state']} / {p['rob']} (only attached and healthy volumes are upgraded live)")
            skipped.append(name)
            continue
        gated = p["ns"] == "yugabytedb"
        if gated and not yb_gate(k, "before"):
            sys.exit(1)
        engine_upgrade(k, name, target)
        start, why = time.time(), "not started"
        while time.time() - start < a.timeout:
            why = unsettled(k, name, target)
            if not why:
                break
            time.sleep(3)
        if why:
            print(f"    STOPPED: {name} did not settle in {a.timeout}s: {why}", file=sys.stderr)
            sys.exit(1)
        if gated and not yb_gate(k, "after"):
            sys.exit(1)
        print(f"    done in {int(time.time() - start)}s", flush=True)
        done += 1

    print(f"\n{done} volume(s) on {target}." + (f" Skipped: {', '.join(skipped)}" if skipped else ""))
    left = [i["metadata"]["name"] for i in kjson(k, "get", "engineimages.longhorn.io", "-n", NS)["items"]
            if i["spec"]["image"] != target and i["status"].get("refCount") == 0]
    if left:
        print(f"Old engine image(s) with no references left: {', '.join(left)} "
              "(Longhorn removes unused images itself after a while, or delete them by hand).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
