-- 教材用の架空ストアデータ（実在の店舗・人物・住所とは関係ありません）

CREATE ROLE portal_web LOGIN PASSWORD 'portal_web_demo_pass';
CREATE ROLE portal_billing LOGIN PASSWORD 'portal_billing_demo_pass';

CREATE TABLE lab_stores (
    store_id              serial PRIMARY KEY,
    store_code            text UNIQUE NOT NULL,
    store_name            text NOT NULL,
    status                text NOT NULL CHECK (status IN ('open', 'closed')),
    catch_copy            text NOT NULL DEFAULT '',
    public_area           text NOT NULL,             -- 公開：都道府県と市区町村まで
    reopen_note           text NOT NULL DEFAULT '',  -- 公開：休店中の案内文
    business_address      text NOT NULL,             -- 非公開：請求書の送付・事務連絡のための業務地住所
    business_contact_name text NOT NULL,             -- 非公開：事務連絡の担当者
    business_phone        text NOT NULL,             -- 非公開
    business_email        text NOT NULL,             -- 非公開
    updated_at            timestamptz NOT NULL DEFAULT now()
);

-- 公開ページの閲覧記録（main では使われていない）
CREATE TABLE lab_page_view_logs (
    log_id       bigserial PRIMARY KEY,
    store_code   text NOT NULL,
    page_state   text NOT NULL,
    shown_fields text NOT NULL,
    viewed_at    timestamptz NOT NULL DEFAULT now()
);

INSERT INTO lab_stores
    (store_code, store_name, status, catch_copy, public_area, reopen_note,
     business_address, business_contact_name, business_phone, business_email)
VALUES
    ('S-1001', 'サンプル雑貨店', 'open', '暮らしの小物をそろえる架空の雑貨店です。', '東京都サンプル区', '',
     '東京都サンプル区業務町1-1-1 サンプルハイツ101', '山田 太郎', '090-0000-0011', 'taro.yamada@example.invalid'),
    ('S-1002', 'サンプル書房', 'closed', '古書と新刊を扱う架空の書店です。', '東京都サンプル区',
     '仕入れのため休店しています。再開日はこのページでお知らせします。',
     '東京都サンプル区業務町2-2-2 サンプルビル5F', '佐藤 花子', '090-0000-0012', 'hanako.sato@example.invalid'),
    ('S-1003', 'サンプル茶舗', 'closed', '日本茶を扱う架空の茶舗です。', '東京都サンプル区',
     '店主の都合により休店しています。',
     '東京都サンプル区業務町3-3-3', '鈴木 一郎', '090-0000-0013', 'ichiro.suzuki@example.invalid'),
    ('S-1004', 'サンプル文具店', 'open', '学用品と事務用品の架空の文具店です。', '東京都サンプル区', '',
     '東京都サンプル区業務町4-4-4 サンプル荘202', '伊藤 美咲', '090-0000-0014', 'misaki.ito@example.invalid');

-- 権限：公開ページ用のロールにも、表のすべての列（業務地住所を含む）を読む権限を渡している
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO portal_web;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO portal_web;

-- 請求書の送付など、業務地住所を本来の目的で使う社内処理のロール
GRANT SELECT ON lab_stores TO portal_billing;
