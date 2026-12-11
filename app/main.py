"""教材用の架空ストアページ（多層修正済みの構成）。

営業中のストアページと、休店中に表示する休店ページの2種類を出し分ける。
データはすべて架空で、実在の店舗・人物・住所とは関係ない。

修正の層：
  1. 表示仕様：状態ごとに出す項目を決め、休店ページに非公開項目を出さない
  2. 内部処理：公開ページは公開区分の列だけを読む（DB側も列単位の権限で止める）
  3. 配信：休店ページは共有キャッシュ・検索エンジンに保存させない
  4. 閲覧記録：ストアページの閲覧を、住所などの値を含めずに記録する
"""
import html
import os
import re

import psycopg
from fastapi import FastAPI
from fastapi.responses import HTMLResponse, JSONResponse
from psycopg.rows import dict_row

SERVICE_ID = "jusnity-store-closure-lab"
VARIANT = "hardened-solution"
DATABASE_URL = os.environ["DATABASE_URL"]
STORE_CODE_RE = re.compile(r"^S-[0-9]{4}$")

# 層2：項目ごとの公開区分。公開ページの処理が読んでよい列はここに挙げたものだけ。
# business_address などの非公開項目は、DBの権限でも公開ページ用ロールからは読めない。
PUBLIC_STORE_FIELDS = ("store_code", "store_name", "status", "catch_copy", "public_area", "reopen_note")

# 層1：状態ごとの表示仕様。ページに出す項目は公開区分の項目に限る。
DISPLAY_SPEC = {
    "open": ("store_name", "catch_copy", "public_area"),
    "closed": ("store_name", "public_area", "reopen_note"),
}
for _state, _fields in DISPLAY_SPEC.items():
    if not set(_fields) <= set(PUBLIC_STORE_FIELDS):
        raise RuntimeError(f"display spec for {_state!r} contains non-public fields")

# 層3：状態ごとの応答ヘッダー
OPEN_HEADERS = {"Cache-Control": "public, max-age=300"}
CLOSED_HEADERS = {"Cache-Control": "no-store", "X-Robots-Tag": "noindex, noarchive"}

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)


def connect():
    return psycopg.connect(DATABASE_URL, autocommit=True, row_factory=dict_row)


def esc(value) -> str:
    return html.escape("" if value is None else str(value), quote=True)


def page(title: str, body: str, noindex: bool = False) -> str:
    robots = '<meta name="robots" content="noindex, noarchive">' if noindex else ""
    return (
        "<!doctype html>\n"
        '<html lang="ja"><head><meta charset="utf-8">'
        f"{robots}<title>{esc(title)}｜デモストアモール</title></head>"
        f"<body><main>{body}</main></body></html>\n"
    )


def not_found() -> HTMLResponse:
    return HTMLResponse(page("見つかりません", "<p>ストアが見つかりません。</p>"), status_code=404)


@app.get("/ready")
def ready():
    try:
        with connect() as conn:
            n = conn.execute("SELECT count(*) AS n FROM lab_stores").fetchone()["n"]
    except psycopg.Error:
        return JSONResponse({"service": SERVICE_ID, "variant": VARIANT, "db": "unavailable"}, status_code=503)
    return {"service": SERVICE_ID, "variant": VARIANT, "stores_seeded": n}


@app.get("/", response_class=HTMLResponse)
def index():
    with connect() as conn:
        rows = conn.execute("SELECT store_code, store_name FROM lab_stores ORDER BY store_code").fetchall()
    items = "".join(
        f'<li><a href="/stores/{esc(r["store_code"])}">{esc(r["store_name"])}</a></li>' for r in rows
    )
    return page("ストア一覧", f"<h1>デモストアモール</h1><ul>{items}</ul>")


def load_public_store(conn, store_code: str):
    columns = ", ".join(PUBLIC_STORE_FIELDS)
    return conn.execute(f"SELECT {columns} FROM lab_stores WHERE store_code = %s", (store_code,)).fetchone()


def record_view(conn, store_code: str, page_state: str, shown_fields) -> None:
    # 層4：値ではなく項目名だけを残す（住所・氏名・電話番号は記録しない）
    conn.execute(
        "INSERT INTO lab_page_view_logs (store_code, page_state, shown_fields) VALUES (%s, %s, %s)",
        (store_code, page_state, ",".join(shown_fields)),
    )


def render_open(store) -> str:
    body = (
        f'<h1 class="store-name">{esc(store["store_name"])}</h1>'
        f'<p class="catch-copy">{esc(store["catch_copy"])}</p>'
        f'<dl><dt>地域</dt><dd class="area">{esc(store["public_area"])}</dd></dl>'
    )
    return page(store["store_name"], body)


def render_closed(store) -> str:
    # 休店ページ：店舗名・休店のお知らせ・案内文・地域（公開項目）だけを出す
    body = (
        f'<h1 class="store-name">{esc(store["store_name"])}</h1>'
        '<p class="closed-notice">このストアは現在休店中です。</p>'
        f'<p class="reopen-note">{esc(store["reopen_note"])}</p>'
        f'<dl><dt>地域</dt><dd class="area">{esc(store["public_area"])}</dd></dl>'
    )
    return page(f'{store["store_name"]}（休店中）', body, noindex=True)


@app.get("/stores/{store_code}", response_class=HTMLResponse)
def store_page(store_code: str):
    if not STORE_CODE_RE.fullmatch(store_code):
        return not_found()
    with connect() as conn:
        store = load_public_store(conn, store_code)
        if store is None:
            return not_found()
        state = "closed" if store["status"] == "closed" else "open"
        view = {k: store[k] for k in DISPLAY_SPEC[state]}
        record_view(conn, store_code, state, DISPLAY_SPEC[state])
    if state == "closed":
        return HTMLResponse(render_closed(view), headers=CLOSED_HEADERS)
    return HTMLResponse(render_open(view), headers=OPEN_HEADERS)
