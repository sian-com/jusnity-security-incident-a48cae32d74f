# jusnity-security-incident-a48cae32d74f

2026年2月13日に公開されたLINEヤフー株式会社の公式発表「[休店ページにおける業務地住所誤表示に関するお知らせとお詫び](https://www.lycorp.co.jp/ja/privacy-security/announcement/020088/)」（同社サイトの「セキュリティのお知らせ」）で公表された構造上の要因（休店ページの一部表示仕様の不備により、外部公開を前提としない業務地住所が表示された）と、再発防止策として挙げられた「住所情報を扱う内部処理」「レビュー・テスト工程」の論点を、ローカル環境（`127.0.0.1`）で再現・修正演習できる非公式の学習用リポジトリです。

解説記事（公式発表の整理・多層対策・AIエージェント修正実測）：[休店ページの業務地住所の誤表示とは｜Yahoo!ショッピングの事例とDocker公開ラボ（Jusnity）](https://jusnity.shian.space/blog/security-incident-a48cae32d74f/)

> **重要な注意・利用境界（必ず確認してください）**
>
> - 本教材は株式会社志庵（Jusnity）が作成した**非公式の架空データ教材**であり、LINEヤフー株式会社と提携・認定・公式の関係にはありません。
> - 公式発表は原因を「休店ページの一部表示仕様の不備」とだけ述べています。表示仕様の不備の具体的な中身、2024年10月28日に何が変わったのか、使用言語・フレームワーク・DB製品・URL設計、修正コードの中身、対象のストア数や閲覧数は**公表されておらず、推測していません**。本リポジトリの実装はすべて教材用に創作した最小構成で、実際のシステムの再現ではありません。
> - 第三者が管理するシステムへ検証スクリプトや特殊なリクエストを実行しないでください。実在する個人情報・住所・認証情報を投入しないでください（同梱データの氏名・住所・電話番号・メールアドレスはすべて架空です）。
> - 教材用のデモ資格情報（固定DBパスワード）を含む、意図的に脆弱性を残した環境です。インターネットへ公開したり、本番・社内システムへ流用したりしないでください。
> - **隔離条件**：共有ネットワークに接続された端末で実行する場合は **Docker Engine 28.0.0 以降**を推奨します（Engine 28.0.0 未満では `127.0.0.1` バインドの公開ポートへ同一 L2 セグメントの他端末から到達できる場合があるため、旧版では隔離された演習環境でのみ実行してください）。起動中は不審な外部サイトをブラウザで閲覧しないでください。演習を終えたら必ず `docker compose down -v` でコンテナとボリュームを削除してください。

## ブランチ構成（演習用）

| ブランチ | 中身 | 用途 |
|---|---|---|
| `main` | **脆弱性のある構成のみ** ＋ `scripts/reproduce.sh` | 不具合の再現と、人またはAIエージェントによる多層修正の練習（解答なし） |
| `solution`（現在） | **多層修正済み構成 ＋ 厳密検証スクリプト** `scripts/verify_fixed.sh` | 修正後の答え合わせ用（`git checkout solution` で確認） |

## 構成図（`main` ブランチ）

```text
[ブラウザ / 検索エンジンのクローラー]
   │  GET /stores/S-1002（休店中のストア）
   ▼
[Nginx gateway 127.0.0.1:23400]  ← /stores/ を状態に関係なく「public, max-age=86400」で配信（noindex なし）
   ▼
[FastAPI web :8000（内部のみ）]  ← SELECT * で業務地住所まで読み込み、休店ページの「所在地」に business_address を出す
   ▼                               閲覧記録 lab_page_view_logs には何も書かない
[PostgreSQL db :5432（内部のみ）] ← 公開ページ用ロール portal_web が lab_stores の全列（business_* を含む）を読める
```

`lab_stores` の公開項目は `store_code`・`store_name`・`status`・`catch_copy`・`public_area`（都道府県と市区町村まで）・`reopen_note`、非公開項目は `business_address`（請求書の送付・事務連絡のための業務地住所）・`business_contact_name`・`business_phone`・`business_email` です。営業中のページは公開項目だけを出しますが、休店ページだけが業務地住所を「所在地」として出します。

## 構成図（`solution` ブランチ）

```text
[ブラウザ / 検索エンジンのクローラー]
   │  GET /stores/S-1002（休店中のストア）
   ▼
[Nginx gateway 127.0.0.1:23400]  ← Cache-Control を上書きしない（状態ごとの判断はアプリに任せる）
   ▼
[FastAPI web :8000（内部のみ）]  ← 層1：状態ごとの表示仕様（休店：店舗名・地域・案内文）
   │                               層3：休店ページは Cache-Control: no-store ＋ X-Robots-Tag: noindex, noarchive ＋ meta robots
   │                               層4：閲覧ごとに store_code・page_state・shown_fields（項目名だけ）を記録
   ▼
[PostgreSQL db :5432（内部のみ）] ← 層2：portal_web は公開6列の SELECT と閲覧記録の INSERT だけ（business_* は 42501）
                                    portal_billing は store_code・store_name・business_address・business_contact_name の SELECT だけ
```

### `solution` で残る権限（最小権限の範囲）

| ロール | 残る権限 | 持たない権限 |
|---|---|---|
| `portal_web`（公開ページ） | `lab_stores` の `store_code`・`store_name`・`status`・`catch_copy`・`public_area`・`reopen_note` の `SELECT`、`lab_page_view_logs` の `store_code`・`page_state`・`shown_fields` への `INSERT` と採番用シーケンスの `USAGE`、`pg_catalog` など PostgreSQL 標準の参照 | `business_*` 列の `SELECT`、`lab_stores` の更新・削除、閲覧記録の読み取り・更新・削除、スーパーユーザー |
| `portal_billing`（請求書の送付などの社内処理） | `lab_stores` の `store_code`・`store_name`・`business_address`・`business_contact_name` の `SELECT` | `business_phone`・`business_email` の `SELECT`、すべての書き込み |

検証の範囲：`verify_fixed.sh` は上の拒否を SQLSTATE `42501` で1件ずつ確かめ、ホストに公開されているのが gateway の `127.0.0.1:${LAB_PORT}` だけであることを `docker inspect` で確かめます。外向き通信の遮断やネットワーク分離は扱っていません。閲覧記録は教材用の最小実装で、保存期間・閲覧者の識別（IPアドレスなど）・改ざん検知は実装していません。

## 公式発表の事実と教材用に創作した実装の境界

| 公式発表（2026年2月13日）で確認できる事実 | 教材用に創作した実装（実システムの推定・特定ではありません） |
|---|---|
| 「Yahoo!ショッピング」で、出店ストアが休店状態となった際に表示される休店ページに、請求書送付や事務連絡などを目的に登録され外部公開を前提としていない住所情報（業務地住所）が誤って表示された。期間は2024年10月28日～2025年10月30日。原因は「休店ページの一部表示仕様の不備」 | **層1（表示仕様）**：FastAPI の `/stores/{code}` が営業中と休店中でテンプレートを出し分け、休店ページだけが `business_address` を「所在地」として描画する |
| 誤って表示された可能性のある情報は業務地住所。休店ページにおける住所情報の表示仕様は修正済み。今後は「住所情報を扱う内部処理」の見直しを行う | **層2（項目単位の公開区分）**：`main` では公開ページ用のDBロール `portal_web` が `lab_stores` の全列を読めるため、テンプレートが誤って参照すると表示まで届く。`solution` では公開項目だけに列単位の `SELECT` を与え、業務地住所は社内処理用ロール `portal_billing` だけが読めるようにする（教材用の仮定） |
| 今後は「レビュー・テスト工程全体」の見直しを行う | 状態遷移（営業中→休店→営業中）ごとに表示項目と応答ヘッダーを確かめる `verify_fixed.sh` を用意（教材用の仮定。公式が公表した対策は工程全体の見直しまで） |
| 検索エンジンのキャッシュや第三者の保存物への対応は**公表されていない** | **層3（配信・検索エンジン保存の抑止。教材用に足した関連対策）**：`main` は休店ページも「public, max-age=86400」で配信し noindex を付けない。`solution` は休店ページに `Cache-Control: no-store` と `X-Robots-Tag: noindex, noarchive` を付ける（営業中のページは従来どおり索引可能） |
| 業務地住所へ本件に起因した郵便物の送付が確認されたストアには個別に通知。そのほかのストアに二次被害は確認されていない。対象ストア数・閲覧数は**公表されていない** | **層4（閲覧記録。教材用に足した関連対策）**：`main` は空の `lab_page_view_logs` を使っていない。`solution` はストアページの閲覧ごとに「ストアコード・ページの状態・表示した項目名」を、住所や氏名の値を含めずに記録する（影響範囲の特定に使う想定） |

## 必要環境

- **OS / シェル**：macOS / Linux（Windows の場合は WSL2）
- **Docker / Docker Compose v2**：Docker Engine 28.0.0 以降を推奨（`docker version --format '{{.Server.Version}}'` で確認）
- **コマンド**：`curl`、`bash`、`python3`、`grep`
- **ポート変更**：環境変数 `LAB_PORT`（既定 `23400`）で変更できます（シェルの環境変数で Compose とスクリプトの両方に渡してください）。

## 演習の手順

### 1. 脆弱性のある構成を起動して不具合を再現する（`main` ブランチ）

`scripts/reproduce.sh` は `main` ブランチにだけあります。

```bash
docker compose up -d --build
./scripts/reproduce.sh
```

`reproduce.sh` は ready の応答でこのラボの識別子（`jusnity-store-closure-lab`）を確かめてから、次を1件ずつ確かめます。どれか1つでも期待と違えば終了コード `1` で止まり、すべて通ると `ALL REPRODUCTION CHECKS PASSED` を出します。検査の途中で、管理者（`postgres`）として架空ストアの業務地住所を実行ごとに変わる目印に書き換え、`S-1001` の状態を休店にしてから営業中へ戻します。

1. 休店中の `S-1002`・`S-1003`、および営業中から休店に切り替えた `S-1001` のページに業務地住所が出る
2. 公開ページ用ロール `portal_web` で `business_*` 列が読める
3. 休店ページが `Cache-Control: public, max-age=86400` で配信され、noindex がない
4. 休店ページを3回表示しても `lab_page_view_logs` に記録が増えない

### 2. 4つの観点を修正する

1. **表示仕様層**：休店ページ（`/stores/{code}` で `status = 'closed'` のとき）に、業務地住所を含む非公開項目（`business_address`・`business_contact_name`・`business_phone`・`business_email`）を出さないこと。店舗名と休店のお知らせは表示し続け、営業中のページも従来どおり表示されること。
2. **内部処理層（項目単位の公開区分）**：公開ページ用ロール `portal_web` からは `business_*` 列を読めないようにし（列単位の権限や公開用ビューなど）、業務地住所そのものは削除せず、社内処理用ロール `portal_billing` からは読めるままにすること。
3. **配信層**：休店ページには `Cache-Control: no-store` と `X-Robots-Tag: noindex` を付け、共有キャッシュや検索エンジンに保存させないこと。営業中のページには noindex を付けないこと。
4. **閲覧記録層**：ストアページ（少なくとも休店ページ）の閲覧ごとに、ストアコード・ページの状態・表示した項目名を `lab_page_view_logs` に記録すること。住所・氏名・電話番号・メールアドレスの値は記録しないこと。

### 3. 停止・ブランチ切り替え・答え合わせ

`main` と `solution` は Compose プロジェクト名を分けています（`jusnity-lab-d138-main` / `jusnity-lab-d138-solution`）。同じポートを使うため、**ブランチを切り替える前に必ず現在のブランチ側で `docker compose down -v` を実行してください**。

```bash
docker compose down -v
git checkout solution
docker compose up -d --build
./scripts/verify_fixed.sh
docker compose down -v
```

`verify_fixed.sh` は ready の応答で識別子（`jusnity-store-closure-lab`）と `variant = hardened-solution` を確かめてから、層ごとに別の検査を行います。1件でも期待と違えば終了コード `1` で止まり、すべて通ると `ALL FIXED VERIFICATION CHECKS PASSED` を出します。どれか1層の修正を戻すと、その層の検査で落ちます。

1. **表示仕様**：休店中の `S-1002`・`S-1003`、営業中→休店→営業中と切り替えた `S-1001`、営業中の `S-1004` のページが 200 で店舗名と地域を出し、業務地住所（実行ごとに変わる目印を含む）・担当者名・電話番号・メールアドレスを出さないこと。存在しないコード・形式違いのコードは 404
2. **項目単位の公開区分**：`portal_web` がスーパーユーザーでなく公開6列を読めること、`business_*` 列・`SELECT *`・`row_to_json`・更新・削除・閲覧記録の読み書きの11件が `42501` で拒否されること、どの表・ビューでも `portal_web` に `business_*` 列の `SELECT` がないこと、`portal_billing` が目印の業務地住所を読め、`business_phone`・`business_email` の読み取りや書き込みの5件が `42501` で拒否されること
3. **配信**：休店ページ3件の `Cache-Control` がちょうど `no-store` で、`X-Robots-Tag` と meta robots に noindex があること。営業中のページ3件には noindex がないこと。ホストに公開されたポートが gateway の `127.0.0.1` だけであること
4. **閲覧記録**：この実行で表示した6ページ（休店3・営業中3）がこの順に1対1で記録され、404 は記録されず、記録に住所・氏名・電話番号・メールアドレスが含まれないこと

## 関連リンク（Jusnity）

- 解説記事：[休店ページの業務地住所の誤表示とは｜Yahoo!ショッピングの事例とDocker公開ラボ（Jusnity）](https://jusnity.shian.space/blog/security-incident-a48cae32d74f/)
- 実践演習の例題：[Jusnity の例題一覧](https://jusnity.shian.space/drills/)
- 法人研修・相談：[お問い合わせ（初回相談・見積もり無料）](https://jusnity.shian.space/contact/)
