"""実行時の設定。値は環境変数から読む（すべて教材用の架空の値）。"""
import os

SERVICE = "jusnity-debug-page-credential-lab"
SEED = "case-portal-v1"

NAMES = ("DATABASE_URL", "PARTNERS_URL", "CRM_API_KEY", "BILLING_API_KEY", "OPERATOR_TOKEN")
VALUES = {name: os.environ[name] for name in NAMES}
if not all(VALUES.values()):
    raise RuntimeError("all settings must be non-empty")

DATABASE_URL = VALUES["DATABASE_URL"]
PARTNERS_URL = VALUES["PARTNERS_URL"]
CRM_API_KEY = VALUES["CRM_API_KEY"]
BILLING_API_KEY = VALUES["BILLING_API_KEY"]
OPERATOR_TOKEN = VALUES["OPERATOR_TOKEN"]
