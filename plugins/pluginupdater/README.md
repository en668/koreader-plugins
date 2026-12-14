# 自作プラグインの更新（pluginupdater.koplugin）

**現在バージョン: v1.7.0**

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
- 未翻訳部分の日本語化（jatranslation）
- 自作プラグインの更新（pluginupdater、自身の更新も可能）

## 起動時の自動確認

KOReaderを起動して少し後（5秒後）に、自動で更新を確認します
（既定オン）。導入済みプラグインに更新がある場合だけ
「N件の更新があります。まとめて更新しますか？」と表示され、
「まとめて更新」で一括更新できます。更新が無い場合と、
オフライン等で確認に失敗した場合は何も表示されません
（失敗時は1時間後から再試行します）。

確認間隔は既定で1日1回です。ツール →「自作プラグインの更新」
→「起動時に更新を確認」から、オン／オフと確認間隔
（起動のたび／1日1回／1週間1回）を変更できます。
未導入プラグインは自動確認では対象にならず、手動の
「更新を確認する」から導入できます。

## 更新元

更新元は `manifest.json` のURL方式のみです。未設定の場合は、
既定でGitHub公開リポジトリ `en668/koreader-plugins` の
`manifest.json`
（`https://raw.githubusercontent.com/en668/koreader-plugins/main/manifest.json`）
を使います。そのため、URLを設定しなくても
「更新を確認する」だけで使えます。

別の場所を使う場合は、ツール →「自作プラグインの更新」→
「更新元URL」で `manifest.json` のURLを設定できます。
「更新元を既定に戻す」や、更新元URL設定画面の「既定に戻す」で
既定のGitHub URLへ戻せます。

旧版にあったGoogle Drive（API）方式と、DriveSync等で同期した
ローカルフォルダ方式は廃止しました。旧版の設定（Driveフォルダ、
APIキー、更新元フォルダ、更新元の種類）が端末に残っていても
使わず、起動時に削除します。更新元URLにGoogle DriveのURLが
残っている場合も使わず、既定のGitHub URLに戻します。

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
   別の更新元を使う場合だけ、「更新元URL」で設定します。
4. 「更新を確認する」で一覧が表示されます。更新がある項目を
   タップするか、「すべて更新する」を選んでください。

## 更新元URLについて

既定ではGitHub公開リポジトリ `en668/koreader-plugins` の
raw URL
`https://raw.githubusercontent.com/en668/koreader-plugins/main/manifest.json`
を使います。別の場所を使う場合は、`manifest.json` と各zipを
HTTPSで取得できる同じフォルダに置き、「更新元URL」に
`manifest.json` のURLを設定してください。空欄で保存するか
「既定に戻す」を押すと、既定のGitHub URLに戻ります。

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

- `name`: 対象プラグイン名（上記8件以外は無視されます）
- `version`: 最新バージョン。`_meta.lua` の `version` と一致させること
- `zip_url`: zipのファイル名（`manifest.json` と同じ場所からの相対指定）またはURL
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
| booksearch | 1.13.0 |
| localbackup | 1.4.0 |
| dictselect | 1.1.0 |
| pluginupdater | 1.6.0 |

## 注意点

- **更新元は信頼の起点です。** そこに置かれたzipはKOReaderの
  中でコードとして実行されます。自分で管理する場所だけを
  設定してください。
- 通信は同期処理のため、ダウンロード中は画面が止まります。
  実行中はモーダル表示で操作できません。
- 更新は `koreader/plugins/` 配下のフォルダを入れ替えます。
  プラグインを別の場所に置いている場合は対象になりません。
- 実機（Androidスマホ／Bigme B6）での動作は未検証です。
  特にzip展開、フォルダ入れ替え、再起動案内が実機で
  通るか確認が必要です。
- 初回だけは手動でこのプラグインを入れる必要があります。
  以後はこのプラグイン自身も更新対象になります。

## バージョンと変更履歴

バージョンはセマンティックバージョニング（`x.y.z`）で付けます。
機能追加は y、修正は z、互換性のない大きな変更は x を上げます。

- **v1.7.0**（2026-12-15）: 更新対象に未翻訳部分の日本語化
  （jatranslation）を追加し、対象を8件に拡大。
- **v1.6.0**（2026-12-14）: Google Drive（API）方式と
  ローカルフォルダ（DriveSync）方式を廃止し、更新元を
  manifest.json のURL方式（既定はGitHub）のみに整理。
  旧版のDrive／フォルダ設定が残っていても使わず起動時に削除し、
  更新元URLにDriveのURLが残っている場合は既定URLへ戻す。
- **v1.5.0**（2026-12-14）: 起動時の自動更新確認を追加
  （既定オン・1日1回、起動5秒後に確認し、更新がある場合だけ
  「まとめて更新」を尋ねる。更新なし・オフライン時は無表示。
  オン／オフと確認間隔はメニューで変更可能）。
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
