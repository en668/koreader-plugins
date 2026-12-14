--[[--
KOReader本体の未翻訳UI文言を日本語で補うプラグイン (jatranslation)

KOReaderの日本語翻訳は最新版でも一部が未翻訳で、
メニューやダイアログに英語が残ることがある。本プラグインは
gettextの翻訳テーブル (gettext.translation / gettext.context) へ
不足分の日本語訳を追加し、表示時に日本語になるようにする。

仕組み:
  - 表示言語が日本語 (ja) のときだけ適用する。
  - 本体に既に訳がある文言は上書きしない (不足分だけ補う)。
  - プラグイン読み込み時と、言語切り替え (changeLang) 後に再適用する。
  - ツールメニューからオン/オフできる (切り替え後は再起動で反映)。

  - 並び順の選択肢や本の状態名のようにモジュール読み込み時に
    文字列化される文言は、確定済みラベル (BookList.collates) の
    差し替えと BookList.getBookStatusString のラップで日本語にする。

制限:
  - 上記以外でプラグイン読み込み前に既に文字列化された文言には
    効かないことがある。
  - 収録はよく目にする画面 (ファイルブラウザ、コレクション、
    ブックマーク/ハイライト、辞書、ステータスバー、表示設定等) を優先。
    言語名の一覧や他プラグインの文言、長い説明文は含まない。

@module koplugin.JaTranslation
--]]

local function stub_module()
    local stub = {}
    function stub:extend(o) o = o or {}; setmetatable(o, { __index = self }); return o end
    function stub:new(o) o = o or {}; setmetatable(o, { __index = self }); return o end
    setmetatable(stub, { __index = function() return function() return 0 end end,
        __call = function(_, o) return stub:new(o) end })
    return stub
end
local load_errors = {}
local function safe_require(name)
    local ok, mod = pcall(require, name)
    if ok and mod ~= nil then return mod end
    load_errors[#load_errors + 1] = name
    return stub_module()
end
local logger = safe_require("logger")
if type(logger.warn) ~= "function" then
    logger = { warn = function() end, info = function() end, dbg = function() end, err = function() end }
end
local InfoMessage = safe_require("ui/widget/infomessage")
local UIManager = safe_require("ui/uimanager")
local WidgetContainer = safe_require("ui/widget/container/widgetcontainer")
local gettext = safe_require("gettext")

local SETTING_ENABLED = "jatranslation_enabled"

-- 通常文言: 英語原文 -> 日本語訳
local TRANSLATIONS = {
    ["%1 (%2): %3"] = "%1 (%2): %3",
    ["%1 / %2"] = "%1 / %2",
    ["%1 annotations imported."] = "注釈を%1件インポートしました。",
    ["%1 books added to collection"] = "%1冊の本をコレクションに追加しました",
    ["%1 books have been skipped."] = "%1冊の本がスキップされました。",
    ["%1 chars per page"] = "1ページあたり%1文字",
    ["%1 documents with hash-based metadata"] = "ハッシュに基づくメタデータを持つドキュメント%1件",
    ["%1 duplicates skipped."] = "重複を%1件スキップしました。",
    ["%1 files were not copied"] = "%1件のファイルはコピーされませんでした",
    ["%1 files were not moved"] = "%1件のファイルは移動されませんでした",
    ["%1 highlights deleted from PDF file"] = "%1件のハイライトをPDFファイルから削除しました",
    ["%1 highlights written into PDF file"] = "%1件のハイライトをPDFファイルに書き込みました",
    ["%1 lines"] = "%1行",
    ["%1 words"] = "%1語",
    ["%1 • %2"] = "%1 • %2",
    ["%1. Title: %2; Author: %3\nDocument: %4"] = "%1. タイトル: %2; 著者: %3\nドキュメント: %4",
    ["(in %1)"] = "(%1内)",
    ["(including hidden flows)"] = "(非表示のフローを含む)",
    ["1 decimal place (%1)"] = "小数点以下1桁 (%1)",
    ["1.2em is our default text indentation."] = "1.2emが既定のテキストインデントです。",
    ["10-page markers"] = "10ページごとのマーカー",
    ["1rem will enforce your main font size."] = "1remでメインのフォントサイズを強制します。",
    ["2 decimal places (%1)"] = "小数点以下2桁 (%1)",
    ["3 seconds"] = "3秒",
    ["5 seconds"] = "5秒",
    ["A preset named '%1' already exists. Please choose a different name."] = "「%1」というプリセットはすでに存在します。別の名前を選んでください。",
    ["Abort?"] = "中止しますか？",
    ["About book map"] = "ブックマップについて",
    ["About book map (overview)"] = "ブックマップについて（概要）",
    ["About custom hidden flows"] = "カスタム非表示フローについて",
    ["About custom table of contents"] = "カスタム目次について",
    ["About page browser"] = "ページブラウザについて",
    ["About stable page numbers"] = "固定ページ番号について",
    ["Add a book to collection"] = "コレクションに本を追加",
    ["Add current book to collection"] = "現在の本をコレクションに追加",
    ["Add custom message to sleep screen"] = "スリープ画面にカスタムメッセージを追加",
    ["Add to folder shortcuts"] = "フォルダーショートカットに追加",
    ["All embedded annotations are already imported."] = "埋め込み注釈はすべてインポート済みです。",
    ["All results"] = "すべての結果",
    ["All types"] = "すべての種類",
    ["Also search in book content (slow)"] = "本の内容も検索 (遅い)",
    ["Also search in book metadata"] = "本のメタデータも検索",
    ["Also show default highlight color"] = "既定のハイライト色も表示",
    ["Also show values in pixels"] = "ピクセル単位の値も表示",
    ["Alternative theme"] = "代替テーマ",
    ["Analyzing local install…"] = "ローカルのインストールを解析中…",
    ["Anchors the width of the progress bar at the selected minimum."] = "進捗バーの幅を選択した最小値に固定します。",
    ["Annotations"] = "注釈",
    ["Anti-alias rounded corners"] = "角丸のアンチエイリアス",
    ["Applied style and color to %1 highlights"] = "%1件のハイライトにスタイルと色を適用しました",
    ["Apply current style and color to all highlights"] = "現在のスタイルと色をすべてのハイライトに適用",
    ["Apply selection"] = "選択を適用",
    ["Archive location: %1"] = "アーカイブの場所: %1",
    ["Archived book list"] = "アーカイブ済みの本の一覧",
    ["Are you sure you want to clear all your custom hidden flows?"] = "カスタム非表示フローをすべて消去してもよろしいですか？",
    ["Are you sure you want to clear your custom table of contents?"] = "カスタム目次を消去してもよろしいですか？",
    ["Are you sure you want to delete all KOReader highlights from PDF file?"] = "PDFファイルからKOReaderのハイライトをすべて削除してもよろしいですか？",
    ["Are you sure you want to delete preset '%1'?"] = "プリセット「%1」を削除しますか？",
    ["Are you sure you want to overwrite preset '%1' with current settings?"] = "プリセット「%1」を現在の設定で上書きしますか？",
    ["Are you sure you want to update all highlights?"] = "すべてのハイライトを更新してもよろしいですか？",
    ["Are you sure you want to write all KOReader highlights into PDF file?"] = "KOReaderのハイライトをすべてPDFファイルに書き込んでもよろしいですか？",
    ["Arrange books in collection"] = "コレクション内の本を並べ替え",
    ["Arrange collections"] = "コレクションを並べ替え",
    ["Arrange items"] = "項目を並べ替え",
    ["Arrange items in status bar"] = "ステータスバーの項目を並べ替え",
    ["Ask"] = "確認する",
    ["Ask to open files"] = "ファイルを開く前に確認",
    ["Auto refresh items"] = "項目を自動更新",
    ["Auto-scroll when selection reaches a corner"] = "選択が角に達したら自動スクロール",
    ["Available dictionaries (%1)"] = "利用可能な辞書 (%1)",
    ["Available gestures"] = "利用できるジェスチャー",
    ["Background Cleanup"] = "背景のクリーンアップ",
    ["Background fill"] = "背景の塗りつぶし",
    ["Banner"] = "バナー",
    ["Battery percentage (%1)"] = "バッテリー残量 (%1)",
    ["Battery symbol"] = "バッテリー記号",
    ["Black fill"] = "黒で塗りつぶし",
    ["Blue"] = "青",
    ["Book folder"] = "本のフォルダー",
    ["Book list"] = "本の一覧",
    ["Book metadata archive folder:"] = "書籍メタデータのアーカイブフォルダー:",
    ["Book source"] = "本のソース",
    ["Book source: %1"] = "本のソース: %1",
    ["Book status: %1"] = "本の状態: %1",
    ["Book-author item"] = "本の著者の項目",
    ["Book-author item: %1 %"] = "本の著者の項目: %1 %",
    ["Book-title item"] = "本のタイトルの項目",
    ["Book-title item: %1 %"] = "本のタイトルの項目: %1 %",
    ["Bookmark browser"] = "しおりブラウザー",
    ["Bookmarks: %1"] = "ブックマーク: %1",
    ["Books: %1"] = "本: %1",
    ["Books: %1 / %2"] = "本: %1 / %2",
    ["Border fill, rotation, and fit"] = "余白の塗りつぶし、回転、フィット",
    ["Bottom margin: %1"] = "下余白: %1",
    ["Box"] = "ボックス",
    ["Brightness level (%1)"] = "明るさレベル (%1)",
    ["Can be set on contiguous footnote blocks to ignore them in the linear pages flow."] = "連続する脚注ブロックに設定すると、線形ページの流れで無視できます。",
    ["Cannot open previous document"] = "前のドキュメントを開けません",
    ["Caution ⚠"] = "注意 ⚠",
    ["Chapter"] = "章",
    ["Chapter levels"] = "章のレベル",
    ["Chapter marker width: %1"] = "章マーカーの幅: %1",
    ["Chapter title"] = "章タイトル",
    ["Chapter-title item"] = "章タイトルの項目",
    ["Chapter-title item: %1 %"] = "章タイトルの項目: %1 %",
    ["Chapters in bottom ribbon"] = "下部リボンに章を表示",
    ["Characters per page"] = "1ページあたりの文字数",
    ["Characters per page: %1"] = "1ページあたりの文字数: %1",
    ["Choose file"] = "ファイルを選択",
    ["Choose image or document cover"] = "画像またはドキュメントの表紙を選ぶ",
    ["Choose random image folder"] = "ランダム画像のフォルダーを選ぶ",
    ["Choose this file?"] = "このファイルを選びますか？",
    ["Choose this folder?"] = "このフォルダーを選びますか？",
    ["Choose this path?"] = "このパスを選びますか？",
    ["Choose when to ignore showing book covers on the sleep screen."] = "スリープ画面で表紙を表示しない場合を選んでください。",
    ["Clear all marked pages"] = "すべてのマーク済みページを消去",
    ["Clear custom table of contents"] = "カスタム目次を消去",
    ["Clear forward location history?"] = "進んだ場所の履歴を消去しますか？",
    ["Clear inactive marked pages (%1)"] = "非アクティブなマーク済みページを消去 (%1)",
    ["Clipboard snippet"] = "クリップボードのスニペット",
    ["Collection already exists: %1"] = "コレクションは既に存在します: %1",
    ["Collections (%1)"] = "コレクション (%1)",
    ["Collections search"] = "コレクション検索",
    ["Color"] = "色",
    ["Color: %1"] = "色: %1",
    ["Combine footnotes in a non-linear flow"] = "脚注を非線形フローにまとめる",
    ["Common classic properties"] = "一般的なクラシックプロパティ",
    ["Configure items"] = "項目を設定",
    ["Connect folders"] = "フォルダーを接続",
    ["Connected folders: %1"] = "接続中のフォルダー: %1",
    ["Container and position"] = "コンテナと位置",
    ["Controls"] = "操作",
    ["Copy here"] = "ここへコピー",
    ["Copy selected files to folder"] = "選択したファイルをフォルダーにコピー",
    ["Create new custom ToC chapter"] = "新しいカスタム目次の章を作成",
    ["Create new preset from current settings"] = "現在の設定から新しいプリセットを作成",
    ["Create new preset from enabled dictionaries"] = "有効な辞書から新しいプリセットを作成",
    ["Crop cover to fit screen"] = "表紙を画面に合わせて切り取る",
    ["Current Wikipedia 'Save as EPUB' folder:"] = "現在のWikipedia「EPUBとして保存」フォルダ:",
    ["Current annotations export folder:"] = "現在の注釈エクスポートフォルダー:",
    ["Current chapter"] = "現在の章",
    ["Current date/time"] = "現在の日付/時刻",
    ["Current home folder:"] = "現在のホームフォルダー:",
    ["Current location added to history."] = "現在の場所を履歴に追加しました。",
    ["Current page:"] = "現在のページ:",
    ["Current page: %1"] = "現在のページ: %1",
    ["Current screen page"] = "現在の画面ページ",
    ["Current/last book"] = "現在/前回の本",
    ["Custom hidden flows"] = "カスタム非表示フロー",
    ["Custom images"] = "カスタム画像",
    ["Custom layout features"] = "カスタムレイアウト機能",
    ["Custom table of contents"] = "カスタム目次",
    ["Custom text (long-press to edit): '%1'%2"] = "カスタムテキスト (長押しで編集): '%1'%2",
    ["Customize buttons"] = "ボタンをカスタマイズ",
    ["Cyan"] = "シアン",
    ["Cycle through images in order"] = "画像を順番に切り替える",
    ["Date"] = "日付",
    ["Default settings for new books"] = "新しい本の既定設定",
    ["Delete all"] = "すべて削除",
    ["Delete all highlights from PDF file"] = "PDFファイルからすべてのハイライトを削除",
    ["Delete highlight"] = "ハイライトを削除",
    ["Delete note"] = "メモを削除",
    ["Details"] = "詳細",
    ["Development (nightly build)"] = "開発版（ナイトリービルド）",
    ["Device no longer supported.\n\nPlease check %1"] = "この端末はサポート対象外です。\n\n%1 を確認してください",
    ["Dictionary downloaded"] = "辞書をダウンロードしました",
    ["Dictionary filesize is %1. Continue with download?"] = "辞書のファイルサイズは%1です。ダウンロードを続けますか？",
    ["Dictionary presets"] = "辞書プリセット",
    ["Dimension units: %1"] = "寸法の単位: %1",
    ["Disable CFA post-processing"] = "CFA後処理を無効化",
    ["Disable cover events"] = "カバーイベントを無効化",
    ["Disable first letter styling from ::first-letter pseudo elements."] = "::first-letter擬似要素による先頭文字の装飾を無効化します。",
    ["Disable first line styling from ::first-line pseudo elements."] = "::first-line擬似要素による先頭行の装飾を無効化します。",
    ["Disable first-letter pseudo elements"] = "first-letter擬似要素を無効化",
    ["Disable first-line pseudo elements"] = "first-line擬似要素を無効化",
    ["Disabled style tweaks."] = "スタイル調整を無効にしました。",
    ["Disables hyphenation inside the targeted elements."] = "対象要素内のハイフネーションを無効にします。",
    ["Disconnect folder"] = "フォルダーの接続を解除",
    ["Do not show this book cover on sleep screen"] = "この本の表紙をスリープ画面に表示しない",
    ["Do you want to use them?"] = "使用しますか？",
    ["Don't include images"] = "画像を含めない",
    ["Download failed:\n\n%1"] = "ダウンロードに失敗しました:\n\n%1",
    ["Download folder"] = "ダウンロードフォルダー",
    ["Downloading update…"] = "アップデートをダウンロード中…",
    ["Dynamic filler 1"] = "動的フィラー 1",
    ["Dynamic filler 2"] = "動的フィラー 2",
    ["Edit 'Exit sleep screen' message"] = "「スリープ画面を終了」メッセージを編集",
    ["Edit TOC chapter"] = "目次の章を編集",
    ["Edit book review"] = "本のレビューを編集",
    ["Edit custom TOC chapter"] = "カスタム目次の章を編集",
    ["Edit highlighted text"] = "ハイライトテキストを編集",
    ["Edit mode"] = "編集モード",
    ["Edit or remove TOC chapter"] = "目次の章を編集または削除",
    ["Edit sleep screen message"] = "スリープ画面メッセージを編集",
    ["Edit text"] = "テキストを編集",
    ["Edited text"] = "編集したテキスト",
    ["Enabled books: %1"] = "有効な本: %1",
    ["Enabled style tweaks."] = "スタイル調整を有効にしました。",
    ["Enter collection name"] = "コレクション名を入力",
    ["Enter file type for new books"] = "新しい本のファイル形式を入力",
    ["Enter folder shortcut name"] = "フォルダーショートカット名を入力",
    ["Enter new preset name"] = "新しいプリセット名を入力",
    ["Enter preset name"] = "プリセット名を入力",
    ["Enter text to search for in filename"] = "ファイル名で検索するテキストを入力",
    ["Entries per page"] = "1ページあたりの項目数",
    ["Entries per page: %1"] = "1ページあたりの項目数: %1",
    ["Entries: %1"] = "項目数: %1",
    ["Entry font size"] = "項目のフォントサイズ",
    ["Entry font size: %1"] = "項目のフォントサイズ: %1",
    ["Export / import folder: %1"] = "エクスポート / インポートフォルダー: %1",
    ["Export annotations for syncing"] = "同期用に注釈をエクスポート",
    ["Export annotations on book closing"] = "本を閉じるときに注釈をエクスポート",
    ["Extend"] = "拡張",
    ["Extend footnote content until next entry"] = "脚注を次の項目まで拡張",
    ["Extend footnote content until next header"] = "脚注を次の見出しまで拡張",
    ["External content"] = "外部コンテンツ",
    ["Extract"] = "抽出",
    ["Extraction failed:\n\n%1"] = "展開に失敗しました:\n\n%1",
    ["Failed to delete %1 files."] = "%1件のファイルの削除に失敗しました。",
    ["Fetching bookmarks…"] = "ブックマークを取得中…",
    ["File name"] = "ファイル名",
    ["File path"] = "ファイルパス",
    ["File size: %1 bytes"] = "ファイルサイズ: %1バイト",
    ["Filter by status"] = "状態で絞り込み",
    ["Filter by type"] = "種類で絞り込み",
    ["Filtered by book"] = "本でフィルター中",
    ["Filtered by current chapter"] = "現在の章でフィルター中",
    ["Filtered by edited highlighted text"] = "編集したハイライトテキストでフィルター中",
    ["Filters"] = "フィルター",
    ["Filters: %1"] = "フィルター: %1",
    ["Folder with subfolders"] = "フォルダーとサブフォルダー",
    ["Folders and files mixed"] = "フォルダーとファイルを混在",
    ["Footnote popup font size"] = "脚注ポップアップのフォントサイズ",
    ["Footnotes and links"] = "脚注とリンク",
    ["For books on hold"] = "保留中の本",
    ["For finished books"] = "読了した本",
    ["Force text to be black."] = "テキストを強制的に黒にします。",
    ["Freeze last read date of finished books"] = "読了した本の最終閲覧日を固定",
    ["Frontlight level"] = "フロントライトの明るさ",
    ["Frontlight on"] = "フロントライト オン",
    ["Fuzzy search"] = "あいまい検索",
    ["Go back to original page: %1"] = "元のページに戻る: %1",
    ["Go forward to next location"] = "次の場所へ進む",
    ["Go to book map"] = "ブックマップへ移動",
    ["Gray"] = "グレー",
    ["Gray highlight opacity"] = "グレーのハイライトの不透明度",
    ["Gray highlight opacity: %1"] = "グレーのハイライトの不透明度: %1",
    ["Gray selection opacity"] = "グレーの選択の不透明度",
    ["Gray selection opacity: %1"] = "グレーの選択の不透明度: %1",
    ["Height: %1"] = "高さ: %1",
    ["Hide battery item at custom threshold"] = "カスタム閾値でバッテリー項目を隠す",
    ["Hide battery item when higher than: %1 %"] = "%1 %より高いときにバッテリー項目を隠す",
    ["Hide inactive items"] = "非アクティブな項目を隠す",
    ["Highlight color: %1"] = "ハイライトの色: %1",
    ["Highlight dialog position: %1"] = "ハイライトダイアログの位置: %1",
    ["Highlight line height"] = "ハイライトの行の高さ",
    ["Highlight line height: %1 %"] = "ハイライトの行の高さ: %1 %",
    ["Highlight menu"] = "ハイライトメニュー",
    ["Highlight position"] = "ハイライトの位置",
    ["Highlight prompt: %1"] = "ハイライトのプロンプト: %1",
    ["Home folder with subfolders"] = "ホームフォルダーとサブフォルダー",
    ["Ignore book cover"] = "表紙を表示しない",
    ["Ignore diacritics and accents"] = "発音区別符号とアクセントを無視",
    ["Ignore font related HTML presentational hints"] = "フォント関連のHTML表示ヒントを無視",
    ["Ignore leading articles"] = "先頭の冠詞を無視",
    ["Ignore tables related HTML presentational hints"] = "テーブル関連のHTML表示ヒントを無視",
    ["Images quality in EPUB: %1"] = "EPUBの画像品質: %1",
    ["Imperial system"] = "ヤード・ポンド法",
    ["Import embedded annotations"] = "埋め込み注釈をインポート",
    ["In-page footnote extension"] = "ページ内脚注の拡張",
    ["Include all chapters in regular flow"] = "すべての章を通常フローに含める",
    ["Include chapter in hidden flow"] = "章を非表示フローに含める",
    ["Include chapter in regular flow"] = "章を通常フローに含める",
    ["Include images in EPUB: %1"] = "EPUBに画像を含める: %1",
    ["Incorrect color code"] = "不正なカラーコード",
    ["Incorrect pattern"] = "不正なパターン",
    ["Info lists items per page: %1"] = "情報一覧の1ページあたりの項目数: %1",
    ["Information will be permanently lost."] = "情報は完全に失われます。",
    ["Insert a visible non-breakable space before an element, so it sticks to what's before."] = "要素の前に改行されない見える空白を挿入し、前のものにくっつけます。",
    ["Insert a visible space before an element."] = "要素の前に見える空白を挿入します。",
    ["Insert the value of the attribute 'title' at start of an element content."] = "要素の内容の先頭に「title」属性の値を挿入します。",
    ["Invalid preset name. Please choose a different name."] = "無効なプリセット名です。別の名前を選んでください。",
    ["Invert Document"] = "ドキュメントを反転",
    ["Invert document in night mode. Useful for image-heavy documents such as comics or manga."] = "夜間モードでドキュメントを反転します。コミックや漫画など画像の多いドキュメントに便利です。",
    ["Invert highlight color in night mode"] = "夜間モードでハイライトの色を反転",
    ["Item font"] = "項目のフォント",
    ["Item font size: %1"] = "項目のフォントサイズ: %1",
    ["Item font: %1"] = "項目のフォント: %1",
    ["Item max width"] = "項目の最大幅",
    ["Item symbols: %1"] = "項目の記号: %1",
    ["Items container height"] = "項目コンテナの高さ",
    ["Items in bold"] = "項目を太字にする",
    ["Items per page: %1"] = "1ページあたりの項目数: %1",
    ["Justify text in footnote popup."] = "脚注ポップアップのテキストを両端揃えにします。",
    ["Justify text in popups"] = "ポップアップのテキストを両端揃え",
    ["Keep all annotations on import"] = "インポート時にすべての注釈を保持",
    ["Keywords"] = "キーワード",
    ["Landscape"] = "横向き",
    ["Language: %1"] = "言語: %1",
    ["Language: %1–%2"] = "言語: %1–%2",
    ["Last book is the first file in the folder. No previous file to open."] = "前回開いた本はフォルダー内の最初のファイルです。開ける前のファイルはありません。",
    ["Last book is the last file in the folder. No next file to open."] = "前回開いた本はフォルダー内の最後のファイルです。開ける次のファイルはありません。",
    ["Last file search results"] = "前回のファイル検索結果",
    ["Last modified: %1"] = "最終更新: %1",
    ["Layout preview"] = "配置プレビュー",
    ["Leave screen as-is"] = "画面をそのままにする",
    ["License: %1"] = "ライセンス: %1",
    ["Link from page %1"] = "%1ページからのリンク",
    ["Loaded preset: %1"] = "読み込んだプリセット: %1",
    ["Lock width at minimum"] = "幅を最小値に固定",
    ["Long-press file's name to choose it"] = "ファイル名を長押しして選択",
    ["Long-press folder's name to choose it"] = "フォルダー名を長押しして選択",
    ["Long-press for info ⓘ"] = "長押しで情報 ⓘ",
    ["Long-press item's name to choose it"] = "項目名を長押しして選択",
    ["Long-press on status bar to skim"] = "ステータスバーの長押しで拾い読み",
    ["Manual sorting"] = "手動並び替え",
    ["Matching elements"] = "一致する要素",
    ["Max buttons in row %1"] = "%1段目の最大ボタン数",
    ["Max buttons in row %1: %2"] = "%1段目の最大ボタン数: %2",
    ["Max lines per bookmark"] = "しおりごとの最大行数",
    ["Max lines per bookmark: %1"] = "しおりごとの最大行数: %1",
    ["Max lines per result"] = "結果ごとの最大行数",
    ["Max lines per result: %1"] = "結果ごとの最大行数: %1",
    ["Maximum percentage of screen width used for the item"] = "項目が使う画面幅の最大割合",
    ["Merge highlights"] = "ハイライトを結合",
    ["Message opacity: %1"] = "メッセージの不透明度: %1",
    ["Metric system"] = "メートル法",
    ["Minimum percentage of screen width assigned to progress bar"] = "進捗バーに割り当てる画面幅の最小割合",
    ["Minimum progress bar width"] = "最小進捗バー幅",
    ["Minimum progress bar width: %1 %"] = "最小進捗バー幅: %1 %",
    ["Minimum threshold to hide battery item"] = "バッテリー項目を隠す最小閾値",
    ["Move here"] = "ここへ移動",
    ["Move selected files to folder"] = "選択したファイルをフォルダーに移動",
    ["Need to fetch %1 out of %2 files (%3), proceed?"] = "%2 ファイル中 %1 ファイル（%3）を取得する必要があります。続行しますか？",
    ["New collection"] = "新規コレクション",
    ["Next result"] = "次の結果",
    ["No OCR languages"] = "OCR言語なし",
    ["No books added to collection"] = "コレクションに本が追加されていません",
    ["No decimal places (%1)"] = "小数点以下なし (%1)",
    ["No documents with hash-based metadata"] = "ハッシュベースのメタデータを持つドキュメントはありません",
    ["No embedded annotations found."] = "埋め込み注釈が見つかりません。",
    ["No fill"] = "塗りつぶしなし",
    ["No introduction."] = "導入部がありません。",
    ["No presets available"] = "利用できるプリセットはありません",
    ["No results for: %1"] = "結果がありません: %1",
    ["No results found"] = "結果が見つかりません",
    ["No results in table of contents"] = "目次に結果がありません",
    ["No results in the document"] = "ドキュメント内に結果がありません",
    ["Normal line height: %1"] = "通常の行の高さ: %1",
    ["Not all books metadata extracted yet.\nExtract metadata now?"] = "すべての本のメタデータがまだ抽出されていません。\n今すぐメタデータを抽出しますか？",
    ["Note marker: %1"] = "メモのマーカー: %1",
    ["Notebook file default location reset"] = "ノートブックファイルの既定の場所をリセットしました",
    ["Notebook file default location saved"] = "ノートブックファイルの既定の場所を保存しました",
    ["Notebook file:"] = "ノートブックファイル:",
    ["Notes"] = "メモ",
    ["Olive"] = "オリーブ",
    ["On page %1."] = "%1ページ。",
    ["On searching, temporarily zoom the document to full page."] = "検索時に、ドキュメントを一時的に全ページ表示にズームします。",
    ["Open and search all results"] = "開いてすべての結果を検索",
    ["Open and search forward"] = "開いて前方を検索",
    ["Open at first search result"] = "最初の検索結果の位置で開く",
    ["Open this file?"] = "このファイルを開きますか？",
    ["Orange"] = "オレンジ",
    ["Overlap status bar"] = "ステータスバーを重ねる",
    ["Override font-based normal line height"] = "フォント基準の通常の行の高さを上書き",
    ["Override publisher page numbers"] = "出版社のページ番号を上書き",
    ["Page %1"] = "%1ページ",
    ["Page bookmarks"] = "ページブックマーク",
    ["Page browser on key press"] = "キー入力でページブラウザ",
    ["Page browser on tap"] = "タップでページブラウザ",
    ["Page numbers font size"] = "ページ番号のフォントサイズ",
    ["Page numbers font size: %1"] = "ページ番号のフォントサイズ: %1",
    ["Page turning inverted (%1)"] = "ページ送り反転 (%1)",
    ["Page-slot width"] = "ページスロットの幅",
    ["Pages left"] = "残りページ数",
    ["Paste to folder"] = "フォルダーに貼り付け",
    ["Patterns"] = "パターン",
    ["Percentage of the text line height."] = "テキストの行の高さに対する割合です。",
    ["Pixels"] = "ピクセル",
    ["Portrait"] = "縦向き",
    ["Postpone screen update after wake-up"] = "復帰後の画面更新を遅らせる",
    ["Preload next/prev thumbnails"] = "前後のサムネイルを先読み",
    ["Prepend a visible marker."] = "見えるマーカーを前に付けます。",
    ["Preset '%1' loaded successfully."] = "プリセット「%1」を読み込みました。",
    ["Preset '%1' was loaded"] = "プリセット「%1」を読み込みました",
    ["Preset '%1' was updated with current settings"] = "プリセット「%1」を現在の設定で更新しました",
    ["Press ScreenKB+Back closes all instances of Page Browser and Book Map."] = "ScreenKB+戻るでページブラウザとブックマップのすべてのインスタンスを閉じます。",
    ["Press ScreenKB+Press on a thumbnail, to open more options."] = "サムネイルでScreenKB+押下すると、追加オプションが開きます。",
    ["Press Shift+Back closes all instances of Page Browser and Book Map."] = "Shift+戻るでページブラウザとブックマップのすべてのインスタンスを閉じます。",
    ["Press Shift+Press on a thumbnail, to open more options."] = "サムネイルでShift+押下すると、追加オプションが開きます。",
    ["Prettify"] = "整形",
    ["Previous result"] = "前の結果",
    ["Private CSS properties"] = "専用CSSプロパティ",
    ["Progress bar height"] = "進捗バーの高さ",
    ["Progress bar margins"] = "進捗バーの余白",
    ["Prompt to add note to page bookmark"] = "ページしおりにメモを追加するよう促す",
    ["Prompt when publisher page numbers available"] = "出版社のページ番号があるときに確認する",
    ["Pseudo-elements"] = "疑似要素",
    ["Publisher page numbers available.\nPage numbers: %1 - %2\nSource (print edition):\n%3"] = "出版社のページ番号が利用できます。\nページ番号: %1 - %2\n出典（印刷版）:\n%3",
    ["Publisher page numbers source info"] = "出版社のページ番号の出典情報",
    ["Publisher pages (℗):\n%1 (%2 - %3)\nSource (print edition):\n%4"] = "出版社ページ (℗):\n%1 (%2 - %3)\n出典 (印刷版):\n%4",
    ["Publisher pages (℗):\navailable"] = "出版社ページ (℗):\n利用可能",
    ["Purple"] = "紫",
    ["Query: %1"] = "検索語: %1",
    ["Rating:"] = "評価:",
    ["Remove any background color."] = "背景色をすべて除去します。",
    ["Remove bold. Use 'bold' to get bold."] = "太字を除去します。太字にするには「bold」を使ってください。",
    ["Remove bookmarks"] = "ブックマークを削除",
    ["Remove bookmarks?"] = "ブックマークを削除しますか？",
    ["Remove collection"] = "コレクションを削除",
    ["Remove collection?"] = "コレクションを削除しますか？",
    ["Remove current book from collection"] = "現在の本をコレクションから削除",
    ["Remove from folder shortcuts"] = "フォルダーショートカットから削除",
    ["Remove notes"] = "メモを削除",
    ["Remove notes?"] = "メモを削除しますか？",
    ["Remove shortcut"] = "ショートカットを削除",
    ["Rename collection"] = "コレクション名を変更",
    ["Rename shortcut"] = "ショートカット名を変更",
    ["Render everything above the threshold white."] = "しきい値より明るい部分をすべて白にします。",
    ["Reset default"] = "既定値をリセット",
    ["Reset default for this file"] = "このファイルの既定値をリセット",
    ["Reset selected documents?"] = "選択したドキュメントをリセットしますか？",
    ["Reset text"] = "テキストをリセット",
    ["Restart regular flow here"] = "ここから通常フローを再開",
    ["Results in current chapter"] = "現在の章の結果",
    ["Results per page"] = "1ページあたりの結果数",
    ["Results per page: %1"] = "1ページあたりの結果数: %1",
    ["Review:"] = "レビュー:",
    ["Rotate cover for best fit"] = "表紙を最適に収まるよう回転",
    ["Saturation"] = "彩度",
    ["Save full chapter titles in annotations"] = "注釈に章タイトル全体を保存",
    ["Save metadata to archive on book closing"] = "本を閉じるときにメタデータをアーカイブへ保存",
    ["Scan folder on showing collection"] = "コレクション表示時にフォルダーをスキャン",
    ["Screen pages"] = "画面ページ数",
    ["Search query: %1"] = "検索クエリ: %1",
    ["Search results: %1"] = "検索結果: %1",
    ["Search with preset"] = "プリセットで検索",
    ["Search: %1"] = "検索: %1",
    ["Searching… (tap to cancel)"] = "検索中… (タップでキャンセル)",
    ["Select a thumbnail to read that page."] = "サムネイルを選ぶとそのページを読みます。",
    ["Select preferred dictionaries"] = "優先する辞書を選択",
    ["Selected files"] = "選択したファイル",
    ["Selected: %1"] = "選択中: %1",
    ["Selection"] = "選択範囲",
    ["Series index:"] = "シリーズ番号:",
    ["Set a custom vertical position for the sleep screen message."] = "スリープ画面メッセージの垂直位置を設定します。",
    ["Set cursor to end of selection, then long-press in text box."] = "カーソルを選択範囲の末尾に置き、テキストボックスを長押ししてください。",
    ["Set cursor to start of selection, then long-press in text box."] = "カーソルを選択範囲の先頭に置き、テキストボックスを長押ししてください。",
    ["Set custom"] = "カスタム設定",
    ["Set default"] = "既定に設定",
    ["Set dictionary priority for this book"] = "この本の辞書の優先順位を設定",
    ["Set folder"] = "フォルダーを設定",
    ["Set maximum number of lines to enable flexible item heights."] = "項目の高さを可変にする最大行数を設定します。",
    ["Set selected documents status?"] = "選択したドキュメントの状態を設定しますか？",
    ["Set the opacity level of the sleep screen message."] = "スリープ画面メッセージの不透明度を設定します。",
    ["Shortcut already exists."] = "ショートカットは既に存在します。",
    ["Shorten date/time"] = "日付/時刻を短縮",
    ["Show 'Exit sleep screen' message"] = "「スリープ画面を終了」メッセージを表示",
    ["Show all files from subfolders"] = "サブフォルダーのすべてのファイルを表示",
    ["Show all results on text selection"] = "テキスト選択時にすべての結果を表示",
    ["Show all selected items at once"] = "選択したすべての項目を一度に表示",
    ["Show book cover on sleep screen"] = "スリープ画面に表紙を表示",
    ["Show book status on sleep screen"] = "スリープ画面に本の状態を表示",
    ["Show chapter length"] = "章の長さを表示",
    ["Show chapter-progress bar instead"] = "代わりに章の進捗バーを表示",
    ["Show collection mark"] = "コレクションのマークを表示",
    ["Show color in side line"] = "サイドラインに色を表示",
    ["Show custom image or cover on sleep screen"] = "スリープ画面にカスタム画像または表紙を表示",
    ["Show documents with hash-based metadata"] = "ハッシュベースのメタデータを持つドキュメントを表示",
    ["Show dot leaders"] = "ドットリーダーを表示",
    ["Show filename in Open previous menu items"] = "「前回開いたもの」メニューの項目にファイル名を表示",
    ["Show full ToC"] = "目次全体を表示",
    ["Show highlight colors"] = "ハイライトの色を表示",
    ["Show in items: %1"] = "項目に表示: %1",
    ["Show initial-position marker"] = "初期位置マーカーを表示",
    ["Show marker in file list"] = "ファイル一覧にマーカーを表示",
    ["Show parent folder"] = "親フォルダーを表示",
    ["Show path in shortcut list"] = "ショートカット一覧にパスを表示",
    ["Show progress bar for the current chapter, instead of the whole book."] = "本全体ではなく、現在の章の進捗バーを表示します。",
    ["Show random image from folder on sleep screen"] = "スリープ画面にフォルダー内のランダムな画像を表示",
    ["Show reading progress on sleep screen"] = "スリープ画面に読書の進捗を表示",
    ["Show reminder on book opening"] = "本を開いたときにリマインダーを表示",
    ["Show selected files list"] = "選択したファイルの一覧を表示",
    ["Show shortcut name in subtitle"] = "サブタイトルにショートカット名を表示",
    ["Show stable page numbers in margin"] = "余白に固定ページ番号を表示",
    ["Show status bar separator"] = "ステータスバーの区切り線を表示",
    ["Show type in shortcut list"] = "ショートカット一覧に種類を表示",
    ["Side line"] = "サイドライン",
    ["Side mark"] = "サイドマーク",
    ["Single book"] = "1冊の本",
    ["Skim dialog position: %1"] = "速読ダイアログの位置: %1",
    ["Sleep screen"] = "スリープ画面",
    ["Sleep screen message"] = "スリープ画面メッセージ",
    ["Smaller footnotes (80%, legacy)"] = "脚注を小さく（80%、旧方式）",
    ["Some dictionaries from this preset have been deleted or are no longer available:"] = "このプリセットの一部の辞書が削除されたか、利用できなくなっています:",
    ["Sort and toggle buttons"] = "ボタンの並び替えと切り替え",
    ["Stable page number list"] = "固定ページ番号リスト",
    ["Stable page numbers"] = "固定ページ番号",
    ["Stable pages"] = "固定ページ",
    ["Stable pages: %1"] = "固定ページ: %1",
    ["Start TOC chapter"] = "目次の章を開始",
    ["Start TOC chapter here"] = "ここから目次の章を開始",
    ["Start a new page with this element. Use 'avoid' to avoid a new page."] = "この要素で改ページします。改ページを避けるには「avoid」を使ってください。",
    ["Start hidden flow here"] = "ここから非表示フローを開始",
    ["Status"] = "状態",
    ["Status bar items"] = "ステータスバーの項目",
    ["Status bar presets"] = "ステータスバーのプリセット",
    ["Status: %1"] = "状態: %1",
    ["Stretch cover to fit screen"] = "表紙を画面に合わせて引き伸ばす",
    ["Style"] = "スタイル",
    ["Style tweak '%1'"] = "スタイル調整「%1」",
    ["Style tweak '%1' toggle"] = "スタイル調整「%1」の切り替え",
    ["Style: %1"] = "スタイル: %1",
    ["Switch current/initial view"] = "現在／初期表示を切り替え",
    ["Switch grid/flat views"] = "グリッド／フラット表示を切り替え",
    ["Synthetic pages"] = "生成ページ数",
    ["TOC chapter title"] = "目次の章のタイトル",
    ["Tap to follow links: %1"] = "リンクを開くタップ方法: %1",
    ["Test button layout"] = "ボタン配置をテスト",
    ["Text selection"] = "テキスト選択",
    ["The date format is year, month, day."] = "日付形式は年・月・日です。",
    ["The higher the value, the darker the gray."] = "値が高いほど、グレーが濃くなります。",
    ["Thickness and height: thick"] = "太さと高さ: 太い",
    ["Thickness and height: thin"] = "太さと高さ: 細い",
    ["This is a mock definition used to preview dictionary button positions."] = "これは辞書ボタンの位置をプレビューするためのダミーの定義です。",
    ["Thumbnail columns"] = "サムネイルの列数",
    ["Thumbnail page numbers"] = "サムネイルのページ番号",
    ["Thumbnail rows"] = "サムネイルの行数",
    ["Time left"] = "残り時間",
    ["Time left to finish book"] = "本を読み終えるまでの残り時間",
    ["Time left to finish book (%1)"] = "本を読み終えるまでの残り時間 (%1)",
    ["Time left to finish chapter (%1)"] = "章を読み終えるまでの残り時間 (%1)",
    ["To use the alternative ToC, disable your custom table of contents first."] = "代替目次を使うには、まずカスタム目次を無効にしてください。",
    ["Toggle page bookmark"] = "ページブックマークを切り替え",
    ["Total screen pages"] = "画面ページ総数",
    ["Translate current page"] = "現在のページを翻訳",
    ["Type: %1"] = "種類: %1",
    ["Unable to contact OTA server. Try again later, or try another mirror."] = "OTAサーバーに接続できません。後でもう一度試すか、別のミラーを試してください。",
    ["Unable to determine OTA model."] = "OTAモデルを特定できません。",
    ["Undo last deletion"] = "最後の削除を取り消す",
    ["Until 'Exit sleep screen' gesture"] = "「スリープ画面を終了」ジェスチャーまで",
    ["Until a key press"] = "キー入力まで",
    ["Use book font in popups"] = "ポップアップに本のフォントを使う",
    ["Use highlight color for selection"] = "選択にハイライトの色を使う",
    ["Use local"] = "ローカルを使用",
    ["Use patterns"] = "パターンを使用",
    ["Use publisher page numbers"] = "出版社のページ番号を使う",
    ["Use publisher page numbers?\nThe document will be reloaded."] = "出版社のページ番号を使いますか？\nドキュメントが再読み込みされます。",
    ["Use selected text"] = "選択したテキストを使う",
    ["Use stable page numbers"] = "固定ページ番号を使う",
    ["Useful 'content:' values"] = "便利な「content:」の値",
    ["Vertical bar (|)"] = "縦棒 (|)",
    ["Vertical position: %1"] = "垂直位置: %1",
    ["View defaults for file types"] = "ファイル形式ごとの既定値を表示",
    ["View in book"] = "本で表示",
    ["Wake up on page-turn button press"] = "ページ送りボタンを押して復帰",
    ["Wallpaper"] = "壁紙",
    ["Warmth level"] = "暖色レベル",
    ["Warmth level (%1)"] = "暖色レベル (%1)",
    ["What would you like to do with preset '%1'?"] = "プリセット「%1」をどうしますか？",
    ["When in file browser"] = "ファイルブラウザー表示中",
    ["White Threshold"] = "白のしきい値",
    ["White fill"] = "白で塗りつぶし",
    ["Whole words"] = "単語全体",
    ["Wi-Fi on"] = "Wi-Fi オン",
    ["Wi-Fi status"] = "Wi-Fiの状態",
    ["Wikipedia 'Save as EPUB' folder"] = "Wikipedia「EPUBとして保存」フォルダー",
    ["Wikipedia lookup history"] = "Wikipedia検索履歴",
    ["Words in context"] = "前後の単語数",
    ["Words in context: %1"] = "前後の単語数: %1",
    ["Would you like to reset the button layout?"] = "ボタン配置をリセットしますか？",
    ["Would you like to search with a preset?"] = "プリセットで検索しますか？",
    ["Would you like to use fuzzy search?"] = "あいまい検索を使用しますか？",
    ["Write all highlights into PDF file"] = "すべてのハイライトをPDFファイルに書き込む",
    ["Write highlights into PDF: %1"] = "ハイライトをPDFに書き込む: %1",
    ["Yellow"] = "黄色",
    ["You can decide between three locations/methods where these will be saved:"] = "保存先として3つの場所／方法から選べます:",
    ["Zoom fixed layout documents to full page"] = "固定レイアウトのドキュメントを全ページにズーム",
    ["Zoom to"] = "ズーム先",
    ["all"] = "すべて",
    ["ask"] = "確認する",
    ["bilingual"] = "二言語",
    ["book metadata folder"] = "本のメタデータフォルダー",
    ["color"] = "色",
    ["custom book metadata"] = "カスタム本メタデータ",
    ["custom cover image"] = "カスタム表紙画像",
    ["date created"] = "作成日",
    ["date/time"] = "日付/時刻",
    ["default"] = "既定",
    ["document settings, progress, bookmarks, highlights, notes"] = "ドキュメント設定、進捗、しおり、ハイライト、メモ",
    ["flexible"] = "可変",
    ["higher"] = "高画質",
    ["highlighted text"] = "ハイライトしたテキスト",
    ["highlighted text and note"] = "ハイライトしたテキストとメモ",
    ["last read date"] = "最後に読んだ日",
    ["middle"] = "中央",
    ["most recent document"] = "最近開いたドキュメント",
    ["name"] = "名前",
    ["name (natural sorting)"] = "名前（自然順）",
    ["name (optional)"] = "名前（任意）",
    ["never"] = "しない",
    ["note if set, otherwise highlighted text"] = "メモがあればメモ、なければハイライトしたテキスト",
    ["number of lines and words not available"] = "行数と単語数は利用できません",
    ["page number"] = "ページ番号",
    ["percent - unopened first"] = "進捗率 - 未読を先に",
    ["percent - unopened last"] = "進捗率 - 未読を後に",
    ["percent – unopened – finished last"] = "進捗率 – 未読 – 読了を後に",
    ["rating"] = "評価",
    ["same as book margins"] = "本の余白と同じ",
    ["standard"] = "標準",
    ["style"] = "スタイル",
    ["style, color"] = "スタイル、色",
    ["text"] = "テキスト",
    ["Authors"] = "著者",
    ["Bypass the WAIT_FOR ioctls"] = "WAIT_FOR ioctlを迂回",
    ["Last: %1"] = "最後に開いた書籍: %1",
    ["Open last document"] = "最後に開いた書籍を開く",
    ["Open next file in last book folder"] = "前回の本のフォルダーで次のファイルを開く",
    ["Open previous document"] = "最後に開いた書籍を開く",
    ["Open previous file in last book folder"] = "前回の本のフォルダーで前のファイルを開く",
    ["Previous: %1"] = "最後に開いた書籍: %1",
    ["Reverse sorting"] = "逆順に並び替え",
    ["Series"] = "シリーズ",
    ["Show filename in Open last/previous menu items"] = "「最後に開いた書籍を開く」メニューの項目にファイル名を表示",
    ["Sort by"] = "並び順",
    ["Sort by: %1"] = "並び順: %1",
    ["Start with: %1"] = "起動時の画面: %1",
    ["Title"] = "題名",
    ["Would you like to open the last document: %1?"] = "最後に開いた書籍を開きますか？\n%1",
    ["Would you like to open the previous document: %1?"] = "最後に開いた書籍を開きますか？\n%1",
    ["date modified"] = "更新日",
    ["favorites"] = "お気に入り",
    ["file browser"] = "ファイルブラウザー",
    ["folder shortcuts"] = "フォルダーのショートカット",
    ["history"] = "履歴",
    ["size"] = "サイズ",
    ["type"] = "種類",
    -- 本の状態まわり (状態名の確定済み文字列は下のラップでも差し替える)
    ["Book status"] = "本の状態",
    ["Book Status"] = "本の状態",
    ["Update Status"] = "状態を変更",
    ["Reading"] = "読書中",
    ["On hold"] = "保留中",
    ["Finished"] = "読了",
    ["Filter by book status"] = "本の状態で絞り込み",
    ["Book status and return to file browser"] = "本の状態を表示してファイルブラウザーに戻る",
    ["Statistics"] = "統計",
    ["Review"] = "レビュー",
    ["Days"] = "日数",
    ["Time"] = "時間",
    ["Read pages"] = "読んだページ数",
    ["A few words about the book"] = "本についてのひとこと",
    ["Save review"] = "レビューを保存",
    ["%1\u{202f}% Completed"] = "%1\u{202f}% 読了",
    ["%1, %2 to read"] = "%1、残り%2ページ",
}

-- 複数形のある文言 (ngettext用。日本語は単複同形なので [0] に入れる)
local PLURAL_TRANSLATIONS = {
    ["1 annotation imported."] = "注釈を1件インポートしました。",
    ["1 book added to collection"] = "1冊の本をコレクションに追加しました",
    ["1 book has been skipped."] = "1冊の本がスキップされました。",
    ["1 char per page"] = "1ページあたり1文字",
    ["1 document with hash-based metadata"] = "ハッシュに基づくメタデータを持つドキュメント1件",
    ["1 duplicate skipped."] = "重複を1件スキップしました。",
    ["1 file was not copied"] = "1件のファイルはコピーされませんでした",
    ["1 file was not moved"] = "1件のファイルは移動されませんでした",
    ["1 highlight deleted from PDF file"] = "1件のハイライトをPDFファイルから削除しました",
    ["1 highlight written into PDF file"] = "1件のハイライトをPDFファイルに書き込みました",
    ["1 line"] = "1行",
    ["1 word"] = "1語",
    ["Applied style and color to 1 highlight"] = "1件のハイライトにスタイルと色を適用しました",
    ["Failed to delete 1 file."] = "1件のファイルの削除に失敗しました。",
    ["File size: 1 byte"] = "ファイルサイズ: 1バイト",
    ["Finished \u{2013} 1 page"] = "読了 \u{2013} %1ページ",
    ["On hold \u{2013} 1 page"] = "保留中 \u{2013} %1ページ",
}

-- 文脈付き文言 (pgettext用): 文脈 -> { 英語原文 -> 日本語訳 }
local CONTEXT_TRANSLATIONS = {
    ["Alt status bar"] = {
        ["off"] = "オフ",
        ["on"] = "オン",
    },
    ["Background Cleanup"] = {
        ["off"] = "オフ",
        ["on"] = "オン",
    },
    ["Dewatermark"] = {
        ["off"] = "オフ",
        ["on"] = "オン",
    },
    ["Dithering"] = {
        ["off"] = "オフ",
        ["on"] = "オン",
    },
    ["Embedded fonts"] = {
        ["off"] = "オフ",
        ["on"] = "オン",
    },
    ["Embedded style"] = {
        ["off"] = "オフ",
        ["on"] = "オン",
    },
    ["Fit mode"] = {
        ["full"] = "全体",
        ["height"] = "高さ",
        ["width"] = "幅",
    },
    ["Font kerning"] = {
        ["best"] = "最高",
        ["fast"] = "高速",
        ["good"] = "良好",
        ["off"] = "オフ",
    },
    ["Font size"] = {
        ["decrease"] = "減らす",
        ["increase"] = "増やす",
    },
    ["FooterLetterPrefix"] = {
        ["LW:"] = "LW:",
        ["Pg:"] = "Pg:",
    },
    ["Forced OCR"] = {
        ["off"] = "オフ",
        ["on"] = "オン",
    },
    ["Highlight"] = {
        ["Color"] = "色",
    },
    ["Image scaling"] = {
        ["best"] = "最高",
        ["fast"] = "高速",
    },
    ["Indentation"] = {
        ["off"] = "オフ",
        ["on"] = "オン",
    },
    ["Invert images"] = {
        ["off"] = "オフ",
        ["on"] = "オン",
    },
    ["Reflow"] = {
        ["off"] = "オフ",
        ["on"] = "オン",
    },
    ["Reflow speckle ignore size"] = {
        ["large"] = "大",
        ["medium"] = "中",
        ["small"] = "小",
    },
    ["Render mode"] = {
        ["book"] = "本",
        ["flat"] = "フラット",
        ["legacy"] = "レガシー",
        ["web"] = "ウェブ",
    },
    ["Search text"] = {
        ["All"] = "すべて",
    },
    ["Status bar"] = {
        ["Letters"] = "文字",
    },
    ["Status of group of books"] = {
        ["All"] = "すべて",
        ["Deleted"] = "削除済み",
        ["Finished"] = "読了",
        ["New"] = "新規",
        ["On hold"] = "保留中",
        ["Reading"] = "読書中",
    },
    ["Status of single book"] = {
        ["Finished"] = "読了",
        ["On hold"] = "保留中",
        ["Reading"] = "読書中",
    },
    ["Style tweak"] = {
        ["Off: %1"] = "オフ: %1",
        ["On: %1"] = "オン: %1",
    },
    ["Sync T/B margins"] = {
        ["off"] = "オフ",
        ["on"] = "オン",
    },
    ["Two columns"] = {
        ["off"] = "オフ",
        ["on"] = "オン",
    },
    ["View mode"] = {
        ["continuous"] = "連続",
        ["page"] = "ページ",
    },
    ["Zoom dpi"] = {
        ["off"] = "オフ",
    },
}


local function is_enabled()
    if G_reader_settings then
        local v = G_reader_settings:readSetting(SETTING_ENABLED)
        if v ~= nil then return v and true or false end
    end
    return true -- 既定オン
end

local function is_japanese()
    local lang = gettext.current_lang
    return type(lang) == "string" and (lang == "ja" or lang:sub(1, 3) == "ja_"
        or lang:sub(1, 3) == "ja-")
end


-- 並び順の選択肢は BookList モジュールの読み込み時に文字列化されるため、
-- 翻訳テーブルへ足すだけでは英語のまま残る。確定済みのラベルも差し替える。
-- 本体に正しい訳がある場合はそれを優先し、英語のままの場合と、
-- 本体の誤訳 (fuzzy) が入っている場合だけこちらの訳を使う。
local COLLATE_LABELS = {
    strcoll = { msgid = "name", ja = "名前", bad = { ["名前を変更"] = true } },
    natural = { msgid = "name (natural sorting)", ja = "名前（自然順）",
        bad = { ["ファイル名(文字列順)で並び替え"] = true } },
    access = { msgid = "last read date", ja = "最後に読んだ日" },
    date = { msgid = "date modified", ja = "更新日" },
    size = { msgid = "size", ja = "サイズ" },
    type = { msgid = "type", ja = "種類" },
    percent_unopened_first = { msgid = "percent - unopened first",
        ja = "進捗率 - 未読を先に" },
    percent_unopened_last = { msgid = "percent - unopened last",
        ja = "進捗率 - 未読を後に" },
    percent_natural = { msgid = "percent \u{2013} unopened \u{2013} finished last",
        ja = "進捗率 \u{2013} 未読 \u{2013} 読了を後に" },
    title = { msgid = "Title", ja = "題名" },
    authors = { msgid = "Authors", ja = "著者", bad = { ["作者"] = true } },
    series = { msgid = "Series", ja = "シリーズ" },
    keywords = { msgid = "Keywords", ja = "キーワード",
        bad = { ["キーワード:"] = true } },
    rating = { msgid = "rating", ja = "評価", bad = { ["評価: %1"] = true } },
}

local function patch_collate_labels()
    if not is_enabled() or not is_japanese() then return 0 end
    local ok, BookList = pcall(require, "ui/widget/booklist")
    if not ok or type(BookList) ~= "table" or type(BookList.collates) ~= "table" then
        return 0
    end
    local patched = 0
    for id, label in pairs(COLLATE_LABELS) do
        local collate = BookList.collates[id]
        if type(collate) == "table" and type(collate.text) == "string" then
            local current = collate.text
            local body = type(gettext.translation) == "table"
                and gettext.translation[label.msgid] or nil
            if type(body) ~= "string" or body == "" or (label.bad and label.bad[body]) then
                body = nil
            end
            local desired = body or label.ja
            if current == label.msgid or (label.bad and label.bad[current]) then
                if current ~= desired then
                    collate.text = desired
                    patched = patched + 1
                end
            end
        end
    end
    return patched
end

-- 本の状態名 (すべて/削除済み/新規/読書中/保留中/読了) は BookList の
-- 読み込み時にローカル変数へ確定するため、翻訳テーブルへ足すだけでは
-- 英語のまま残る。getBookStatusString を包んで、英語のままの場合だけ
-- 日本語へ差し替える (本体に訳がある場合はそのまま使う)。
local STATUS_LABELS = {
    all = "すべて", deleted = "削除済み", new = "新規",
    reading = "読書中", abandoned = "保留中", complete = "読了",
}
local STATUS_ENGLISH = {
    All = true, Deleted = true, New = true,
    Reading = true, ["On hold"] = true, Finished = true,
}

local function patch_book_status_string()
    if not is_enabled() or not is_japanese() then return 0 end
    local ok, BookList = pcall(require, "ui/widget/booklist")
    if not ok or type(BookList) ~= "table"
            or type(BookList.getBookStatusString) ~= "function"
            or BookList._jatranslation_status_wrapped then
        return 0
    end
    local orig = BookList.getBookStatusString
    BookList.getBookStatusString = function(status, with_prefix, singular)
        local base = orig(status, false, singular)
        if type(base) ~= "string" or not STATUS_ENGLISH[base]
                or not STATUS_LABELS[status]
                or not is_enabled() or not is_japanese() then
            return orig(status, with_prefix, singular)
        end
        local ja = STATUS_LABELS[status]
        if with_prefix then
            local fmt = type(gettext.translation) == "table"
                and gettext.translation["Status: %1"] or nil
            if type(fmt) ~= "string" or not fmt:find("%%1") then
                fmt = "状態: %1"
            end
            return (fmt:gsub("%%1", function() return ja end))
        end
        return ja
    end
    BookList._jatranslation_status_wrapped = true
    return 1
end

-- 翻訳テーブルへ不足分を追加する。既存の訳は上書きしない。
local function apply_translations()
    if not is_enabled() or not is_japanese() then return 0 end
    if type(gettext.translation) ~= "table" then return 0 end
    local added = 0
    for msgid, ja in pairs(TRANSLATIONS) do
        if gettext.translation[msgid] == nil then
            gettext.translation[msgid] = ja
            added = added + 1
        end
    end
    for msgid, ja in pairs(PLURAL_TRANSLATIONS) do
        if gettext.translation[msgid] == nil then
            gettext.translation[msgid] = { [0] = ja }
            added = added + 1
        end
    end
    if type(gettext.context) == "table" then
        for ctxt, tbl in pairs(CONTEXT_TRANSLATIONS) do
            if type(gettext.context[ctxt]) ~= "table" then
                gettext.context[ctxt] = {}
            end
            for msgid, ja in pairs(tbl) do
                if gettext.context[ctxt][msgid] == nil then
                    gettext.context[ctxt][msgid] = ja
                    added = added + 1
                end
            end
        end
    end
    local ok, patched = pcall(patch_collate_labels)
    if ok and type(patched) == "number" then added = added + patched end
    local ok2, wrapped = pcall(patch_book_status_string)
    if ok2 and type(wrapped) == "number" then added = added + wrapped end
    return added
end

-- 言語切り替えで翻訳テーブルが作り直されたら再適用する
if type(gettext.changeLang) == "function" and not gettext._jatranslation_wrapped then
    gettext._jatranslation_wrapped = true
    local orig_change_lang = gettext.changeLang
    gettext.changeLang = function(...)
        local result = orig_change_lang(...)
        local ok, err = pcall(apply_translations)
        if not ok then logger.warn("JaTranslation: apply failed:", err) end
        return result
    end
end

-- プラグイン読み込み時点で適用する (メニュー構築より前に効かせるため)
do
    local ok, added_or_err = pcall(apply_translations)
    if ok then
        logger.info("JaTranslation: added", added_or_err, "translations")
    else
        logger.warn("JaTranslation: apply failed:", added_or_err)
    end
end

local JaTranslation = WidgetContainer:extend{
    name = "jatranslation",
    is_doc_only = false,
}

function JaTranslation:addToMainMenu(menu_items)
    menu_items.ja_translation = {
        text = "未翻訳部分の日本語化",
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = "未翻訳の文言を日本語で補う",
                checked_func = function() return is_enabled() end,
                callback = function()
                    if G_reader_settings then
                        G_reader_settings:saveSetting(SETTING_ENABLED,
                            not is_enabled())
                    end
                    UIManager:show(InfoMessage:new{
                        text = "設定を変えました。KOReaderを再起動すると反映されます。",
                    })
                end,
            },
            {
                text = "使い方",
                callback = function()
                    UIManager:show(InfoMessage:new{
                        text = "KOReader本体で翻訳されていないメニューや"
                            .. "ダイアログの文言を、日本語で補います。\n\n"
                            .. "表示言語が日本語のときだけ働きます。"
                            .. "本体に既に訳がある文言はそのまま使います。\n\n"
                            .. "オン/オフの切り替えは再起動後に反映されます。",
                    })
                end,
            },
        },
    }
end

function JaTranslation:init()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
        -- 既に構築済みのメニュー (並び順・起動時の画面など) があれば、
        -- 次に開くときに翻訳済みの文言で作り直させる
        if self.ui.menu.tab_item_table and self.ui.menu.teardownMenu then
            pcall(function() self.ui.menu:teardownMenu() end)
        end
    end
    local ok, err = pcall(apply_translations)
    if not ok then logger.warn("JaTranslation: apply failed:", err) end
end

-- テスト用に公開しておく (動作には影響しない)
JaTranslation._internals = {
    translations = TRANSLATIONS,
    plural_translations = PLURAL_TRANSLATIONS,
    context_translations = CONTEXT_TRANSLATIONS,
    apply_translations = apply_translations,
    is_japanese = is_japanese,
    is_enabled = is_enabled,
    patch_collate_labels = patch_collate_labels,
    collate_labels = COLLATE_LABELS,
    patch_book_status_string = patch_book_status_string,
    status_labels = STATUS_LABELS,
}

return JaTranslation

