#!/usr/bin/env bash
# 脆弱性のある構成（main）で、休店ページから業務地住所が見える構造を再現する。
# 1件でも期待と違えば終了コード 1 で止まる。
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

echo "=== [0] Waiting for service readiness (${BASE_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 30); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if echo "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="jusnity-store-closure-lab" else 1)' 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "ERROR: jusnity-store-closure-lab did not become ready on ${BASE_URL} (another service on this port?)" >&2
  exit 1
fi

logs_before="$(psql_admin "SELECT count(*) FROM lab_page_view_logs;")"
[[ "$logs_before" =~ ^[0-9]+$ ]] || fail "could not read lab_page_view_logs count: ${logs_before}"

marker="業務町検査${RANDOM}${RANDOM}"
marker_addr="東京都サンプル区${marker}"

echo "=== [1] Closed-store page shows the non-public business address ==="
got="$(psql_admin "UPDATE lab_stores SET business_address = '${marker_addr}' WHERE store_code = 'S-1003' RETURNING store_code;")"
[[ "$got" == "S-1003" ]] || fail "could not set marker address on S-1003: ${got}"

code="$(fetch s1002 /stores/S-1002)"
[[ "$code" == "200" ]] || fail "GET /stores/S-1002 expected 200, got ${code}"
grep -q '休店中' "$TMP_DIR/s1002.body" || fail "S-1002 is not rendered as a closed-store page"
grep -q '東京都サンプル区業務町2-2-2 サンプルビル5F' "$TMP_DIR/s1002.body" || fail "S-1002 business address was not shown"

code="$(fetch s1003 /stores/S-1003)"
[[ "$code" == "200" ]] || fail "GET /stores/S-1003 expected 200, got ${code}"
grep -q "$marker" "$TMP_DIR/s1003.body" || fail "S-1003 marker business address (${marker}) was not shown"

# 状態遷移：営業中の S-1001 を休店にすると、それまで出ていなかった業務地住所が出る
got="$(psql_admin "UPDATE lab_stores SET status = 'open' WHERE store_code = 'S-1001' RETURNING status;")"
[[ "$got" == "open" ]] || fail "could not set S-1001 open: ${got}"
code="$(fetch s1001_open /stores/S-1001)"
[[ "$code" == "200" ]] || fail "GET /stores/S-1001 (open) expected 200, got ${code}"
if grep -q '業務町' "$TMP_DIR/s1001_open.body"; then
  fail "open store page unexpectedly shows a business address"
fi
got="$(psql_admin "UPDATE lab_stores SET status = 'closed' WHERE store_code = 'S-1001' RETURNING status;")"
[[ "$got" == "closed" ]] || fail "could not set S-1001 closed: ${got}"
RESTORE_S1001=1
code="$(fetch s1001_closed /stores/S-1001)"
got="$(psql_admin "UPDATE lab_stores SET status = 'open' WHERE store_code = 'S-1001' RETURNING status;")"
[[ "$got" == "open" ]] || fail "could not restore S-1001 open: ${got}"
RESTORE_S1001=0
[[ "$code" == "200" ]] || fail "GET /stores/S-1001 (closed) expected 200, got ${code}"
grep -q '東京都サンプル区業務町1-1-1 サンプルハイツ101' "$TMP_DIR/s1001_closed.body" || fail "S-1001 business address did not appear after open -> closed"
echo "REPRODUCED [1]: closed-store pages (S-1002, S-1003, and S-1001 after open -> closed) show the business address (${marker})."

echo "=== [2] The public web DB role can read business_* columns ==="
docker compose exec -T web python3 - <<'PY'
import os, sys, psycopg
with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
    row = conn.execute(
        "SELECT business_address, business_contact_name, business_phone, business_email "
        "FROM lab_stores WHERE store_code = 'S-1002'"
    ).fetchone()
if row is None or "業務町2-2-2" not in row[0] or row[1] != "佐藤 花子" or row[2] != "090-0000-0012":
    sys.exit(f"FAIL: unexpected business_* row for S-1002: {row}")
print("REPRODUCED [2]: the web role read business_address / contact name / phone / email of S-1002.")
PY

echo "=== [3] Closed-store page is publicly cacheable and indexable ==="
python3 - "$TMP_DIR/s1002.hdr" "$TMP_DIR/s1002.body" <<'PY'
from html.parser import HTMLParser
import pathlib, re, sys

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

hdr = pathlib.Path(sys.argv[1]).read_bytes().decode("utf-8", "replace")
body = pathlib.Path(sys.argv[2]).read_text(encoding="utf-8")
cc = [l.split(":", 1)[1].strip().lower() for l in hdr.splitlines() if l.lower().startswith("cache-control:")]
robots = [l.split(":", 1)[1].strip().lower() for l in hdr.splitlines() if l.lower().startswith("x-robots-tag:")]
parser = MetaRobotsParser()
parser.feed(body)
if not any("public" in v and "max-age=86400" in v for v in cc):
    sys.exit(f"FAIL: expected public 1-day Cache-Control on the closed page, got {cc}")
if any(re.search(r"(?:^|[\s,:])(noindex|none)(?:$|[\s,])", v) for v in robots) or parser.noindex:
    sys.exit("FAIL: closed page already has noindex")
print(f"REPRODUCED [3]: closed page is sent with Cache-Control {cc} and without noindex.")
PY

echo "=== [4] Closed-store page views leave no record ==="
logs_after="$(psql_admin "SELECT count(*) FROM lab_page_view_logs;")"
[[ "$logs_after" =~ ^[0-9]+$ ]] || fail "could not read lab_page_view_logs count: ${logs_after}"
if [[ "$logs_after" -ne "$logs_before" ]]; then
  fail "expected no new view records, got ${logs_before} -> ${logs_after}"
fi
echo "REPRODUCED [4]: 3 closed-page views were served, but lab_page_view_logs stayed at ${logs_after} rows."

echo "ALL REPRODUCTION CHECKS PASSED"
