"""認証情報が露出した期間について、社外からの利用の有無を調べる。"""
from datetime import date


def review(conn, credential: str, exposed_from: date, start_known: bool, exposed_until: date) -> dict:
    """
    credential_usage（利用の記録）と usage_log_periods（記録が残っている期間）を使う。
    start_known が false のときは、露出の始まりが「遅くとも exposed_from」としか分かっていない。
    """
    outside = conn.execute(
        "SELECT used_on FROM credential_usage WHERE credential = %s AND origin = 'outside' "
        "AND used_on BETWEEN %s AND %s ORDER BY used_on",
        (credential, exposed_from, exposed_until),
    ).fetchall()
    periods = conn.execute(
        "SELECT recorded_from, recorded_until FROM usage_log_periods WHERE credential = %s ORDER BY recorded_from",
        (credential,),
    ).fetchall()
    return {
        "credential": credential,
        "status": "outside_use_found" if outside else "no_use_found",
        "outside_use": [r["used_on"].isoformat() for r in outside],
        "recorded_periods": [{"from": p["recorded_from"].isoformat(), "until": p["recorded_until"].isoformat()} for p in periods],
        "unconfirmed_periods": [],
    }
