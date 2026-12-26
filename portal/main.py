"""
架空の案件サイトと、企業向けの画面・運用者用の口（非公式・架空データ・教材専用）。

この構成には、教材用の防御の欠如を意図的に残している（README の「4つの観点」を参照）。
127.0.0.1 の演習環境だけで動かし、公開環境へ流用しないこと。
"""
import hmac
import html
from datetime import date

import psycopg
from fastapi import FastAPI, Header, HTTPException
from fastapi.responses import HTMLResponse
from psycopg.rows import dict_row
from pydantic import BaseModel, ConfigDict, Field

import accounts
import impact
import partner_client
import settings
from error_view import error_response

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
app.add_exception_handler(Exception, error_response)


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class LoginIn(Strict):
    login_id: str = Field(max_length=100)
    password: str = Field(max_length=200)


class SetupIn(Strict):
    token: str = Field(max_length=200)
    new_password: str = Field(max_length=200)


class DisableIn(Strict):
    login_ids: list[str] = Field(min_length=1, max_length=1000)


class ReviewIn(Strict):
    credential: str = Field(max_length=60)
    exposed_from: date
    start_known: bool
    exposed_until: date


def connect():
    return psycopg.connect(settings.DATABASE_URL, row_factory=dict_row, connect_timeout=5)


def bearer(authorization: str | None) -> str:
    scheme, _, token = (authorization or "").partition(" ")
    if scheme != "Bearer" or not token:
        raise HTTPException(status_code=401, detail="authentication_required")
    return token


def require_operator(authorization: str | None) -> None:
    if not hmac.compare_digest(bearer(authorization).encode("utf-8"), settings.OPERATOR_TOKEN.encode("utf-8")):
        raise HTTPException(status_code=401, detail="authentication_required")


def require_contact(conn, authorization: str | None) -> dict:
    contact = accounts.contact_of_session(conn, bearer(authorization))
    if contact is None:
        raise HTTPException(status_code=401, detail="authentication_required")
    return contact


def known_contact(conn, login_id: str) -> dict:
    contact = accounts.find_contact(conn, login_id)
    if contact is None:
        raise HTTPException(status_code=404, detail="not_found")
    return contact


@app.get("/ready")
def ready():
    try:
        with connect() as conn:
            seed = conn.execute("SELECT value FROM lab_meta WHERE key = 'seed'").fetchone()
        ok = seed is not None and seed["value"] == settings.SEED and partner_client.is_ready()
    except (psycopg.Error, OSError):
        ok = False
    if not ok:
        raise HTTPException(status_code=503, detail="not_ready")
    return {"service": settings.SERVICE, "seed": settings.SEED, "ready": True}


# ---- 案件の公開ページ ----
def case_detail(conn, case_id: int) -> dict:
    row = conn.execute("SELECT id, title, place, starts_on FROM cases WHERE id = %s", (case_id,)).fetchone()
    if row is None:
        raise HTTPException(status_code=404, detail="not_found")
    # 教材用の固定の失敗要求：id=900 は開始日が空のため、ここで必ず失敗する
    return {"id": row["id"], "title": row["title"], "place": row["place"], "starts_on": row["starts_on"].strftime("%Y-%m-%d")}


@app.get("/cases", response_class=HTMLResponse)
def cases_page():
    with connect() as conn:
        rows = conn.execute("SELECT id, title FROM cases ORDER BY id").fetchall()
    items = "".join(f'<li><a href="/cases/{r["id"]}">{html.escape(r["title"])}</a></li>' for r in rows)
    return f'<!doctype html><html lang="ja"><meta charset="utf-8"><title>案件の一覧</title><h1>案件の一覧（架空）</h1><ul>{items}</ul></html>'


@app.get("/cases/{case_id}", response_class=HTMLResponse)
def case_page(case_id: int):
    with connect() as conn:
        c = case_detail(conn, case_id)
    return (
        f'<!doctype html><html lang="ja"><meta charset="utf-8"><title>{html.escape(c["title"])}</title>'
        f'<h1>{html.escape(c["title"])}</h1><p>場所：{html.escape(c["place"])}</p><p>開始日：{c["starts_on"]}</p></html>'
    )


@app.get("/api/cases")
def cases_api():
    with connect() as conn:
        return {"cases": conn.execute("SELECT id, title FROM cases ORDER BY id").fetchall()}


@app.get("/api/cases/{case_id}")
def case_api(case_id: int):
    with connect() as conn:
        return case_detail(conn, case_id)


# ---- 企業のご担当者の画面 ----
@app.post("/company/login")
def company_login(body: LoginIn):
    with connect() as conn:
        token = accounts.log_in(conn, body.login_id, body.password)
    if token is None:
        raise HTTPException(status_code=401, detail="login_failed")
    return {"session": token}


@app.get("/company/me")
def company_me(authorization: str | None = Header(default=None)):
    with connect() as conn:
        c = require_contact(conn, authorization)
    return {"login_id": c["login_id"], "company_code": c["company_code"], "display_name": c["display_name"]}


@app.get("/company/invoices")
def company_invoices(authorization: str | None = Header(default=None)):
    with connect() as conn:
        c = require_contact(conn, authorization)
    return {"invoices": partner_client.invoices(c["company_code"])}


@app.post("/company/setup")
def company_setup(body: SetupIn):
    with connect() as conn:
        result = accounts.set_up_password(conn, body.token, body.new_password)
    if result != "ok":
        raise HTTPException(status_code=422, detail=result)
    return {"result": "ok"}


# ---- 運用者用の口 ----
@app.post("/ops/contacts/disable")
def ops_disable(body: DisableIn, authorization: str | None = Header(default=None)):
    require_operator(authorization)
    with connect() as conn:
        return {"disabled": accounts.disable_logins(conn, body.login_ids)}


@app.post("/ops/contacts/{login_id}/setup-link")
def ops_setup_link(login_id: str, authorization: str | None = Header(default=None)):
    require_operator(authorization)
    with connect() as conn:
        contact = known_contact(conn, login_id)
        return {"login_id": login_id, "setup_token": accounts.issue_setup_token(conn, contact)}


@app.post("/ops/contacts/{login_id}/invite")
def ops_invite(login_id: str, authorization: str | None = Header(default=None)):
    require_operator(authorization)
    with connect() as conn:
        return accounts.invite(conn, known_contact(conn, login_id))


@app.get("/ops/contacts/{login_id}/history")
def ops_history(login_id: str, authorization: str | None = Header(default=None)):
    require_operator(authorization)
    with connect() as conn:
        known_contact(conn, login_id)
    return {"login_id": login_id, "notes": partner_client.contact_history(login_id)}


@app.post("/ops/impact-review")
def ops_impact_review(body: ReviewIn, authorization: str | None = Header(default=None)):
    require_operator(authorization)
    if body.exposed_until < body.exposed_from:
        raise HTTPException(status_code=422, detail="invalid_period")
    with connect() as conn:
        if conn.execute("SELECT 1 FROM service_credentials WHERE name = %s", (body.credential,)).fetchone() is None:
            raise HTTPException(status_code=404, detail="not_found")
        return impact.review(conn, body.credential, body.exposed_from, body.start_known, body.exposed_until)
