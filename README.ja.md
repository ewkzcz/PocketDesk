# PocketDesk

[简体中文](README.zh.md) · [English](README.md) · [العربية](README.ar.md) · [Français](README.fr.md) · [Русский](README.ru.md) · [Español](README.es.md)

**概要：** Mac で動作する AI コーディングツールを、チャット形式の Android アプリから操作できます。

**接続方法：** ローカルネットワーク、または Tailscale によるリモート接続。

**主な機能：**

1. Claude Code、Codex、Pi、DSH をスマートフォンから利用。
2. パソコンの CC Switch に保存された設定を使って、プロバイダー、モデル、skill を切り替え。
3. パソコンのファイルやフォルダーを閲覧し、文書を読んだり簡単な編集をしたりできます。
4. 端末間でファイルを転送。ワンタップでパソコンの画面を撮影してスマートフォンに送信。
5. Markdown、Mermaid、PPT、DOCX、数式、横幅の広い表をアプリ内で表示。
6. プリセットアシスタント、お気に入り、クリップボード、プロンプトライブラリ。
7. テーマを選び、自分と各 AI に別々のアバターを設定。

リモート接続には Tailscale を使います。Clash Verge の TUN モードを使う場合は、DNS 通信をプロキシ内に保つため、Tailscale の **Use Tailscale DNS settings** をオフにしてください。

<img src="assets/ja/phone-sessions.webp" width="240" alt="チャット一覧"> <img src="assets/ja/phone-chat.webp" width="240" alt="チャット、変更、承認"> <img src="assets/ja/phone-preset.webp" width="240" alt="プリセットアシスタント">

## 1. 仕組み

### 1.1 パソコンとスマートフォン

AI コーディングツールはパソコン上で動作し、パソコンのファイルを読み書きします。スマートフォンからメッセージを送り、結果を確認し、承認リクエストに対応します。

- **デスクトップサービス：** バックグラウンドで動作します。要求に応じて Claude Code、Codex、Pi、DSH を起動し、応答、ツール呼び出し、変更をリアルタイムでスマートフォンに送ります。ファイルの閲覧や転送も担当します。
- **スマートフォンアプリ：** 暗号化された接続でデスクトップサービスと通信します。ペアリング時にパソコンの証明書フィンガープリントを保存し、次回以降の接続で照合します。

### 1.2 リモート接続

同じ Wi-Fi に接続している場合はローカルネットワークを使います。別々のネットワークにいる場合は、Tailscale のプライベート仮想ネットワークで接続します。

Tailscale は各端末に固定の `100.x.x.x` アドレスを割り当て、WireGuard で通信を暗号化します。可能な場合は直接接続し、必要な場合も中継されるのは暗号化されたデータだけです。PocketDesk に公開 IP、ルーターのポート開放、ホスティングサーバーは必要ありません。

両方の端末に Tailscale をインストールし、同じアカウントでログインして起動しておきます。

| 端末 | ダウンロード |
| --- | --- |
| Android スマートフォン | [Android 版 Tailscale](https://github.com/tailscale/tailscale-android)、または Google Play で Tailscale を検索 |
| Mac | [Mac 版 Tailscale](https://tailscale.com/download/mac) |

アプリの **自分 → リモート接続** で接続状態を確認できます。

## 2. スクリーンショット

スクリーンショットにはデモデータを使用しています。プロバイダー名、IP アドレス、パソコン名は匿名化または置き換えています。Claude のダークテーマで撮影しています。

### 2.1 チャットとセッション

右上の「+」メニューから、インストール済みツールのセッション、承認なしのセッション、ターミナル、プリセットアシスタントを作成できます。パソコンのセッションを再開したり、画面を撮影したり、スマートフォンをペアリングしたりすることもできます。

<img src="assets/ja/phone-sessions.webp" width="240" alt="チャット一覧"> <img src="assets/ja/phone-new-menu.webp" width="240" alt="新規作成メニュー"> <img src="assets/ja/phone-chat.webp" width="240" alt="チャット、変更、承認">

入力パネルには写真、カメラ、ファイル、プロンプト、モデルとプロバイダーの選択、Skills があります。スラッシュを入力すると利用可能なコマンドが表示されます。

<img src="assets/ja/phone-chat-panel.webp" width="240" alt="チャット入力パネル"> <img src="assets/ja/phone-chat-slash.webp" width="240" alt="スラッシュコマンド"> <img src="assets/ja/phone-diff.webp" width="240" alt="行単位の差分">

各セッションで名前、通知、モデル、プロバイダー、skills、作業フォルダーを個別に設定できます。

<img src="assets/ja/phone-settings.webp" width="240" alt="セッション設定"> <img src="assets/ja/phone-provider.webp" width="240" alt="プロバイダー選択"> <img src="assets/ja/phone-skills.webp" width="240" alt="Skills">

### 2.2 連絡先とプリセットアシスタント

連絡先には、パソコンにインストールされた AI ツールと内蔵プリセットアシスタントが表示されます。Agent とパラメーターを選んで会話を開始できます。プリセットプロンプトは編集または初期状態に戻せます。

<img src="assets/ja/phone-contacts.webp" width="240" alt="連絡先"> <img src="assets/ja/phone-preset.webp" width="240" alt="アシスタントの設定とプロンプト"> <img src="assets/ja/phone-preset-chat.webp" width="240" alt="プリセットアシスタントとのチャット">

### 2.3 発見

ファイル、転送、クリップボード、お気に入り、プロンプト、パソコンの画面撮影は **発見** にまとめられています。

<img src="assets/ja/phone-discover.webp" width="240" alt="発見"> <img src="assets/ja/phone-files.webp" width="240" alt="ワークスペースのファイル"> <img src="assets/ja/phone-file-menu.webp" width="240" alt="ファイル操作">

<img src="assets/ja/phone-transfer.webp" width="240" alt="転送"> <img src="assets/ja/phone-clip.webp" width="240" alt="クリップボード"> <img src="assets/ja/phone-fav.webp" width="240" alt="お気に入り">

<img src="assets/ja/phone-prompt.webp" width="240" alt="プロンプトライブラリ">

### 2.4 文書

<img src="assets/ja/phone-docx.webp" width="240" alt="Word のプレビュー"> <img src="assets/ja/phone-xlsx.webp" width="240" alt="Excel のプレビュー">

<img src="assets/ja/phone-md.webp" width="240" alt="Markdown リーダー"> <img src="assets/ja/phone-md-outline.webp" width="240" alt="Markdown のアウトライン">

### 2.5 接続と設定

<img src="assets/ja/phone-me.webp" width="240" alt="自分"> <img src="assets/ja/phone-computers.webp" width="240" alt="ペアリング済みのパソコン"> <img src="assets/ja/phone-remote.webp" width="240" alt="リモート接続">

<img src="assets/ja/phone-security.webp" width="240" alt="セキュリティ設定"> <img src="assets/ja/phone-transfer-settings.webp" width="240" alt="転送設定"> <img src="assets/ja/phone-terminal.webp" width="240" alt="ターミナル">

<img src="assets/ja/phone-mermaid.webp" width="240" alt="チャット内の Mermaid 図">

### 2.6 外観とテーマ

**自分 → 外観** から 8 種類のスタイルを選べます。

<img src="assets/ja/phone-appearance.webp" width="240" alt="外観スタイル">

### 2.7 デスクトップアプリ

<img src="assets/ja/desktop-chat.webp" width="800" alt="デスクトップのチャット">

<img src="assets/ja/desktop-mermaid.webp" width="800" alt="デスクトップの Mermaid 図">

<img src="assets/ja/desktop-new-menu.webp" width="800" alt="デスクトップの新規作成メニュー">

デスクトップアプリには連絡先、プリセットアシスタント、クリップボード、お気に入り、プロンプト、ワークスペースファイルをまとめたツールボックスもあります。

<img src="assets/ja/desktop-preset.webp" width="800" alt="デスクトップのプリセットアシスタント">

<img src="assets/ja/desktop-clip.webp" width="800" alt="デスクトップのクリップボード">

<img src="assets/ja/desktop-fav.webp" width="800" alt="デスクトップのお気に入り">

<img src="assets/ja/desktop-prompt.webp" width="800" alt="デスクトップのプロンプト">

<img src="assets/ja/desktop-workspace.webp" width="800" alt="デスクトップのワークスペースファイル">

ファイルとフォルダーはコンテキストメニューから操作します。ターミナルはパソコン上で直接実行されます。

<img src="assets/ja/desktop-file-menu.webp" width="800" alt="ファイルのコンテキストメニュー">

<img src="assets/ja/desktop-terminal.webp" width="800" alt="デスクトップのターミナル">

### 2.8 デスクトップ設定

<img src="assets/ja/desktop-settings-overview.webp" width="800" alt="設定の概要">

<img src="assets/ja/desktop-settings-permissions.webp" width="800" alt="アクセス許可">

<img src="assets/ja/desktop-settings-pair.webp" width="800" alt="ペアリング設定">

<img src="assets/ja/desktop-settings-transfer.webp" width="800" alt="転送設定">

<img src="assets/ja/desktop-settings-security.webp" width="800" alt="セキュリティ設定">

<img src="assets/ja/desktop-settings-appearance.webp" width="800" alt="外観とテーマの設定">

## 3. 機能

### 3.1 複数の AI コーディングツールを利用

| ツール | 機能 |
| --- | --- |
| Claude Code | チャット、各操作の承認、モデルとプロバイダーの切り替え、skills、パソコンのセッション再開 |
| Codex | Claude Code と同じセッション機能 |
| Pi | チャット、スマートフォンからのコマンド承認、モデル切り替え |
| DSH（DeepSeek Harness） | チャットとモデル切り替え |

承認なしのセッションも作成できます。Claude Code は確認を省略し、Codex は承認とサンドボックスを使わずに実行します。

### 3.2 スマートフォンから作業を確認

- **承認カード：** ファイル変更やコマンドを許可または拒否します。**このセッションでは常に許可** も選べます。
- **今回の変更：** 各ターン後に変更ファイルと追加・削除行数を確認し、ファイルを開いて行単位の差分を表示できます。コマンドやスクリプト、ワークスペース外のファイル、Word、PowerPoint、Excel の変更も含まれます。
- **通知：** 承認が必要なときやタスク完了時に通知します。通知を開くと該当セッションに移動します。スマートフォンがオフラインの場合、ntfy または Bark でコードやプロンプトを含まない通知を送れます。

### 3.3 セッションごとにモデルとプロバイダーを切り替え

- セッションごとにモデルを選択できます。一覧にないモデルも入力できます。
- パソコンで [CC Switch](https://github.com/farion1231/cc-switch) を使用している場合、Claude Code と Codex のセッションで DeepSeek やゲートウェイなどのプロバイダーを選べます。保存済みの CC Switch プロファイルをそのセッションだけに適用し、パソコンの全体設定は変更しません。
- Claude Code と Codex のインストール済み skill を表示、有効化、無効化できます。選択した skill は次のメッセージで使われます。
- パソコンの Claude Code と Codex のセッションをスマートフォンで再開できます。パソコン側で増えたメッセージはセッションを開いたときに同期されます。

### 3.4 パソコンのファイルを閲覧

- **ワークスペース：** フォルダーを追加すると、スマートフォンから閲覧、検索、アップロード、新規作成、編集ができます。
- **このコンピューター：** パソコンのディスク全体からファイルを検索できます。
- **スマートフォン：** スマートフォンのフォルダーをワークスペースとして追加し、デスクトップからも管理できます。

### 3.5 スマートフォンで文書を読む

| 形式 | 表示 |
| --- | --- |
| Markdown | 書式付き表示、Mermaid、横スクロールできる表、数式 |
| PowerPoint | 元のレイアウト、フォント、色を保持 |
| Word、Excel | 見出し、表、画像、シートをアプリ内で表示 |
| PDF、画像 | アプリ内表示 |
| TXT | 章分け、ページ送り、セリフ体、3 種類の背景色を備えた読書ビューアー |

チャットのコードブロックや Mermaid 図を描画し、全画面表示、拡大縮小、画像保存できます。

ビューアーからファイルを、ファイル一覧からフォルダーをピン留めできます。ピン留め項目はチャット画面の **ファイル管理** に表示されます。ファイルを開いたり、フォルダーに入ったりできます。チャットをプロジェクト別または日付別にまとめ、更新日時で並べ替えられます。チャット一覧にプロジェクト名とメッセージ概要が表示されます。

文書を開くと文書だけが表示されます。**この文書に質問** を選ぶと、専用の AI チャット画面が開きます。文書ごとに履歴が分かれており、作成、名前変更、切り替え、削除と、1〜50 ターンの上限設定ができます。

スマートフォンの **自分 → 文書 AI**、パソコンの **設定 → 文書 AI**、または文書チャットのメニューで設定します。モデル情報を入力するか、CC Switch プロファイルを選択して適用を確認します。Chat Completions、Responses、Anthropic Messages に対応しています。**スマートフォンからモデルに接続** を有効にすると、抽出した文書テキストと質問を HTTPS モデル API に直接送ります。キーはスマートフォンに保存され、履歴はパソコンと同期されます。回答は順次表示され、返された思考内容は別に展開できます。画像やスキャン文書には抽出可能なテキストが必要です。

### 3.6 パソコンに接続

- **ローカルネットワーク：** 同じ Wi-Fi 上で QR コードを使ってペアリングします。
- **Tailscale：** 両方の端末にインストールし、同じアカウントでログインします。PocketDesk はローカルネットワークを先に試し、その後 Tailscale を使います。
- **手動アドレス：** パソコンの接続アドレスを入力します。

ペアリング時にパソコンの証明書フィンガープリントを確認し、接続のたびに再検証します。指紋認証または顔認証を有効にできます。

### 3.7 ファイルを転送

テキスト、画像、ファイルをスマートフォンとパソコンの間で送受信できます。大きな転送は並列チャンクを使い、ネットワーク切断やアプリ再起動後に再開します。受信ファイルは日付フォルダーに整理されます。

ファイル転送アシスタントのメニューで **転送履歴を消去** を選ぶと、ペアリング済み端末のチャット記録を消去します。送受信済みのファイルは残ります。

### 3.8 主なタブ

| タブ | 機能 |
| --- | --- |
| メッセージ | チャット一覧と「+」メニューからのセッション作成 |
| 連絡先 | AI ツール（Claude Code、Codex、Pi、DSH）とプリセットアシスタント |
| 発見 | ファイル、転送、クリップボード、お気に入り、プロンプト、パソコン画面の撮影 |
| 自分 | パソコン接続、ワークスペース、セキュリティ、外観、ログ |

### 3.9 連絡先とプリセットアシスタント

プリセットアシスタントには、任意の Agent で使えるシステムプロンプトが設定されています。翻訳、OCR、文章編集、要約、コードレビュー、プロンプト改善のアシスタントがあり、自作もできます。

- **Agent を選ぶ：** チャット開始前にパソコンにインストール済みの Agent を選択します。
- **パラメーター：** 入力した値はプリセットプロンプトに挿入され、各ターンでメッセージの前に送信されます。
- **OCR：** チャットに画像やスキャンを送ります。Agent が読み取り、認識した文字を返します。

### 3.10 お気に入り、クリップボード、プロンプト

これらはパソコンに保存され、スマートフォンとデスクトップで共有されます。変更は端末間で同期されます。

- **お気に入り：** チャットのメッセージを保存するか、項目を手動で追加します。検索、ピン留め、名前変更ができます。
- **クリップボード：** テキスト、画像、ファイルを端末間で受け渡します。1 件 25 MB 以下で、最新 200 件とピン留め項目が保持されます。デスクトップでは画像を貼り付けるかファイルをドラッグできます。
- **プロンプト：** プロンプトを保存・分類し、「+」メニューからチャット入力欄に追加します。

### 3.11 テーマ、アバター、言語

WeChat、Codex、QQ、Claude、Glacier Glass、Aurora、Neo-Brutalism、Paper から選べます。各スタイルにライトとダークがあります。自分と AI ごとにアバターを設定できます。

**外観** から、スマートフォンとデスクトップの表示言語を簡体字中国語、英語、アラビア語、フランス語、ロシア語、スペイン語、日本語に切り替えられます。

## 4. インストールと利用

### 4.1 対応プラットフォーム

| 端末 | プラットフォーム |
| --- | --- |
| スマートフォン | Android 8.0 以降 |
| パソコン | Intel または Apple silicon の macOS。Windows は未対応です。 |

パソコンに対応する AI コーディングツールを少なくとも 1 つインストールしてください。PocketDesk は Claude Code、Codex、Pi、DSH を自動検出します。

### 4.2 ソースからビルド

Go と Flutter を用意して、次を実行します。

```bash
# macOS アプリ。出力先：server/dist/。--install を付けると Applications にインストールします。
scripts/package-mac.sh

# CPU アーキテクチャ別の Android APK。出力先：app/build/app/outputs/flutter-apk/
scripts/build-apk.sh
```

### 4.3 ペアリングして利用開始

1. パソコンで PocketDesk を開き、**スマートフォンをペアリング** を選んで QR コードを表示します。
2. スマートフォンのアプリで読み取り、パソコンで **許可** を選びます。

リモート接続するには Mac とスマートフォンに Tailscale をインストールし、同じアカウントでログインします。

## 5. 注意事項

Clash Verge の TUN モードを使う場合、パソコンの Tailscale で **Use Tailscale DNS settings** をオフにしてください。

オンのままだと DNS クエリや一部の通信が Clash を通らず、住宅プロキシの外へ出て実際のネットワーク位置が分かる可能性があります。

| 端末 | 操作 |
| --- | --- |
| Mac | メニューバーの Tailscale アイコンを押し、**Use Tailscale DNS settings** をオフにします。 |
| Android | スマートフォンでもプロキシを使う場合は、Tailscale の設定で **Use Tailscale DNS** をオフにします。 |

## 6. コミュニティ

[LINUX DO](https://linux.do/) は開発者、オープンソースプロジェクト、AI ツールについて話し合うコミュニティです。オープンソースツールや Agent ワークフローに関する議論とフィードバックに感謝します。

## 7. ライセンス

MIT。詳細は [LICENSE](LICENSE) をご覧ください。
