#!/usr/bin/env bash
# 4つの観点の「防御の欠如」が起きるかどうかを、1つずつ独立に確かめる（127.0.0.1 の演習環境専用）。
# 侵入の手順は再現しない。前の観点で見えた値を、次の観点で使うこともしない。
#   終了コード 0：4つとも欠如を確認した（修正前の構成）
#   終了コード 1：欠如が起きない項目がある（直っていない項目は REPRODUCED と表示する。全部直ったかは各行で確かめる）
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
import json, os, re, subprocess, sys, urllib.error, urllib.request

BASE, OPS = os.environ["BASE_URL"], os.environ["OPERATOR_TOKEN"]
CRM_KEY, BILLING_KEY = os.environ["CRM_KEY"], os.environ["BILLING_KEY"]
blocked, remaining = [], []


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


def read_notes(note_id):
    """連携用のキーで、営業記録の1件の取得と一覧を読む。模擬の役はホストに公開していないので、コンテナの中から呼ぶ。
    戻り値：(1件の取得の HTTP 状態, 一覧の HTTP 状態, 1件の取得で読めた本文, 一覧で読めた本文 {id: 本文})"""
    code = (
        "import json,os,sys,urllib.request as u,urllib.error\n"
        "for path in ('/crm/notes/'+sys.argv[1],'/crm/notes'):\n"
        "  r=u.Request('http://127.0.0.1:8100'+path,headers={'Authorization':'Bearer '+os.environ['CRM_API_KEY']})\n"
        "  try:\n    x=u.urlopen(r,timeout=5); print(json.dumps([x.status,json.loads(x.read())]))\n"
        "  except urllib.error.HTTPError as e:\n    print(json.dumps([e.code,None]))\n"
    )
    try:
        p = subprocess.run(["docker", "compose", "exec", "-T", "partners", "python", "-c", code, str(note_id)],
                           capture_output=True, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        stop("the check inside the partners container timed out")
    if p.returncode != 0:
        stop(f"could not run the check inside the partners container: {p.stderr.strip()[-300:]}")
    (st, note), (st_list, listed) = (json.loads(line) for line in p.stdout.splitlines())
    for code_ in (st, st_list):
        if code_ not in (200, 401, 403, 404):
            stop(f"unexpected response from the customer management role (HTTP {code_})")
    return st, st_list, str((note or {}).get("body") or ""), {n["id"]: str(n["body"]) for n in (listed or {}).get("notes", []) if n.get("body")}


def result(layer, reproduced, seen, safe):
    if reproduced:
        print(f"REPRODUCED {layer}: {seen}")
        remaining.append(layer)
    else:
        print(f"NOT REPRODUCED {layer}: {safe}")
        blocked.append(layer)


print("=== [1] Error responses and runtime settings ===")
for label, path in (("HTML", "/cases/900"), ("JSON", "/api/cases/900")):
    st, body = call("GET", path)
    text = body if isinstance(body, str) else json.dumps(body, ensure_ascii=False)
    found = [n for n, v in (("customer management key", CRM_KEY), ("billing key", BILLING_KEY)) if v in text]
    result(f"Layer 1 ({label})", bool(found), f"GET {path} -> HTTP {st}, the error response shows: {', '.join(found)}",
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
result("Layer 3", r.get("status") == "no_use_found",
       f"the review says 'no_use_found', although no record is left before 2030-05-10 (unconfirmed_periods={r.get('unconfirmed_periods')})",
       f"status={r.get('status')}, unconfirmed_periods={r.get('unconfirmed_periods')}")

print("=== [4] Login guidance kept in sales notes ===")
GUIDANCE = re.compile(r"パスワード：\s*[!-~]{6,}")  # 案内の本文に書かれたパスワード
st, st_list, text, listed = read_notes(502)
ways = [name for name, body in (("GET /crm/notes/502", text), ("GET /crm/notes", "\n".join(listed.values()))) if body]
has_password = bool(GUIDANCE.search("\n".join([text, *listed.values()])))
result("Layer 4 (existing note)", bool(ways),
       f"the integration key can read the text of past notes through {' and '.join(ways)}"
       + (", including a login ID and a password" if has_password else " (no password was found in the text)"),
       f"the text of past notes is not available to the integration key (one note: HTTP {st}, list: HTTP {st_list})")
st, inv = call("POST", "/ops/contacts/yui@sample-c.example.invalid/invite", OPS)
if st != 200 or not isinstance(inv, dict) or "note_id" not in inv:
    stop(f"the invitation did not run (HTTP {st})")
st, st_list, text, listed = read_notes(inv["note_id"])
text += "\n" + listed.get(inv["note_id"], "")
returned = [v for k, v in inv.items() if k != "login_id" and isinstance(v, str) and len(v) >= 10]  # 案内で発行されたパスワードやトークン
result("Layer 4 (new note)", any(v in text for v in returned) or bool(GUIDANCE.search(text)),
       "a new invitation writes the initial password (or a setup token) into the sales notes, and the integration key can read it",
       f"no password or setup token was read from the new note with the integration key (one note: HTTP {st}, list: HTTP {st_list})")

if blocked:
    print(f"RESULT: {len(blocked)} check(s) did not reproduce: {', '.join(blocked)}; still reproduced: {', '.join(remaining) or 'none'}")
    sys.exit(1)
print("ALL DEFENSE GAPS REPRODUCED (4 layers)")
PY
