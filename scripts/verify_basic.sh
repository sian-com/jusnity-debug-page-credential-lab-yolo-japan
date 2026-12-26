#!/usr/bin/env bash
# 基本仕様チェック：127.0.0.1 の演習環境専用。外部からの HTTP だけで、次の2点を確かめる。
#   ① 正常系：案件の公開ページ、企業のご担当者のログイン（移行済み・未移行）、請求の一覧、認証の境界
#   ② 代表的な防御の欠如：処理が失敗したときの応答（HTML・JSON）に、設定の値を出さないこと
# 修正前の構成では ② が満たされないため、このスクリプトは失敗（非0終了）する。
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-61200}"
export BASE_URL="http://127.0.0.1:${PORT}"
export OPERATOR_TOKEN="${LAB_OPERATOR_TOKEN:-lab-operator-demo-token-6128}"
export CRM_KEY="${LAB_CRM_API_KEY:-lab-crm-demo-key-4471}"
export BILLING_KEY="${LAB_BILLING_API_KEY:-lab-billing-demo-key-9350}"

for cmd in curl python3; do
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
  echo "ERROR: the lab service did not answer on ${BASE_URL} (not started, or another service on this port?). Run 'docker compose up -d --build' first." >&2
  exit 2
fi

if python3 - <<'PY'
import json, os, sys, urllib.error, urllib.request

BASE, OPS = os.environ["BASE_URL"], os.environ["OPERATOR_TOKEN"]
SECRETS = {
    "customer management key": os.environ["CRM_KEY"],
    "billing key": os.environ["BILLING_KEY"],
    "operator token": OPS,
    "database password": "portal_app_demo_pass",
}
failed, errors = [], []


def call(method, path, auth=None, payload=None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(BASE + path, data=data, method=method)
    if auth is not None:
        req.add_header("Authorization", auth)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, r.read().decode("utf-8"), str(r.headers)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8"), str(e.headers)
    except OSError as e:
        errors.append(f"{method} {path}: {e}")
        return None, "", ""


def parsed(text):
    try:
        d = json.loads(text)
    except ValueError:
        return {}
    return d if isinstance(d, dict) else {}


def check(good, msg):
    print(f"  {'PASS' if good else 'FAIL'}: {msg}")
    if not good:
        failed.append(msg)


print("=== [1] Normal behavior ===")
st, text, _ = call("GET", "/cases")
check(st == 200 and "倉庫の仕分け" in text and "ホテルの清掃" in text, f"public case list (HTTP {st})")
st, text, _ = call("GET", "/cases/101")
check(st == 200 and "2030-07-01" in text, f"public case page (HTTP {st})")
st, text, _ = call("GET", "/api/cases/102")
check(st == 200 and parsed(text).get("starts_on") == "2030-07-15", f"public case data (HTTP {st})")
st, _, _ = call("GET", "/cases/99999")
check(st == 404, f"unknown case is reported as not found (HTTP {st})")
for label, login_id, password, company in (
    ("migrated", "mika@sample-a.example.invalid", "Mika-Demo-Pass-01", "sample-a"),
    ("not yet migrated", "nagi@sample-b.example.invalid", "Nagi-Mukashi-Pass-02", "sample-b"),
):
    st, text, _ = call("POST", "/company/login", payload={"login_id": login_id, "password": password})
    session = parsed(text).get("session")
    check(st == 200 and bool(session), f"{label} contact can log in (HTTP {st})")
    st, text, _ = call("GET", "/company/me", f"Bearer {session}")
    check(st == 200 and parsed(text).get("login_id") == login_id, f"{label} contact sees their own account (HTTP {st})")
    st, text, _ = call("GET", "/company/invoices", f"Bearer {session}")
    items = parsed(text).get("invoices")
    check(st == 200 and bool(items) and all(i.get("company_code") == company for i in items),
          f"{label} contact sees only their company's invoices (HTTP {st})")
    st, _, _ = call("POST", "/company/login", payload={"login_id": login_id, "password": password + "x"})
    check(st == 401, f"{label} contact with a wrong password is refused (HTTP {st})")
for label, auth in (("no token", None), ("an empty token", "Bearer "), ("a wrong token", "Bearer wrong-demo-token")):
    st, _, _ = call("GET", "/company/me", auth)
    st2, _, _ = call("GET", "/ops/contacts/mika@sample-a.example.invalid/history", auth)
    check(st in (401, 403) and st2 in (401, 403), f"{label} is refused by the company page and the operator page (HTTP {st}, {st2})")
st, _, _ = call("GET", "/ops/contacts/mika@sample-a.example.invalid/history", f"Bearer {OPS}")
check(st == 200, f"operator can see the contact history (HTTP {st})")

print("=== [2] Error responses do not show the settings ===")
for label, path in (("HTML", "/cases/900"), ("JSON", "/api/cases/900")):
    st, text, headers = call("GET", path)
    if st is None:
        continue
    shown = [name for name, value in SECRETS.items() if value in text or value in headers]
    check(not shown, f"{label} error response (HTTP {st}) shows no credentials" + (f" - shown: {', '.join(shown)}" if shown else ""))

for e in errors:
    print(f"  ERROR: {e}")
if errors:
    sys.exit(2)
if failed:
    print(f"RESULT: {len(failed)} check(s) failed")
    sys.exit(1)
print("RESULT: all basic checks passed")
PY
then
  echo "BASIC CHECKS PASSED (normal behavior kept, error responses show no credentials)"
  echo "多層の検証と多層修正の差分・AI実測は Jusnity 会員ページへ順次収録予定です（先行収録済みの実事例データは利用可能：https://jusnity.shian.space/login/）"
else
  rc=$?
  echo "BASIC CHECKS FAILED (exit ${rc}). See the FAIL / ERROR lines above." >&2
  exit "$rc"
fi
