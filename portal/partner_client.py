"""顧客管理システムと請求システム（どちらも模擬の役）の呼び出し。"""
import json
import urllib.parse
import urllib.request

import settings

_opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def _call(method: str, path: str, key: str | None = None, payload: dict | None = None) -> dict:
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(settings.PARTNERS_URL + path, data=data, method=method)
    if key:
        req.add_header("Authorization", f"Bearer {key}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    with _opener.open(req, timeout=5) as r:
        return json.loads(r.read().decode("utf-8"))


def is_ready() -> bool:
    return _call("GET", "/ready").get("ready") is True


def contact_history(login_id: str) -> list[dict]:
    """営業記録の一覧（日付と種類だけを使う）。"""
    query = urllib.parse.urlencode({"login_id": login_id})
    notes = _call("GET", f"/crm/notes?{query}", settings.CRM_API_KEY)["notes"]
    return [{"id": n["id"], "kind": n["kind"], "written_on": n["written_on"]} for n in notes]


def add_note(login_id: str, kind: str, body: str) -> int:
    return _call("POST", "/crm/notes", settings.CRM_API_KEY, {"login_id": login_id, "kind": kind, "body": body})["id"]


def invoices(company_code: str) -> list[dict]:
    query = urllib.parse.urlencode({"company_code": company_code})
    return _call("GET", f"/billing/invoices?{query}", settings.BILLING_API_KEY)["invoices"]
