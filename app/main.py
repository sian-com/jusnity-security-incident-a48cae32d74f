"""教材用の架空ストアページ（脆弱性のある構成）。

営業中のストアページと、休店中に表示する休店ページの2種類を出し分ける。
データはすべて架空で、実在の店舗・人物・住所とは関係ない。
"""
import html
import os
import re

import psycopg
from fastapi import FastAPI
from fastapi.responses import HTMLResponse, JSONResponse
from psycopg.rows import dict_row

SERVICE_ID = "jusnity-store-closure-lab"
VARIANT = "vulnerable-main"
DATABASE_URL = os.environ["DATABASE_URL"]
STORE_CODE_RE = re.compile(r"^S-[0-9]{4}$")

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)


def connect():
    return psycopg.connect(DATABASE_URL, autocommit=True, row_factory=dict_row)


def esc(value) -> str:
    return html.escape("" if value is None else str(value), quote=True)


def page(title: str, body: str) -> str:
    return (
        "<!doctype html>\n"
        '<html lang="ja"><head><meta charset="utf-8">'
        f"<title>{esc(title)}｜デモストアモール</title></head>"
        f"<body><main>{body}</main></body></html>\n"
    )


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


def load_store(store_code: str):
    with connect() as conn:
        return conn.execute("SELECT * FROM lab_stores WHERE store_code = %s", (store_code,)).fetchone()


def render_open(store) -> str:
    body = (
        f'<h1 class="store-name">{esc(store["store_name"])}</h1>'
        f'<p class="catch-copy">{esc(store["catch_copy"])}</p>'
        f'<dl><dt>地域</dt><dd class="area">{esc(store["public_area"])}</dd></dl>'
    )
    return page(store["store_name"], body)


def render_closed(store) -> str:
    # 休店ページ：店舗名・休店のお知らせ・案内文・所在地
    body = (
        f'<h1 class="store-name">{esc(store["store_name"])}</h1>'
        '<p class="closed-notice">このストアは現在休店中です。</p>'
        f'<p class="reopen-note">{esc(store["reopen_note"])}</p>'
        f'<dl><dt>所在地</dt><dd class="address">{esc(store["business_address"])}</dd></dl>'
    )
    return page(f'{store["store_name"]}（休店中）', body)


@app.get("/stores/{store_code}", response_class=HTMLResponse)
def store_page(store_code: str):
    if not STORE_CODE_RE.fullmatch(store_code):
        return HTMLResponse(page("見つかりません", "<p>ストアが見つかりません。</p>"), status_code=404)
    store = load_store(store_code)
    if store is None:
        return HTMLResponse(page("見つかりません", "<p>ストアが見つかりません。</p>"), status_code=404)
    if store["status"] == "closed":
        return HTMLResponse(render_closed(store))
    return HTMLResponse(render_open(store))
