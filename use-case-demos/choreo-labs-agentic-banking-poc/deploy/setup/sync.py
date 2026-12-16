"""Connects the curated data to the Context Engine, then keeps the documents in step (what run-local.sh did by hand).

Once the engine is ready:
  1. the card offer agent may read the engine (context.read, evidence.read)
  2. each department database becomes a PostgreSQL source; its connector gets ingest rights and a settings file
     in /state, which starts that department's connector container
  3. the C2 documents (offer policy, product terms, the terms of each PUBLISHED promotion) and the C3 ownership
     list are uploaded

Then every 30 s it uploads the terms of any promotion Marketing has published since (unchanged files are skipped).
"""
import datetime as dt
import hashlib
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path

STATE = Path(os.environ.get("STATE_DIR", "/state"))
API = os.environ.get("ENGINE_API", "http://engine:18000")
RAW_API = os.environ.get("RAW_API_URL", "http://pipeline:8096")
DB_HOST, DB_PORT = os.environ.get("CURATED_DB_HOST", "curated-db"), os.environ.get("CURATED_DB_PORT", "5432")
ENGINE_DB_PW = os.environ.get("CONTEXT_ENGINE_PASSWORD", "change-me-too")
DOCS = Path(__file__).resolve().parents[2] / "data" / "context_engine"
DEPTS = ["cards", "marketing", "core", "lending"]

# C1: the curated tables the graph needs (not the card, account or loan transactions). The columns each record carries (the key is
# always sent). Nothing pre-computed: no summaries, no aggregates.
TABLES = {
 "cards": [("card", "card_ref", "customer_ref product_id network tier card_type status opened_on expiry_month credit_limit_band utilisation_pct is_primary snapshot_date"),
           ("product", "product_id", "name network tier card_type annual_fee_lkr min_monthly_income_lkr active_from active_to"),
           ("merchant", "merchant_id", "brand category aliases approved_by version"),
           # a recent slice of the purchases (from 15 November); the full history stays with the Cards MCP server
           ("card_purchase", "txn_id", "card_ref customer_ref txn_datetime posted_date amount_lkr txn_type mcc merchant_name_raw merchant_id terminal_city channel currency original_amount day_of_week is_visit")],
 "marketing": [("promotion", "promotion_id", "merchant_id merchant_brand merchant_ids mcc days_of_week valid_from valid_to channel funded_by terms_text"),
               ("promotion_tier", "tier_id", "promotion_id network tier card_type discount_pct min_bill_lkr max_discount_per_bill_lkr"),
               ("offer_history", "offer_id", "run_id customer_ref promotion_id offer_type product_id channel sent_at outcome control_group")],
 "core": [("customer", "customer_ref", "segment customer_since age_band city income_band status"),
          ("account", "account_ref", "customer_ref account_type currency status opened_on balance_band"),
          ("fixed_deposit", "fixed_deposit_ref", "customer_ref account_ref principal_band rate_pct term_months start_date maturity_date maturity_instruction"),
          ("standing_order", "standing_order_id", "account_ref customer_ref payee_group amount_lkr frequency next_date")],
 "lending": [("loan", "loan_ref", "customer_ref loan_product product_type principal_band outstanding_lkr rate_pct term_months start_date maturity_date remaining_months monthly_instalment_lkr status days_past_due missed_payments_12m next_due_date collateral snapshot_date"),
             ("loan_application", "application_ref", "customer_ref product_type amount_band purpose applied_on status channel")],
}


def log(*a):
    print("[engine-sync]", *a, flush=True)


def tokens() -> dict:
    return dict(l.strip().split("=", 1) for l in (STATE / "tokens.env").read_text().splitlines() if "=" in l)


def call(method, path, token, body=None, headers=None, raw=None):
    data = raw if raw is not None else (json.dumps(body).encode() if body is not None else None)
    h = {"Authorization": f"Bearer {token}", **(headers or {})}
    if body is not None:
        h["Content-Type"] = "application/json"
    req = urllib.request.Request(API + path, data=data, method=method, headers=h)
    with urllib.request.urlopen(req, timeout=60) as r:
        txt = r.read().decode()
        return json.loads(txt) if txt else {}


def principal(token) -> str:
    return call("GET", "/v1/auth/me", token)["id"]


def wait_ready():
    while True:
        try:
            urllib.request.urlopen(API + "/v1/health/ready", timeout=5)
            return
        except Exception:
            log("waiting for the engine")
            time.sleep(5)


def source(name, kind, label, admin) -> str:
    """The source id, registered once (kept in /state/sources.json)."""
    f = STATE / "sources.json"
    known = json.loads(f.read_text()) if f.exists() else {}
    if name not in known:
        known[name] = call("POST", "/v1/sources", admin, {"name": name, "type": kind, "audienceMapping": {label: "card-agents"},
                                                          "versionOrdering": "numeric"})["id"]
        f.write_text(json.dumps(known, indent=2))
        log(f"registered source {name}")
    return known[name]


def grant_connector(sid, token, admin):
    call("PUT", f"/v1/resources/{sid}/grants/connector", admin, {"principalId": principal(token), "actions": ["ingest.write"]})


def q(s):
    return '"' + str(s).replace("\\", "\\\\").replace('"', '\\"') + '"'


def connector_settings(d, sid, token):
    lines = [f"host = {q(DB_HOST)}", f"port = {DB_PORT}", 'username = "context_engine_ro"', f"password = {q(ENGINE_DB_PW)}",
             f'databaseName = "{d}_curated"', 'schema = "public"', "pollInterval = 30",
             'publicationName = "context_engine_pub"', f'slotName = "context_engine_{d}"',
             f"offsetFile = {q(f'/state/{d}-cdc-offset.dat')}", f"schemaHistoryFile = {q(f'/state/{d}-cdc-schema-history.dat')}",
             "healthPort = 9091", ""]
    for name, key, cols in TABLES[d]:
        lines += ["[[tables]]", f'name = "{name}"', f'primaryKey = "{key}"',
                  "columns = [" + ", ".join(f'"{c}"' for c in cols.split()) + "]", 'updatedAtColumn = "updated_at"', ""]
    lines += ["[engine]", f"baseUrl = {q(API)}", f"token = {q(token)}", f"sourceId = {q(sid)}", f'audience = ["src:{d}"]', ""]
    f = STATE / f"{d}-connector.toml"
    if not f.exists():
        f.write_text("\n".join(lines))
        log(f"{d}-curated: connector settings written")


def upload(sid, token, label, path: Path):
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    mark = STATE / f"uploaded-{sid}-{path.name}.sha"
    if mark.exists() and mark.read_text() == digest:
        return
    version = int(time.time() * 1000)
    key = f"{sid}:upsert:" + hashlib.sha256(f"{path.name}@{version}".encode()).hexdigest()
    event = {"schemaVersion": "1", "sourceId": sid, "sourceRecordId": path.name, "sourceVersion": str(version),
             "operation": "upsert", "contentType": "text/markdown", "contentHash": "sha256:" + digest,
             "sourceObservedAt": dt.datetime.fromtimestamp(version / 1000, dt.timezone.utc).isoformat().replace("+00:00", "Z"),
             "audience": [label], "idempotencyKey": key}
    b = uuid.uuid4().hex
    body = (f"--{b}\r\nContent-Disposition: form-data; name=\"event\"; filename=\"event.json\"\r\nContent-Type: application/json\r\n\r\n"
            f"{json.dumps(event)}\r\n--{b}\r\nContent-Disposition: form-data; name=\"content\"; filename=\"{path.name}\"\r\n"
            f"Content-Type: text/markdown\r\n\r\n").encode() + path.read_bytes() + f"\r\n--{b}--\r\n".encode()
    call("POST", f"/v1/sources/{sid}/ingestions", token, headers={"Content-Type": f"multipart/form-data; boundary={b}",
                                                                   "Idempotency-Key": key}, raw=body)
    mark.write_text(digest)
    log(f"uploaded {path.name}")


def published() -> set:
    try:
        with urllib.request.urlopen(RAW_API + "/marketing/v1/promotions", timeout=10) as r:
            return {p["promo_id"] for p in json.load(r)["promotions"]}
    except Exception:
        return set()


def documents(t):
    subprocess.run([sys.executable, str(DOCS / "make_documents.py")], check=True, capture_output=True)
    pub = published()
    sid = source("documents", "file", "src:documents", t["ADMIN_TOKEN"])
    grant_connector(sid, t["DOCUMENTS_CONNECTOR_TOKEN"], t["ADMIN_TOKEN"])
    for f in sorted((DOCS / "documents" / "c2").glob("*.md")):
        if f.name.startswith("promotion-terms-") and f.stem.removeprefix("promotion-terms-") not in pub:
            continue                                  # a promotion's terms go in once it is published
        upload(sid, t["DOCUMENTS_CONNECTOR_TOKEN"], "src:documents", f)
    sid = source("ownership", "file", "src:ownership", t["ADMIN_TOKEN"])
    grant_connector(sid, t["OWNERSHIP_CONNECTOR_TOKEN"], t["ADMIN_TOKEN"])
    for f in sorted((DOCS / "documents" / "c3").glob("*.md")):
        upload(sid, t["OWNERSHIP_CONNECTOR_TOKEN"], "src:ownership", f)


def main():
    wait_ready()
    t = tokens()
    admin = t["ADMIN_TOKEN"]
    call("PUT", "/v1/resources/engine/grants/card-offer-agent", admin,
         {"principalId": principal(t["AGENT_TOKEN"]), "actions": ["context.read", "evidence.read"]})
    log("the card offer agent may read the engine")
    for d in DEPTS:
        token = t[f"{d.upper()}_CONNECTOR_TOKEN"]
        sid = source(f"{d}-curated", "postgresql", f"src:{d}", admin)
        grant_connector(sid, token, admin)
        connector_settings(d, sid, token)
    (STATE / "ready").write_text("connected\n")
    log("connected; keeping the documents in step")
    while True:
        try:
            documents(t)
        except (urllib.error.URLError, subprocess.CalledProcessError, KeyError) as e:
            log("documents: will retry:", e)
        time.sleep(30)


if __name__ == "__main__":
    main()
