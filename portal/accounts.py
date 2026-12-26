"""
企業のご担当者のログイン。

パスワードは新しい表（passwords）へ移している途中で、まだ登録し直していない利用者の分は、
以前の表（legacy_passwords）に残っている。
"""
import hashlib
import hmac
import secrets

import partner_client

ITERATIONS = 100_000
MIN_LENGTH = 12


def hash_password(password: str) -> str:
    salt = secrets.token_hex(16)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), bytes.fromhex(salt), ITERATIONS).hex()
    return f"pbkdf2${ITERATIONS}${salt}${digest}"


def matches(password: str, stored: str) -> bool:
    _, iterations, salt, digest = stored.split("$")
    got = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), bytes.fromhex(salt), int(iterations)).hex()
    return hmac.compare_digest(got, digest)


def token_hash(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def find_contact(conn, login_id: str) -> dict | None:
    return conn.execute("SELECT * FROM contacts WHERE login_id = %s", (login_id,)).fetchone()


def log_in(conn, login_id: str, password: str) -> str | None:
    """成功したらログイン状態のトークンを返す。"""
    contact = find_contact(conn, login_id)
    if contact is None:
        return None
    current = conn.execute("SELECT * FROM passwords WHERE contact_id = %s", (contact["id"],)).fetchone()
    if current is not None:
        if current["disabled"] or not matches(password, current["password_hash"]):
            return None
    else:
        legacy = conn.execute("SELECT * FROM legacy_passwords WHERE contact_id = %s", (contact["id"],)).fetchone()
        if legacy is None or not matches(password, legacy["password_hash"]):
            return None
    token = secrets.token_urlsafe(32)
    conn.execute(
        "INSERT INTO sessions (token_hash, contact_id, expires_at) VALUES (%s, %s, now() + interval '8 hours')",
        (token_hash(token), contact["id"]),
    )
    return token


def contact_of_session(conn, token: str) -> dict | None:
    return conn.execute(
        "SELECT c.* FROM sessions s JOIN contacts c ON c.id = s.contact_id WHERE s.token_hash = %s AND s.expires_at > now()",
        (token_hash(token),),
    ).fetchone()


def disable_logins(conn, login_ids: list[str]) -> int:
    """緊急時に、指定した利用者のパスワードを一斉に無効にする。"""
    return conn.execute(
        "UPDATE passwords SET disabled = true WHERE contact_id IN (SELECT id FROM contacts WHERE login_id = ANY(%s))",
        (login_ids,),
    ).rowcount


def issue_setup_token(conn, contact: dict) -> str:
    """パスワードの設定に使う、1回限りのトークンを発行する（24時間有効）。"""
    token = secrets.token_urlsafe(32)
    conn.execute(
        "INSERT INTO setup_tokens (token_hash, contact_id, expires_at) VALUES (%s, %s, now() + interval '24 hours')",
        (token_hash(token), contact["id"]),
    )
    return token


def set_password(conn, contact_id: int, password: str) -> None:
    conn.execute(
        "INSERT INTO passwords (contact_id, password_hash) VALUES (%s, %s) "
        "ON CONFLICT (contact_id) DO UPDATE SET password_hash = EXCLUDED.password_hash, disabled = false",
        (contact_id, hash_password(password)),
    )


def set_up_password(conn, token: str, password: str) -> str:
    """設定用のトークンでパスワードを登録する。結果は ok / invalid_token / password_too_short。"""
    row = conn.execute(
        "SELECT * FROM setup_tokens WHERE token_hash = %s AND expires_at > now() FOR UPDATE", (token_hash(token),)
    ).fetchone()
    if row is None:
        return "invalid_token"
    if len(password) < MIN_LENGTH:
        return "password_too_short"
    conn.execute("DELETE FROM setup_tokens WHERE token_hash = %s", (row["token_hash"],))
    set_password(conn, row["contact_id"], password)
    return "ok"


def invite(conn, contact: dict) -> dict:
    """企業のご担当者へ管理画面の利用開始を案内し、案内したことを営業記録に残す。"""
    password = "Lab-" + secrets.token_urlsafe(12)
    set_password(conn, contact["id"], password)
    note_id = partner_client.add_note(
        contact["login_id"],
        "login_guidance",
        f"管理画面の利用開始を案内した（架空）。\nログインID：{contact['login_id']}\nパスワード：{password}",
    )
    return {"login_id": contact["login_id"], "note_id": note_id, "initial_password": password}
