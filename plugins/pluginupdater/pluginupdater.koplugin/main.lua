--[[--
自作KOReaderプラグイン限定の更新プラグイン

ここで作った自作プラグインだけを対象に、更新を確認して
最新版へ更新する。対象は下の ALLOWLIST に固定されており、
マニフェストにそれ以外のプラグインが載っていても無視する。

更新元は3種類から選べる。未設定の場合は、GitHub公開リポジトリ
  en668/koreader-plugins の manifest.json をURL方式で使うため、
  URLを設定しなくてもそのまま更新を確認できる。保存済みの設定が
  ある場合はそちらを優先し、設定画面から変更や既定へのリセットも
  できる:
  A. Google Drive (API): プラグイン自体がGoogle Drive APIへ
     接続し、指定フォルダの manifest.json と各zipを取得する。
     フォルダは「リンクを知っている全員」に共有し、ユーザーが
     Google Cloudで取得したAPIキーで読む (公開フォルダの
     一覧取得にAPIキーが使えることは公式ドキュメントにある)。
     OAuthは、クライアントID/シークレットの埋め込み、同意画面、
     トークン保存・更新が必要で重いため採用していない。
  B. ローカルフォルダ: DriveSync等で端末へ同期したフォルダから
     読む。ネットワーク不要で確実。
  C. URL: GitHub等に置いた manifest.json のURLから取得する。
     Google Driveの共有リンクも直接ダウンロードURLへ変換して
     試みるが、非公式の仕様のため安定性は保証されない。

仕組み:
  1. 設定した更新元からマニフェスト (manifest.json) を取得する。
  2. 各プラグインの現在バージョン (_meta.lua の version) と
     マニフェストの最新バージョンを比較して一覧表示する。
  3. 選んだプラグインのzipをダウンロードし、sha256が
     マニフェストにあれば照合する。
  4. 一時フォルダへ展開して中身 (main.lua / _meta.lua、
     名前とバージョン) を検証してから、現在のフォルダを
     バックアップへ退避し、新しいフォルダと入れ替える。
     失敗したらバックアップへ戻す。
  5. 更新後はKOReaderの再起動を案内する (再起動するまで
     旧コードが動き続けるため)。

起動時の自動確認 (既定オン、1日1回):
  KOReader起動の少し後 (5秒後) に、画面表示なしで更新を確認し、
  導入済みプラグインに更新がある場合だけ「N件の更新があります。
  まとめて更新しますか？」と尋ねる。更新が無い場合と、オフライン
  等で確認に失敗した場合は何も表示しない (失敗時は1時間後に再試行
  できるよう記録する)。確認間隔は毎起動 / 1日1回 / 1週間1回から
  選べ、自動確認自体をオフにもできる。未導入プラグインは自動確認
  では対象にせず、手動の「更新を確認する」でのみ導入できる。

ダウンロードはKOReader同梱のLuaSocket (socket.http / ssl.https)、
zip展開はKOReader本体の ffi/archiver (libarchive、2025.08以降。
それ以前は Device:unpackArchive) を使う。どちらも公式の
辞書ダウンロードやReadest公式プラグインの自己更新で使われている
経路と同じである。

マニフェスト形式 (manifest.json):
  {
    "manifest_version": 1,
    "plugins": [
      {
        "name": "booksearch",
        "fullname": "著者・題名で本を探す",
        "version": "1.8.0",
        "zip_url": "booksearch.koplugin.zip",
        "sha256": "<zipのsha256 (任意だが推奨)>",
        "notes": "変更点 (任意)"
      }
    ]
  }
zip_url は相対指定でもよい (manifest.json とzipを同じ
フォルダに置く運用を想定)。ローカルフォルダ方式では
フォルダ内の相対パスとして解決する。Google Drive直接リンク
方式では相対指定が使えないため、各zipの直接ダウンロードURLを
zip_url に書く必要がある。

注意: 更新元URLは信頼の起点になる。そこに置かれたzipは
KOReaderの中でコードとして実行されるため、自分で管理する
場所 (自分のGitHubリポジトリや自分のサーバー等) のURLだけを
設定すること。

@module koplugin.PluginUpdater
--]]--

-- 読み込み時のrequireが1つでも失敗すると、PluginLoaderはこの
-- プラグインを有効一覧にも無効一覧にも入れず、プラグイン管理からも
-- 消えてしまう (booksearchで実際に起きた)。そのため読み込み時は
-- すべてpcallで守り、失敗したモジュールはダミーに差し替えて、
-- 少なくともプラグインとして表示・登録される状態を保証する。
local function stub_module()
    local stub = {}
    function stub:extend(o)
        o = o or {}
        setmetatable(o, { __index = self })
        return o
    end
    function stub:new(o)
        o = o or {}
        setmetatable(o, { __index = self })
        return o
    end
    setmetatable(stub, {
        __index = function() return function() return 0 end end,
        __call = function(_, o) return stub:new(o) end,
    })
    return stub
end

local load_errors = {}
local essential_errors = {}
local function safe_require(name, essential)
    local ok, mod = pcall(require, name)
    if ok and mod ~= nil then return mod end
    load_errors[#load_errors + 1] = name
    if essential then
        essential_errors[#essential_errors + 1] = name
    end
    return stub_module()
end

local logger = safe_require("logger")
if type(logger.warn) ~= "function" then
    logger = { warn = function() end, info = function() end,
        dbg = function() end, err = function() end }
end
local ConfirmBox = safe_require("ui/widget/confirmbox", true)
local DataStorage = safe_require("datastorage", true)
local InfoMessage = safe_require("ui/widget/infomessage", true)
local InputDialog = safe_require("ui/widget/inputdialog", true)
local ok_input, InputContainer = pcall(require, "ui/widget/container/inputcontainer")
if not ok_input then InputContainer = nil end
local Menu = safe_require("ui/widget/menu", true)
-- device は frontend/device.lua なので require("device")。
local Device = safe_require("device", true)
local Screen = (type(Device) == "table" and type(Device.screen) == "table")
    and Device.screen or stub_module()
local ok_progressbar, ProgressbarDialog = pcall(require, "ui/widget/progressbardialog")
if not ok_progressbar then ProgressbarDialog = nil end
local UIManager = safe_require("ui/uimanager", true)
local WidgetContainer = safe_require("ui/widget/container/widgetcontainer", true)
local ffiutil = safe_require("ffi/util", true)
local lfs = safe_require("libs/libkoreader-lfs", true)
if #load_errors > 0 then
    logger.warn("PluginUpdater: modules failed to load:",
        table.concat(load_errors, ", "))
end

local PluginUpdater = WidgetContainer:extend{
    name = "pluginupdater",
    is_doc_only = false,
}

-- 更新対象はここで作った自作プラグインだけに固定する。
-- マニフェスト側で対象を増やすことはできない。
local ALLOWLIST = {
    { name = "unifysettings", fullname = "書籍設定を既定に一括で揃える" },
    { name = "readestbulksync", fullname = "Readest進捗・履歴一括同期" },
    { name = "fixepubdates", fullname = "EPUBの異常な日時を修正" },
    { name = "booksearch", fullname = "著者・題名で本を探す" },
    { name = "localbackup", fullname = "ローカルバックアップ" },
    { name = "dictselect", fullname = "辞書の選択範囲調整" },
    { name = "pluginupdater", fullname = "自作プラグインの更新" },
}
local ALLOW_BY_NAME = {}
for _, entry in ipairs(ALLOWLIST) do
    ALLOW_BY_NAME[entry.name] = entry
end

local SETTING_MANIFEST_URL = "pluginupdater_manifest_url"
local SETTING_SOURCE_TYPE = "pluginupdater_source_type" -- "drive" / "url" / "folder"
local SETTING_SOURCE_FOLDER = "pluginupdater_source_folder"
local SETTING_DRIVE_FOLDER_ID = "pluginupdater_drive_folder_id"
local SETTING_DRIVE_API_KEY = "pluginupdater_drive_api_key"
local SETTING_AUTO_CHECK = "pluginupdater_auto_check_on_startup"
local SETTING_AUTO_CHECK_INTERVAL = "pluginupdater_auto_check_interval"
local SETTING_LAST_AUTO_CHECK = "pluginupdater_last_auto_check"

-- 起動時の自動確認。既定はオンで、間隔は1日1回。
-- 未保存 (nil) の場合は既定値として扱う。
local DEFAULT_AUTO_CHECK_ENABLED = true
local DEFAULT_AUTO_CHECK_INTERVAL = "daily"
local AUTO_CHECK_INTERVALS = {
    startup = 0,        -- 起動のたび
    daily = 86400,      -- 1日1回
    weekly = 604800,    -- 1週間1回
}
local AUTO_CHECK_DELAY_SECONDS = 5
-- 自動確認に失敗したら、次回起動時にこの秒数だけ空けて再試行する
-- (オフラインのたびに確認を繰り返して起動を重くしないため)。
local AUTO_CHECK_RETRY_SECONDS = 3600

-- ファイルマネージャと読書画面の両方でinitが呼ばれても、
-- 自動確認は1回の起動で1度だけにするための共有状態。
local auto_check_state = { scheduled = false, done = false }

-- 未設定時の既定の更新元。ユーザーが設定を保存している場合は
-- 保存済み設定を優先する。
local DEFAULT_SOURCE_TYPE = "url"
local DEFAULT_MANIFEST_URL =
    "https://raw.githubusercontent.com/en668/koreader-plugins/main/manifest.json"

local function defer(fn)
    if UIManager.nextTick then
        local ok = pcall(UIManager.nextTick, UIManager, fn)
        if ok then return end
    end
    fn()
end

local function showInfo(text, timeout)
    UIManager:show(InfoMessage:new{
        text = text,
        timeout = timeout or 4,
    })
end

-- 入口はツール配下。順序テーブルへの差し込みは、ユーザー設定で
-- 順序が置き換えられていても消えないよう、メニュー構築のたびに
-- 入れ直す (booksearch v1.1.0 と同じ対策)。
do
    local function insert_into_tools(order)
        if type(order) ~= "table" or type(order.tools) ~= "table" then return end
        for _, key in ipairs(order.tools) do
            if key == "plugin_updater" then return end
        end
        table.insert(order.tools, "plugin_updater")
    end
    local ok_r, reader_order = pcall(require, "ui/elements/reader_menu_order")
    if ok_r then insert_into_tools(reader_order) end
    local ok_f, fm_order = pcall(require, "ui/elements/filemanager_menu_order")
    if ok_f then insert_into_tools(fm_order) end
    local ok_s, MenuSorter = pcall(require, "ui/menusorter")
    if ok_s and type(MenuSorter) == "table"
            and type(MenuSorter.sort) == "function"
            and not MenuSorter._pluginupdater_patched then
        MenuSorter._pluginupdater_patched = true
        local orig_sort = MenuSorter.sort
        MenuSorter.sort = function(sorter, menu_items, order)
            pcall(insert_into_tools, order)
            return orig_sort(sorter, menu_items, order)
        end
    end
end

----------------------------------------------------------------------
-- 純粋関数 (バージョン比較・マニフェスト検証・URL解決・sha256)
----------------------------------------------------------------------

-- "1.8.0" / "v1.8" 等を数値の並びに変換する。読めなければ nil。
local function parse_version(version)
    if type(version) ~= "string" then return nil end
    local body = version:match("^%s*[vV]?([%d%.]+)%s*$")
    if not body then return nil end
    local parts = {}
    for num in body:gmatch("%d+") do
        parts[#parts + 1] = tonumber(num)
    end
    if #parts == 0 then return nil end
    return parts
end

-- a < b なら -1、a == b なら 0、a > b なら 1。読めない場合は nil。
local function compare_versions(a, b)
    local pa, pb = parse_version(a), parse_version(b)
    if not pa or not pb then return nil end
    local n = math.max(#pa, #pb)
    for i = 1, n do
        local va, vb = pa[i] or 0, pb[i] or 0
        if va ~= vb then return va < vb and -1 or 1 end
    end
    return 0
end

-- 現在版と最新版から更新要否を判定する。
-- 戻り値: "update" / "latest" / "unknown" (現在版不明) /
--         "not_installed" (未導入)
local function decide_update(installed_version, latest_version, installed)
    if not installed then return "not_installed" end
    local cmp = compare_versions(installed_version, latest_version)
    if cmp == nil then return "unknown" end
    if cmp < 0 then return "update" end
    return "latest"
end

-- 起動時の自動確認を実行してよいか判定する。
-- enabled: オン/オフ、interval: "startup"/"daily"/"weekly"、
-- last_check: 前回確認した時刻 (epoch秒、未確認なら nil)、
-- now: 現在時刻 (epoch秒)。
local function should_auto_check(enabled, interval, last_check, now)
    if not enabled then return false end
    local seconds = AUTO_CHECK_INTERVALS[interval]
    if seconds == nil then
        seconds = AUTO_CHECK_INTERVALS[DEFAULT_AUTO_CHECK_INTERVAL]
    end
    if seconds == 0 then return true end
    if type(last_check) ~= "number" or type(now) ~= "number" then
        return true
    end
    -- 時計が巻き戻った場合は確認し直す (確認後に記録が更新される)
    if last_check > now then return true end
    return now - last_check >= seconds
end

-- 自動確認に失敗したときに記録する「前回確認時刻」。
-- 次回起動時、AUTO_CHECK_RETRY_SECONDS 後から再試行できるようにする。
local function auto_check_retry_timestamp(interval, now)
    local seconds = AUTO_CHECK_INTERVALS[interval]
    if seconds == nil then
        seconds = AUTO_CHECK_INTERVALS[DEFAULT_AUTO_CHECK_INTERVAL]
    end
    if seconds <= AUTO_CHECK_RETRY_SECONDS then return now end
    return now - seconds + AUTO_CHECK_RETRY_SECONDS
end

-- マニフェスト (デコード済みテーブル) を検証し、対象プラグインの
-- 一覧を返す。対象外・形式不正の項目は読み飛ばす。
-- 戻り値: entries (name -> entry), error_message
local function validate_manifest(data)
    if type(data) ~= "table" then
        return nil, "マニフェストの形式が正しくありません。"
    end
    if type(data.plugins) ~= "table" then
        return nil, "マニフェストに plugins がありません。"
    end
    local entries = {}
    for _, item in ipairs(data.plugins) do
        if type(item) == "table"
                and type(item.name) == "string"
                and ALLOW_BY_NAME[item.name]
                and parse_version(item.version)
                and type(item.zip_url) == "string"
                and item.zip_url ~= "" then
            entries[item.name] = {
                name = item.name,
                fullname = type(item.fullname) == "string"
                    and item.fullname ~= "" and item.fullname
                    or ALLOW_BY_NAME[item.name].fullname,
                version = item.version,
                zip_url = item.zip_url,
                sha256 = type(item.sha256) == "string"
                    and item.sha256:lower():match("^[0-9a-f]+$")
                    and #item.sha256 == 64 and item.sha256:lower() or nil,
                notes = type(item.notes) == "string" and item.notes or nil,
            }
        end
    end
    if not next(entries) then
        return nil, "マニフェストに対象プラグインの情報がありません。"
    end
    return entries, nil
end

-- 相対URLを基準URLから解決する (manifest.json と同じ場所に
-- zipを置く運用のため)。絶対URLはそのまま返す。
local function resolve_url(base_url, url)
    if type(url) ~= "string" then return nil end
    if url:match("^https?://") then return url end
    if type(base_url) ~= "string" then return url end
    if url:sub(1, 2) == "//" then
        local scheme = base_url:match("^(https?)://")
        return (scheme or "https") .. ":" .. url
    end
    if url:sub(1, 1) == "/" then
        local origin = base_url:match("^(https?://[^/]+)")
        return origin and (origin .. url) or url
    end
    local dir = base_url:match("^(.*/)")
    if not dir then return url end
    -- ./ と ../ を単純に処理する
    local rest = url
    while true do
        if rest:sub(1, 2) == "./" then
            rest = rest:sub(3)
        elseif rest:sub(1, 3) == "../" then
            rest = rest:sub(4)
            dir = dir:match("^(.*/)[^/]+/$") or dir
        else
            break
        end
    end
    return dir .. rest
end

-- Google Driveの共有リンクを直接ダウンロードURLへ変換する。
-- Driveの直接ダウンロードはGoogle公式APIではなく、仕様変更で
-- 動かなくなる可能性がある。ウイルススキャン警告ページが
-- 返る場合に備え confirm=t を付ける (小さいファイルでは
-- 通常そのままダウンロードできる)。
-- 変換できなければ元のURLをそのまま返す。
local function normalize_drive_url(url)
    if type(url) ~= "string" then return url end
    local id = url:match("^https://drive%.google%.com/file/d/([%w%-%_]+)")
        or url:match("^https://drive%.google%.com/open%?id=([%w%-%_]+)")
        or url:match("^https://drive%.google%.com/uc%?[^#]*[?&]id=([%w%-%_]+)")
        or url:match("^https://drive%.usercontent%.google%.com/download%?[^#]*[?&]id=([%w%-%_]+)")
    if not id then
        -- uc?id=... のように id が先頭パラメータの場合
        id = url:match("^https://drive%.google%.com/uc%?id=([%w%-%_]+)")
            or url:match("^https://drive%.usercontent%.google%.com/download%?id=([%w%-%_]+)")
    end
    if not id then return url end
    local resourcekey = url:match("[?&]resourcekey=([%w%-%_]+)")
    local direct = "https://drive.usercontent.google.com/download?id="
        .. id .. "&export=download&confirm=t"
    if resourcekey then
        direct = direct .. "&resourcekey=" .. resourcekey
    end
    return direct
end

local function is_drive_url(url)
    return type(url) == "string"
        and (url:match("^https://drive%.google%.com/") ~= nil
            or url:match("^https://drive%.usercontent%.google%.com/") ~= nil)
end

-- 取得した中身がHTMLページらしいか (Driveの警告/ログイン/
-- プレビューページを掴んだ場合の検出用)。
local function looks_like_html(data)
    if type(data) ~= "string" then return false end
    local head = data:sub(1, 512):lower()
    return head:match("^%s*<!doctype") ~= nil
        or head:match("^%s*<html") ~= nil
end

-- ローカルフォルダ方式で、zip_url (相対パス) をフォルダ内の
-- 実パスへ解決する。絶対パス・親参照・URLは拒否する
-- (URLの場合は nil, "url" を返し、呼び出し側でダウンロードする)。
local function resolve_local_path(base_folder, zip_url)
    if type(base_folder) ~= "string" or base_folder == ""
            or type(zip_url) ~= "string" or zip_url == "" then
        return nil
    end
    if zip_url:match("^https?://") then
        return nil, "url"
    end
    local rel = zip_url:gsub("\\", "/"):gsub("^%./", "")
    if rel:sub(1, 1) == "/" or rel:match("^%a:") then
        return nil
    end
    local parts = {}
    for part in rel:gmatch("[^/]+") do
        if part == ".." then
            return nil
        elseif part ~= "." then
            parts[#parts + 1] = part
        end
    end
    if #parts == 0 then return nil end
    local base = base_folder:gsub("/+$", "")
    return base .. "/" .. table.concat(parts, "/")
end

----------------------------------------------------------------------
-- Google Drive API (公開フォルダ + APIキー)
-- 公式仕様: files.list の q に "'<フォルダID>' in parents and
-- trashed = false" を指定すると公開フォルダの中身をAPIキーで
-- 一覧できる。ダウンロードは files.get に alt=media を付ける。
----------------------------------------------------------------------

local function url_encode(text)
    return (tostring(text):gsub("([^%w%-%._~])", function(c)
        return string.format("%%%02X", c:byte())
    end))
end

-- エラー表示等でAPIキーを漏らさないための伏せ字化。
local function sanitize_url(url)
    if type(url) ~= "string" then return tostring(url) end
    return (url:gsub("([?&]key=)[^&]+", "%1***"))
end

-- フォルダIDそのもの、またはフォルダURLからIDを取り出す。
local function parse_drive_folder_id(input)
    if type(input) ~= "string" then return nil end
    local text = input:match("^%s*(.-)%s*$")
    if not text or text == "" then return nil end
    local id = text:match("/folders/([%w%-%_]+)")
        or text:match("[?&]id=([%w%-%_]+)")
    if id then return id end
    if text:match("^[%w%-%_]+$") and #text >= 10 then
        return text
    end
    return nil
end

local function build_drive_list_url(folder_id, api_key, page_token)
    local q = "'" .. folder_id .. "' in parents and trashed = false"
    local url = "https://www.googleapis.com/drive/v3/files"
        .. "?q=" .. url_encode(q)
        .. "&fields=" .. url_encode(
            "nextPageToken,files(id,name,mimeType,modifiedTime,size)")
        .. "&pageSize=100"
        .. "&supportsAllDrives=true&includeItemsFromAllDrives=true"
        .. "&key=" .. url_encode(api_key)
    if page_token and page_token ~= "" then
        url = url .. "&pageToken=" .. url_encode(page_token)
    end
    return url
end

local function build_drive_download_url(file_id, api_key)
    return "https://www.googleapis.com/drive/v3/files/"
        .. url_encode(file_id)
        .. "?alt=media&supportsAllDrives=true&key="
        .. url_encode(api_key)
end

-- files.list のレスポンス (デコード済み) を名前 -> ファイル情報の
-- 表にする。同名が複数あれば更新日時が新しい方を採用する。
local function index_drive_files(data)
    if type(data) ~= "table" or type(data.files) ~= "table" then
        return nil
    end
    local map = {}
    for _, file in ipairs(data.files) do
        if type(file) == "table"
                and type(file.id) == "string" and file.id ~= ""
                and type(file.name) == "string" and file.name ~= ""
                and file.mimeType ~= "application/vnd.google-apps.folder" then
            local existing = map[file.name]
            if not existing
                    or tostring(file.modifiedTime or "")
                        > tostring(existing.modifiedTime or "") then
                map[file.name] = file
            end
        end
    end
    return map
end

-- Drive APIのエラーレスポンス (JSON文字列) から説明を取り出す。
local function parse_drive_api_error(text)
    if type(text) ~= "string" then return nil end
    local message = text:match('"message"%s*:%s*"([^"]+)"')
    local status = text:match('"status"%s*:%s*"([^"]+)"')
    if message then
        return status and (message .. " (" .. status .. ")") or message
    end
    return nil
end

-- SHA-256 (純Lua実装)。KOReaderのLuaJITには bit ライブラリが
-- あるので通常はそれを使い、無い環境では算術演算で代用する。
-- zipは数十KB程度なので速度は問題にならない。
local sha256_hex
do
    local ok_bit, bit = pcall(require, "bit")
    local band, bor, bxor, bnot, rshift, lshift
    if ok_bit and type(bit) == "table" and bit.band then
        local function u32(x)
            x = x % 4294967296
            return x
        end
        band = function(a, b) return u32(bit.band(a, b)) end
        bor = function(a, b) return u32(bit.bor(a, b)) end
        bxor = function(a, b) return u32(bit.bxor(a, b)) end
        bnot = function(a) return u32(bit.bnot(a)) end
        rshift = function(a, n) return u32(bit.rshift(a, n)) end
        lshift = function(a, n) return u32(bit.lshift(a, n)) end
    else
        local function bitop(a, b, fn)
            local result, place = 0, 1
            for _ = 1, 32 do
                local abit, bbit = a % 2, b % 2
                if fn(abit, bbit) then result = result + place end
                a = (a - abit) / 2
                b = (b - bbit) / 2
                place = place * 2
            end
            return result
        end
        band = function(a, b)
            return bitop(a, b, function(x, y) return x == 1 and y == 1 end)
        end
        bor = function(a, b)
            return bitop(a, b, function(x, y) return x == 1 or y == 1 end)
        end
        bxor = function(a, b)
            return bitop(a, b, function(x, y) return x ~= y end)
        end
        bnot = function(a) return 4294967295 - a end
        rshift = function(a, n) return math.floor(a / 2 ^ n) end
        lshift = function(a, n) return (a * 2 ^ n) % 4294967296 end
    end
    local function rotr(a, n)
        return bor(rshift(a, n), lshift(a, 32 - n))
    end
    local K = {
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
        0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
        0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
        0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
        0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    }
    sha256_hex = function(message)
        local h = {
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
        }
        local len = #message
        local padded = message .. "\128"
        local pad_len = (56 - (len + 1) % 64) % 64
        padded = padded .. string.rep("\0", pad_len)
        local bit_len = len * 8
        local len_bytes = {}
        for i = 8, 1, -1 do
            len_bytes[i] = string.char(bit_len % 256)
            bit_len = math.floor(bit_len / 256)
        end
        padded = padded .. table.concat(len_bytes)
        local w = {}
        for block = 1, #padded, 64 do
            for i = 0, 15 do
                local p = block + i * 4
                local a, b, c, d = padded:byte(p, p + 3)
                w[i + 1] = ((a * 256 + b) * 256 + c) * 256 + d
            end
            for i = 17, 64 do
                local x, y = w[i - 15], w[i - 2]
                local s0 = bxor(bxor(rotr(x, 7), rotr(x, 18)), rshift(x, 3))
                local s1 = bxor(bxor(rotr(y, 17), rotr(y, 19)), rshift(y, 10))
                w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % 4294967296
            end
            local a, b, c, d, e, f, g, hh =
                h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8]
            for i = 1, 64 do
                local s1 = bxor(bxor(rotr(e, 6), rotr(e, 11)), rotr(e, 25))
                local ch = bxor(band(e, f), band(bnot(e), g))
                local temp1 = (hh + s1 + ch + K[i] + w[i]) % 4294967296
                local s0 = bxor(bxor(rotr(a, 2), rotr(a, 13)), rotr(a, 22))
                local maj = bxor(bxor(band(a, b), band(a, c)), band(b, c))
                local temp2 = (s0 + maj) % 4294967296
                hh, g, f, e, d, c, b, a =
                    g, f, e, (d + temp1) % 4294967296,
                    c, b, a, (temp1 + temp2) % 4294967296
            end
            h[1] = (h[1] + a) % 4294967296
            h[2] = (h[2] + b) % 4294967296
            h[3] = (h[3] + c) % 4294967296
            h[4] = (h[4] + d) % 4294967296
            h[5] = (h[5] + e) % 4294967296
            h[6] = (h[6] + f) % 4294967296
            h[7] = (h[7] + g) % 4294967296
            h[8] = (h[8] + hh) % 4294967296
        end
        local out = {}
        for i = 1, 8 do
            out[i] = string.format("%08x", h[i])
        end
        return table.concat(out)
    end
end

----------------------------------------------------------------------
-- ファイル・フォルダ操作
----------------------------------------------------------------------

local function is_dir(path)
    if not path then return false end
    local attr = lfs.attributes(path)
    return attr ~= nil and attr.mode == "directory"
end

local function is_file(path)
    if not path then return false end
    local attr = lfs.attributes(path)
    return attr ~= nil and attr.mode == "file"
end

local function ensure_dir(path)
    if is_dir(path) then return true end
    local parent = path:match("^(.*)/[^/]+$")
    if parent and parent ~= "" and not is_dir(parent) then
        if not ensure_dir(parent) then return false end
    end
    local ok = lfs.mkdir(path)
    return ok ~= nil or is_dir(path)
end

local function remove_tree(path)
    local attr = lfs.attributes(path)
    if not attr then return true end
    if attr.mode ~= "directory" then
        return os.remove(path) ~= nil
    end
    local ok, iter, dir_obj = pcall(lfs.dir, path)
    if ok and iter then
        for entry in iter, dir_obj do
            if entry ~= "." and entry ~= ".." then
                remove_tree(path .. "/" .. entry)
            end
        end
    end
    return lfs.rmdir(path) ~= nil
end

local function copy_tree(src, dest)
    local attr = lfs.attributes(src)
    if not attr then return false end
    if attr.mode ~= "directory" then
        local fin = io.open(src, "rb")
        if not fin then return false end
        local data = fin:read("*a")
        fin:close()
        local fout = io.open(dest, "wb")
        if not fout then return false end
        fout:write(data or "")
        fout:close()
        return true
    end
    if not ensure_dir(dest) then return false end
    local ok, iter, dir_obj = pcall(lfs.dir, src)
    if not ok or not iter then return false end
    for entry in iter, dir_obj do
        if entry ~= "." and entry ~= ".." then
            if not copy_tree(src .. "/" .. entry, dest .. "/" .. entry) then
                return false
            end
        end
    end
    return true
end

-- フォルダを移動する。同一ファイルシステムなら rename、
-- 駄目ならコピーしてから消す。
local function move_tree(src, dest)
    if os.rename(src, dest) then return true end
    if copy_tree(src, dest) then
        remove_tree(src)
        return is_dir(dest)
    end
    return false
end

local function read_file(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local data = file:read("*a")
    file:close()
    return data
end

-- _meta.lua は実行せず、文字列として version / name を読む。
local function read_meta_field(meta_path, field)
    local content = read_file(meta_path)
    if not content then return nil end
    return content:match(field .. "%s*=%s*\"([^\"]+)\"")
        or content:match(field .. "%s*=%s*'([^']+)'")
end

function PluginUpdater:dataDir()
    local ok, dir = pcall(function() return DataStorage:getDataDir() end)
    if ok and type(dir) == "string" and dir ~= "" then
        return (dir:gsub("/+$", ""))
    end
    return nil
end

function PluginUpdater:pluginsDir()
    local data_dir = self:dataDir()
    return data_dir and (data_dir .. "/plugins") or nil
end

function PluginUpdater:pluginDir(name)
    local plugins_dir = self:pluginsDir()
    return plugins_dir and (plugins_dir .. "/" .. name .. ".koplugin") or nil
end

function PluginUpdater:cacheDir()
    local data_dir = self:dataDir()
    return data_dir and (data_dir .. "/cache/pluginupdater") or nil
end

function PluginUpdater:backupDir()
    local plugins_dir = self:pluginsDir()
    return plugins_dir and (plugins_dir .. "/.pluginupdater-backup") or nil
end

function PluginUpdater:installedVersion(name)
    local dir = self:pluginDir(name)
    if not dir or not is_dir(dir) then return nil, false end
    return read_meta_field(dir .. "/_meta.lua", "version"), true
end

-- バックアップ一覧 (新しい順)。フォルダ名は
-- <name>.koplugin.bak-<yyyymmddhhmmss> 形式。
function PluginUpdater:listBackups(name)
    local backup_dir = self:backupDir()
    local backups = {}
    if not backup_dir or not is_dir(backup_dir) then return backups end
    local prefix = name .. ".koplugin.bak-"
    local ok, iter, dir_obj = pcall(lfs.dir, backup_dir)
    if ok and iter then
        for entry in iter, dir_obj do
            if entry:sub(1, #prefix) == prefix
                    and is_dir(backup_dir .. "/" .. entry) then
                backups[#backups + 1] = entry
            end
        end
    end
    table.sort(backups, function(a, b) return a > b end)
    return backups
end

function PluginUpdater:pruneBackups(name, keep)
    local backup_dir = self:backupDir()
    if not backup_dir then return end
    local backups = self:listBackups(name)
    for i = keep + 1, #backups do
        remove_tree(backup_dir .. "/" .. backups[i])
    end
end

----------------------------------------------------------------------
-- ネットワーク (LuaSocket)。同期処理なのでUIは止まる。
-- 呼び出し側でモーダル表示＋deferしてから実行する。
----------------------------------------------------------------------

local function http_modules()
    local ok_http, http = pcall(require, "socket.http")
    local ok_https, https = pcall(require, "ssl.https")
    local ok_ltn12, ltn12 = pcall(require, "ltn12")
    local ok_socketutil, socketutil = pcall(require, "socketutil")
    if not ok_ltn12 then return nil end
    return {
        http = ok_http and http or nil,
        https = ok_https and https or nil,
        ltn12 = ltn12,
        socketutil = ok_socketutil and socketutil or nil,
    }
end

-- URLを取得する。dest_path があればファイルへ、無ければ文字列で返す。
-- リダイレクト (GitHub Releases等) は最大5回まで手動で追う。
-- opts.block_timeout / opts.total_timeout でタイムアウトを短くできる
-- (起動時の自動確認で、オフライン時に画面を長く止めないため)。
-- 戻り値: data_or_true, error_message
local function fetch_url(url, dest_path, opts)
    local mods = http_modules()
    if not mods then
        return nil, "通信用モジュール (ltn12) が読み込めません。"
    end
    local current = url
    for _ = 1, 6 do
        local scheme = current:match("^(https?)://")
        if not scheme then
            return nil, "URLの形式が正しくありません: " .. sanitize_url(current)
        end
        local client = scheme == "https" and mods.https or mods.http
        if not client then
            return nil, scheme .. " 通信用モジュールが読み込めません。"
        end
        if mods.socketutil and mods.socketutil.set_timeout then
            local block_timeout = (opts and opts.block_timeout)
                or mods.socketutil.FILE_BLOCK_TIMEOUT or 15
            local total_timeout = (opts and opts.total_timeout) or 120
            pcall(mods.socketutil.set_timeout, mods.socketutil,
                block_timeout, total_timeout)
        end
        local chunks = {}
        local file, sink
        if dest_path then
            file = io.open(dest_path, "wb")
            if not file then
                return nil, "保存先ファイルを開けません: " .. dest_path
            end
            sink = mods.ltn12.sink.file(file)
        else
            sink = mods.ltn12.sink.table(chunks)
        end
        local ok, _, code, headers = pcall(client.request, {
            url = current,
            method = "GET",
            headers = { ["User-Agent"] = "KOReader-PluginUpdater/1.2" },
            sink = sink,
            redirect = false,
        })
        if mods.socketutil and mods.socketutil.reset_timeout then
            pcall(mods.socketutil.reset_timeout, mods.socketutil)
        end
        if not ok then
            if file then pcall(function() file:close() end) end
            return nil, "通信に失敗しました: " .. tostring(code)
        end
        code = tonumber(code)
        if code and code >= 300 and code < 400
                and type(headers) == "table" and headers.location then
            current = resolve_url(current, headers.location)
        elseif code == 200 then
            if dest_path then return true end
            return table.concat(chunks)
        else
            -- Drive API等のエラー本文 (JSON) があれば説明に含める
            local body
            if dest_path then
                body = read_file(dest_path)
                os.remove(dest_path)
            else
                body = table.concat(chunks)
            end
            local detail = parse_drive_api_error(body)
            if not detail and body and body ~= ""
                    and not looks_like_html(body) then
                detail = body:sub(1, 300)
            end
            return nil, "取得に失敗しました (HTTP "
                .. tostring(code) .. "): " .. sanitize_url(current)
                .. (detail and ("\n" .. detail) or "")
        end
    end
    return nil, "リダイレクトが多すぎます: " .. sanitize_url(url)
end

local function decode_json(text)
    local ok, rapidjson = pcall(require, "rapidjson")
    if ok and rapidjson and rapidjson.decode then
        local ok_decode, data = pcall(rapidjson.decode, text)
        if ok_decode then return data end
        return nil, "JSONの解析に失敗しました: " .. tostring(data)
    end
    local ok_dk, dkjson = pcall(require, "dkjson")
    if ok_dk and dkjson and dkjson.decode then
        local data, _, err = dkjson.decode(text)
        if data then return data end
        return nil, "JSONの解析に失敗しました: " .. tostring(err)
    end
    return nil, "JSON解析用モジュールが読み込めません。"
end

----------------------------------------------------------------------
-- zip展開とインストール
----------------------------------------------------------------------

-- zip内のパスが安全か (絶対パス・親参照・対象フォルダ外でないか)。
local function safe_entry_relpath(entry_path, plugin_name)
    if type(entry_path) ~= "string" or entry_path == "" then return nil end
    local path = entry_path:gsub("\\", "/")
    if path:sub(1, 1) == "/" or path:match("^%a:") then return nil end
    for part in path:gmatch("[^/]+") do
        if part == ".." then return nil end
    end
    local prefix = plugin_name .. ".koplugin/"
    if path:sub(1, #prefix) == prefix then
        return path
    end
    -- フォルダなしで main.lua / _meta.lua が入っているzipも許容する
    if path == "main.lua" or path == "_meta.lua" then
        return prefix .. path
    end
    return nil
end

-- zipを staging_dir へ展開する。戻り値: true / nil, error
local function extract_zip(zip_path, staging_dir, plugin_name)
    remove_tree(staging_dir)
    if not ensure_dir(staging_dir) then
        return nil, "一時フォルダを作れません: " .. staging_dir
    end
    local ok_arc, Archiver = pcall(require, "ffi/archiver")
    if ok_arc and Archiver and Archiver.Reader then
        local arc = Archiver.Reader:new()
        local opened, open_err = arc:open(zip_path)
        if not opened then
            local err = arc.err or open_err
            pcall(function() arc:close() end)
            return nil, "zipを開けません: " .. tostring(err)
        end
        local extract_err
        for entry in arc:iterate() do
            local rel = safe_entry_relpath(entry.path, plugin_name)
            if not rel then
                extract_err = "zip内に想定外のパスがあります: "
                    .. tostring(entry.path)
                break
            end
            if entry.mode ~= "directory" then
                if entry.mode and entry.mode ~= "file" then
                    extract_err = "zip内に通常ファイル以外が含まれています: "
                        .. tostring(entry.path)
                    break
                end
                local dest = staging_dir .. "/" .. rel
                local parent = dest:match("^(.*)/[^/]+$")
                if parent then ensure_dir(parent) end
                if not arc:extractToPath(entry.path, dest) then
                    extract_err = "展開に失敗しました: "
                        .. tostring(entry.path)
                        .. " (" .. tostring(arc.err) .. ")"
                    break
                end
            end
        end
        pcall(function() arc:close() end)
        if extract_err then return nil, extract_err end
        return true
    end
    -- 古いKOReader (2025.08より前) 向けフォールバック。
    -- この経路ではzip内パスの事前検証ができないため、
    -- 展開後の検証 (main.lua / _meta.lua / 名前 / バージョン) で守る。
    if Device and type(Device.unpackArchive) == "function" then
        local ok, result = pcall(Device.unpackArchive, Device,
            zip_path, staging_dir, false)
        if ok and result then return true end
        return nil, "zipの展開に失敗しました。"
    end
    return nil, "このKOReaderにはzip展開の手段がありません。"
end

-- 展開済みフォルダの中身を検証する。戻り値: true / nil, error
local function validate_staged(staging_dir, entry)
    local dir = staging_dir .. "/" .. entry.name .. ".koplugin"
    if not is_file(dir .. "/main.lua") then
        return nil, "zip内に main.lua がありません。"
    end
    if not is_file(dir .. "/_meta.lua") then
        return nil, "zip内に _meta.lua がありません。"
    end
    local meta_name = read_meta_field(dir .. "/_meta.lua", "name")
    if meta_name and meta_name ~= entry.name then
        return nil, "zip内のプラグイン名が一致しません: "
            .. tostring(meta_name)
    end
    local meta_version = read_meta_field(dir .. "/_meta.lua", "version")
    if meta_version and compare_versions(meta_version, entry.version) ~= 0 then
        return nil, "zip内のバージョン ("
            .. tostring(meta_version)
            .. ") がマニフェスト ("
            .. tostring(entry.version) .. ") と一致しません。"
    end
    return true
end

-- 1件のプラグインを更新する。progress(label) で進捗を通知する。
-- source は { kind = "url", manifest_url = ... } か
-- { kind = "folder", folder = ... }。
-- 戻り値: true / nil, error_message
function PluginUpdater:installUpdate(entry, source, progress)
    if type(source) == "string" then
        source = { kind = "url", manifest_url = source }
    end
    local plugins_dir = self:pluginsDir()
    local cache_dir = self:cacheDir()
    local backup_dir = self:backupDir()
    if not plugins_dir or not cache_dir or not backup_dir then
        return nil, "KOReaderのデータフォルダが取得できません。"
    end
    if not ensure_dir(plugins_dir) or not ensure_dir(cache_dir)
            or not ensure_dir(backup_dir) then
        return nil, "必要なフォルダを作れません。"
    end
    local zip_path = cache_dir .. "/" .. entry.name .. ".koplugin.zip"
    local staging_dir = cache_dir .. "/staging-" .. entry.name
    local target_dir = plugins_dir .. "/" .. entry.name .. ".koplugin"

    local local_zip, local_kind
    if source.kind == "folder" then
        local_zip, local_kind = resolve_local_path(source.folder, entry.zip_url)
    end
    if local_zip then
        progress(entry.fullname .. " を更新元フォルダからコピー中…")
        if not is_file(local_zip) then
            return nil, "更新元フォルダにzipがありません:\n" .. local_zip
                .. "\nDriveSyncの同期が終わっているか確認してください。"
        end
        os.remove(zip_path)
        if not copy_tree(local_zip, zip_path) then
            return nil, "zipをコピーできません: " .. local_zip
        end
    elseif source.kind == "folder" and local_kind ~= "url" then
        return nil, "マニフェストの zip_url が不正です: "
            .. tostring(entry.zip_url)
    else
        local zip_url
        if source.kind == "drive" then
            -- zip_url はフォルダ内のファイル名 (相対指定) を基本とし、
            -- Drive共有リンクや通常URLが書かれていればそれを使う
            if entry.zip_url:match("^https?://") then
                zip_url = entry.zip_url
            else
                local file_name = entry.zip_url:gsub("\\", "/")
                    :match("([^/]+)$") or entry.zip_url
                local file = source.drive_files
                    and source.drive_files[file_name]
                if not file then
                    return nil, "Google Driveのフォルダにzipが"
                        .. "ありません: " .. file_name
                        .. "\nmanifest.json と同じフォルダに"
                        .. "置いてあるか確認してください。"
                end
                zip_url = build_drive_download_url(
                    file.id, source.api_key)
            end
        elseif source.kind == "folder" then
            zip_url = entry.zip_url
        else
            zip_url = resolve_url(source.manifest_url, entry.zip_url)
        end
        zip_url = normalize_drive_url(zip_url)
        progress(entry.fullname .. " をダウンロード中…")
        local fetched, fetch_err = fetch_url(zip_url, zip_path)
        if not fetched then return nil, fetch_err end
        -- Driveの警告/プレビューページ (HTML) を掴んでいないか確認
        local head = read_file(zip_path)
        if head and looks_like_html(head) then
            os.remove(zip_path)
            if is_drive_url(zip_url) then
                return nil, "Google DriveからzipではなくWebページが"
                    .. "返りました。共有設定が「リンクを知っている全員」"
                    .. "になっているか確認してください。\n"
                    .. "安定しない場合は、DriveSyncで同期した"
                    .. "ローカルフォルダ方式をおすすめします。"
            end
            return nil, "zipではなくWebページが返りました: " .. sanitize_url(zip_url)
        end
        if not head or head:sub(1, 2) ~= "PK" then
            os.remove(zip_path)
            return nil, "ダウンロードしたファイルがzipではありません。"
        end
    end

    if entry.sha256 then
        progress(entry.fullname .. " のハッシュを照合中…")
        local data = read_file(zip_path)
        if not data then
            return nil, "ダウンロードしたzipが読めません。"
        end
        local digest = sha256_hex(data)
        if digest ~= entry.sha256 then
            os.remove(zip_path)
            return nil, "sha256が一致しません。更新を中止しました。\n"
                .. "期待値: " .. entry.sha256 .. "\n"
                .. "実際: " .. digest
        end
    end

    progress(entry.fullname .. " を展開・検証中…")
    local extracted, extract_err = extract_zip(zip_path, staging_dir, entry.name)
    if not extracted then return nil, extract_err end
    local valid, valid_err = validate_staged(staging_dir, entry)
    if not valid then
        remove_tree(staging_dir)
        return nil, valid_err
    end

    progress(entry.fullname .. " を入れ替え中…")
    local backup_path
    if is_dir(target_dir) then
        backup_path = backup_dir .. "/" .. entry.name
            .. ".koplugin.bak-" .. os.date("%Y%m%d%H%M%S")
        if is_dir(backup_path) then
            backup_path = backup_path .. "-" .. tostring(os.time() % 1000)
        end
        if not move_tree(target_dir, backup_path) then
            remove_tree(staging_dir)
            return nil, "現在のプラグインをバックアップへ退避できません。"
        end
    end
    local staged_plugin = staging_dir .. "/" .. entry.name .. ".koplugin"
    if not move_tree(staged_plugin, target_dir) then
        -- ロールバック: 部分的に入ったものを消してバックアップを戻す
        remove_tree(target_dir)
        if backup_path and is_dir(backup_path) then
            move_tree(backup_path, target_dir)
        end
        remove_tree(staging_dir)
        return nil, "新しいプラグインを配置できませんでした。"
            .. "元の状態へ戻しました。"
    end
    remove_tree(staging_dir)
    os.remove(zip_path)
    self:pruneBackups(entry.name, 2)
    return true
end

-- バックアップから戻す。現在のフォルダは新しいバックアップとして残す。
function PluginUpdater:restoreBackup(name)
    local plugins_dir = self:pluginsDir()
    local backup_dir = self:backupDir()
    if not plugins_dir or not backup_dir then
        return nil, "KOReaderのデータフォルダが取得できません。"
    end
    local backups = self:listBackups(name)
    if #backups == 0 then
        return nil, "バックアップがありません。"
    end
    local target_dir = plugins_dir .. "/" .. name .. ".koplugin"
    local backup_path = backup_dir .. "/" .. backups[1]
    local stash_path
    if is_dir(target_dir) then
        stash_path = backup_dir .. "/" .. name
            .. ".koplugin.bak-" .. os.date("%Y%m%d%H%M%S")
        if not move_tree(target_dir, stash_path) then
            return nil, "現在のプラグインを退避できません。"
        end
    end
    if not move_tree(backup_path, target_dir) then
        if stash_path and is_dir(stash_path) then
            move_tree(stash_path, target_dir)
        end
        return nil, "バックアップを戻せませんでした。"
    end
    self:pruneBackups(name, 2)
    return true
end

----------------------------------------------------------------------
-- 実行中の入力ロックと進捗表示 (他の自作プラグインと同じ方式)
----------------------------------------------------------------------

local InputShield
if InputContainer then
    InputShield = InputContainer:extend{ modal = true }
    function InputShield:handleEvent(event)
        if event and (event.handler == "Gesture"
                or event.handler == "KeyPress") then
            return true
        end
        return InputContainer.handleEvent(self, event)
    end
end

function PluginUpdater:showInputShield()
    if self._input_shield or not InputShield then return end
    local ok, shield = pcall(function() return InputShield:new{} end)
    if ok and shield then
        self._input_shield = shield
        UIManager:show(shield)
    end
end

function PluginUpdater:hideInputShield()
    if self._input_shield then
        local shield = self._input_shield
        self._input_shield = nil
        pcall(function() UIManager:close(shield) end)
    end
end

-- 進捗ダイアログ。同期処理の合間にラベルを差し替えて描き直す。
function PluginUpdater:showProgress(label)
    self:hideProgress()
    self._progress_dialog = InfoMessage:new{
        text = label .. "\n終わるまで画面は操作できません。",
        dismissable = false,
        modal = true,
    }
    UIManager:show(self._progress_dialog)
    pcall(function() UIManager:forceRePaint() end)
end

function PluginUpdater:hideProgress()
    if self._progress_dialog then
        local dialog = self._progress_dialog
        self._progress_dialog = nil
        pcall(function() UIManager:close(dialog) end)
    end
end

-- モーダル＋進捗付きで同期処理を実行する。
-- work(progress_fn) は結果文字列を返すか、nil, error を返す。
-- done(result, error) が終了時に呼ばれる。
function PluginUpdater:runWithProgress(title, work, done)
    if self._running then
        showInfo("すでに実行中です。", 3)
        return
    end
    self._running = true
    self:showInputShield()
    self:showProgress(title)
    defer(function()
        local ok, result, err = pcall(work, function(label)
            self:showProgress(label)
        end)
        self:hideProgress()
        self:hideInputShield()
        self._running = false
        if not ok then
            done(nil, tostring(result))
        else
            done(result, err)
        end
    end)
end

function PluginUpdater:essentialErrorText()
    if #essential_errors == 0 then return nil end
    return "必須モジュールを読み込めなかったため、"
        .. "このプラグインは使えません。\n"
        .. "読み込みに失敗したモジュール: "
        .. table.concat(essential_errors, ", ")
end

function PluginUpdater:savedManifestUrl()
    local url = G_reader_settings:readSetting(SETTING_MANIFEST_URL)
    if type(url) == "string" and url ~= "" then return url end
    return nil
end

function PluginUpdater:manifestUrl()
    return self:savedManifestUrl() or DEFAULT_MANIFEST_URL
end

function PluginUpdater:isDefaultManifestUrl()
    return self:savedManifestUrl() == nil
end

function PluginUpdater:resetSourceToDefault()
    G_reader_settings:saveSetting(SETTING_MANIFEST_URL, nil)
    G_reader_settings:saveSetting(SETTING_SOURCE_TYPE, DEFAULT_SOURCE_TYPE)
end

function PluginUpdater:sourceFolder()
    local folder = G_reader_settings:readSetting(SETTING_SOURCE_FOLDER)
    if type(folder) == "string" and folder ~= "" then
        return (folder:gsub("/+$", ""))
    end
    return nil
end

function PluginUpdater:driveFolderId()
    local value = G_reader_settings:readSetting(SETTING_DRIVE_FOLDER_ID)
    return parse_drive_folder_id(value)
end

function PluginUpdater:driveApiKey()
    local key = G_reader_settings:readSetting(SETTING_DRIVE_API_KEY)
    if type(key) == "string" and key ~= "" then return key end
    return nil
end

-- 更新元の種類。保存済みの種類を最優先し、種類が未保存でも
-- フォルダやDriveの設定だけが保存されていればそれを尊重する。
-- 何も保存されていない場合の既定はURL方式。
function PluginUpdater:sourceType()
    local kind = G_reader_settings:readSetting(SETTING_SOURCE_TYPE)
    if kind == "drive" or kind == "folder" or kind == "url" then
        return kind
    end
    if self:sourceFolder() and not self:savedManifestUrl() then
        return "folder"
    end
    if self:driveFolderId() and self:driveApiKey()
            and not self:savedManifestUrl() and not self:sourceFolder() then
        return "drive"
    end
    return DEFAULT_SOURCE_TYPE
end

function PluginUpdater:setSourceType(kind)
    G_reader_settings:saveSetting(SETTING_SOURCE_TYPE, kind)
end

-- 現在の更新元。設定が足りなければ nil, error_message。
function PluginUpdater:currentSource()
    if self:sourceType() == "drive" then
        local folder_id = self:driveFolderId()
        local api_key = self:driveApiKey()
        if not folder_id or not api_key then
            return nil, "Google Driveの設定が未完了です。\n"
                .. "「Driveフォルダ」と「Drive APIキー」を"
                .. "設定してください。\n"
                .. "フォルダは「リンクを知っている全員」に"
                .. "共有しておく必要があります。"
        end
        return { kind = "drive", folder_id = folder_id,
            api_key = api_key }
    end
    if self:sourceType() == "folder" then
        local folder = self:sourceFolder()
        if not folder then
            return nil, "更新元フォルダが未設定です。\n"
                .. "「更新元フォルダ」から、DriveSyncで同期した"
                .. "フォルダを選んでください。"
        end
        return { kind = "folder", folder = folder }
    end
    local url = self:manifestUrl()
    return { kind = "url", manifest_url = normalize_drive_url(url) }
end

-- 更新元からマニフェスト本文を取得する。
-- 戻り値: text / nil, error_message
function PluginUpdater:fetchManifestText(source, progress, fetch_opts)
    if source.kind == "drive" then
        progress("Google Driveのフォルダを確認中…")
        local files_map = {}
        local page_token
        for _ = 1, 10 do
            local list_url = build_drive_list_url(
                source.folder_id, source.api_key, page_token)
            local text, fetch_err = fetch_url(list_url, nil, fetch_opts)
            if not text then
                return nil, "Google Driveの一覧取得に失敗しました。\n"
                    .. tostring(fetch_err)
                    .. "\nフォルダの共有設定（リンクを知っている全員）と、"
                    .. "APIキー（Drive API有効化・制限）を確認してください。"
            end
            local data, decode_err = decode_json(text)
            if not data then return nil, decode_err end
            local page_map = index_drive_files(data)
            if not page_map then
                return nil, "Google Driveの応答形式が想定と違います。"
            end
            for name, file in pairs(page_map) do
                local existing = files_map[name]
                if not existing
                        or tostring(file.modifiedTime or "")
                            > tostring(existing.modifiedTime or "") then
                    files_map[name] = file
                end
            end
            page_token = data.nextPageToken
            if not page_token or page_token == "" then break end
        end
        source.drive_files = files_map
        local manifest_file = files_map["manifest.json"]
        if not manifest_file then
            return nil, "Google Driveのフォルダに manifest.json が"
                .. "ありません。\nmanifest.json と各zipを"
                .. "同じフォルダに置いてください。"
        end
        progress("Google Driveからマニフェストを取得中…")
        local text, fetch_err = fetch_url(build_drive_download_url(
            manifest_file.id, source.api_key), nil, fetch_opts)
        if not text then
            return nil, "マニフェストの取得に失敗しました。\n"
                .. tostring(fetch_err)
        end
        return text
    end
    if source.kind == "folder" then
        progress("更新元フォルダのマニフェストを読み込み中…")
        local path = source.folder .. "/manifest.json"
        local text = read_file(path)
        if not text then
            return nil, "マニフェストが見つかりません:\n" .. path
                .. "\nGoogle Drive側に manifest.json と各zipを置き、"
                .. "DriveSyncの同期が終わっているか確認してください。"
        end
        return text
    end
    progress("マニフェストを取得中…")
    local text, fetch_err = fetch_url(source.manifest_url, nil, fetch_opts)
    if not text then return nil, fetch_err end
    if looks_like_html(text) then
        if is_drive_url(source.manifest_url) then
            return nil, "Google Driveからマニフェストではなく"
                .. "Webページが返りました。共有設定が"
                .. "「リンクを知っている全員」になっているか"
                .. "確認してください。\n安定しない場合は、"
                .. "DriveSyncで同期したローカルフォルダ方式を"
                .. "おすすめします。"
        end
        return nil, "マニフェストではなくWebページが返りました: "
            .. sanitize_url(source.manifest_url)
    end
    return text
end

function PluginUpdater:init()
    if self.ui and self.ui.menu
            and type(self.ui.menu.registerToMainMenu) == "function" then
        local ok, err = pcall(self.ui.menu.registerToMainMenu,
            self.ui.menu, self)
        if not ok then
            logger.warn("PluginUpdater: registerToMainMenu failed", err)
        end
    end
    -- 起動直後の操作を邪魔しないよう、少し遅らせて自動確認する。
    -- ファイルマネージャと読書画面で複数回initされても1度だけ。
    local ok, err = pcall(function() self:scheduleAutoCheck() end)
    if not ok then
        logger.warn("PluginUpdater: scheduleAutoCheck failed", err)
    end
end

function PluginUpdater:addToMainMenu(menu_items)
    menu_items.plugin_updater = {
        text = "自作プラグインの更新",
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = "更新を確認する",
                callback = function() self:checkForUpdates() end,
            },
            {
                text_func = function()
                    return "起動時に更新を確認: "
                        .. (self:autoCheckEnabled() and "オン" or "オフ")
                end,
                sub_item_table = {
                    {
                        text = "オン（更新があれば知らせる）",
                        checked_func = function()
                            return self:autoCheckEnabled()
                        end,
                        callback = function()
                            self:setAutoCheckEnabled(true)
                            showInfo("起動時の自動確認をオンにしました。\n"
                                .. "次回起動時から、更新がある場合だけ"
                                .. "知らせます。", 4)
                        end,
                    },
                    {
                        text = "オフ",
                        checked_func = function()
                            return not self:autoCheckEnabled()
                        end,
                        callback = function()
                            self:setAutoCheckEnabled(false)
                            showInfo("起動時の自動確認をオフにしました。", 3)
                        end,
                    },
                    {
                        text_func = function()
                            return "確認間隔: "
                                .. self:autoCheckIntervalLabel()
                        end,
                        sub_item_table = {
                            {
                                text = "起動のたび",
                                checked_func = function()
                                    return self:autoCheckInterval()
                                        == "startup"
                                end,
                                callback = function()
                                    self:setAutoCheckInterval("startup")
                                    showInfo("確認間隔を「起動のたび」"
                                        .. "にしました。", 3)
                                end,
                            },
                            {
                                text = "1日1回（おすすめ）",
                                checked_func = function()
                                    return self:autoCheckInterval()
                                        == "daily"
                                end,
                                callback = function()
                                    self:setAutoCheckInterval("daily")
                                    showInfo("確認間隔を「1日1回」"
                                        .. "にしました。", 3)
                                end,
                            },
                            {
                                text = "1週間1回",
                                checked_func = function()
                                    return self:autoCheckInterval()
                                        == "weekly"
                                end,
                                callback = function()
                                    self:setAutoCheckInterval("weekly")
                                    showInfo("確認間隔を「1週間1回」"
                                        .. "にしました。", 3)
                                end,
                            },
                        },
                    },
                },
            },
            {
                text_func = function()
                    local labels = {
                        drive = "Google Drive（API）",
                        folder = "ローカルフォルダ（DriveSync）",
                        url = "URL",
                    }
                    return "更新元の種類: "
                        .. (labels[self:sourceType()] or "URL")
                end,
                sub_item_table = {
                    {
                        text = "Google Drive（APIで直接接続）",
                        checked_func = function()
                            return self:sourceType() == "drive"
                        end,
                        callback = function()
                            self:setSourceType("drive")
                            showInfo("更新元をGoogle Driveにしました。", 3)
                        end,
                    },
                    {
                        text = "ローカルフォルダ（Google Drive＋DriveSync）",
                        checked_func = function()
                            return self:sourceType() == "folder"
                        end,
                        callback = function()
                            self:setSourceType("folder")
                            showInfo("更新元をローカルフォルダにしました。", 3)
                        end,
                    },
                    {
                        text = "URL（GitHub等／Google Drive直接リンク）",
                        checked_func = function()
                            return self:sourceType() == "url"
                        end,
                        callback = function()
                            self:setSourceType("url")
                            showInfo("更新元をURLにしました。", 3)
                        end,
                    },
                },
            },
            {
                text_func = function()
                    local id = self:driveFolderId()
                    return "Driveフォルダ: "
                        .. (id and "設定済み" or "（未設定）")
                end,
                callback = function() self:promptDriveFolder() end,
            },
            {
                text_func = function()
                    return "Drive APIキー: "
                        .. (self:driveApiKey() and "設定済み" or "（未設定）")
                end,
                callback = function() self:promptDriveApiKey() end,
            },
            {
                text_func = function()
                    local folder = self:sourceFolder()
                    return "更新元フォルダ: " .. (folder or "（未設定）")
                end,
                callback = function() self:promptSourceFolder() end,
            },
            {
                text_func = function()
                    local url = self:manifestUrl()
                    if self:isDefaultManifestUrl() then
                        return "更新元URL: （既定）" .. url
                    end
                    return "更新元URL: " .. url
                end,
                callback = function() self:promptManifestUrl() end,
            },
            {
                text = "更新元を既定に戻す",
                callback = function()
                    self:resetSourceToDefault()
                    showInfo("更新元を既定のGitHub URLに戻しました。", 3)
                end,
            },
            {
                text = "現在のバージョン一覧",
                callback = function() self:showInstalledVersions() end,
            },
            {
                text = "バックアップから戻す",
                callback = function() self:promptRestore() end,
            },
        },
    }
end

function PluginUpdater:promptDriveFolder()
    local essential = self:essentialErrorText()
    if essential then showInfo(essential, 6) return end
    local dialog
    dialog = InputDialog:new{
        title = "Google Driveフォルダ",
        input = self:driveFolderId() or "",
        input_hint = "フォルダURLまたはフォルダID",
        description = "manifest.json と各zipを置いたDriveフォルダの"
            .. "URL（またはID）を入力してください。フォルダは"
            .. "「リンクを知っている全員」に共有しておく必要があります。",
        buttons = {
            {
                {
                    text = "キャンセル",
                    id = "close",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = "保存",
                    is_enter_default = true,
                    callback = function()
                        local input = dialog:getInputText()
                        UIManager:close(dialog)
                        local id = parse_drive_folder_id(input)
                        if id then
                            G_reader_settings:saveSetting(
                                SETTING_DRIVE_FOLDER_ID, id)
                            self:setSourceType("drive")
                            showInfo("Driveフォルダを設定しました。", 3)
                        else
                            showInfo("フォルダIDを読み取れませんでした。\n"
                                .. "Driveでフォルダを開いたときのURLか、"
                                .. "共有リンクを貼ってください。", 6)
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function PluginUpdater:promptDriveApiKey()
    local essential = self:essentialErrorText()
    if essential then showInfo(essential, 6) return end
    local dialog
    dialog = InputDialog:new{
        title = "Google Drive APIキー",
        input = "",
        input_hint = self:driveApiKey()
            and "設定済み（変更する場合のみ入力）"
            or "AIza… で始まるAPIキー",
        description = "Google CloudでDrive APIを有効化して作成した"
            .. "APIキーを入力してください。キーはこの端末の設定に"
            .. "だけ保存され、表示やエラー文には出しません。"
            .. "キーの制限でDrive APIだけに絞ることをおすすめします。",
        buttons = {
            {
                {
                    text = "キャンセル",
                    id = "close",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = "削除",
                    callback = function()
                        UIManager:close(dialog)
                        G_reader_settings:saveSetting(
                            SETTING_DRIVE_API_KEY, nil)
                        showInfo("APIキーを削除しました。", 3)
                    end,
                },
                {
                    text = "保存",
                    is_enter_default = true,
                    callback = function()
                        local input = dialog:getInputText()
                        UIManager:close(dialog)
                        if input then
                            input = input:match("^%s*(.-)%s*$")
                        end
                        if input and input ~= "" then
                            G_reader_settings:saveSetting(
                                SETTING_DRIVE_API_KEY, input)
                            self:setSourceType("drive")
                            showInfo("APIキーを保存しました。", 3)
                        else
                            showInfo("変更しませんでした。", 3)
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function PluginUpdater:promptManifestUrl()
    local essential = self:essentialErrorText()
    if essential then showInfo(essential, 6) return end
    local dialog
    dialog = InputDialog:new{
        title = "更新元マニフェストURL",
        input = self:manifestUrl(),
        input_hint = "https://…/manifest.json",
        description = "未設定の場合は既定のGitHub URLを使います。"
            .. "変更する場合は、自分で管理する場所に置いた "
            .. "manifest.json のURLを設定してください。そこに置かれた"
            .. "zipがコードとして実行されます。空欄で保存するか"
            .. "「既定に戻す」を押すと既定URLに戻ります。",
        buttons = {
            {
                {
                    text = "キャンセル",
                    id = "close",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = "既定に戻す",
                    callback = function()
                        UIManager:close(dialog)
                        self:resetSourceToDefault()
                        showInfo("更新元URLを既定に戻しました。", 3)
                    end,
                },
                {
                    text = "保存",
                    is_enter_default = true,
                    callback = function()
                        local url = dialog:getInputText()
                        UIManager:close(dialog)
                        if url then
                            url = url:match("^%s*(.-)%s*$")
                        end
                        if url and url ~= "" then
                            G_reader_settings:saveSetting(
                                SETTING_MANIFEST_URL, url)
                            self:setSourceType("url")
                            showInfo("更新元URLを保存しました。", 3)
                        else
                            self:resetSourceToDefault()
                            showInfo("更新元URLを既定に戻しました。", 3)
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function PluginUpdater:promptSourceFolder()
    local essential = self:essentialErrorText()
    if essential then showInfo(essential, 6) return end
    local ok, PathChooser = pcall(require, "ui/widget/pathchooser")
    if not ok or not PathChooser then
        -- フォルダ選択が使えない環境ではパス入力で代替する
        local dialog
        dialog = InputDialog:new{
            title = "更新元フォルダのパス",
            input = self:sourceFolder() or "",
            input_hint = "/sdcard/KOReaderPluginUpdates",
            description = "DriveSyncで同期した、manifest.json と"
                .. "各zipが入っているフォルダのパスを入力してください。",
            buttons = {
                {
                    {
                        text = "キャンセル",
                        id = "close",
                        callback = function() UIManager:close(dialog) end,
                    },
                    {
                        text = "保存",
                        is_enter_default = true,
                        callback = function()
                            local path = dialog:getInputText()
                            UIManager:close(dialog)
                            if path then
                                path = path:match("^%s*(.-)%s*$")
                            end
                            if path and path ~= "" then
                                self:saveSourceFolder(path)
                            end
                        end,
                    },
                },
            },
        }
        UIManager:show(dialog)
        dialog:onShowKeyboard()
        return
    end
    local start = self:sourceFolder()
        or G_reader_settings:readSetting("home_dir")
    if not is_dir(start) then start = "/" end
    local chooser = PathChooser:new{
        title = "更新元フォルダを選ぶ",
        select_directory = true,
        select_file = false,
        show_files = false,
        path = start,
        onConfirm = function(dir)
            if type(dir) == "string" and dir ~= "" then
                self:saveSourceFolder(dir)
            end
        end,
    }
    UIManager:show(chooser)
end

function PluginUpdater:saveSourceFolder(dir)
    dir = dir:gsub("/+$", "")
    if dir == "" then dir = "/" end
    G_reader_settings:saveSetting(SETTING_SOURCE_FOLDER, dir)
    self:setSourceType("folder")
    local has_manifest = is_file(dir .. "/manifest.json")
    showInfo("更新元フォルダを設定しました。\n" .. dir
        .. (has_manifest and "\nmanifest.json が見つかりました。"
            or "\nmanifest.json がまだありません。"
                .. "DriveSyncの同期を確認してください。"), 5)
end

function PluginUpdater:showInstalledVersions()
    local lines = { "現在のバージョン" }
    for _, entry in ipairs(ALLOWLIST) do
        local version, installed = self:installedVersion(entry.name)
        lines[#lines + 1] = string.format("・%s: %s",
            entry.fullname,
            installed and (version or "（バージョン不明）") or "未導入")
    end
    showInfo(table.concat(lines, "\n"), 8)
end

function PluginUpdater:checkForUpdates()
    local essential = self:essentialErrorText()
    if essential then showInfo(essential, 6) return end
    local source, source_err = self:currentSource()
    if not source then
        showInfo(source_err, 6)
        return
    end
    self:runWithProgress("更新情報を取得中…", function(progress)
        local text, fetch_err = self:fetchManifestText(source, progress)
        if not text then return nil, fetch_err end
        local data, decode_err = decode_json(text)
        if not data then return nil, decode_err end
        local entries, validate_err = validate_manifest(data)
        if not entries then return nil, validate_err end
        return entries
    end, function(entries, err)
        if not entries then
            showInfo("更新確認に失敗しました。\n" .. tostring(err), 8)
            return
        end
        -- 手動で確認した直後に自動確認で重ねて知らせない
        self:recordAutoCheck(os.time())
        self:showUpdateList(entries, source)
    end)
end

----------------------------------------------------------------------
-- 起動時の自動確認
----------------------------------------------------------------------

function PluginUpdater:autoCheckEnabled()
    local value = G_reader_settings:readSetting(SETTING_AUTO_CHECK)
    if value == nil then return DEFAULT_AUTO_CHECK_ENABLED end
    return value == true
end

function PluginUpdater:setAutoCheckEnabled(enabled)
    G_reader_settings:saveSetting(SETTING_AUTO_CHECK, enabled == true)
    if enabled then
        -- 次回起動時に必ず確認できるよう、前回記録を消す
        G_reader_settings:saveSetting(SETTING_LAST_AUTO_CHECK, nil)
    end
end

function PluginUpdater:autoCheckInterval()
    local value = G_reader_settings:readSetting(SETTING_AUTO_CHECK_INTERVAL)
    if AUTO_CHECK_INTERVALS[value] ~= nil then return value end
    return DEFAULT_AUTO_CHECK_INTERVAL
end

function PluginUpdater:setAutoCheckInterval(interval)
    if AUTO_CHECK_INTERVALS[interval] == nil then return end
    G_reader_settings:saveSetting(SETTING_AUTO_CHECK_INTERVAL, interval)
end

function PluginUpdater:autoCheckIntervalLabel()
    local labels = {
        startup = "起動のたび",
        daily = "1日1回",
        weekly = "1週間1回",
    }
    return labels[self:autoCheckInterval()] or "1日1回"
end

function PluginUpdater:lastAutoCheck()
    local value = G_reader_settings:readSetting(SETTING_LAST_AUTO_CHECK)
    if type(value) == "number" then return value end
    return nil
end

function PluginUpdater:recordAutoCheck(timestamp)
    G_reader_settings:saveSetting(SETTING_LAST_AUTO_CHECK, timestamp)
end

-- 導入済みで更新があるものだけを集める (未導入・現在版不明は
-- 自動確認では対象にしない。手動の一覧から導入・更新できる)。
-- 戻り値: { { entry = entry, installed_version = "..." }, ... }
function PluginUpdater:collectInstalledUpdates(entries)
    local updates = {}
    for _, allow in ipairs(ALLOWLIST) do
        local entry = entries[allow.name]
        if entry then
            local installed_version, installed =
                self:installedVersion(allow.name)
            if decide_update(installed_version, entry.version, installed)
                    == "update" then
                updates[#updates + 1] = {
                    entry = entry,
                    installed_version = installed_version,
                }
            end
        end
    end
    return updates
end

function PluginUpdater:scheduleAutoCheck()
    if auto_check_state.scheduled or auto_check_state.done then return end
    if #essential_errors > 0 then return end
    if not should_auto_check(self:autoCheckEnabled(),
            self:autoCheckInterval(), self:lastAutoCheck(), os.time()) then
        return
    end
    auto_check_state.scheduled = true
    local function run()
        auto_check_state.scheduled = false
        local ok, err = pcall(function() self:runAutoCheck() end)
        if not ok then
            logger.warn("PluginUpdater: auto check failed", err)
        end
    end
    if UIManager.scheduleIn then
        local ok = pcall(UIManager.scheduleIn, UIManager,
            AUTO_CHECK_DELAY_SECONDS, run)
        if ok then return end
    end
    auto_check_state.scheduled = false
    defer(run)
end

-- 起動時の自動確認本体。更新がある場合だけ確認ダイアログを出し、
-- それ以外 (更新なし・オフライン・設定不足) は何も表示しない。
function PluginUpdater:runAutoCheck()
    if auto_check_state.done or self._running then return end
    if #essential_errors > 0 then return end
    local now = os.time()
    if not should_auto_check(self:autoCheckEnabled(),
            self:autoCheckInterval(), self:lastAutoCheck(), now) then
        return
    end
    local source, source_err = self:currentSource()
    if not source then
        logger.warn("PluginUpdater: auto check skipped:", source_err)
        return
    end
    auto_check_state.done = true
    -- 進捗表示は出さず、短いタイムアウトで静かに確認する
    local text, fetch_err = self:fetchManifestText(source,
        function() end, { block_timeout = 5, total_timeout = 15 })
    local entries, validate_err
    if text then
        local data, decode_err = decode_json(text)
        if data then
            entries, validate_err = validate_manifest(data)
        else
            validate_err = decode_err
        end
    end
    if not entries then
        logger.warn("PluginUpdater: auto check failed:",
            tostring(fetch_err or validate_err))
        self:recordAutoCheck(auto_check_retry_timestamp(
            self:autoCheckInterval(), now))
        return
    end
    self:recordAutoCheck(now)
    local updates = self:collectInstalledUpdates(entries)
    if #updates == 0 then return end
    local lines = {
        string.format("自作プラグインに %d件の更新があります。",
            #updates),
        "まとめて更新しますか？",
        "",
    }
    for _, update in ipairs(updates) do
        lines[#lines + 1] = string.format("・%s: %s → %s",
            update.entry.fullname,
            update.installed_version or "不明",
            update.entry.version)
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "更新前にバックアップを取ります。"
    lines[#lines + 1] = "更新後はKOReaderの再起動が必要です。"
    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = "まとめて更新",
        cancel_text = "あとで",
        ok_callback = function()
            local to_install = {}
            for _, update in ipairs(updates) do
                to_install[#to_install + 1] = update.entry
            end
            self:runInstall(to_install, source)
        end,
    })
end

-- 更新一覧を表示する。更新できる項目をタップすると確認のうえ更新。
function PluginUpdater:showUpdateList(entries, source)
    local items = {}
    local updatable = {}
    for _, allow in ipairs(ALLOWLIST) do
        local entry = entries[allow.name]
        if entry then
            local installed_version, installed =
                self:installedVersion(allow.name)
            local decision = decide_update(
                installed_version, entry.version, installed)
            local status
            if decision == "update" then
                status = string.format("%s → %s（更新あり）",
                    installed_version, entry.version)
                updatable[#updatable + 1] = entry
            elseif decision == "not_installed" then
                status = string.format("未導入（最新 %s）", entry.version)
                updatable[#updatable + 1] = entry
            elseif decision == "unknown" then
                status = string.format("現在版不明 → %s", entry.version)
                updatable[#updatable + 1] = entry
            else
                status = string.format("%s（最新）", entry.version)
            end
            local item = {
                text = entry.fullname,
                mandatory = status,
            }
            if decision ~= "latest" then
                item.callback = function()
                    self:confirmInstall({ entry }, source)
                end
            end
            items[#items + 1] = item
        end
    end
    if #updatable > 1 then
        table.insert(items, 1, {
            text = string.format("すべて更新する（%d件）", #updatable),
            callback = function()
                self:confirmInstall(updatable, source)
            end,
        })
    end
    if #items == 0 then
        showInfo("対象プラグインの情報がありませんでした。", 5)
        return
    end
    local width = Screen:getWidth()
    local height = Screen:getHeight()
    local menu
    menu = Menu:new{
        title = "自作プラグインの更新",
        item_table = items,
        ui = self.ui,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        width = width,
        height = height,
        single_line = true,
        align_baselines = true,
        close_callback = function()
            UIManager:close(menu)
        end,
    }
    UIManager:show(menu)
end

function PluginUpdater:confirmInstall(entries, source)
    local lines = { "次のプラグインを更新しますか？" }
    for _, entry in ipairs(entries) do
        local installed_version, installed =
            self:installedVersion(entry.name)
        lines[#lines + 1] = string.format("・%s: %s → %s",
            entry.fullname,
            installed and (installed_version or "不明") or "未導入",
            entry.version)
        if entry.notes and entry.notes ~= "" then
            lines[#lines + 1] = "　" .. entry.notes
        end
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "更新前にバックアップを取ります。"
    lines[#lines + 1] = "更新後はKOReaderの再起動が必要です。"
    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = "更新する",
        ok_callback = function()
            self:runInstall(entries, source)
        end,
    })
end

function PluginUpdater:runInstall(entries, source)
    self:runWithProgress("更新中…", function(progress)
        local done, failed = {}, {}
        for i, entry in ipairs(entries) do
            local ok, err = self:installUpdate(entry, source,
                function(label)
                    progress(string.format("%d / %d 件目\n%s",
                        i, #entries, label))
                end)
            if ok then
                done[#done + 1] = entry
            else
                failed[#failed + 1] = entry.fullname
                    .. ": " .. tostring(err)
            end
        end
        return { done = done, failed = failed }
    end, function(result, err)
        if not result then
            showInfo("更新に失敗しました。\n" .. tostring(err), 8)
            return
        end
        local lines = {}
        if #result.done > 0 then
            lines[#lines + 1] = "更新しました:"
            for _, entry in ipairs(result.done) do
                lines[#lines + 1] = string.format("・%s %s",
                    entry.fullname, entry.version)
            end
        end
        if #result.failed > 0 then
            lines[#lines + 1] = "失敗しました:"
            for _, message in ipairs(result.failed) do
                lines[#lines + 1] = "・" .. message
            end
        end
        if #result.done == 0 then
            showInfo(table.concat(lines, "\n"), 10)
            return
        end
        lines[#lines + 1] = ""
        lines[#lines + 1] = "反映にはKOReaderの再起動が必要です。"
        lines[#lines + 1] = "今すぐ再起動しますか？"
        UIManager:show(ConfirmBox:new{
            text = table.concat(lines, "\n"),
            ok_text = "今すぐ再起動",
            cancel_text = "あとで",
            ok_callback = function()
                local ok = pcall(function()
                    return UIManager:restartKOReader()
                end)
                if not ok then
                    showInfo("自動再起動できませんでした。\n"
                        .. "KOReaderを手動で再起動してください。", 6)
                end
            end,
        })
    end)
end

function PluginUpdater:promptRestore()
    local essential = self:essentialErrorText()
    if essential then showInfo(essential, 6) return end
    local items = {}
    for _, allow in ipairs(ALLOWLIST) do
        local backups = self:listBackups(allow.name)
        if #backups > 0 then
            local backup_version = read_meta_field(
                self:backupDir() .. "/" .. backups[1] .. "/_meta.lua",
                "version")
            items[#items + 1] = {
                text = allow.fullname,
                mandatory = "バックアップ: "
                    .. (backup_version or "バージョン不明"),
                callback = function()
                    UIManager:show(ConfirmBox:new{
                        text = allow.fullname
                            .. " をバックアップ（"
                            .. (backup_version or "バージョン不明")
                            .. "）へ戻しますか？\n"
                            .. "現在のフォルダもバックアップとして残します。\n"
                            .. "反映には再起動が必要です。",
                        ok_text = "戻す",
                        ok_callback = function()
                            local ok, err = self:restoreBackup(allow.name)
                            if ok then
                                showInfo("戻しました。\n"
                                    .. "KOReaderを再起動してください。", 6)
                            else
                                showInfo("戻せませんでした。\n"
                                    .. tostring(err), 6)
                            end
                        end,
                    })
                end,
            }
        end
    end
    if #items == 0 then
        showInfo("バックアップはまだありません。\n"
            .. "更新を実行すると自動で作られます。", 5)
        return
    end
    local width = Screen:getWidth()
    local height = Screen:getHeight()
    local menu
    menu = Menu:new{
        title = "バックアップから戻す",
        item_table = items,
        ui = self.ui,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        width = width,
        height = height,
        single_line = true,
        align_baselines = true,
        close_callback = function()
            UIManager:close(menu)
        end,
    }
    UIManager:show(menu)
end

-- モックテスト用に純粋関数を公開する。
PluginUpdater._test = {
    parse_version = parse_version,
    compare_versions = compare_versions,
    decide_update = decide_update,
    validate_manifest = validate_manifest,
    resolve_url = resolve_url,
    sha256_hex = sha256_hex,
    safe_entry_relpath = safe_entry_relpath,
    normalize_drive_url = normalize_drive_url,
    is_drive_url = is_drive_url,
    looks_like_html = looks_like_html,
    resolve_local_path = resolve_local_path,
    url_encode = url_encode,
    sanitize_url = sanitize_url,
    parse_drive_folder_id = parse_drive_folder_id,
    build_drive_list_url = build_drive_list_url,
    build_drive_download_url = build_drive_download_url,
    index_drive_files = index_drive_files,
    parse_drive_api_error = parse_drive_api_error,
    allowlist = ALLOWLIST,
    default_source_type = DEFAULT_SOURCE_TYPE,
    default_manifest_url = DEFAULT_MANIFEST_URL,
    should_auto_check = should_auto_check,
    auto_check_retry_timestamp = auto_check_retry_timestamp,
    auto_check_intervals = AUTO_CHECK_INTERVALS,
    default_auto_check_enabled = DEFAULT_AUTO_CHECK_ENABLED,
    default_auto_check_interval = DEFAULT_AUTO_CHECK_INTERVAL,
}

return PluginUpdater
