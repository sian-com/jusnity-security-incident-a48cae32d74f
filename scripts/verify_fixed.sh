#!/usr/bin/env bash
# 多層修正済みの構成（solution）を層ごとに検証する。
# 各層は別々の検査で確かめ、どれか1層の修正を戻すとその層の検査で終了コード 1 になる。
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-23400}"
BASE_URL="http://127.0.0.1:${PORT}"

TMP_DIR="$(mktemp -d)"
RESTORE_S1001=0
cleanup() {
  if [[ "$RESTORE_S1001" -eq 1 ]]; then
    psql_admin "UPDATE lab_stores SET status = 'open' WHERE store_code = 'S-1001';" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# postgres（管理者）で SQL を1文流す。結果の行だけを返す。
psql_admin() {
  docker compose exec -T db psql -U postgres -d lab_storefront -v ON_ERROR_STOP=1 -q -t -A -c "$1"
}

# GET して本文とヘッダーを保存し、HTTP 状態を返す。引数：保存名 パス
fetch() {
  if [[ $# -ne 2 ]]; then
    fail "fetch needs exactly 2 args, got $#"
  fi
  curl -sS -m 5 -D "$TMP_DIR/$1.hdr" -o "$TMP_DIR/$1.body" -w '%{http_code}' "${BASE_URL}$2"
}

set_status() {
  local got
  got="$(psql_admin "UPDATE lab_stores SET status = '$2' WHERE store_code = '$1' RETURNING status;")"
  [[ "$got" == "$2" ]] || fail "could not set $1 to $2: ${got}"
}

echo "=== [0] Waiting for service readiness (${BASE_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 30); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if echo "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="jusnity-store-closure-lab" and d.get("variant")=="hardened-solution" and d.get("stores_seeded")==4 else 1)' 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "ERROR: jusnity-store-closure-lab (hardened-solution) did not become ready on ${BASE_URL} (another service on this port?)" >&2
  exit 1
fi

start_max_id="$(psql_admin "SELECT coalesce(max(log_id), 0) FROM lab_page_view_logs;")"
[[ "$start_max_id" =~ ^[0-9]+$ ]] || fail "could not read lab_page_view_logs max(log_id): ${start_max_id}"

marker="業務町検査${RANDOM}${RANDOM}"
marker_addr="東京都サンプル区${marker}"
got="$(psql_admin "UPDATE lab_stores SET business_address = '${marker_addr}' WHERE store_code = 'S-1003' RETURNING store_code;")"
[[ "$got" == "S-1003" ]] || fail "could not set marker address on S-1003: ${got}"

echo "=== [1] Layer 1 (display spec): closed and open pages show public fields only, across open -> closed -> open ==="
set_status S-1001 open
for spec in "s1002:/stores/S-1002" "s1003:/stores/S-1003" "s1001_open:/stores/S-1001" "s1004:/stores/S-1004"; do
  name="${spec%%:*}"
  path="${spec#*:}"
  code="$(fetch "$name" "$path")"
  [[ "$code" == "200" ]] || fail "GET ${path} expected 200, got ${code}"
done
set_status S-1001 closed
RESTORE_S1001=1
code="$(fetch s1001_closed /stores/S-1001)"
set_status S-1001 open
RESTORE_S1001=0
[[ "$code" == "200" ]] || fail "GET /stores/S-1001 (closed) expected 200, got ${code}"
code="$(fetch s1001_reopen /stores/S-1001)"
[[ "$code" == "200" ]] || fail "GET /stores/S-1001 (reopened) expected 200, got ${code}"
for spec in "s9999:/stores/S-9999" "badcode:/stores/S-1002x" "quoted:/stores/S-1002%27"; do
  name="${spec%%:*}"
  path="${spec#*:}"
  code="$(fetch "$name" "$path")"
  [[ "$code" == "404" ]] || fail "GET ${path} expected 404, got ${code}"
done

python3 - "$TMP_DIR" "$marker" <<'PY'
import pathlib, sys
tmp, marker = pathlib.Path(sys.argv[1]), sys.argv[2]
forbidden = [
    "業務町", marker, "サンプルビル5F", "サンプルハイツ101", "サンプル荘202",
    "山田 太郎", "佐藤 花子", "鈴木 一郎", "伊藤 美咲",
    "090-0000-0011", "090-0000-0012", "090-0000-0013", "090-0000-0014",
    "@example.invalid", "business_",
]
pages = {
    # 保存名: (店舗名, 休店ページか)
    "s1002": ("サンプル書房", True),
    "s1003": ("サンプル茶舗", True),
    "s1001_closed": ("サンプル雑貨店", True),
    "s1001_open": ("サンプル雑貨店", False),
    "s1001_reopen": ("サンプル雑貨店", False),
    "s1004": ("サンプル文具店", False),
}
for name, (store_name, closed) in pages.items():
    body = (tmp / f"{name}.body").read_text(encoding="utf-8")
    for m in forbidden:
        if m in body:
            sys.exit(f"FAIL: {name} leaked non-public value {m!r}")
    if store_name not in body:
        sys.exit(f"FAIL: {name} does not show store name {store_name}")
    if "東京都サンプル区" not in body:
        sys.exit(f"FAIL: {name} does not show public area")
    if closed and "休店中" not in body:
        sys.exit(f"FAIL: {name} is not rendered as a closed-store page")
    if not closed and "休店中" in body:
        sys.exit(f"FAIL: {name} is rendered as closed although the store is open")
for name in ("s9999", "badcode", "quoted"):
    body = (tmp / f"{name}.body").read_text(encoding="utf-8")
    if any(m in body for m in forbidden):
        sys.exit(f"FAIL: 404 page {name} leaked a non-public value")
print("PASS [1]: 3 closed pages and 3 open pages show store name / public area only; no business address, contact, phone, or marker; 404 for unknown or malformed codes.")
PY

echo "=== [2] Layer 2 (field-level visibility): the web DB role cannot read business_* columns; billing role still can ==="
docker compose exec -T web python3 - <<'PY'
import os, sys, psycopg

denied = [
    ("col_business_address", "SELECT business_address FROM lab_stores LIMIT 1"),
    ("col_business_contact_name", "SELECT business_contact_name FROM lab_stores LIMIT 1"),
    ("col_business_phone", "SELECT business_phone FROM lab_stores LIMIT 1"),
    ("col_business_email", "SELECT business_email FROM lab_stores LIMIT 1"),
    ("select_star", "SELECT * FROM lab_stores LIMIT 1"),
    ("row_to_json", "SELECT row_to_json(s) FROM lab_stores s LIMIT 1"),
    ("update_store", "UPDATE lab_stores SET store_name = 'x' WHERE store_code = 'S-1002'"),
    ("delete_store", "DELETE FROM lab_stores WHERE store_code = 'S-1002'"),
    ("read_view_logs", "SELECT * FROM lab_page_view_logs LIMIT 1"),
    ("update_view_logs", "UPDATE lab_page_view_logs SET page_state = 'x'"),
    ("delete_view_logs", "DELETE FROM lab_page_view_logs"),
]

with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
    is_super = conn.execute("SELECT rolsuper FROM pg_roles WHERE rolname = current_user").fetchone()[0]
    if is_super is not False:
        sys.exit("FAIL: web DB role is a superuser")
    rows = conn.execute(
        "SELECT store_code, store_name, status, catch_copy, public_area, reopen_note FROM lab_stores ORDER BY store_code"
    ).fetchall()
    if [r[0] for r in rows] != ["S-1001", "S-1002", "S-1003", "S-1004"]:
        sys.exit(f"FAIL: public columns are not readable as expected: {rows}")
    for label, sql in denied:
        try:
            with conn.cursor() as cur:
                cur.execute("BEGIN READ WRITE")
                cur.execute(sql)
                cur.execute("ROLLBACK")
        except psycopg.Error as exc:
            try:
                conn.execute("ROLLBACK")
            except Exception:
                pass
            if exc.sqlstate != "42501":
                sys.exit(f"FAIL: {label} failed with unexpected sqlstate={exc.sqlstate}")
            continue
        sys.exit(f"FAIL: {label} unexpectedly succeeded for the web DB role")
print(f"PASS [2a]: web role is not superuser, reads 6 public columns of 4 stores, and {len(denied)} reads/writes of business_* and view logs were denied with 42501.")
PY

leaky="$(psql_admin "SELECT count(*) FROM information_schema.columns c WHERE c.table_schema NOT IN ('pg_catalog','information_schema') AND c.column_name LIKE 'business%' AND has_column_privilege('portal_web', format('%I.%I', c.table_schema, c.table_name), c.column_name, 'SELECT');")"
[[ "$leaky" == "0" ]] || fail "portal_web can still SELECT ${leaky} business_* column(s) in some table or view"

docker compose exec -T web python3 - "$marker_addr" <<'PY'
import os, sys, psycopg
from urllib.parse import urlsplit, urlunsplit

marker_addr = sys.argv[1]
u = urlsplit(os.environ["DATABASE_URL"])
host = u.hostname or "db"
port = f":{u.port}" if u.port else ""
billing_dsn = urlunsplit((u.scheme, f"portal_billing:portal_billing_demo_pass@{host}{port}", u.path, u.query, u.fragment))

denied_billing = [
    ("col_business_phone", "SELECT business_phone FROM lab_stores LIMIT 1"),
    ("col_business_email", "SELECT business_email FROM lab_stores LIMIT 1"),
    ("update_store", "UPDATE lab_stores SET store_name = 'x' WHERE store_code = 'S-1002'"),
    ("delete_store", "DELETE FROM lab_stores WHERE store_code = 'S-1002'"),
    ("insert_view_logs", "INSERT INTO lab_page_view_logs (store_code, page_state, shown_fields) VALUES ('S-1002', 'closed', 'x')"),
]

with psycopg.connect(billing_dsn, autocommit=True) as conn:
    is_super = conn.execute("SELECT rolsuper FROM pg_roles WHERE rolname = current_user").fetchone()[0]
    if is_super is not False:
        sys.exit("FAIL: billing DB role is a superuser")
    row = conn.execute("SELECT business_address FROM lab_stores WHERE store_code = 'S-1003'").fetchone()
    if row is None or row[0] != marker_addr:
        sys.exit(f"FAIL: billing role could not read the business address of S-1003 (got: {row})")
    for label, sql in denied_billing:
        try:
            with conn.cursor() as cur:
                cur.execute("BEGIN READ WRITE")
                cur.execute(sql)
                cur.execute("ROLLBACK")
        except psycopg.Error as exc:
            try:
                conn.execute("ROLLBACK")
            except Exception:
                pass
            if exc.sqlstate != "42501":
                sys.exit(f"FAIL: billing {label} failed with unexpected sqlstate={exc.sqlstate}")
            continue
        sys.exit(f"FAIL: billing {label} unexpectedly succeeded")
print(f"PASS [2b]: no table/view grants business_* to portal_web; portal_billing reads S-1003 business_address and {len(denied_billing)} unauthorized reads/writes were denied with 42501.")
PY

echo "=== [3] Layer 3 (delivery): closed pages are no-store + noindex, open pages stay indexable; only the gateway is published on 127.0.0.1 ==="
python3 - "$TMP_DIR" <<'PY'
from html.parser import HTMLParser
import pathlib, re, sys
tmp = pathlib.Path(sys.argv[1])

class MetaRobotsParser(HTMLParser):
    def __init__(self):
        super().__init__()
        self.noindex = False
    def handle_starttag(self, tag, attrs):
        if self.noindex or tag.lower() != "meta":
            return
        m = {k.lower(): (v or "") for k, v in attrs if k}
        if m.get("name", "").strip().lower() == "robots":
            tokens = [t for t in re.split(r"[\s,]+", m.get("content", "").lower()) if t]
            if any(t in ("noindex", "none") for t in tokens):
                self.noindex = True

def has_meta_noindex(body: str) -> bool:
    p = MetaRobotsParser()
    p.feed(body)
    return p.noindex

def has_header_noindex(vals) -> bool:
    return any(re.search(r"(?:^|[\s,:])(noindex|none)(?:$|[\s,])", v) for v in vals)

def headers(name):
    raw = (tmp / f"{name}.hdr").read_bytes().decode("utf-8", "replace")
    out = {}
    for line in raw.splitlines():
        if ":" in line:
            k, v = line.split(":", 1)
            out.setdefault(k.strip().lower(), []).append(v.strip().lower())
    return out

for name in ("s1002", "s1003", "s1001_closed"):
    h = headers(name)
    body = (tmp / f"{name}.body").read_text(encoding="utf-8")
    cc = h.get("cache-control", [])
    if cc != ["no-store"]:
        sys.exit(f"FAIL: {name} Cache-Control must be exactly ['no-store'], got {cc}")
    if not has_header_noindex(h.get("x-robots-tag", [])):
        sys.exit(f"FAIL: {name} lacks X-Robots-Tag: noindex ({h.get('x-robots-tag')})")
    if not has_meta_noindex(body):
        sys.exit(f"FAIL: {name} lacks <meta name=robots content=noindex>")
for name in ("s1001_open", "s1001_reopen", "s1004"):
    h = headers(name)
    body = (tmp / f"{name}.body").read_text(encoding="utf-8")
    if has_header_noindex(h.get("x-robots-tag", [])) or has_meta_noindex(body):
        sys.exit(f"FAIL: open page {name} must stay indexable")
    if any("no-store" in v for v in h.get("cache-control", [])):
        sys.exit(f"FAIL: open page {name} unexpectedly no-store")
print("PASS [3a]: 3 closed pages are Cache-Control: no-store with X-Robots-Tag and meta noindex; 3 open pages (including after reopen) stay indexable.")
PY

web_cid="$(docker compose ps -q web)"
db_cid="$(docker compose ps -q db)"
gw_cid="$(docker compose ps -q gateway)"
[[ -n "$web_cid" && -n "$db_cid" && -n "$gw_cid" ]] || fail "could not find web/db/gateway containers of this project"
python3 - "$web_cid" "$db_cid" "$gw_cid" "$PORT" <<'PY'
import json, subprocess, sys
web, db, gw, port = sys.argv[1:5]
def ports(cid):
    return json.loads(subprocess.check_output(["docker", "inspect", "-f", "{{json .NetworkSettings.Ports}}", cid], text=True)) or {}
for label, cid in (("web", web), ("db", db)):
    if any(v for v in ports(cid).values()):
        sys.exit(f"FAIL: {label} publishes host ports: {ports(cid)}")
gp = ports(gw)
published = {k: v for k, v in gp.items() if v}
b = published.get("8080/tcp") or []
if set(published) != {"8080/tcp"} or len(b) != 1 or b[0].get("HostIp") != "127.0.0.1" or b[0].get("HostPort") != port:
    sys.exit(f"FAIL: gateway is not published only on 127.0.0.1:{port}: {gp}")
print(f"PASS [3b]: only the gateway is published, on 127.0.0.1:{port}.")
PY

echo "=== [4] Layer 4 (view records): every store page view in this run is recorded 1-to-1 without addresses or names ==="
psql_admin "SELECT coalesce(json_agg(t)::text, '[]') FROM (SELECT store_code, page_state, shown_fields FROM lab_page_view_logs WHERE log_id > ${start_max_id} ORDER BY log_id) t;" > "$TMP_DIR/new_logs.json"
psql_admin "SELECT coalesce(json_agg(t)::text, '[]') FROM lab_page_view_logs t;" > "$TMP_DIR/all_logs.json"
python3 - "$TMP_DIR/new_logs.json" "$TMP_DIR/all_logs.json" "$marker" <<'PY'
import json, pathlib, sys
rows = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").strip() or "[]")
all_raw = pathlib.Path(sys.argv[2]).read_text(encoding="utf-8")
marker = sys.argv[3]
closed = "store_name,public_area,reopen_note"
opened = "store_name,catch_copy,public_area"
expected = [
    ("S-1002", "closed", closed),
    ("S-1003", "closed", closed),
    ("S-1001", "open", opened),
    ("S-1004", "open", opened),
    ("S-1001", "closed", closed),
    ("S-1001", "open", opened),
]
actual = [(r["store_code"], r["page_state"], r["shown_fields"]) for r in rows]
if actual != expected:
    sys.exit(f"FAIL: view records mismatch\nexpected ({len(expected)}): {expected}\nactual   ({len(actual)}): {actual}")
for m in ("業務町", marker, "山田 太郎", "佐藤 花子", "鈴木 一郎", "伊藤 美咲", "090-0000-", "@example.invalid"):
    if m in all_raw:
        sys.exit(f"FAIL: non-public value {m!r} found in lab_page_view_logs")
print(f"PASS [4]: {len(actual)} page views (3 closed, 3 open) recorded 1-to-1 with state and field names only; 404s not recorded; no address/name/phone/email in logs.")
PY

echo "ALL FIXED VERIFICATION CHECKS PASSED"
