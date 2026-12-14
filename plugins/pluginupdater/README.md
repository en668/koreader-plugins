# 自作プラグインの更新（pluginupdater.koplugin）

**現在バージョン: v1.4.0**

ここで作った自作KOReaderプラグインだけを対象に、更新を確認して
最新版へ更新するプラグインです。対象はプラグイン内に固定されており、
マニフェスト側で対象を増やすことはできません。

対象プラグイン:

- 書籍設定を既定に一括で揃える（unifysettings）
- Readest進捗・履歴一括同期（readestbulksync）
- EPUBの異常な日時を修正（fixepubdates）
- 著者・題名で本を探す（booksearch）
- ローカルバックアップ（localbackup）
- 辞書の選択範囲調整（dictselect）
- 自作プラグインの更新（pluginupdater、自身の更新も可能）

## 更新元の種類

未設定の場合は、既定でGitHub公開リポジトリ
`en668/koreader-plugins` の `manifest.json`
（`https://raw.githubusercontent.com/en668/koreader-plugins/main/manifest.json`）
をURL方式で使います。そのため、URLを設定しなくても
「更新を確認する」だけで使えます。

保存済みの設定がある場合はそちらを優先します。変更したい場合は
ツール →「自作プラグインの更新」→「更新元の種類」から選べます。
「更新元を既定に戻す」や、更新元URL設定画面の「既定に戻す」で
既定のGitHub URLへ戻せます。

1. **Google Drive（APIで直接接続）** … プラグイン自体が
   Google Drive APIへ接続し、指定フォルダの `manifest.json` と
   各zipを取得します。DriveSyncは不要です。
2. **ローカルフォルダ（Google Drive＋DriveSync）** …
   DriveSync等で端末へ同期したフォルダから読みます。
   ネットワーク不要で確実です。
3. **URL（GitHub等／Google Drive直接リンク）** …
   `manifest.json` のURLから取得します。

## 仕組み

1. 設定した更新元から `manifest.json` を取得します。
2. 各プラグインの現在バージョン（`_meta.lua` の `version`）と
   マニフェストの最新バージョンを比較して一覧表示します。
3. 更新するプラグインを選ぶと、zipを取得し、
   マニフェストに `sha256` があれば照合します。
4. 一時フォルダへ展開して中身（`main.lua` / `_meta.lua`、
   プラグイン名とバージョン）を検証してから、現在のフォルダを
   バックアップへ退避し、新しいフォルダと入れ替えます。
   失敗した場合はバックアップへ戻します。
5. 更新後はKOReaderの再起動を案内します。再起動するまで
   旧コードが動き続けます。

通信はKOReader同梱のLuaSocket（`socket.http` / `ssl.https`）、
zip展開はKOReader本体の `ffi/archiver`（libarchive、2025.08以降。
それ以前の版では `Device:unpackArchive`）を使います。

バックアップは `koreader/plugins/.pluginupdater-backup/` に
プラグインごとに最大2世代残ります。メニューの
「バックアップから戻す」で前版へ戻せます（戻す前の状態も
バックアップとして残ります）。

## 導入

1. `pluginupdater.koplugin.zip` を解凍し、`pluginupdater.koplugin`
   フォルダを `koreader/plugins/`（Androidは `/sdcard/koreader/plugins/`）
   へ入れます。
2. KOReaderを完全に終了して再起動します。
3. 既定のGitHub URLを使う場合は、更新元の設定は不要です。
   別の更新元を使う場合だけ、下のいずれかの方法で用意し、設定します。
4. 「更新を確認する」で一覧が表示されます。更新がある項目を
   タップするか、「すべて更新する」を選んでください。

## 方法A: Google Driveに直接接続する（APIキー方式）

プラグインがDrive APIでフォルダの中身を一覧し、
`manifest.json` と必要なzipだけをダウンロードします。

### なぜAPIキー方式なのか

- Google公式ドキュメントに、公開共有フォルダ
  （「リンクを知っている全員」）の中身は、OAuthではなく
  APIキーで一覧取得できることが書かれています
  （`files.list` に `'フォルダID' in parents and trashed = false`
  を指定）。ダウンロードは `files.get` に `alt=media` を付けます。
- OAuth方式は、クライアントID／シークレットの管理、同意画面、
  トークンの保存と更新が必要で、プラグイン単体では重く、
  秘密情報をコードや端末に持つことになります。
- APIキーは「公開データを読むための鍵」なので、フォルダを
  公開共有にしても、置くのがプラグインのzipとマニフェスト
  だけなら実害は小さいです。ただしリンクを知った人は
  そのフォルダの中身を見られます。個人情報や認証情報は
  置かないでください。

### 準備手順

1. Google Driveに更新用フォルダを作ります
   （例: `KOReaderプラグイン更新`）。
2. そのフォルダに `manifest.json` と各 `*.koplugin.zip` を
   置きます。同梱の `manifest.json` はzipを相対指定
   （ファイル名だけ）しているので、そのまま置けば動きます。
3. フォルダを右クリック →「共有」→ 一般的なアクセスを
   **「リンクを知っている全員」**（閲覧者）にします。
   フォルダのリンク（URL）をコピーしておきます。
4. Google CloudでAPIキーを作ります。
   1. [Google Cloud Console](https://console.cloud.google.com/)
      でプロジェクトを作成（または既存を選択）します。
   2. メニュー →「APIとサービス」→「ライブラリ」で
      **Google Drive API** を検索して有効化します。
   3. メニュー →「APIとサービス」→「認証情報」→
      「認証情報を作成」→「APIキー」でキーを作成します。
   4. 作成したキーの編集画面で、APIの制限を
      **Google Drive APIだけ**に絞ることをおすすめします。
5. KOReaderでツール →「自作プラグインの更新」を開きます。
   1. 「更新元の種類」→「Google Drive（APIで直接接続）」
   2. 「Driveフォルダ」に、手順3でコピーしたフォルダの
      URL（またはID）を貼ります。
   3. 「Drive APIキー」に、手順4のAPIキーを貼ります。
      キーは端末の設定にだけ保存され、画面やエラー文には
      表示されません。
6. 「更新を確認する」を押します。

### 更新するとき

Driveフォルダ内のzipを新しいものに差し替え、
`manifest.json` のバージョンと `sha256` を更新してください。
プラグイン側で「更新を確認する」を押せば反映されます。
同名ファイルが複数ある場合は、更新日時が新しい方を使います。

### うまくいかないとき

- 「API key not valid」等のエラー: APIキーの貼り間違い、
  Drive APIが有効化されていない、キーの制限でDrive APIが
  許可されていない、のどれかが多いです。
- 一覧が空／404: フォルダIDの間違いか、共有設定が
  「リンクを知っている全員」になっていない可能性があります。
- 共有ドライブ内のフォルダでも取得を試みますが、
  権限設定によっては取得できない場合があります。
  その場合はマイドライブ直下のフォルダで試してください。

## 方法B: DriveSyncで同期したローカルフォルダ

1. Google Driveに更新用フォルダを作り、`manifest.json` と
   各zipを置きます。
2. DriveSyncで、そのDriveフォルダを端末のフォルダ
   （例: `/sdcard/KOReaderPluginUpdates`）へ同期する設定にします。
   同期方向は「ダウンロードのみ」がおすすめです。
3. KOReaderで「更新元の種類」→「ローカルフォルダ」を選び、
   「更新元フォルダ」で同期先フォルダを指定します。
4. 更新するときは、Drive側のzipと `manifest.json` を差し替え、
   DriveSyncの同期が終わってから「更新を確認する」を押します。
   同期の途中で確認すると、古いマニフェストと新しいzipの
   組み合わせになることがありますが、その場合はsha256照合で
   止まります。少し待ってからもう一度確認してください。

## 方法C: URL（GitHub等）

既定ではGitHub公開リポジトリ `en668/koreader-plugins` の
raw URL
`https://raw.githubusercontent.com/en668/koreader-plugins/main/manifest.json`
を使います。別の場所を使う場合は、`manifest.json` と各zipを
HTTPSで取得できる同じフォルダに置き、「更新元URL」に
`manifest.json` のURLを設定してください。空欄で保存するか
「既定に戻す」を押すと、既定のGitHub URLに戻ります。

Google Driveの共有リンクをURLとして設定することもできます。
プラグインが直接ダウンロードURLへ変換して取得を試みますが、
これはGoogle公式の仕様ではなく、警告ページが返ったり
仕様変更で動かなくなったりする可能性があります。
その場合は方法AかBを使ってください。なお、この方式では
マニフェスト内の `zip_url` にも各zipの共有リンクを
書く必要があります（相対指定は使えません）。

## マニフェスト形式

```json
{
  "manifest_version": 1,
  "generated_at": "2026-12-14",
  "plugins": [
    {
      "name": "booksearch",
      "fullname": "著者・題名で本を探す",
      "version": "1.8.0",
      "zip_url": "booksearch.koplugin.zip",
      "sha256": "<zipファイルのsha256>",
      "notes": "変更点（任意）"
    }
  ]
}
```

- `name`: 対象プラグイン名（上記7件以外は無視されます）
- `version`: 最新バージョン。`_meta.lua` の `version` と一致させること
- `zip_url`: zipのファイル名（方法A・B）またはURL（方法C）
- `sha256`: zipのSHA-256（任意だが強く推奨。照合に失敗すると更新中止）
- `notes`: 確認ダイアログに表示する変更点（任意）

zipの中身は `<name>.koplugin/main.lua` と
`<name>.koplugin/_meta.lua` の構成にしてください
（フォルダなしで `main.lua` / `_meta.lua` だけのzipも許容します）。

## バージョンの付け方

各プラグインの `_meta.lua` に `version = "x.y.z"` を入れ、
更新のたびに数字を上げてください。現在の版は次のとおりです。

| プラグイン | バージョン |
| --- | --- |
| unifysettings | 1.0.0 |
| readestbulksync | 1.0.0 |
| fixepubdates | 1.1.0 |
| booksearch | 1.12.0 |
| localbackup | 1.2.0 |
| dictselect | 1.0.0 |
| pluginupdater | 1.4.0 |

## 注意点

- **更新元は信頼の起点です。** そこに置かれたzipはKOReaderの
  中でコードとして実行されます。自分で管理する場所だけを
  設定してください。
- Google Drive方式では、フォルダが「リンクを知っている全員」に
  公開されます。置くのはプラグインのzipとマニフェストだけにし、
  個人情報や認証情報は含めないでください。
- APIキーはコードに埋め込まず、端末の設定に保存します。
  キーの制限でGoogle Drive APIだけに絞ってください。
- 通信は同期処理のため、ダウンロード中は画面が止まります。
  実行中はモーダル表示で操作できません。
- 更新は `koreader/plugins/` 配下のフォルダを入れ替えます。
  プラグインを別の場所に置いている場合は対象になりません。
- 実機（Androidスマホ／Bigme B6）での動作は未検証です。
  特にDrive APIへの接続、zip展開、フォルダ入れ替え、
  再起動案内が実機で通るか確認が必要です。
- 初回だけは手動でこのプラグインを入れる必要があります。
  以後はこのプラグイン自身も更新対象になります。

## バージョンと変更履歴

バージョンはセマンティックバージョニング（`x.y.z`）で付けます。
機能追加は y、修正は z、互換性のない大きな変更は x を上げます。

- **v1.4.0**（2026-12-14）: 更新対象に辞書の選択範囲調整
  （dictselect）を追加し、対象を7件に拡大。
- **v1.3.0**（2026-12-14）: 更新対象にローカルバックアップ
  （localbackup）を追加し、対象を6件に拡大。
- **v1.2.1**（2026-12-14）: 更新元URLの既定値をGitHub公開リポジトリ
  `en668/koreader-plugins` に設定。未設定でも更新確認ができ、
  保存済み設定は優先。設定画面から変更と既定へのリセットが可能。
- **v1.2.0**（2026-12-14）: Google Drive API直接接続（APIキー方式）、
  DriveSyncローカルフォルダ、URL（GitHub等）の3方式に対応。
- **v1.0.0**（2026-12-14）: 初版。自作プラグイン5件限定の更新確認・更新、
  sha256照合、バックアップとロールバック。
