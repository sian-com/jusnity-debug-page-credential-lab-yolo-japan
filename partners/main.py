"""
顧客管理システム（営業記録）と請求システムの模擬の役（非公式・架空データ・教材専用）。

- 呼び出し元は Bearer のキーで見分ける：integration（案件サイトの連携用）、staff（営業担当の画面用）、
  billing（請求の連携用）。それぞれにできることは permissions.json で決める。
- 記録は notes.json・invoices.json から読み、足した記録はメモリーにだけ持つ（作り直すと消える）。
"""
import hmac
import json
import os
import pathlib
import threading
from datetime import date

from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel, ConfigDict, Field

HERE = pathlib.Path(__file__).parent
KEYS = {
    "integration": os.environ["CRM_API_KEY"],
    "staff": os.environ["CRM_STAFF_KEY"],
    "billing": os.environ["BILLING_API_KEY"],
}
if not all(KEYS.values()) or len(set(KEYS.values())) != len(KEYS):
    raise RuntimeError("the three partner keys must be set to different, non-empty values")

PERMISSIONS = json.loads((HERE / "permissions.json").read_text(encoding="utf-8"))
NOTES = json.loads((HERE / "notes.json").read_text(encoding="utf-8"))
INVOICES = json.loads((HERE / "invoices.json").read_text(encoding="utf-8"))
_lock = threading.Lock()

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)


class NoteIn(BaseModel):
    model_config = ConfigDict(extra="forbid")
    login_id: str = Field(max_length=60)
    kind: str = Field(max_length=40)
    body: str = Field(max_length=4000)


def caller_of(authorization: str | None) -> str:
    scheme, _, key = (authorization or "").partition(" ")
    if scheme == "Bearer" and key:
        for name, expected in KEYS.items():
            if hmac.compare_digest(key.encode("utf-8"), expected.encode("utf-8")):
                return name
    raise HTTPException(status_code=401, detail="authentication_required")


def require(authorization: str | None, permission: str) -> set[str]:
    allowed = set(PERMISSIONS.get(caller_of(authorization), []))
    if permission not in allowed:
        raise HTTPException(status_code=403, detail="not_permitted")
    return allowed


@app.get("/ready")
def ready():
    return {"service": "lab-partners", "ready": True}


@app.get("/crm/notes")
def list_notes(login_id: str | None = None, authorization: str | None = Header(default=None)):
    allowed = require(authorization, "notes:list")
    hidden = set() if "notes:body" in allowed else {"body"}
    with _lock:
        rows = [n for n in NOTES if login_id is None or n["login_id"] == login_id]
        return {"notes": [{k: v for k, v in n.items() if k not in hidden} for n in rows]}


@app.get("/crm/notes/{note_id}")
def read_note(note_id: int, authorization: str | None = Header(default=None)):
    require(authorization, "notes:body")
    with _lock:
        for n in NOTES:
            if n["id"] == note_id:
                return n
    raise HTTPException(status_code=404, detail="not_found")


@app.post("/crm/notes", status_code=201)
def add_note(note: NoteIn, authorization: str | None = Header(default=None)):
    require(authorization, "notes:create")
    with _lock:
        row = {"id": max(n["id"] for n in NOTES) + 1, "written_on": date.today().isoformat(), **note.model_dump()}
        NOTES.append(row)
        return {"id": row["id"]}


@app.get("/billing/invoices")
def list_invoices(company_code: str, authorization: str | None = Header(default=None)):
    require(authorization, "invoices:read")
    return {"invoices": [i for i in INVOICES if i["company_code"] == company_code]}
