# google-cloud-terraform

Vertex AI の Gemini にプロンプトを送るためのサービスアカウント（SA）と、
同じプロジェクトの月次予算通知を管理します。SA の鍵は作成しません。

## ディレクトリ構成

- `terraform/gemini` が唯一の実行ルートです。GCS バックエンド、Google provider、
  入力の検証、出力、ロックファイルとモックテストを置きます。
- `terraform/modules/services` は共有 API を有効化します。
- `terraform/modules/inference` は推論用 SA と IAM を管理します。
- `terraform/modules/budget` はプロジェクト番号を取得し、通知先と予算を管理します。

## 認証不要のチェック

Node.js、Python 3.11 以上（標準の `tomllib`）と mise を用意し、設定内容を確認してからリポジトリ直下で実行します。

```sh
mise trust
mise install
mise run check
```

PR と共通の `scripts/check-terraform.sh` は一時的な `TF_DATA_DIR` を使い、
`terraform init -backend=false -lockfile=readonly` を実行し、fmt、validate、
合成データによるルートと各モジュールのモック plan テストを実行します。
TFLint と Trivy も `terraform/` 全体を検査します。
Terraform の検査だけなら `mise run tfcheck` を使います。
`mise run check` は共通のリンターと、Terraform をスタブに置き換えた
タスクの引数・入力チェックのテストも実行します。
どちらも GCS 用の `tfinit` や ADC の設定は不要です。

## 初回の準備

1. 対象プロジェクトを請求先アカウントにリンクします。予算の対象はこのプロジェクトだけです。
2. 専用 GCS バケットを事前に用意し、バージョニングを有効にしてアクセスを制限します。
   state の prefix は `google-cloud-terraform` です。
3. 対象で Service Usage API と Cloud Resource Manager API を事前に有効化します。
   管理用 SA の借用に使うプロジェクトでは IAM Service Account Credentials API も先に有効化します。
   Terraform は対象の Vertex AI、IAM、IAM Service Account Credentials、
   Cloud Monitoring、Cloud Billing Budget の各 API を有効化します。
   有効化済みでも停止せず、別の state と管理が重複しないことを確認します。
   管理から外しても共有 API は無効化しません。
4. 既存の管理用 SA に、以下の権限を準備します。

- state バケットでオブジェクトの一覧、読み書き、削除とロック管理
- 対象プロジェクトでプロジェクト情報の取得、API の有効化と参照、カスタムロールと SA の管理、
  プロジェクトと推論 SA の IAM ポリシーの取得・更新、Monitoring 通知チャンネルの管理
- 割り当て先の対象プロジェクトで `serviceusage.services.use`
  （[予算 API 用の provider 設定](https://registry.terraform.io/providers/hashicorp/google/8.12.0/docs/resources/billing_budget)）
- 請求先アカウントで予算の作成、取得、更新、削除（`billing.budgets.*`）

管理者本人には管理用 SA 上で Service Account Token Creator を付与します。
管理用 ADC を推論アプリに渡さないでください。

## ローカルでの plan と apply

管理専用のシェルでリポジトリ直下から実行します。最初に上記の
`mise trust` と `mise install` を済ませ、次の設定項目を用意してください。

- `TF_STATE_BUCKET` は GCS バケット名
- `TF_SERVICE_ACCOUNT` は管理用 SA のメールアドレス
- `TF_VAR_project_id` は対象のプロジェクト ID
- `TF_VAR_inference_principal` は `user:` に続けて借用する個人の Google アカウントのメールアドレスを 1 件
- `TF_VAR_billing_account_id` はリンク済みの請求先 ID（接頭辞なし、英大文字・数字 6 文字をハイフンで 3 組連結）
- `TF_VAR_monthly_budget` は請求先通貨の基本単位で指定する正の整数（円なら円、米ドルならドル）
- `TF_VAR_budget_email` は予算通知を受け取るメールアドレス 1 件

### 設定の自動読み込み

次のファイルがあれば、mise タスクはこのファイルだけから必要な項目を読みます。
環境変数で設定元を指定する必要はありません。

```text
$HOME/.config/yororaji/infra-config-private/google-cloud-terraform/config.toml
```

管理者本人だけが読み書きできる場所に、上記 7 項目を `[env]` テーブルで保存します。
`TF_VAR_monthly_budget` は引用符なしの正の整数、他は文字列です。
鍵、トークン、ADC、`op://` 参照やシェル式は入れません。
ファイルは TOML データとして読み、mise の信頼対象には加えません。

`gemini:adc` は管理用 SA、`tfinit` はバケット、`gemini:plan` と
`gemini:apply` はバケットと 5 件の `TF_VAR_*` を使います。読み取りに失敗した場合や
必要な項目の不足・形式エラーがある場合は、旧設定で補わずに処理を止めます。
`tfcheck` と `check` に利用者の設定は不要です。

移行中は検証が済むまで旧ファイルを残します。戻す場合は上記の `config.toml` だけを
管理者専用の別の場所へ一時退避します。設定の切り替えだけでは ADC は変わりません。
実作業では GCS バケット、prefix `google-cloud-terraform`、workspace、
対象プロジェクト、請求先、管理用 SA、借用者が意図した対象であることを確認してから、
新たに計算したリソースごとの操作差分を確認します。追加の変数ファイルや CLI 引数で
対象を上書きせず、不一致なら中止します。state 移行や `-reconfigure` は行わず、
保存済み plan は再利用しません。

### 移行中の旧設定（上記ファイルがない場合のみ）

従来のシェル環境、ローカル設定、または 1Password を使えます。

ローカル設定を使う場合は、次のファイルがまだないときだけ例をコピーし、
空欄を手元で埋めます。作成したファイルは Git の管理対象外です。

```sh
cp -n .mise/config.local.toml.example .mise/config.local.toml
```

1Password CLI を使う場合、リポジトリ外のファイルに上記の変数を
`変数名=op://<保管庫>/<項目>/<フィールド>` の形式で 1 行ずつ書きます。
`LOCAL_ENV_FILE` にそのパスを設定し、次のシェル内で以降の手順を実行します。
同じ変数は空欄も含めて `.mise/config.local.toml` から外してください。

```sh
op run --env-file="${LOCAL_ENV_FILE:?}" -- bash
```

### 管理用 ADC と初期化

[権限借用による ADC](https://cloud.google.com/docs/authentication/set-up-adc-local-dev-environment)
はローカルに保存され、他のアプリにも使われます。普段の ADC を上書きしないように、
管理専用の OS ユーザーで実行してください。`TF_SERVICE_ACCOUNT` はこのログインで使います。
管理用 ADC を設定済みならログインは省略できます。

```sh
mise run gemini:adc
mise run tfinit
```

`tfinit` は `TF_STATE_BUCKET` を使い、`terraform/gemini` を初期化します。
バケットの変更を求められたら作業を止め、設定を確認してください。

### 差分を確認して適用する

```sh
mise run gemini:plan
mise run gemini:apply
```

両タスクはバケット名と上記の `TF_VAR_*` 5 件が設定されているかを確認し、
同じバケットで初期化を再実行します。`apply` はその時点の差分を再計算します。
プロジェクト、借用者、請求先と差分を再確認し、適用する場合だけ `yes` を入力します。
適用後に表示される `inference_service_account` が推論用 SA のメールアドレスです。

追加引数は `mise run gemini:plan -- -no-color` のように渡します。
`gemini:apply` は `-no-color`、`-compact-warnings`、`-lock-timeout=...`、
`-parallelism=...` だけを受け付けます。保存済み plan と自動承認は使えません。
`TF_CLI_ARGS`、`TF_CLI_ARGS_init`、`TF_CLI_ARGS_apply` は解除してください。
値や個人設定はコミットせず、state、plan、端末の出力にもアクセスを制限します。

## 推論時の権限借用

出力された SA メールを別の利用者環境の `INFERENCE_SA` に渡します。
指定した本人が Google Cloud CLI にログインし、短期トークンを取得します。
トークンは表示や記録を避け、対象プロジェクトの Vertex AI リクエストにだけ使います。

```sh
gcloud auth login
ACCESS_TOKEN="$(gcloud auth print-access-token --impersonate-service-account="${INFERENCE_SA:?}")"
```

借用者には推論 SA 上で [`iam.serviceAccounts.getAccessToken`](https://cloud.google.com/iam/docs/create-short-lived-credentials-direct)
だけを付与します。推論 SA は [Google の権限表](https://docs.cloud.google.com/gemini/platform/models/access-control)
に従い、対象プロジェクトの `aiplatform.endpoints.predict` だけを受け取ります。
同じ権限で呼べる他のモデルにも適用されます。別途 quota project を指定する構成は対象外です。

## 予算通知の範囲と限界

[月次予算](https://docs.cloud.google.com/billing/docs/how-to/budgets)は
プロジェクト ID から取得した番号で絞り、全サービスの当月実績が
50%、90%、100% に達すると指定の Monitoring メールチャンネルに通知します。
既定の請求先 IAM 宛ての通知はこの予算では無効です。適用後にチャンネルの
有効状態と宛先を確認し、確認メールが届いた場合は認証を完了してください。
迷惑メール設定や配布リストの受信制限も確認します。

通知には遅延があり、集計時点やクレジットの扱いによって最終請求額と差が出ます。
予算に達しても利用は停止せず、クレジット残高を超えない保証もありません。
利用額の上限は将来ランナー側で制御します。

## Vertex AI の支出上限を手動で設定する

[Cloud Billing の支出上限](https://docs.cloud.google.com/billing/docs/how-to/budgets-spend-caps)
が発動すると、対象プロジェクトで **Vertex AI 全体の新規利用が停止** します。
Gemini 以外のモデルや別の利用者にも影響するため、設定前に利用範囲を確認してください。

[REST API](https://docs.cloud.google.com/billing/docs/how-to/budget-api-spend-cap)
では作成時に `spendCap.inputState` を `CONFIGURED` にできますが、
Google provider 8.12.0 には対応する設定がありません。
全サービスの実績を指定先に 50%、90%、100% で通知する Terraform の予算は残します。
通知専用予算は支出上限付きに変換できません。別の予算をコンソールで作成し、
手動で管理します。Terraform には import しません。

Google Cloud と直接契約する請求先（first-party）のみが対象で、再販経由は対象外です。
設定者には通常の予算管理権限に加え、請求先アカウントの
`billing.budgets.configureSpendCap` または対象プロジェクトの
`billing.resourcebudgets.configureSpendCap` が必要です。

1. Google Cloud コンソールの **Billing** で対象の請求先を選び、
   **Budgets & alerts** → **Create new budget** を開きます。
2. **Spend cap enforcement** を選び、通知専用予算と区別できる名前を付けます。
3. **Scope** で **Monthly** 固定を確認し、対象プロジェクトを 1 件、
   サービスは Vertex AI（Gemini Enterprise Agent Platform、
   `aiplatform.googleapis.com`）だけを選びます。
4. **Amount** で **Specified amount** を確認し、**Target amount** に
   希望する月額を入力します。停止までの遅れを見込んで余裕を持たせてください。
5. **Actions** で請求先管理者とプロジェクト所有者へのメール通知を確認します。
   閾値は 50%、80%、100% で、宛先も固定です。**Finish** で保存します。
6. 予算一覧の **Spend cap status** を確認します。**Configured** は設定済みで
   未発動、**Enforced** は利用停止中、**Lifted** は手動解除済みです。

判定には割引やクレジットを差し引く前の定価ベースの推定総額を使います。
停止は即時ではなく、超過分も請求されます。処理中のリクエストは完了まで課金され、
永続的な計算資源やストレージなどの固定費も発生し続けます。
請求額の厳密な上限やクレジット残高内での利用は保証されません。

翌月初に停止は自動解除され、集計額はゼロ、状態は **Configured** に戻ります。
発動中は編集・削除の前に解除が必要です。手動で解除すると、
上限額を引き上げて再設定しない限り、その月は再発動しません。

## バージョンと配布物の確認

2026-12-30 に [Terraform Releases](https://releases.hashicorp.com/terraform/) と
[公式 Registry](https://registry.terraform.io/v1/providers/hashicorp/google)
の安定版を確認し、[Terraform 1.17.3](https://releases.hashicorp.com/terraform/1.17.3/)
と [Google 8.12.0](https://releases.hashicorp.com/terraform-provider-google/8.12.0/)
に固定しました。両方の SHA256SUMS の署名を GPG で検証し、
[公式の主鍵指紋](https://developer.hashicorp.com/well-architected-framework/verify-hashicorp-binary)
`C874 011F 0AB4 0511 0D02 1055 3436 5D94 72D7 468F` と照合しました。
darwin_arm64 と linux_amd64 の ZIP も署名済みの SHA-256 と一致しました。

[HCSEC-2026-64](https://discuss.hashicorp.com/t/78844)
では Terraform と GCP を含む公式 provider の整合性確認が完了し、
公式配布経路にも改変の証拠はありません。両版の署名日はそれぞれ
12 月 2 日と 11 月 17 日で、12 月 5 日の検知以前です。
この事象による影響を示す証拠は確認されていません。

CI は [TFLint 0.66.0](https://github.com/terraform-linters/tflint/releases/tag/v0.66.0)
と [Trivy 0.77.0](https://github.com/aquasecurity/trivy/releases/tag/v0.77.0)
の公式リリースの SHA-256 も照合します。
[3 月の侵害](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23)
対象の Trivy 0.69.4、Docker Hub 版 0.69.5・0.69.6、
trivy-action、setup-trivy は使いません。

更新時は配布元と署名を再確認し、mise と CI の固定値も更新します。
リポジトリ直下で次を実行し、`terraform/gemini/.terraform.lock.hcl` の差分を
レビューしてコミットします。

```sh
terraform -chdir=terraform/gemini providers lock -platform=darwin_arm64 -platform=linux_amd64
```
