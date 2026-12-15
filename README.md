# KOReader自作プラグイン

KOReader用の自作プラグイン集です。更新プラグイン（pluginupdater）で、
このリポジトリから直接更新できます。

## プラグイン一覧

| プラグイン | フォルダ | バージョン | 説明 |
| --- | --- | --- | --- |
| 書籍設定を既定に一括で揃える | `unifysettings.koplugin` | v1.0.0 | 開いたことのある全書籍の書籍設定を既定値へ一括で揃える |
| Readest進捗・履歴一括同期 | `readestbulksync.koplugin` | v1.1.0 | 前回同期以降に開いた本の進捗・履歴一括同期（強制同期で全書籍）、ライブラリ取り込み、重複整理、読書位置保護 |
| EPUBの異常な日時を修正 | `fixepubdates.koplugin` | v1.1.0 | 正常な日時を記録し、異常時は記録日時で修正 |
| 著者・題名で本を探す | `booksearch.koplugin` | v1.22.0 | 著者一覧（名前順／履歴順／冊数順の切り替え）、題名・著者名検索、著書一覧の並び順切り替え（名前順／自由／更新順）と手動並び替え、読了後に自由順の次の作品を開く設定（確認／自動、既定オフ）、ファイルブラウザ長押しからの同作者の著書一覧（本体クラッシュ修正まで無効化中）、本体の「起動時の画面」の選択肢に追加される著者一覧（2冊以上）。入口は🔎タブの一番上と、≡タブの「最後に開いた書籍を開き直す」の下の「著者一覧」 |
| ローカルバックアップ | `localbackup.koplugin` | v1.4.0 | 設定・プラグイン・履歴等を端末内へzipでバックアップ・復元（1日1回の自動バックアップ既定オン、保持数超過分は古いものから自動削除）。同一Wi-Fi内で読書位置・読書履歴・読書統計と著者・著書一覧設定を同期するWi-Fi同期内蔵 |
| 辞書の選択範囲調整 | `dictselect.koplugin` | v1.1.0 | 辞書ポップアップに左+1字/右+1字/左-1字/右-1字/単語全体のボタンを追加し、選択範囲を調整して引き直せる（EPUB等のリフロー文書のみ） |
| 未翻訳部分の日本語化 | `jatranslation.koplugin` | v1.3.0 | KOReader本体で未翻訳のメニュー・ダイアログ文言をほぼ全件日本語で補う（表示言語が日本語のときだけ、本体の既存訳は上書きしない） |
| 自作プラグインの更新 | `pluginupdater.koplugin` | v1.7.0 | このリポジトリから自作プラグインを更新する（URL設定不要、更新元はmanifest URL方式のみ）。起動時に自動で更新を確認し、更新がある場合だけまとめて更新を尋ねる（既定オン・1日1回） |

各プラグインの詳しい説明と変更履歴は `plugins/<名前>/README.md` を見てください。
全体の変更履歴は [CHANGELOG.md](CHANGELOG.md) にまとめています。

バージョンはセマンティックバージョニング（`x.y.z`）です。
機能追加は y、修正は z、互換性のない大きな変更は x を上げます。
各プラグインの現在バージョンは `_meta.lua` の `version` と
`manifest.json` の `version` が一致しています。

## 導入方法（初回）

1. 使いたいプラグインのzip（例: `booksearch.koplugin.zip`）をダウンロードし、
   解凍して出てきた `<名前>.koplugin` フォルダごと、
   端末の `koreader/plugins/`（Androidは `/sdcard/koreader/plugins/`）へ入れます。
2. KOReaderを完全に終了して再起動します。
3. 更新も自動で受け取りたい場合は、`pluginupdater.koplugin` も入れてください。

## 更新プラグインの使い方（GitHub）

更新元URLの既定値は、このリポジトリの `manifest.json` の raw URL
`https://raw.githubusercontent.com/en668/koreader-plugins/main/manifest.json`
です。URLを設定しなくても使えます。保存済みの設定がある場合は
そちらが優先され、メニューの「更新元を既定に戻す」で既定へ戻せます。

1. KOReaderで ツール →「自作プラグインの更新」を開きます。
2. 「更新を確認する」を押すと、現在版と最新版の一覧が出ます。
   更新がある項目をタップするか、「すべて更新する」を選んでください。
   更新後はKOReaderの再起動を案内します。

zipは `manifest.json` と同じ場所（リポジトリのルート）に置いてあります。
更新時はzipの `sha256` を照合し、失敗した場合はバックアップへ戻します。

## リポジトリ構成

```
manifest.json                  更新判定用マニフェスト（ルート必須）
<名前>.koplugin.zip            配布用zip（ルート必須、manifestと同階層）
plugins/<名前>/README.md       各プラグインの説明と変更履歴
plugins/<名前>/<名前>.koplugin/  ソース（main.lua / _meta.lua）
tools/build_manifest.py        zip再作成とmanifest更新スクリプト
CHANGELOG.md                   全体の変更履歴
```

## 今後の更新手順

プラグインを修正したら、次の順で更新します。

1. `plugins/<名前>/<名前>.koplugin/main.lua` を修正する。
2. **バージョンを上げる**: `_meta.lua` の `version` を上げ、
   `plugins/<名前>/README.md` の「現在バージョン」と変更履歴、
   このREADMEの一覧表、`CHANGELOG.md` を更新する。
3. ビルドスクリプトを実行して、zip再作成と `manifest.json` の
   バージョン・`sha256` 更新をまとめて行う。

   ```
   python3 tools/build_manifest.py
   ```

4. 変更をコミットして GitHub へ push する。
5. 端末で「更新を確認する」を押して、新しいバージョンが出ることを確認する。

### バージョン上げ忘れ防止チェックリスト

- [ ] `_meta.lua` の `version` を上げたか
- [ ] 各READMEの「現在バージョン」と変更履歴を更新したか
- [ ] このREADMEの一覧表のバージョンを更新したか
- [ ] `CHANGELOG.md` に追記したか
- [ ] `python3 tools/build_manifest.py` を実行し、エラーなく終わったか
      （バージョン未変更のまま中身だけ変わっていると、スクリプトが警告します）
- [ ] `manifest.json` の `version` と `sha256` が新しいzipと一致しているか
      （スクリプトが自動で合わせます）
- [ ] push後、端末で更新が表示されるか確認したか

## 注意点

- 更新元は信頼の起点です。置かれたzipはKOReaderの中でコードとして
  実行されるため、自分で管理するリポジトリだけを設定してください。
- 実機での動作確認状況は各プラグインのREADMEに書いてあります。
- readestbulksync は Readest公式プラグインが導入・ログイン済みであることが前提です。
