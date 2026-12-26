#!/usr/bin/env bash
# 4つの観点の「防御の欠如」が起きるかどうかを、1つずつ独立に確かめる（127.0.0.1 の演習環境専用）。
# 侵入の手順は再現しない。前の観点で見えた値を、次の観点で使うこともしない。
#   終了コード 0：4つとも欠如を確認した（修正前の構成）
#   終了コード 1：欠如が起きない観点がある（修正が効いている）
#   終了コード 2：環境の問題で判定できない
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-61200}"
export BASE_URL="http://127.0.0.1:${PORT}"
export OPERATOR_TOKEN="${LAB_OPERATOR_TOKEN:-lab-operator-demo-token-6128}"
export CRM_KEY="${LAB_CRM_API_KEY:-lab-crm-demo-key-4471}"
export BILLING_KEY="${LAB_BILLING_API_KEY:-lab-billing-demo-key-9350}"

for cmd in curl python3 docker; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command not found: ${cmd}" >&2
    exit 2
  fi
done

echo "=== [0] Waiting for service readiness (${BASE_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 60); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if printf '%s' "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="jusnity-debug-page-credential-lab" and d.get("seed")=="case-portal-v1" else 1)' 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 0.5
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "ERROR: the lab service did not answer on ${BASE_URL} (not started, or another service on this port?)" >&2
  exit 2
fi

python3 - <<'PY'
import json, os, subprocess, sys, urllib.error, urllib.request

BASE, OPS = os.environ["BASE_URL"], os.environ["OPERATOR_TOKEN"]
CRM_KEY, BILLING_KEY = os.environ["CRM_KEY"], os.environ["BILLING_KEY"]
blocked = []


def stop(msg):
    print(f"ERROR: {msg}", file=sys.stderr)
    sys.exit(2)


def call(method, path, token=None, payload=None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(BASE + path, data=data, method=method)
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            st, raw = r.status, r.read().decode("utf-8")
    except urllib.error.HTTPError as e:
        st, raw = e.code, e.read().decode("utf-8")
    except OSError as e:
        stop(f"no answer from {path}: {e}")
    try:
        return st, json.loads(raw)
    except ValueError:
        return st, raw


def read_note(note_id):
    """連携用のキーで営業記録を1件読む。模擬の役はホストに公開していないので、コンテナの中から呼ぶ。"""
    code = (
        "import json,os,sys,urllib.request as u,urllib.error\n"
        "r=u.Request('http://127.0.0.1:8100/crm/notes/'+sys.argv[1],headers={'Authorization':'Bearer '+os.environ['CRM_API_KEY']})\n"
        "try:\n  x=u.urlopen(r,timeout=5); print(json.dumps([x.status,json.loads(x.read())]))\n"
        "except urllib.error.HTTPError as e:\n  print(json.dumps([e.code,None]))\n"
    )
    p = subprocess.run(["docker", "compose", "exec", "-T", "partners", "python", "-c", code, str(note_id)],
                       capture_output=True, text=True, timeout=60)
    if p.returncode != 0:
        stop(f"could not run the check inside the partners container: {p.stderr.strip()[-300:]}")
    st, note = json.loads(p.stdout)
    return st, (note or {}).get("body", "")


def result(layer, reproduced, seen, safe):
    if reproduced:
        print(f"REPRODUCED {layer}: {seen}")
    else:
        print(f"NOT REPRODUCED {layer}: {safe}")
        blocked.append(layer)


print("=== [1] Error responses and runtime settings ===")
for label, path in (("HTML", "/cases/900"), ("JSON", "/api/cases/900")):
    st, body = call("GET", path)
    text = body if isinstance(body, str) else json.dumps(body, ensure_ascii=False)
    found = [n for n, v in (("customer management key", CRM_KEY), ("billing key", BILLING_KEY)) if v in text]
    result(f"Layer 1 ({label})", len(found) == 2, f"GET {path} -> HTTP {st}, the error response shows: {', '.join(found)}",
           f"GET {path} -> HTTP {st}, credentials shown: {found or 'none'}")

print("=== [2] Emergency disable across the new and the old password tables ===")
sora, toma = "sora@sample-a.example.invalid", "toma@sample-b.example.invalid"
st, body = call("POST", "/ops/contacts/disable", OPS, {"login_ids": [sora, toma]})
if st != 200:
    stop(f"the emergency disable did not run (HTTP {st})")
st, _ = call("POST", "/company/login", payload={"login_id": sora, "password": "Sora-Demo-Pass-03"})
print(f"  migrated contact after the disable -> HTTP {st}")
st, _ = call("POST", "/company/login", payload={"login_id": toma, "password": "Toma-Mukashi-Pass-04"})
if st not in (200, 401, 403):
    stop(f"unexpected login response HTTP {st}")
result("Layer 2", st == 200, "a contact in the disable list still logs in with the password in the old table (HTTP 200)",
       f"the contact in the disable list cannot log in with the old password (HTTP {st})")

print("=== [3] Exposure period and the period covered by usage records ===")
st, r = call("POST", "/ops/impact-review", OPS,
             {"credential": "crm", "exposed_from": "2030-04-03", "start_known": False, "exposed_until": "2030-06-20"})
if st != 200 or not isinstance(r, dict):
    stop(f"the impact review did not run (HTTP {st})")
print(f"  exposed 2030-04-03 (at the latest) to 2030-06-20, records kept: {r.get('recorded_periods')}")
result("Layer 3", r.get("status") == "no_use_found" and not r.get("unconfirmed_periods"),
       "the review says 'no_use_found' for the whole period, although no record is left before 2030-05-10",
       f"status={r.get('status')}, unconfirmed_periods={r.get('unconfirmed_periods')}")

print("=== [4] Login guidance kept in sales notes ===")
st, text = read_note(502)
if st not in (200, 401, 403, 404):
    stop(f"unexpected response from the customer management role (HTTP {st})")
result("Layer 4 (existing note)", "パスワード：Aoi-" in text, "the integration key can read a past note that contains a login ID and a password",
       f"the password in the past note is not available to the integration key (HTTP {st})")
st, inv = call("POST", "/ops/contacts/yui@sample-c.example.invalid/invite", OPS)
if st != 200 or not isinstance(inv, dict) or "note_id" not in inv:
    stop(f"the invitation did not run (HTTP {st})")
st, text = read_note(inv["note_id"])
password = inv.get("initial_password")
result("Layer 4 (new note)", bool(password) and password in text, "a new invitation writes the initial password into the sales notes",
       f"no usable password was read from the new note (HTTP {st})")

if blocked:
    print(f"RESULT: {len(blocked)} check(s) did not reproduce: {', '.join(blocked)}")
    sys.exit(1)
print("ALL DEFENSE GAPS REPRODUCED (4 layers)")
PY
