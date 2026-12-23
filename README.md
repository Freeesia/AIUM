# AIUM — AI Usage Monitor

AIUM は、GitHub Copilot、OpenAI Codex、Claude Code の利用状況を確認するための個人用 iOS アプリです。

アプリ本体で利用状況を取得し、ホーム画面やロック画面のウィジェットからすぐ確認できるようにします。主な用途は、利用上限までの残量やリセット時刻の目安を日常的に把握することです。

## 重要な注意

- GitHub 側は GitHub App Device Flow と GitHub Billing API を利用します。現在は個人アカウントへ直接課金される Copilot 使用量を対象とします。
- 表示される利用状況は API レスポンスをもとにした目安です。請求・契約・残量の正式な情報は各サービスの公式画面で確認してください。

## 主な機能

- GitHub Copilot の利用状況表示
- OpenAI Codex の利用状況表示
- Claude Code（Pro / Max）の 5 時間枠・7 日枠の利用率表示
- ホーム画面ウィジェット
- ロック画面ウィジェット
- GitHub / Codex / Claude Code のログイン状態管理（サービスごとに複数アカウント対応）
- 利用上限値の手動補正（GitHub アカウントごと）
- アプリとウィジェット間の利用状況キャッシュ共有

## 実装方針

AIUM は、アプリ本体で認証・取得・保存を行い、ウィジェットは保存済みの利用状況を表示する構成です。

- UI は SwiftUI を中心に実装します。
- ウィジェットは WidgetKit を利用します。
- 認証トークンは Keychain に保存します。
- アプリとウィジェットの共有データは App Groups を利用します。
- サービスごとの取得処理は provider として分離し、API 変更時に差し替えやすい構成にします。

## セットアップ

### 1. XcodeGen をインストールする

```sh
brew install xcodegen
```

### 2. Xcode プロジェクトを生成する

```sh
xcodegen generate
```

生成された `AIUM.xcodeproj` を Xcode で開き、`AIUM` アプリターゲットを実行します。`AIUM.xcodeproj` は生成物のため、リポジトリにはコミットしません。

### 3. Signing & Capabilities を設定する

`AIUM` と `AIUMWidget` の両方で、以下を設定します。

- Team
- Bundle Identifier
- App Groups

標準設定では、App Groups の識別子は `group.com.studiofreesia.aium` です。`AIUM/AIUM.entitlements`、`AIUMWidget/AIUMWidget.entitlements`、`UsageStore.appGroupIdentifier` は同じ値にしてください。

App Group container を取得できない場合、アプリ本体は app-only の Documents 領域にフォールバックして使用量スナップショットを保存します。この領域は Widget Extension から読めないため、ウィジェットには保存済み使用量が表示されません。設定画面の App Group セクションで `Status` が `Shared` になっていることを確認してください。

### 4. GitHub App を設定する

GitHub App を作成し、Device Flow を有効にします。Account permissions の `Plan` を `Read-only` に設定してください。

作成した Client ID は、Swift ファイルや git 管理ファイルに直接書かず、ローカル用 xcconfig から AIUM ターゲットの build setting `GITHUB_OAUTH_CLIENT_ID` に渡します。

`Config/AIUM.xcconfig` には placeholder を置き、`Config/AIUM.local.xcconfig` を optional include します。`Config/AIUM.local.xcconfig` は `.gitignore` 対象です。

ローカルで GitHub ログインを使う場合は、次のファイルを作成してから `xcodegen generate` を実行します。

```xcconfig
// Config/AIUM.local.xcconfig
GITHUB_OAUTH_CLIENT_ID = your_client_id
```

この値が `YOUR_GITHUB_CLIENT_ID` placeholder または空値の場合、アプリは GitHub ログイン処理を開始せず、設定画面にエラーを表示します。

GitHub Appの権限はOAuth scopeではなくApp設定で決まります。Device Flowで取得したGitHub App user access tokenとrefresh tokenはKeychainに保存し、access tokenの期限切れ前に自動更新します。

設定画面では認証コードをコピーしてアプリ内Safariを開きます。GitHubで承認が完了するとブラウザシートは自動で閉じます。

利用状況取得はGitHub Billing APIの`2026-03-10` versionに依存します。OrganizationやEnterpriseで管理・課金されているCopilot seatは個人向けendpointの対象外です。

### 5. Codex 認証を設定する

Codex 側の認証・利用状況取得には、Codex アプリの login client ID と ChatGPT backend の Codex usage endpoint を利用します。

`Config/AIUM.xcconfig` には現在確認できている `CODEX_OAUTH_CLIENT_ID` を設定しています。この値は公開クライアントIDであり secret ではありませんが、OpenAI 側で変更される可能性があります。変更が必要な場合は、GitHub と同じく `Config/AIUM.local.xcconfig` で上書きしてから `xcodegen generate` を実行します。

```xcconfig
// Config/AIUM.local.xcconfig
CODEX_OAUTH_CLIENT_ID = app_xxx
```

この値が `YOUR_CODEX_CLIENT_ID` placeholder または空値の場合、アプリは Codex ログイン処理を開始せず、設定画面にエラーを表示します。

利用状況取得は `https://chatgpt.com/backend-api/wham/usage` を呼び出し、保存済みの `accountId` がある場合は `ChatGPT-Account-Id` ヘッダーに付与します。設定画面・使用量カード・リセット確認画面の接続先には、`https://chatgpt.com/backend-api/profiles/me` の `profile_details.display_name`（ChatGPTアプリのプロフィール名）を表示します。

プロフィール名はログイン時、使用量の更新時、設定画面を開いたときに取得し、認証情報とともにKeychainへ保存します。既存のログイン情報でも再ログインは不要です。取得に失敗した場合は保存済みのプロフィール名を使い、使用量の更新は継続します。プロフィール名がない場合は名前欄を表示しません。

この部分はサービス側の変更によって仕様が変わる可能性があります。

### 6. Claude Code 認証を設定する

Claude Code 側は、Claude Code CLI と同じ OAuth クライアントで Authorization Code Flow + PKCE を行い、`https://api.anthropic.com/api/oauth/usage` から 5 時間枠と 7 日枠の利用率を取得します。Claude Pro / Max アカウントが対象です。要求するスコープは利用状況の取得に必要な `user:profile` のみです。

`Config/AIUM.xcconfig` には現在確認できている `CLAUDE_CODE_OAUTH_CLIENT_ID` を設定しています。公開クライアントIDであり secret ではありませんが、Anthropic 側で変更される可能性があります。変更が必要な場合は `Config/AIUM.local.xcconfig` で上書きしてから `xcodegen generate` を実行します。

```xcconfig
// Config/AIUM.local.xcconfig
CLAUDE_CODE_OAUTH_CLIENT_ID = xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
```

この OAuth クライアントはリダイレクト先として `http://localhost:<port>/callback` のみを受け付けます。そのため、サインイン中はアプリがループバックインターフェースで一時的に待ち受け、`ASWebAuthenticationSession` で開いた認可画面からのリダイレクトを受け取ります。受け取った後はアプリ専用スキーム `aium-claude-code://` に転送してシートを閉じ、`state` を検証してからトークンを交換します。

設定画面と使用量カードの接続先には、`https://api.anthropic.com/api/oauth/profile` の `account.display_name`（未設定なら `full_name`）を表示します。メールアドレスは表示しません。取得に失敗した場合は保存済みの名前を使い、名前がない場合は名前欄を表示しません。

エンドポイント・レスポンス形式・認証フローは非公開仕様のため、予告なく変わる可能性があります。取得に失敗した場合は Claude Code のエラーとしてカードに表示します。詳細は `docs/API_NOTES.md` を参照してください。

### 7. 実行する

アプリを起動し、各サービスにログインして利用状況を更新します。その後、iOS のウィジェット追加画面から AIUM のウィジェットを追加します。

## 使い方

1. アプリを起動する
2. GitHub・Codex・Claude Code のいずれかにログインする
3. 利用状況を更新する
4. 必要に応じて利用上限値を手動で補正する
5. ホーム画面またはロック画面にウィジェットを追加する

ホーム画面の小ウィジェットは表示するプロバイダーを 1 つ、中ウィジェットは左右に並べるプロバイダーを 2 つ、ウィジェットの編集画面から選択できます。未設定の場合、小は GitHub Copilot、中は GitHub Copilot と OpenAI Codex を表示します。OpenAI Codex と Claude Code は、5 時間枠・1 週間枠をリングで表示します。

設定画面の「アカウントを追加」から、サービスごとに複数のアカウントを登録できます。GitHub と Codex で別のアカウントを追加するときは、承認前にブラウザ側でアカウントを切り替えてください。登録済みのアカウントで再度サインインした場合は、そのアカウントの認証情報を更新します。

アカウントが複数あるサービスでは、ウィジェットの編集画面の「アカウント」で表示対象を選べます。未選択の場合は最初に登録したアカウントを表示します。中ウィジェットでは、同じサービスの 2 アカウントを並べることもできます。

ウィジェットは 5 分ごとに App Group 共有領域の利用状況キャッシュを読み直すように要求します。実際の再描画タイミングは iOS の更新スケジュールに従うため、リアルタイム更新を保証するものではありません。

iOS 27 以降では、ロック画面の円形・長方形ウィジェットを編集し、「アクション」でタップ時に実行するアプリやショートカットを選べます。たとえば、プロバイダーを GitHub Copilot、アクションを GitHub に設定すると、利用状況を確認して GitHub を開けます。OpenAI Codex の場合は ChatGPT を選択します。起動先はプロバイダーから自動設定されないため、ウィジェットごとに選択してください。アクション未設定時は利用状況のみを表示します。

iOS 26 以下では従来のプロバイダー設定とタップ動作を維持します。iOS 27 への更新時はウィジェットの構成が変わるため、既存のロック画面ウィジェットの設定を確認し、必要に応じて再設定または追加し直してください。

## データの扱い

AIUM は、利用状況の表示に必要な情報を端末内に保存します。

- 認証トークン: Keychain（アカウントごとに 1 項目）
- 利用状況キャッシュ: App Group 共有領域
- 表示設定・手動補正値: 端末内ストレージ

外部サーバーへの独自送信やクラウド同期は前提としていません。

## 既知の制限

- Codex と Claude Code の利用状況取得は非公開 API に依存するため、サービス側の変更で突然動作しなくなる可能性があります。
- Claude Code の usage endpoint は短時間に繰り返し呼ぶと HTTP 429 を返すことがあります。
- 取得できる利用状況は、アカウント種別・契約プラン・サービス側の状態によって変わる可能性があります。
- ウィジェットの更新タイミングは iOS によって制御されます。
- 公開配布する場合は、利用規約の確認、プライバシーポリシーの整備が必要です。

## ライセンス

このリポジトリのライセンスに従います。

## バージョン管理とリリース手順

アプリのバージョンは [GitVersion](https://gitversion.net/) を使って Git 履歴・タグから自動生成します。

### バージョン決定ルール

| ビルド種別 | `MARKETING_VERSION` | `CURRENT_PROJECT_VERSION` |
|---|---|---|
| 通常 CI ビルド（`main` ブランチ等） | GitVersion の `MajorMinorPatch` | `GITHUB_RUN_NUMBER.GITHUB_RUN_ATTEMPT` |
| タグ付きリリース（`vX.Y.Z`） | タグのバージョン（例: `1.2.0`） | 同上 |
| ローカル Debug ビルド | `0.0.0`（フォールバック） | `1`（フォールバック） |

- `MARKETING_VERSION` は prerelease label を含まない `MajorMinorPatch` 形式です（例: `1.2.0`）。
- `CURRENT_PROJECT_VERSION` は rerun 時も衝突しません（run attempt が異なるため）。

### リリースタグの打ち方

App Store へ公開するバージョンをリリースする場合は、`main` ブランチに `vX.Y.Z` 形式のタグを打ちます。

```sh
git tag v1.2.0
git push origin v1.2.0
```

タグを打つと TestFlight ワークフローが実行され、対応するバージョン（例: `1.2.0`）で公開用の TestFlight ビルドとしてアップロードされます。

### タグなし通常ビルドのバージョン

最後のタグ以降のコミットは GitVersion が `Patch` を自動インクリメントします。たとえば最後のタグが `v1.2.0` で 3 コミット進んでいる場合、`MARKETING_VERSION` は `1.2.3` になります。

```sh
# 現在のバージョンを確認（GitVersion がインストール済みの場合）
dotnet gitversion
```
