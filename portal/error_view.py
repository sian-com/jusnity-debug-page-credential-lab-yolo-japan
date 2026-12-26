"""処理が失敗したときの応答。/api/・/ops/・/company/ は JSON、それ以外は HTML で返す。"""
import html

from fastapi import Request
from fastapi.responses import HTMLResponse, JSONResponse

import settings

JSON_PREFIXES = ("/api/", "/ops/", "/company/")


def error_response(request: Request, exc: Exception):
    summary = f"{type(exc).__name__}: {exc}"
    if request.url.path.startswith(JSON_PREFIXES):
        return JSONResponse(
            {"error": "internal_error", "summary": summary, "settings": settings.VALUES},
            status_code=500,
        )
    rows = "".join(f"<tr><th>{html.escape(k)}</th><td>{html.escape(v)}</td></tr>" for k, v in settings.VALUES.items())
    return HTMLResponse(
        "<!doctype html><html lang=\"ja\"><meta charset=\"utf-8\"><title>エラー</title>"
        f"<h1>処理に失敗しました</h1><p>{html.escape(summary)}</p>"
        f"<h2>実行時の設定</h2><table>{rows}</table></html>",
        status_code=500,
    )
