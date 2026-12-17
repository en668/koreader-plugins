--[[--
自作KOReaderプラグイン限定の更新プラグイン

ここで作った自作プラグインだけを対象に、更新を確認して
最新版へ更新する。対象はマニフェストに載っているプラグイン
すべてで、新しいプラグインを公開してマニフェストに載せる
だけで対象に増える (このプラグイン自体の更新は不要)。

更新元は manifest.json のURL方式のみ。未設定の場合は、GitHub公開
リポジトリ en668/koreader-plugins の manifest.json を使うため、
URLを設定しなくてもそのまま更新を確認できる。保存済みのURLが
ある場合はそちらを優先し、設定画面から変更や既定へのリセットも
できる。旧版のGoogle Drive／ローカルフォルダ方式の設定が残って
いても使わず、起動時に削除する。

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
  KOReader起動の少し後 (60秒後) に、画面表示なしで更新を確認し、
  導入済みプラグインに更新がある場合だけ「N件の更新があります。
  まとめて更新しますか？」と尋ねる。更新が無い場合と、オフライン
  等で確認に失敗した場合は何も表示しない (失敗時は1時間後に再試行
  できるよう記録する)。確認間隔は毎起動 / 1日1回 / 1週間1回から
  選べ、自動確認自体をオフにもできる。未導入プラグインは自動確認
  では勝手に入れず、新しく公開されたものがある場合だけ1回知らせる。
  導入は手動の「更新を確認する」の一覧から選んで行う。

起動時の自動処理の直列化:
  自動確認は、自動バックアップの完了待ちに加え、共通ロック
  (settings/kai_startup_serial.lock) を取ってから実行する。
  Koofr自動更新やEPUB修正の自動処理が先にロックを持っていれば
  10秒ごとに再確認して順番待ちし、30分待っても取れなければ
  その起動では見送る (1時間後に再試行できるよう記録する)。
  10分以上更新されていないロックは、落ちた処理の残骸として奪う。
  手動の更新確認・更新実行は順番待ちせず即開始するが、実行中は
  ロックを持つため、後から来る自動処理は割り込めない。手動開始時に
  他の自動処理がロックを持っていた場合はロックを取り替える
  (その自動処理自体は止められないが、次の自動処理からは直列化
  される)。確認ダイアログや更新一覧を表示する段階ではロックを
  解放し、ユーザーの操作待ちで他の自動処理を止めない。

ダウンロードはノンブロッキングsocketの非同期・段階実行
(接続・TLS・送信・受信を刻み、合間にUIへ戻す)、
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
フォルダに置く運用を想定)。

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

-- 既知の自作プラグイン (表示名の補完と、バージョン一覧・
-- バックアップ戻しの対象に使う)。更新対象そのものは
-- マニフェストに載っているものすべてで、ここに無い新しい
-- プラグインも自動で対象になる。
local ALLOWLIST = {
    { name = "unifysettings", fullname = "書籍設定を既定に一括で揃える" },
    { name = "readestbulksync", fullname = "Readest進捗・履歴一括同期" },
    { name = "fixepubdates", fullname = "EPUBの異常な日時を修正" },
    { name = "booksearch", fullname = "著者・題名で本を探す" },
    { name = "localbackup", fullname = "ローカルバックアップ" },
    { name = "dictselect", fullname = "辞書の選択範囲調整" },
    { name = "jatranslation", fullname = "未翻訳部分の日本語化" },
    { name = "pluginupdater", fullname = "自作プラグインの更新" },
}
local ALLOW_BY_NAME = {}
for _, entry in ipairs(ALLOWLIST) do
    ALLOW_BY_NAME[entry.name] = entry
end

local SETTING_MANIFEST_URL = "pluginupdater_manifest_url"
-- 旧版 (Google Drive／ローカルフォルダ方式) の設定キー。
-- 現在は使わないため、起動時に削除する。
local LEGACY_SETTING_KEYS = {
    "pluginupdater_source_type",
    "pluginupdater_source_folder",
    "pluginupdater_drive_folder_id",
    "pluginupdater_drive_api_key",
}
local SETTING_AUTO_CHECK = "pluginupdater_auto_check_on_startup"
local SETTING_AUTO_CHECK_INTERVAL = "pluginupdater_auto_check_interval"
local SETTING_LAST_AUTO_CHECK = "pluginupdater_last_auto_check"
-- 自動確認で「新しいプラグイン」として知らせ済みの名前の一覧。
-- 同じ新規を繰り返し知らせないために記録する。
local SETTING_SEEN_PLUGINS = "pluginupdater_seen_plugins"

-- 起動時の自動確認。既定はオンで、間隔は1日1回。
-- 未保存 (nil) の場合は既定値として扱う。
local DEFAULT_AUTO_CHECK_ENABLED = true
local DEFAULT_AUTO_CHECK_INTERVAL = "daily"
local AUTO_CHECK_INTERVALS = {
    startup = 0,        -- 起動のたび
    daily = 86400,      -- 1日1回
    weekly = 604800,    -- 1週間1回
}
-- 他プラグインの起動処理と重ならないよう、起動直後ではなく
-- 少し空けてから確認する。自動バックアップ (起動20秒後) や
-- EPUB修正の起動時走査より後ろに回し、更新確認は急がない分
-- 最後に回す。順番待ち自体は下の直列ロックが保証する。
local AUTO_CHECK_DELAY_SECONDS = 60
-- 自動確認に失敗したら、次回起動時にこの秒数だけ空けて再試行する
-- (オフラインのたびに確認を繰り返して起動を重くしないため)。
local AUTO_CHECK_RETRY_SECONDS = 3600
-- 通信は同期処理で画面が止まるため、リダイレクトを通算した
-- 全体デッドラインを必ず設ける。自動確認は進捗表示も出さない
-- ので特に短くする。手動側も通算で打ち切る。
local AUTO_CHECK_DEADLINE_SECONDS = 15
local AUTO_CHECK_BLOCK_TIMEOUT_SECONDS = 5
local MANUAL_MANIFEST_DEADLINE_SECONDS = 20
local MANUAL_MANIFEST_BLOCK_TIMEOUT_SECONDS = 8
local ZIP_DOWNLOAD_DEADLINE_SECONDS = 60
local ZIP_DOWNLOAD_BLOCK_TIMEOUT_SECONDS = 15
-- 取得・展開するデータの上限。プラグインは通常数十KB程度なので、
-- 壊れた・想定外に大きい応答でメモリやストレージを圧迫しない
-- 範囲で十分に余裕を持たせる。
local MAX_MANIFEST_BYTES = 2 * 1024 * 1024
local MAX_ZIP_BYTES = 16 * 1024 * 1024
local MAX_EXTRACT_ENTRIES = 512
local MAX_EXTRACT_BYTES = 32 * 1024 * 1024
local MAX_MANIFEST_PLUGINS = 512

-- 起動時自動処理の共通直列ロック。他の自作プラグイン (Koofr自動
-- 更新、EPUB修正の自動処理) と同じファイル・同じ約束で使う:
--   場所: DataStorage:getSettingsDir() .. "/kai_startup_serial.lock"
--   中身: 1行目=所有者名、2行目=開始時刻 (epoch秒)
--   取得: 無ければ作る。あれば更新時刻が10分以内なら他者が実行中
--         として10秒ごとに再確認して待つ。10分以上古ければ残骸
--         として奪ってよい。
--   保持: 段階の区切りで更新時刻を新しくする (heartbeat)。
--   解放: 終了・中止・例外時に、自分のロックの場合だけ消す。
local SERIAL_LOCK_FILENAME = "kai_startup_serial.lock"
local SERIAL_LOCK_OWNER = "pluginupdater"
local SERIAL_LOCK_STALE_SECONDS = 600     -- 10分
local SERIAL_LOCK_POLL_SECONDS = 10
local SERIAL_LOCK_WAIT_MAX_SECONDS = 1800 -- 30分
local SERIAL_HEARTBEAT_TIMER_SECONDS = 60
local SERIAL_HEARTBEAT_THROTTLE_SECONDS = 30
-- 段階がこの秒数まったく進んでいなければ、heartbeatタイマーでは
-- ロックを延命しない (例外で処理が死んだ場合に、残骸として
-- 10分後に奪える状態へ戻すため)。通常の段階は最長でも
-- zip取得60秒デッドラインなので十分に余裕がある。
local SERIAL_HEARTBEAT_ACTIVITY_SECONDS = 600

-- ファイルマネージャと読書画面の両方でinitが呼ばれても、
-- 自動確認は1回の起動で1度だけにするための共有状態。
local auto_check_state = { scheduled = false, done = false,
    active = false, cancel_fn = nil }
-- 手動実行が自動確認を追い越すときに使う (実体は自動確認の節で代入)。
local cancel_auto_check
local plugin_init_at = os.time()

-- 未設定時の既定の更新元。ユーザーがURLを保存している場合は
-- 保存済みURLを優先する。
local DEFAULT_MANIFEST_URL =
    "https://raw.githubusercontent.com/en668/koreader-plugins/main/manifest.json"

-- 次の描画機会へ処理を回す。予約できなかった場合は false を返し、
-- 呼び出し側で見送る (同期実行へ倒すと、自動確認がinit内で即実行
-- されて起動を止めたり、進捗表示が出る前に重い処理が走ったりする)。
local function defer(fn)
    if UIManager.nextTick then
        local ok, err = pcall(UIManager.nextTick, UIManager, fn)
        if ok then return true end
        logger.warn("PluginUpdater: nextTick failed:", err)
    end
    return false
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
local insert_into_tools
do
    -- 順序テーブルのどのタブ (tools以外、例えば他プラグインが
    -- 用意したタブ) にも既に入っていれば、toolsへ重ねて足さない。
    local function order_contains(order, target)
        for _, tab in pairs(order) do
            if type(tab) == "table" then
                for _, key in ipairs(tab) do
                    if key == target then return true end
                end
            end
        end
        return false
    end
    insert_into_tools = function(order)
        if type(order) ~= "table" or type(order.tools) ~= "table" then
            return
        end
        if order_contains(order, "plugin_updater") then return end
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
        MenuSorter.sort = function(sorter, menu_items, order, ...)
            -- このプラグインの項目があるメニューの時だけ触る。
            if type(menu_items) == "table"
                    and menu_items.plugin_updater ~= nil then
                pcall(insert_into_tools, order)
            end
            return orig_sort(sorter, menu_items, order, ...)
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
-- 一覧を返す。マニフェストに載っているものがすべて対象で、
-- 形式不正の項目だけ読み飛ばす。名前はフォルダ名として使うため、
-- 英数字・ハイフン・アンダースコアだけを許す。
-- 戻り値: entries (name -> entry), error_message, order (名前の並び)
local function validate_manifest(data)
    if type(data) ~= "table" then
        return nil, "マニフェストの形式が正しくありません。"
    end
    if type(data.plugins) ~= "table" then
        return nil, "マニフェストに plugins がありません。"
    end
    if #data.plugins > MAX_MANIFEST_PLUGINS then
        return nil, "マニフェストのプラグイン数が多すぎます。"
    end
    local entries = {}
    local order = {}
    for _, item in ipairs(data.plugins) do
        if type(item) == "table"
                and type(item.name) == "string"
                and item.name:match("^[%w_%-]+$")
                and parse_version(item.version)
                and type(item.zip_url) == "string"
                and item.zip_url ~= "" then
            if not entries[item.name] then
                order[#order + 1] = item.name
            end
            entries[item.name] = {
                name = item.name,
                fullname = type(item.fullname) == "string"
                    and item.fullname ~= "" and item.fullname
                    or (ALLOW_BY_NAME[item.name]
                        and ALLOW_BY_NAME[item.name].fullname)
                    or item.name,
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
    return entries, nil, order
end

-- マニフェストの並び順で entry を返す。order が無い場合は
-- 既知プラグインを先に、残りを名前順に並べる。
local function ordered_entries(entries, order)
    local list, seen = {}, {}
    if type(order) == "table" then
        for _, name in ipairs(order) do
            if entries[name] and not seen[name] then
                seen[name] = true
                list[#list + 1] = entries[name]
            end
        end
    end
    for _, allow in ipairs(ALLOWLIST) do
        if entries[allow.name] and not seen[allow.name] then
            seen[allow.name] = true
            list[#list + 1] = entries[allow.name]
        end
    end
    local rest = {}
    for name in pairs(entries) do
        if not seen[name] then rest[#rest + 1] = name end
    end
    table.sort(rest)
    for _, name in ipairs(rest) do
        list[#list + 1] = entries[name]
    end
    return list
end

-- 既知でも知らせ済みでもない「新しく公開された」プラグインを集める。
-- seen: 知らせ済みの名前集合 (name -> true)。
local function collect_new_plugins(entries, order, seen)
    local new_plugins = {}
    for _, entry in ipairs(ordered_entries(entries, order)) do
        if not ALLOW_BY_NAME[entry.name]
                and not (seen and seen[entry.name]) then
            new_plugins[#new_plugins + 1] = entry
        end
    end
    return new_plugins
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

-- 取得した中身がHTMLページらしいか (zipやマニフェストではなく
-- Webページを掴んだ場合の検出用)。
local function looks_like_html(data)
    if type(data) ~= "string" then return false end
    local head = data:sub(1, 512):lower()
    return head:match("^%s*<!doctype") ~= nil
        or head:match("^%s*<html") ~= nil
end

-- 旧版で保存されたGoogle DriveのURLかどうか。
-- そのようなURLが更新元に残っていても使わず、既定URLへ戻す。
local function is_legacy_drive_url(url)
    return type(url) == "string"
        and (url:match("^https://drive%.google%.com/") ~= nil
            or url:match("^https://drive%.usercontent%.google%.com/")
                ~= nil
            or url:match("^https://www%.googleapis%.com/drive/")
                ~= nil)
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

-- limit を渡すと先頭 limit バイトだけ読む (巨大なファイルを
-- 丸ごとメモリへ載せないため)。
local function read_file(path, limit)
    local file = io.open(path, "rb")
    if not file then return nil end
    local data
    if type(limit) == "number" and limit >= 0 then
        data = file:read(limit)
    else
        data = file:read("*a")
    end
    file:close()
    return data
end

local function file_size(path)
    local attr = path and lfs.attributes(path) or nil
    if attr and attr.mode == "file" and type(attr.size) == "number" then
        return attr.size
    end
    return nil
end

-- _meta.lua は実行せず、文字列として version / name を読む。
local function read_meta_field(meta_path, field)
    local content = read_file(meta_path, 256 * 1024)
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
    local ok_socket, socket = pcall(require, "socket")
    if not ok_ltn12 then return nil end
    return {
        http = ok_http and http or nil,
        https = ok_https and https or nil,
        ltn12 = ltn12,
        socketutil = ok_socketutil and socketutil or nil,
        -- デッドライン計測用の壁時計 (秒、小数可)。無ければ os.time。
        now = (ok_socket and type(socket) == "table"
            and type(socket.gettime) == "function")
            and socket.gettime or os.time,
    }
end

-- URLを取得する。dest_path があればファイルへ、無ければ文字列で返す。
-- リダイレクト (GitHub Releases等) は最大5回まで手動で追う。
-- opts:
--   block_timeout     1回の送受信で待つ上限 (秒)
--   deadline_seconds  リダイレクトを通算した全体の上限 (秒)。
--                     受信中もシンクで確認して打ち切るため、
--                     遅い応答やリダイレクトの積み重ねで画面が
--                     長く止まらない (旧 total_timeout も同義)。
--   max_bytes         応答本文の上限。超えたら打ち切る。
-- 戻り値: data_or_true, error_message
local function fetch_url(url, dest_path, opts)
    opts = opts or {}
    local mods = http_modules()
    if not mods then
        return nil, "通信用モジュール (ltn12) が読み込めません。"
    end
    local deadline_seconds = opts.deadline_seconds
        or opts.total_timeout or 60
    local max_bytes = opts.max_bytes or MAX_ZIP_BYTES
    local started_at = mods.now()
    local function remaining_seconds()
        return deadline_seconds - (mods.now() - started_at)
    end
    local function reset_timeout()
        if mods.socketutil and mods.socketutil.reset_timeout then
            pcall(mods.socketutil.reset_timeout, mods.socketutil)
        end
    end
    local current = url
    for _ = 1, 6 do
        if type(current) ~= "string" then
            return nil, "URLの形式が正しくありません: " .. tostring(url)
        end
        if remaining_seconds() <= 0 then
            if dest_path then os.remove(dest_path) end
            return nil, "通信が時間内に終わりませんでした ("
                .. tostring(deadline_seconds) .. "秒): " .. url
        end
        local scheme = current:match("^(https?)://")
        if not scheme then
            return nil, "URLの形式が正しくありません: " .. current
        end
        local client = scheme == "https" and mods.https or mods.http
        if not client then
            return nil, scheme .. " 通信用モジュールが読み込めません。"
        end
        -- 保存先はタイムアウト設定より先に開く。開けない場合に
        -- set_timeout だけ残る状態を作らない。
        local chunks = {}
        local file, file_closed
        if dest_path then
            file = io.open(dest_path, "wb")
            if not file then
                return nil, "保存先ファイルを開けません: " .. dest_path
            end
        end
        local function close_file()
            if file and not file_closed then
                file_closed = true
                pcall(function() file:close() end)
            end
        end
        -- 本文の受信シンク。サイズ上限と全体デッドラインを
        -- チャンクごとに確認し、超えたら受信を打ち切る。
        local received = 0
        local sink_err
        local function sink(chunk)
            if chunk then
                received = received + #chunk
                if received > max_bytes then
                    sink_err = "取得したデータが大きすぎます (上限 "
                        .. tostring(max_bytes) .. " バイト): " .. current
                    return nil, sink_err
                end
                if remaining_seconds() <= 0 then
                    sink_err = "通信が時間内に終わりませんでした ("
                        .. tostring(deadline_seconds) .. "秒): " .. url
                    return nil, sink_err
                end
                if file then
                    local written, write_err = file:write(chunk)
                    if not written then
                        sink_err = "保存先へ書き込めません: "
                            .. tostring(write_err)
                        return nil, sink_err
                    end
                else
                    chunks[#chunks + 1] = chunk
                end
                return 1
            end
            close_file()
            return 1
        end
        if mods.socketutil and mods.socketutil.set_timeout then
            local block_timeout = opts.block_timeout
                or mods.socketutil.FILE_BLOCK_TIMEOUT or 15
            -- 残り時間より長く待たないよう、通算デッドラインで絞る。
            local remaining = math.max(1,
                math.ceil(remaining_seconds()))
            block_timeout = math.min(block_timeout, remaining)
            pcall(mods.socketutil.set_timeout, mods.socketutil,
                block_timeout, remaining)
        end
        local ok, result, code, headers = pcall(client.request, {
            url = current,
            method = "GET",
            headers = { ["User-Agent"] = "KOReader-PluginUpdater/1.2" },
            sink = sink,
            redirect = false,
        })
        -- どの経路でも必ずタイムアウト設定を戻し、ファイルを閉じる。
        reset_timeout()
        close_file()
        if sink_err then
            if dest_path then os.remove(dest_path) end
            return nil, sink_err
        end
        if not ok then
            if dest_path then os.remove(dest_path) end
            return nil, "通信に失敗しました: " .. tostring(result)
        end
        if result == nil then
            -- LuaSocket側のエラー (timeout / closed 等) は code に入る。
            if dest_path then os.remove(dest_path) end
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
            local body
            if dest_path then
                body = read_file(dest_path, 4096)
                os.remove(dest_path)
            else
                body = table.concat(chunks)
            end
            local detail
            if body and body ~= "" and not looks_like_html(body) then
                detail = body:sub(1, 300)
            end
            return nil, "取得に失敗しました (HTTP "
                .. tostring(code) .. "): " .. current
                .. (detail and ("\n" .. detail) or "")
        end
    end
    if dest_path then os.remove(dest_path) end
    return nil, "リダイレクトが多すぎます: " .. url
end

----------------------------------------------------------------------
-- 非同期HTTP取得 (段階実行)
-- 同期ssl.https.requestはDNS/TLS/受信待ちでUIを塞ぎ、進捗表示の
-- まま止まって見える。接続・TLS・送信・受信をsettimeout(0)で
-- 小さく刻み、合間にscheduleInでUIへ戻す。全体デッドラインと
-- 無進捗タイムアウトの両方で必ず抜け、実際のエラーを返す。
----------------------------------------------------------------------
local function schedule_in(delay, fn)
    if UIManager.scheduleIn then
        local ok, err = pcall(UIManager.scheduleIn, UIManager, delay, fn)
        if ok then return true end
        logger.warn("PluginUpdater: scheduleIn failed:", tostring(err))
    end
    return false
end
local function now_sec()
    local ok, socket = pcall(require, "socket")
    if ok and socket and socket.gettime then return socket.gettime() end
    return os.time()
end
local function parse_url_async(url)
    local scheme, host, port, path = url:match("^(https?)://([^/:]+):?(%d*)(/.*)$")
    if not scheme then
        scheme, host, port = url:match("^(https?)://([^/:]+):?(%d*)$")
        path = "/"
    end
    if not scheme then return nil end
    return { scheme=scheme, host=host, port=tonumber(port) or (scheme=="https" and 443 or 80), path=path }
end
local function trim_async(v) return (v:gsub("^%s+",""):gsub("%s+$","")) end

-- opts: dest_path, max_bytes, deadline_seconds, inactivity_seconds,
--       retries, on_stage(stage, received), on_retry(n, err)
-- on_done(data_or_true, err)  handle.abort()
local function async_http_get(url, opts, on_done)
    opts = opts or {}
    local handle = { aborted=false }
    local started = now_sec()
    local deadline = opts.deadline_seconds or 20
    local inactivity = opts.inactivity_seconds or opts.block_timeout or 8
    local max_retries = opts.retries or 1
    local attempt = 0
    local current_abort = nil
    local finished = false
    local function finish(data, err)
        if finished then return end
        finished = true
        local ok, e = pcall(on_done, data, err)
        if not ok then logger.warn("PluginUpdater: on_done failed:", tostring(e)) end
    end
    handle.abort = function()
        handle.aborted = true
        if current_abort then pcall(current_abort) end
        if opts.dest_path then os.remove(opts.dest_path) end
        finish(nil, "中止しました。")
    end
    local function start_attempt()
        if handle.aborted or finished then return end
        attempt = attempt + 1
        local parsed = parse_url_async(url)
        if not parsed then finish(nil, "URLの形式が正しくありません: "..tostring(url)) return end
        local ok_socket, socket = pcall(require, "socket")
        if not ok_socket or not socket or not socket.tcp then
            finish(nil, "通信用モジュール (socket) が読み込めません。") return
        end
        local conn, file, stage, wrapped_done = nil, nil, "connect", false
        local send_data, send_pos = nil, 1
        local recv_buf, head_done, code, headers = "", false, nil, nil
        local chunks, received, content_remaining, chunked_state = {}, 0, nil, nil
        local chunk_buf, chunk_remaining = "", 0
        local last_progress = now_sec()
        local redirects = opts._redirects or 0
        local function cleanup()
            if file then pcall(function() file:close() end) file=nil end
            if conn then pcall(function() conn:close() end) conn=nil end
        end
        local function fail(err, retryable)
            if stage=="done" or finished then return end
            stage="done" cleanup()
            if opts.dest_path then os.remove(opts.dest_path) end
            if retryable and not handle.aborted and attempt <= max_retries
                    and now_sec()-started < deadline then
                if opts.on_retry then pcall(opts.on_retry, attempt, err) end
                if schedule_in(1, start_attempt) then return end
            end
            finish(nil, err)
        end
        current_abort = function()
            stage="done" cleanup()
        end
        local function succeed()
            if stage=="done" then return end
            stage="done" cleanup()
            if code and code>=200 and code<300 then
                if opts.dest_path then finish(true) else finish(table.concat(chunks)) end
            else
                if opts.dest_path then os.remove(opts.dest_path) end
                local body = table.concat(chunks)
                local detail = trim_async(body:gsub("<[^>]+>"," ")):sub(1,200)
                finish(nil, "取得に失敗しました (HTTP "..tostring(code).."): "..url..(detail~="" and ("\n"..detail) or ""))
            end
        end
        local deliver
        local function feed_chunked(data)
            chunk_buf = chunk_buf .. data
            while true do
                if chunked_state=="size" then
                    local e = chunk_buf:find("\r\n",1,true)
                    if not e then
                        if #chunk_buf>8192 then fail("chunked応答の行が長すぎます") end
                        return stage=="done"
                    end
                    local line = chunk_buf:sub(1,e-1); chunk_buf=chunk_buf:sub(e+2)
                    local size = tonumber(line:match("^%s*(%x+)"),16)
                    if not size then fail("chunked応答の解析に失敗しました: "..line:sub(1,80)) return true end
                    if size==0 then chunked_state="trailer" else chunk_remaining=size chunked_state="data" end
                elseif chunked_state=="data" then
                    if #chunk_buf==0 then return false end
                    local take = math.min(#chunk_buf, chunk_remaining, 8192)
                    if not deliver(chunk_buf:sub(1,take)) then return true end
                    chunk_buf=chunk_buf:sub(take+1); chunk_remaining=chunk_remaining-take
                    if chunk_remaining==0 then chunked_state="crlf" end
                elseif chunked_state=="crlf" then
                    if #chunk_buf<2 then return false end
                    chunk_buf=chunk_buf:sub(3); chunked_state="size"
                else -- trailer
                    local e = chunk_buf:find("\r\n",1,true)
                    if not e then return false end
                    local line = chunk_buf:sub(1,e-1); chunk_buf=chunk_buf:sub(e+2)
                    if line=="" then succeed() return true end
                end
            end
        end
        deliver = function(data)
            if #data==0 then return true end
            received = received + #data
            if received > (opts.max_bytes or MAX_ZIP_BYTES) then
                fail("取得したデータが大きすぎます (上限 "..tostring(opts.max_bytes or MAX_ZIP_BYTES).." バイト): "..url)
                return false
            end
            last_progress = now_sec()
            if opts.on_stage then pcall(opts.on_stage, "recv", received) end
            if opts.dest_path then
                if not file then
                    file = io.open(opts.dest_path, "wb")
                    if not file then fail("保存先ファイルを開けません: "..opts.dest_path) return false end
                end
                local okw, werr = file:write(data)
                if not okw then fail("保存先へ書き込めません: "..tostring(werr)) return false end
            else
                chunks[#chunks+1]=data
            end
            return true
        end
        local feed
        feed = function(data)
            if not head_done then
                recv_buf = recv_buf .. data
                local e = recv_buf:find("\r\n\r\n",1,true)
                if not e then
                    if #recv_buf>65536 then fail("応答ヘッダが大きすぎます") return true end
                    return false
                end
                local head = recv_buf:sub(1,e-1); local rest = recv_buf:sub(e+4); recv_buf=""
                code = tonumber(head:match("^HTTP/%d%.%d%s+(%d+)"))
                headers = {}
                for line in head:gmatch("[^\r\n]+") do
                    local k,v = line:match("^([^:]+):%s*(.*)$")
                    if k then headers[k:lower()]=trim_async(v) end
                end
                if not code then fail("応答を解釈できません: "..head:sub(1,120)) return true end
                head_done=true; last_progress=now_sec()
                local loc = headers["location"]
                if loc and code>=300 and code<400 then
                    if redirects>=5 then fail("リダイレクトが多すぎます: "..url) return true end
                    stage="done" cleanup()
                    local next_opts={} for k,v in pairs(opts) do next_opts[k]=v end
                    next_opts._redirects=redirects+1
                    next_opts.deadline_seconds=math.max(1, deadline-(now_sec()-started))
                    local next_url = resolve_url(url, loc)
                    local h = async_http_get(next_url, next_opts, function(d,err) finish(d,err) end)
                    current_abort = h.abort
                    handle.abort = function() handle.aborted=true h.abort() end
                    return true
                end
                local te = (headers["transfer-encoding"] or ""):lower()
                if te:find("chunked",1,true) then chunked_state="size"
                elseif headers["content-length"] then content_remaining=tonumber(headers["content-length"]) end
                if content_remaining and content_remaining>(opts.max_bytes or MAX_ZIP_BYTES) then
                    fail("取得したデータが大きすぎます (上限 "..tostring(opts.max_bytes or MAX_ZIP_BYTES).." バイト): "..url) return true
                end
                if rest~="" then return feed(rest) end
                if content_remaining==0 then succeed() return true end
                return false
            end
            if chunked_state then return feed_chunked(data)
            elseif content_remaining then
                local take=math.min(#data, content_remaining)
                if not deliver(data:sub(1,take)) then return true end
                content_remaining=content_remaining-take
                if content_remaining<=0 then succeed() return true end
                return false
            else
                return not deliver(data)
            end
        end
        local function build_request()
            local lines={ "GET "..parsed.path.." HTTP/1.1",
                "Host: "..parsed.host..(parsed.port~=(parsed.scheme=="https" and 443 or 80) and (":"..parsed.port) or ""),
                "User-Agent: KOReader-PluginUpdater/1.9", "Connection: close" }
            return table.concat(lines,"\r\n").."\r\n\r\n"
        end
        local step
        step = function()
            if handle.aborted or finished or stage=="done" then return end
            local ok_step, step_err = pcall(function()
                if now_sec()-started > deadline then
                    fail("通信が時間内に終わりませんでした ("..tostring(deadline).."秒): "..url, false) return
                end
                if now_sec()-last_progress > inactivity then
                    fail("通信が"..tostring(inactivity).."秒以上進まなかったため中断しました (段階: "..stage.."): "..url, true) return
                end
                local slice_start, slice_bytes = now_sec(), 0
                while stage~="done" and not handle.aborted do
                    if stage=="connect" then
                        if not conn then
                            if opts.on_stage then pcall(opts.on_stage,"connect",received) end
                            local ok_tcp, tcp = pcall(socket.tcp)
                            if not ok_tcp or not tcp then fail("ソケットを作れません") return end
                            conn=tcp; pcall(conn.settimeout, conn, 0)
                            local okc, err = conn:connect(parsed.host, parsed.port)
                            if okc or err=="already connected" then
                                stage = parsed.scheme=="https" and "handshake" or "send"
                                if stage=="send" then send_data=build_request() end
                                last_progress=now_sec()
                            elseif err=="timeout" or err=="Operation already in progress" then break
                            else fail("接続に失敗しました: "..tostring(err), true) return end
                        else
                            local writable=false
                            if socket.select then
                                local ok_sel,_,sendt=pcall(socket.select,nil,{conn},0)
                                writable=ok_sel and sendt and sendt[1]==conn
                            end
                            local ok_peer, peer = pcall(conn.getpeername, conn)
                            if ok_peer and peer then
                                stage = parsed.scheme=="https" and "handshake" or "send"
                                if stage=="send" then send_data=build_request() end
                                last_progress=now_sec()
                            elseif writable then fail("接続に失敗しました (相手に届きません)", true) return
                            else break end
                        end
                    elseif stage=="handshake" then
                        if not wrapped_done then
                            if opts.on_stage then pcall(opts.on_stage,"handshake",received) end
                            local ok_ssl, ssl = pcall(require,"ssl")
                            if not ok_ssl or not ssl or not ssl.wrap then fail("TLS用モジュール (ssl) が読み込めません") return end
                            local ok_wrap, wrapped, werr = pcall(ssl.wrap, conn, { mode="client", protocol="any", verify="none",
                                options={"all","no_sslv2","no_sslv3","no_tlsv1"} })
                            if not ok_wrap or not wrapped then fail("TLS接続を作れません: "..tostring(wrapped or werr)) return end
                            conn=wrapped; wrapped_done=true
                            if conn.sni then pcall(conn.sni, conn, parsed.host) end
                            pcall(conn.settimeout, conn, 0)
                        end
                        local okh, herr = conn:dohandshake()
                        if okh then stage="send"; send_data=build_request(); last_progress=now_sec()
                        elseif herr=="wantread" or herr=="wantwrite" or herr=="timeout" then break
                        else fail("TLSハンドシェイクに失敗しました: "..tostring(herr), true) return end
                    elseif stage=="send" then
                        if opts.on_stage then pcall(opts.on_stage,"send",received) end
                        local sent, serr, partial = conn:send(send_data, send_pos)
                        if sent then
                            send_pos=sent+1; last_progress=now_sec()
                            if send_pos>#send_data then stage="recv" end
                        elseif serr=="timeout" or serr=="wantwrite" or serr=="wantread" then
                            if partial then send_pos=partial+1 end break
                        else fail("送信に失敗しました: "..tostring(serr), true) return end
                    elseif stage=="recv" then
                        local data, rerr, partial = conn:receive(8192)
                        if data then
                            last_progress=now_sec(); slice_bytes=slice_bytes+#data
                            if feed(data) then return end
                        elseif partial and #partial>0 then
                            last_progress=now_sec(); slice_bytes=slice_bytes+#partial
                            if feed(partial) then return end
                            if rerr=="closed" then
                                if head_done and not chunked_state and not content_remaining then succeed()
                                else fail("接続が途中で切れました", true) end
                                return
                            end
                            break
                        elseif rerr=="timeout" or rerr=="wantread" or rerr=="wantwrite" then break
                        elseif rerr=="closed" then
                            if head_done and not chunked_state and (not content_remaining or content_remaining==0) then succeed()
                            else fail("接続が途中で切れました", true) end
                            return
                        else fail("受信に失敗しました: "..tostring(rerr), true) return end
                    end
                    if now_sec()-slice_start>0.02 or slice_bytes>131072 then break end
                end
            end)
            if not ok_step then fail("内部エラーで中断しました: "..tostring(step_err)) return end
            if stage~="done" and not handle.aborted and not finished then
                if not schedule_in(0.05, step) then fail("処理の再予約に失敗したため中断しました (scheduleIn)") end
            end
        end
        if not schedule_in(0.01, step) then fail("処理の予約に失敗したため中断しました (scheduleIn)") end
    end
    start_attempt()
    return handle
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

-- 展開済みフォルダの件数と合計サイズが上限内か確認する
-- (事前検証できないフォールバック展開の後始末用)。
-- 戻り値: true / nil, error
local function check_extracted_limits(dir)
    local state = { count = 0, bytes = 0 }
    local function walk(path)
        local attr = lfs.attributes(path)
        if not attr then return true end
        if attr.mode ~= "directory" then
            state.count = state.count + 1
            state.bytes = state.bytes + (attr.size or 0)
            return state.count <= MAX_EXTRACT_ENTRIES
                and state.bytes <= MAX_EXTRACT_BYTES
        end
        local ok, iter, dir_obj = pcall(lfs.dir, path)
        if not ok or not iter then return false end
        for entry in iter, dir_obj do
            if entry ~= "." and entry ~= ".." then
                if not walk(path .. "/" .. entry) then return false end
            end
        end
        return true
    end
    if walk(dir) then return true end
    return nil, "zipの展開結果が大きすぎます (上限 "
        .. tostring(MAX_EXTRACT_ENTRIES) .. "件 / "
        .. tostring(MAX_EXTRACT_BYTES) .. " バイト)。"
end

-- zipを staging_dir へ展開する。件数と展開後サイズに上限を設け、
-- 超えたら途中まで展開した分も消して中止する。
-- 戻り値: true / nil, error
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
            remove_tree(staging_dir)
            return nil, "zipを開けません: " .. tostring(err)
        end
        local extract_err
        local entry_count = 0
        local extracted_bytes = 0
        for entry in arc:iterate() do
            entry_count = entry_count + 1
            if entry_count > MAX_EXTRACT_ENTRIES then
                extract_err = "zip内のファイル数が多すぎます (上限 "
                    .. tostring(MAX_EXTRACT_ENTRIES) .. "件)。"
                break
            end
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
                -- 展開前に申告サイズで上限を確認する。サイズが
                -- 読めない場合は展開後に実サイズで確認する。
                local declared_size = tonumber(entry.size)
                if declared_size then
                    extracted_bytes = extracted_bytes + declared_size
                    if extracted_bytes > MAX_EXTRACT_BYTES then
                        extract_err = "zipの展開結果が大きすぎます (上限 "
                            .. tostring(MAX_EXTRACT_BYTES) .. " バイト)。"
                        break
                    end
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
                if not declared_size then
                    extracted_bytes = extracted_bytes
                        + (file_size(dest) or 0)
                    if extracted_bytes > MAX_EXTRACT_BYTES then
                        extract_err = "zipの展開結果が大きすぎます (上限 "
                            .. tostring(MAX_EXTRACT_BYTES) .. " バイト)。"
                        break
                    end
                end
            end
        end
        pcall(function() arc:close() end)
        if extract_err then
            remove_tree(staging_dir)
            return nil, extract_err
        end
        return true
    end
    -- 古いKOReader (2025.08より前) 向けフォールバック。
    -- この経路ではzip内パスの事前検証ができないため、
    -- 展開後の検証 (main.lua / _meta.lua / 名前 / バージョン) で守る。
    -- 件数・サイズは展開後に確認し、超えていれば消して中止する。
    if Device and type(Device.unpackArchive) == "function" then
        local ok, result = pcall(Device.unpackArchive, Device,
            zip_path, staging_dir, false)
        if not (ok and result) then
            remove_tree(staging_dir)
            return nil, "zipの展開に失敗しました。"
        end
        local within, limit_err = check_extracted_limits(staging_dir)
        if not within then
            remove_tree(staging_dir)
            return nil, limit_err
        end
        return true
    end
    remove_tree(staging_dir)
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

-- 1件のプラグインを段階実行で更新する。
-- 段階: ダウンロード(非同期) → 照合 → 展開・検証 → 入れ替え。
-- 各段階の合間にUIへ制御を戻し、進捗に段階を表示する。
-- on_done(ok, err)。戻り値は中止用ハンドル。
function PluginUpdater:installUpdateAsync(entry, source, progress, on_done)
    if type(source) == "string" then
        source = { kind = "url", manifest_url = source }
    end
    local handle = { aborted = false }
    local function done(ok, err)
        local ok_cb, e = pcall(on_done, ok, err)
        if not ok_cb then logger.warn("PluginUpdater: install done failed:", tostring(e)) end
    end
    local plugins_dir = self:pluginsDir()
    local cache_dir = self:cacheDir()
    local backup_dir = self:backupDir()
    if not plugins_dir or not cache_dir or not backup_dir then
        done(nil, "KOReaderのデータフォルダが取得できません。") return handle
    end
    if not ensure_dir(plugins_dir) or not ensure_dir(cache_dir)
            or not ensure_dir(backup_dir) then
        done(nil, "必要なフォルダを作れません。") return handle
    end
    local zip_path = cache_dir .. "/" .. entry.name .. ".koplugin.zip"
    local staging_dir = cache_dir .. "/staging-" .. entry.name
    local target_dir = plugins_dir .. "/" .. entry.name .. ".koplugin"
    local zip_url = resolve_url(source.manifest_url, entry.zip_url)
    local function stage(fn)
        if handle.aborted then done(nil, "中止しました。") return end
        if not schedule_in(0.05, function()
            if handle.aborted then done(nil, "中止しました。") return end
            local ok, err = pcall(fn)
            if not ok then done(nil, tostring(err)) end
        end) then
            done(nil, "処理の予約に失敗しました (scheduleIn)。")
        end
    end
    progress(entry.fullname .. " をダウンロード中…\n段階: 接続中")
    local last_dl_shown, last_dl_stage = 0, nil
    local dl = async_http_get(zip_url, {
        dest_path = zip_path,
        inactivity_seconds = ZIP_DOWNLOAD_BLOCK_TIMEOUT_SECONDS,
        deadline_seconds = ZIP_DOWNLOAD_DEADLINE_SECONDS,
        max_bytes = MAX_ZIP_BYTES,
        retries = 1,
        on_stage = function(st, received)
            -- 受信のたびに進捗ダイアログを作り直すと再描画が重い。
            -- 段階が変わった時と0.5秒ごとのみに絞る (heartbeatは
            -- progress側で間引かれるため、ここで落としてもよい)。
            local t = now_sec()
            if st == last_dl_stage and t - last_dl_shown < 0.5 then
                return
            end
            last_dl_stage, last_dl_shown = st, t
            progress(string.format("%s をダウンロード中…\n段階: %s / %.1f MB受信",
                entry.fullname, st, (received or 0) / 1048576))
        end,
        on_retry = function(n, err)
            progress(entry.fullname .. " をダウンロード中…\n再試行します ("
                .. n .. "回目)\n" .. tostring(err))
        end,
    }, function(fetched, fetch_err)
        if handle.aborted then os.remove(zip_path) done(nil, "中止しました。") return end
        if not fetched then done(nil, fetch_err) return end
        progress(entry.fullname .. " の内容を照合中…")
        stage(function()
            local zip_size = file_size(zip_path)
            if not zip_size or zip_size > MAX_ZIP_BYTES then
                os.remove(zip_path)
                done(nil, "ダウンロードしたzipが大きすぎます (上限 "
                    .. tostring(MAX_ZIP_BYTES) .. " バイト)。") return
            end
            local data = read_file(zip_path)
            if not data then
                os.remove(zip_path)
                done(nil, "ダウンロードしたzipが読めません。") return
            end
            if looks_like_html(data) then
                os.remove(zip_path)
                done(nil, "zipではなくWebページが返りました: " .. zip_url) return
            end
            if data:sub(1, 2) ~= "PK" then
                os.remove(zip_path)
                done(nil, "ダウンロードしたファイルがzipではありません。") return
            end
            if entry.sha256 then
                progress(entry.fullname .. " のハッシュを照合中…")
                local digest = sha256_hex(data)
                if digest ~= entry.sha256 then
                    os.remove(zip_path)
                    done(nil, "sha256が一致しません。更新を中止しました。\n"
                        .. "期待値: " .. entry.sha256 .. "\n実際: " .. digest)
                    return
                end
            end
            data = nil
            progress(entry.fullname .. " を展開・検証中…")
            stage(function()
                local extracted, extract_err = extract_zip(zip_path, staging_dir, entry.name)
                if not extracted then os.remove(zip_path) done(nil, extract_err) return end
                local valid, valid_err = validate_staged(staging_dir, entry)
                if not valid then
                    remove_tree(staging_dir); os.remove(zip_path)
                    done(nil, valid_err) return
                end
                progress(entry.fullname .. " を入れ替え中…")
                stage(function()
                    local backup_path
                    if is_dir(target_dir) then
                        backup_path = backup_dir .. "/" .. entry.name
                            .. ".koplugin.bak-" .. os.date("%Y%m%d%H%M%S")
                        if is_dir(backup_path) then
                            backup_path = backup_path .. "-" .. tostring(os.time() % 1000)
                        end
                        if not move_tree(target_dir, backup_path) then
                            remove_tree(staging_dir)
                            done(nil, "現在のプラグインをバックアップへ退避できません。") return
                        end
                    end
                    local staged_plugin = staging_dir .. "/" .. entry.name .. ".koplugin"
                    if not move_tree(staged_plugin, target_dir) then
                        remove_tree(target_dir)
                        if backup_path and is_dir(backup_path) then
                            move_tree(backup_path, target_dir)
                        end
                        remove_tree(staging_dir)
                        done(nil, "新しいプラグインを配置できませんでした。元の状態へ戻しました。")
                        return
                    end
                    remove_tree(staging_dir)
                    os.remove(zip_path)
                    self:pruneBackups(entry.name, 2)
                    done(true)
                end)
            end)
        end)
    end)
    handle.abort = function()
        handle.aborted = true
        if dl then dl.abort() end
    end
    return handle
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
-- 起動時自動処理の直列ロック (共通プロトコルは定数の節を参照)
-- ローカルバックアップは凍結中のためこのロックに参加しない。
-- その分は従来のバックアップ完了待ち (下の節) で譲る。
----------------------------------------------------------------------
local serial_state = {
    held = false,
    path = nil,
    start = nil,        -- 自分が書いた開始時刻 (所有確認に使う)
    generation = 0,     -- heartbeatタイマーの世代管理
    last_heartbeat = 0, -- ロック更新時刻を最後に新しくした時刻
    last_activity = 0,  -- 段階が最後に進んだ時刻
}

local function serial_lock_path()
    local ok, dir = pcall(function()
        return DataStorage:getSettingsDir() end)
    if not ok or type(dir) ~= "string" or dir == "" then return nil end
    return (dir:gsub("/+$", "")) .. "/" .. SERIAL_LOCK_FILENAME
end

-- ロックファイルを読む。無ければ nil。読めない・形式不正でも
-- 存在する場合は owner=nil のまま返し、更新時刻だけで判定する
-- (新しいロックを形式不正を理由に奪わないため)。
local function read_serial_lock(path)
    local attr = path and lfs.attributes(path) or nil
    if not attr then return nil end
    local info = { mtime = attr.modification or 0 }
    local f = io.open(path, "rb")
    if f then
        local content = f:read(256)
        f:close()
        if type(content) == "string" then
            local owner, start = content:match("^([^\r\n]+)\r?\n(%d+)")
            if owner then
                info.owner = (owner:gsub("^%s+", ""):gsub("%s+$", ""))
                info.start = tonumber(start)
            end
        end
    end
    return info
end

local function write_serial_lock(path, start, exclusive)
    local mode = exclusive and "wx" or "w"
    local ok_open, f = pcall(io.open, path, mode)
    if not ok_open then f = nil end
    if not f and exclusive and not lfs.attributes(path) then
        -- "wx" (排他作成) が使えない環境では通常作成へ倒す。
        -- ファイルが無いことは確認済みなので競合は増えない。
        local ok2, f2 = pcall(io.open, path, "w")
        if ok2 then f = f2 end
    end
    if not f then return false end
    local ok_write = f:write(SERIAL_LOCK_OWNER .. "\n"
        .. tostring(start) .. "\n")
    local ok_close = f:close()
    if not ok_write or not ok_close then return false end
    -- 書いた直後に読み直し、同時取得で上書きされていないか確かめる。
    local info = read_serial_lock(path)
    return info ~= nil and info.owner == SERIAL_LOCK_OWNER
        and info.start == start
end

local serial_heartbeat -- 前方宣言 (タイマーから呼ぶ)
local function start_serial_heartbeat_timer(generation, start)
    local function tick()
        if not serial_state.held
                or serial_state.generation ~= generation
                or serial_state.start ~= start then
            return
        end
        if now_sec() - serial_state.last_activity
                <= SERIAL_HEARTBEAT_ACTIVITY_SECONDS then
            serial_heartbeat(true)
        else
            logger.warn("PluginUpdater: serial lock heartbeat stopped"
                .. " (no stage progress); lock will go stale")
            return
        end
        if not schedule_in(SERIAL_HEARTBEAT_TIMER_SECONDS, tick) then
            logger.warn("PluginUpdater: serial heartbeat timer"
                .. " could not be rescheduled")
        end
    end
    schedule_in(SERIAL_HEARTBEAT_TIMER_SECONDS, tick)
end

-- ロック取得を1回試みる。
-- 戻り値: true, previous_info (奪った/取り替えた相手。無ければnil)
--         false, holder_info (他者が保持中)
-- force=true は手動実行用: 他者が保持中でも取り替えて開始する。
-- ロック場所が取得できない環境では、処理自体は止めずに
-- ロック無しで進む (単体動作を壊さないため)。
local function try_acquire_serial(force)
    if serial_state.held then
        local info = read_serial_lock(serial_state.path)
        if info and info.owner == SERIAL_LOCK_OWNER
                and info.start == serial_state.start then
            serial_state.last_activity = now_sec()
            return true, nil
        end
        -- 自分のロックが奪われていた。保持状態を捨てて取り直す。
        serial_state.held = false
        serial_state.generation = serial_state.generation + 1
    end
    local path = serial_lock_path()
    if not path then
        logger.warn("PluginUpdater: settings dir unavailable;"
            .. " running without serial lock")
        return true, nil
    end
    local now = os.time()
    local info = read_serial_lock(path)
    local previous = nil
    if info then
        local age = now - (info.mtime or 0)
        if age < SERIAL_LOCK_STALE_SECONDS and not force then
            return false, info
        end
        previous = info
        info._fresh = age < SERIAL_LOCK_STALE_SECONDS
        if age >= SERIAL_LOCK_STALE_SECONDS then
            logger.warn("PluginUpdater: taking over stale serial lock"
                .. " from", tostring(info.owner),
                "age", tostring(age))
        else
            logger.warn("PluginUpdater: manual run takes over serial"
                .. " lock from", tostring(info.owner))
        end
    end
    if not write_serial_lock(path, now, info == nil) then
        -- 同時に他者が作った可能性がある。読み直して保持者を返す。
        local holder = read_serial_lock(path)
        if holder and not force
                and now - (holder.mtime or 0)
                    < SERIAL_LOCK_STALE_SECONDS then
            return false, holder
        end
        if not force then return false, holder end
        if not write_serial_lock(path, now, false) then
            logger.warn("PluginUpdater: could not write serial lock;"
                .. " running without it")
            return true, previous
        end
    end
    serial_state.held = true
    serial_state.path = path
    serial_state.start = now
    serial_state.generation = serial_state.generation + 1
    serial_state.last_heartbeat = now_sec()
    serial_state.last_activity = now_sec()
    start_serial_heartbeat_timer(serial_state.generation, now)
    return true, previous
end

-- 段階の区切りで呼ぶ。ロックの更新時刻を新しくし、他者が
-- 残骸と誤認して奪わないようにする。ファイル書き換えは
-- 30秒に1回までに間引く (活動時刻の記録は毎回行う)。
-- 自分のロックでなくなっていたら保持を諦め、相手のロックには
-- 触らない。force=true はタイマーからの延命用。
serial_heartbeat = function(force)
    if not serial_state.held then return false end
    local t = now_sec()
    if not force then serial_state.last_activity = t end
    if not force
            and t - serial_state.last_heartbeat
                < SERIAL_HEARTBEAT_THROTTLE_SECONDS then
        return true
    end
    local info = read_serial_lock(serial_state.path)
    if not info or info.owner ~= SERIAL_LOCK_OWNER
            or info.start ~= serial_state.start then
        logger.warn("PluginUpdater: serial lock lost to",
            tostring(info and info.owner))
        serial_state.held = false
        serial_state.generation = serial_state.generation + 1
        return false
    end
    local now = os.time()
    local touched = false
    if type(lfs.touch) == "function" then
        local ok, ret = pcall(lfs.touch, serial_state.path, now, now)
        touched = ok and ret ~= nil
    end
    if not touched then
        -- touchが無い/効かない環境では同じ内容を書き直す。
        if not write_serial_lock(serial_state.path,
                serial_state.start, false) then
            logger.warn("PluginUpdater: serial lock heartbeat failed")
            return false
        end
    end
    serial_state.last_heartbeat = t
    return true
end

-- 自分のロックの場合だけ消す。expected_start を渡すと、その
-- 取得分でなければ消さない (中止後に手動実行が取り替えた
-- ロックを、遅れて来た自動確認の後始末で消さないため)。
local function release_serial(expected_start)
    if not serial_state.held then return end
    if expected_start ~= nil
            and serial_state.start ~= expected_start then
        return
    end
    local path, start = serial_state.path, serial_state.start
    serial_state.held = false
    serial_state.path, serial_state.start = nil, nil
    serial_state.generation = serial_state.generation + 1
    local info = read_serial_lock(path)
    if info and info.owner == SERIAL_LOCK_OWNER
            and info.start == start then
        os.remove(path)
    end
end

-- ロックが取れるまで10秒ごとに再確認して待つ (自動処理用)。
-- max_wait 秒待っても取れなければ on_timeout(holder_info)。
-- progress があれば順番待ちの段階と保持者を表示する。
-- 戻り値: 中止用ハンドル (abortで待機をやめる。ロックは持たない)
local function wait_for_serial(progress, max_wait,
        on_acquired, on_timeout)
    local handle = { aborted = false }
    local started = now_sec()
    local function poll()
        if handle.aborted then return end
        local acquired, info = try_acquire_serial(false)
        if handle.aborted then
            if acquired then release_serial(serial_state.start) end
            return
        end
        if acquired then on_acquired(info) return end
        local elapsed = now_sec() - started
        if elapsed >= max_wait then
            on_timeout(info)
            return
        end
        if progress then
            progress(string.format(
                "順番待ち中…\n段階: 他の自動処理（%s）と重ならないよう待機中 / %d秒経過",
                tostring(info and info.owner or "不明"),
                math.floor(elapsed)))
        end
        if not schedule_in(SERIAL_LOCK_POLL_SECONDS, poll) then
            on_timeout(info)
        end
    end
    poll()
    handle.abort = function() handle.aborted = true end
    return handle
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

-- 実行中状態はインスタンスではなくモジュールで共有する。
-- ファイルマネージャと読書画面で別インスタンスになっても、
-- 二重実行やシールド・進捗の取り残しが起きないようにするため。
local run_state = {
    running = false,
    input_shield = nil,
    progress_dialog = nil,
}

function PluginUpdater:showInputShield()
    if run_state.input_shield or not InputShield then return end
    local ok, shield = pcall(function() return InputShield:new{} end)
    if ok and shield then
        run_state.input_shield = shield
        local shown, show_err = pcall(UIManager.show, UIManager, shield)
        if not shown then
            run_state.input_shield = nil
            logger.warn("PluginUpdater: show input shield failed:",
                show_err)
        end
    end
end

function PluginUpdater:hideInputShield()
    if run_state.input_shield then
        local shield = run_state.input_shield
        run_state.input_shield = nil
        pcall(function() UIManager:close(shield) end)
    end
end

-- 進捗ダイアログ。段階ごとにラベルを差し替えて描き直す。
-- on_cancel がある場合はタップで中止できる。
function PluginUpdater:showProgress(label, on_cancel)
    self:hideProgress()
    local dialog = InfoMessage:new{
        text = label .. (on_cancel
            and "\nタップで中止できます。"
            or "\n終わるまで画面は操作できません。"),
        dismissable = on_cancel ~= nil,
        modal = true,
        dismiss_callback = on_cancel,
    }
    run_state.progress_dialog = dialog
    local shown, show_err = pcall(UIManager.show, UIManager, dialog)
    if not shown then
        run_state.progress_dialog = nil
        error(show_err)
    end
    pcall(function() UIManager:forceRePaint() end)
end

function PluginUpdater:hideProgress()
    if run_state.progress_dialog then
        local dialog = run_state.progress_dialog
        run_state.progress_dialog = nil
        dialog.dismiss_callback = nil
        pcall(function() UIManager:close(dialog) end)
    end
end

-- 段階実行の共通枠 (手動の更新確認・更新実行用)。ロック・
-- シールド・進捗を保持し、finish で必ず解除する。cancel は
-- 現在の段階へ伝える。手動実行は直列ロックの順番待ちをせず
-- 即開始するが、実行中はロックを持つため後から来る自動処理は
-- 割り込めない。自動確認が待機・実行中なら、手動を優先して
-- そちらを中止する (同じ確認を二重に走らせないため)。
function PluginUpdater:beginStaged(title)
    if run_state.running then
        showInfo("すでに実行中です。", 3)
        return nil
    end
    if cancel_auto_check then pcall(cancel_auto_check) end
    local _, previous = try_acquire_serial(true)
    local lock_start = serial_state.held and serial_state.start or nil
    run_state.running = true
    local ctx = { cancelled = false, cancel_fn = nil, label = nil,
        _finished = false, _lock_start = lock_start }
    local first_label = title
    if previous and previous._fresh and previous.owner
            and previous.owner ~= SERIAL_LOCK_OWNER then
        first_label = title
            .. "\n他の自動処理（" .. tostring(previous.owner)
            .. "）が実行中でしたが、手動のため開始します。"
            .. "終わるまで次の自動処理は順番待ちします。"
    end
    local ok_setup, setup_err = pcall(function()
        self:showInputShield()
        self:showProgress(first_label, function()
            ctx.cancelled = true
            if ctx.cancel_fn then pcall(ctx.cancel_fn) end
        end)
        ctx.label = first_label
    end)
    if not ok_setup then
        run_state.running = false
        release_serial(lock_start)
        pcall(function() self:hideProgress() end)
        pcall(function() self:hideInputShield() end)
        showInfo("処理を開始できませんでした。\n" .. tostring(setup_err), 6)
        return nil
    end
    function ctx.progress(label)
        -- 段階の区切りとしてheartbeatする (書き換えは間引き済み)。
        serial_heartbeat()
        if label == ctx.label and run_state.progress_dialog then
            return
        end
        ctx.label = label
        pcall(function()
            self:showProgress(label, function()
                ctx.cancelled = true
                if ctx.cancel_fn then pcall(ctx.cancel_fn) end
            end)
        end)
    end
    function ctx.finish()
        if ctx._finished then return end
        ctx._finished = true
        ctx.cancel_fn = nil
        pcall(function() self:hideProgress() end)
        pcall(function() self:hideInputShield() end)
        run_state.running = false
        release_serial(ctx._lock_start)
    end
    return ctx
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
    if type(url) == "string" and url ~= ""
            and not is_legacy_drive_url(url) then
        return url
    end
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
end

-- 旧版のGoogle Drive／ローカルフォルダ方式の設定を削除する。
-- 更新元URLにDriveのURLが残っている場合も消して既定へ戻す。
function PluginUpdater:cleanupLegacySettings()
    for _, key in ipairs(LEGACY_SETTING_KEYS) do
        if G_reader_settings:readSetting(key) ~= nil then
            G_reader_settings:saveSetting(key, nil)
        end
    end
    local url = G_reader_settings:readSetting(SETTING_MANIFEST_URL)
    if is_legacy_drive_url(url) then
        G_reader_settings:saveSetting(SETTING_MANIFEST_URL, nil)
    end
end

-- 現在の更新元。manifest.json のURL方式のみ。
function PluginUpdater:currentSource()
    return { kind = "url", manifest_url = self:manifestUrl() }
end


----------------------------------------------------------------------
-- ローカルバックアップとの重なり回避 (相手は凍結中のため変更せず、
-- こちら側で譲る)。自動バックアップは起動20秒後・1日1回で
-- zip作成が同期処理のため、重なると画面が止まって見える。
-- 判定: 設定キーと作成中一時ファイル localbackup-*.zip.tmp。
-- 落ちて残った一時ファイルは、更新が止まっていれば残骸として
-- 待たずに進む (次回も同じ所で止まらないため)。
----------------------------------------------------------------------
local function backup_state()
    local ok_dir, data_dir = pcall(function()
        return DataStorage:getDataDir() end)
    if not ok_dir or type(data_dir) ~= "string" then return "unknown" end
    if not lfs.attributes(data_dir
            .. "/plugins/localbackup.koplugin/main.lua") then
        return "absent"
    end
    local enabled = G_reader_settings:readSetting("localbackup_auto_daily")
    if enabled == false then return "disabled" end
    local today = os.date("%Y-%m-%d")
    local last = tonumber(G_reader_settings:readSetting(
        "localbackup_last_backup"))
    if last and os.date("%Y-%m-%d", last) == today then return "done" end
    local attempt = G_reader_settings:readSetting(
        "localbackup_last_auto_attempt")
    if attempt == today then return "attempted" end
    return "pending"
end
local function backup_tmp_info()
    local folder = G_reader_settings:readSetting("localbackup_folder")
    if type(folder) ~= "string" or folder == "" then
        local ok_dir, data_dir = pcall(function()
            return DataStorage:getDataDir() end)
        if not ok_dir or type(data_dir) ~= "string" then return nil end
        folder = data_dir .. "/backups"
    end
    folder = folder:gsub("/+$", "")
    local newest = nil
    local ok = pcall(function()
        for name in lfs.dir(folder) do
            if type(name) == "string"
                    and (name:match("^localbackup%-.*%.zip%.tmp$")
                        or name:match("^snapshot%-.*%.zip%.tmp$")) then
                local attr = lfs.attributes(folder .. "/" .. name)
                if attr and (not newest
                        or (attr.modification or 0) > newest.mtime) then
                    newest = { size = attr.size or 0,
                        mtime = attr.modification or 0 }
                end
            end
        end
    end)
    if not ok then return nil end
    return newest
end
-- いま自動バックアップが動いていそうか (直列ロック取得直後の
-- 再確認用)。ロック待ちの間にバックアップが始まっていたら、
-- ロックを返してバックアップ待ちへ戻るために使う。作成中
-- 一時ファイルの更新が止まっていれば残骸として動いていない
-- 扱いにする (wait_for_backup の残骸判定と揃える)。
local function backup_is_active()
    local tmp = backup_tmp_info()
    if tmp and os.time() - tmp.mtime < 30 then return true end
    return backup_state() == "pending"
        and os.time() - plugin_init_at < 90
end
-- バックアップが終わるまで段階的に待ってから next_fn を呼ぶ。
-- progress があれば待機段階を表示する。最大 max_wait 秒。
-- 戻り値: 中止用ハンドル
local function wait_for_backup(progress, max_wait, next_fn)
    local handle = { aborted = false }
    local started = now_sec()
    local last_sig, last_change = nil, now_sec()
    local function poll()
        if handle.aborted then return end
        local state = backup_state()
        local tmp = backup_tmp_info()
        local now = now_sec()
        local sig = tmp and (tmp.size .. ":" .. tmp.mtime) or nil
        if sig ~= last_sig then last_sig = sig last_change = now end
        local tmp_active = tmp ~= nil
            and os.time() - tmp.mtime < 1800
            and now - last_change < 30
        local pending_soon = state == "pending"
            and os.time() - plugin_init_at < 90
        if not tmp_active and not pending_soon then
            next_fn() return
        end
        if now - started > max_wait then
            next_fn() return
        end
        if progress then
            progress(string.format(
                "バックアップ完了待ち…\n段階: 自動バックアップと重ならないよう待機中 / %d秒経過",
                math.floor(now - started)))
        end
        if not schedule_in(2, poll) then next_fn() end
    end
    if not schedule_in(0.01, poll) then next_fn() end
    handle.abort = function() handle.aborted = true end
    return handle
end

-- 更新元からマニフェスト本文を非同期・段階実行で取得する。
-- on_done(text, err)。戻り値は中止用ハンドル。
function PluginUpdater:fetchManifestAsync(source, progress, fetch_opts, on_done)
    local opts = {
        inactivity_seconds = MANUAL_MANIFEST_BLOCK_TIMEOUT_SECONDS,
        deadline_seconds = MANUAL_MANIFEST_DEADLINE_SECONDS,
        max_bytes = MAX_MANIFEST_BYTES,
        retries = 1,
    }
    if type(fetch_opts) == "table" then
        for k, v in pairs(fetch_opts) do opts[k] = v end
    end
    local started = now_sec()
    local stage_names = { connect="接続中", handshake="TLS接続中",
        send="送信中", recv="受信中" }
    local last_shown = 0
    opts.on_stage = function(stage, received)
        serial_heartbeat()
        if not progress then return end
        local t = now_sec()
        if t - last_shown < 0.5 and stage ~= "connect" then return end
        last_shown = t
        progress(string.format("マニフェストを取得中…\n段階: %s / %d秒経過 / %dバイト",
            stage_names[stage] or stage,
            math.floor(t - started), received or 0))
    end
    opts.on_retry = function(n, err)
        if progress then
            progress(string.format(
                "マニフェストを取得中…\n通信が止まったため再試行します (%d回目)\n%s",
                n, tostring(err)))
        end
    end
    if progress then progress("マニフェストを取得中…\n段階: 接続中 / 0秒経過") end
    return async_http_get(source.manifest_url, opts, function(text, err)
        if not text then on_done(nil, err) return end
        if looks_like_html(text) then
            on_done(nil, "マニフェストではなくWebページが返りました: "
                .. source.manifest_url)
            return
        end
        on_done(text)
    end)
end

function PluginUpdater:init()
    pcall(function() self:cleanupLegacySettings() end)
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
    if not source then showInfo(source_err, 6) return end
    local ctx = self:beginStaged("更新情報を取得中…")
    if not ctx then return end
    local handle
    local wait_handle = wait_for_backup(ctx.progress, 600, function()
    if ctx.cancelled then
        ctx.finish()
        showInfo("更新確認を中止しました。もう一度実行できます。", 4)
        return
    end
    handle = self:fetchManifestAsync(source, ctx.progress, nil,
        function(text, fetch_err)
            ctx.cancel_fn = nil
            if ctx.cancelled then
                ctx.finish()
                showInfo("更新確認を中止しました。もう一度実行できます。", 4)
                return
            end
            if not text then
                ctx.finish()
                showInfo("更新確認に失敗しました。\n" .. tostring(fetch_err)
                    .. "\nもう一度「更新を確認する」を実行できます。", 8)
                return
            end
            ctx.progress("マニフェストを解析中…")
            if not schedule_in(0.05, function()
                local data, decode_err = decode_json(text)
                local entries, validate_err, order
                if data then
                    entries, validate_err, order = validate_manifest(data)
                else validate_err = decode_err end
                ctx.finish()
                if not entries then
                    showInfo("更新確認に失敗しました。\n"
                        .. tostring(validate_err), 8)
                    return
                end
                self:recordAutoCheck(os.time())
                self:recordSeenPlugins(entries)
                self:showUpdateList(entries, source, order)
            end) then
                ctx.finish()
                showInfo("処理の予約に失敗しました。もう一度お試しください。", 6)
            end
        end)
    ctx.cancel_fn = function() if handle then handle.abort() end end
    end)
    ctx.cancel_fn = function()
        if wait_handle then wait_handle.abort() end
        if handle then handle.abort() end
        ctx.finish()
        showInfo("更新確認を中止しました。もう一度実行できます。", 4)
    end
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

-- 知らせ済みプラグイン名の集合を読む。
function PluginUpdater:seenPlugins()
    local seen = {}
    local value = G_reader_settings:readSetting(SETTING_SEEN_PLUGINS)
    if type(value) == "table" then
        for _, name in ipairs(value) do
            if type(name) == "string" then seen[name] = true end
        end
    end
    return seen
end

-- マニフェストに載っていた名前をすべて知らせ済みとして記録する。
function PluginUpdater:recordSeenPlugins(entries)
    local seen = self:seenPlugins()
    local changed = false
    for name in pairs(entries) do
        if not seen[name] then
            seen[name] = true
            changed = true
        end
    end
    -- 変化が無ければ設定ファイルへ書き直さない (自動確認の
    -- たびに無駄な書き込みをしないため)。
    if not changed then return end
    local list = {}
    for name in pairs(seen) do list[#list + 1] = name end
    table.sort(list)
    G_reader_settings:saveSetting(SETTING_SEEN_PLUGINS, list)
end

-- 導入済みで更新があるものだけを集める (未導入・現在版不明は
-- 自動確認では対象にしない。手動の一覧から導入・更新できる)。
-- 戻り値: { { entry = entry, installed_version = "..." }, ... }
function PluginUpdater:collectInstalledUpdates(entries, order)
    local updates = {}
    for _, entry in ipairs(ordered_entries(entries, order)) do
        local installed_version, installed =
            self:installedVersion(entry.name)
        if decide_update(installed_version, entry.version, installed)
                == "update" then
            updates[#updates + 1] = {
                entry = entry,
                installed_version = installed_version,
            }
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
    -- 遅延予約できない場合は、起動直後に同期実行せず見送る
    -- (次回起動時に改めて予約する)。
    if UIManager.scheduleIn then
        local ok, err = pcall(UIManager.scheduleIn, UIManager,
            AUTO_CHECK_DELAY_SECONDS, run)
        if ok then return end
        logger.warn("PluginUpdater: scheduleIn failed:", err)
    end
    auto_check_state.scheduled = false
end

-- 起動時の自動確認本体。更新がある場合だけ確認ダイアログを出し、
-- それ以外 (更新なし・オフライン・設定不足) は何も表示しない。
-- 実行順序: バックアップ完了待ち → 直列ロック順番待ち →
-- マニフェスト取得 → ロック解放 → 結果表示。ロックを持ったまま
-- ユーザーの操作待ちに入らない。待ちの合計が30分を超えたら
-- その起動では見送り、1時間後に再試行できるよう記録する。
function PluginUpdater:runAutoCheck()
    if auto_check_state.done or run_state.running then return end
    if #essential_errors > 0 then return end
    if not should_auto_check(self:autoCheckEnabled(),
            self:autoCheckInterval(), self:lastAutoCheck(),
            os.time()) then
        return
    end
    local source, source_err = self:currentSource()
    if not source then
        logger.warn("PluginUpdater: auto check skipped:", source_err)
        return
    end
    auto_check_state.done = true
    auto_check_state.active = true
    local started_at = now_sec()
    local cancelled = false
    local lock_start = nil
    local wait_handle, serial_handle, fetch_handle
    local function remaining()
        return SERIAL_LOCK_WAIT_MAX_SECONDS
            - (now_sec() - started_at)
    end
    local function finish_auto()
        auto_check_state.active = false
        auto_check_state.cancel_fn = nil
        if lock_start then
            release_serial(lock_start)
            lock_start = nil
        end
    end
    local function skip_auto(reason)
        if cancelled then return end
        logger.warn("PluginUpdater: auto check skipped:", reason)
        self:recordAutoCheck(auto_check_retry_timestamp(
            self:autoCheckInterval(), os.time()))
        finish_auto()
    end
    -- 手動実行に追い越されたら、待機・取得を止めてロックを返す。
    -- 記録はしない (手動確認が成功すればそちらで記録される)。
    cancel_auto_check = function()
        if not auto_check_state.active then return end
        cancelled = true
        if wait_handle then wait_handle.abort() end
        if serial_handle then serial_handle.abort() end
        if fetch_handle then fetch_handle.abort() end
        finish_auto()
    end
    auto_check_state.cancel_fn = cancel_auto_check

    local phase_backup, phase_serial, phase_fetch
    local backup_loops = 0
    phase_fetch = function()
        if cancelled then return end
        serial_heartbeat()
        fetch_handle = self:fetchManifestAsync(source, nil, {
            inactivity_seconds = AUTO_CHECK_BLOCK_TIMEOUT_SECONDS,
            deadline_seconds = AUTO_CHECK_DEADLINE_SECONDS,
            max_bytes = MAX_MANIFEST_BYTES,
            retries = 0,
        }, function(text, fetch_err)
            if cancelled then return end
            local ok_cb, cb_err = pcall(function()
                serial_heartbeat()
                local entries, validate_err, order
                if text then
                    local data, decode_err = decode_json(text)
                    if data then
                        entries, validate_err, order =
                            validate_manifest(data)
                    else
                        validate_err = decode_err
                    end
                end
                if not entries then
                    logger.warn("PluginUpdater: auto check failed:",
                        tostring(fetch_err or validate_err))
                    self:recordAutoCheck(auto_check_retry_timestamp(
                        self:autoCheckInterval(), os.time()))
                    finish_auto()
                    return
                end
                self:recordAutoCheck(os.time())
                local updates = self:collectInstalledUpdates(
                    entries, order)
                -- 新しく公開されたプラグインは勝手に入れず、
                -- 1回だけ知らせる。
                local new_plugins = collect_new_plugins(entries,
                    order, self:seenPlugins())
                self:recordSeenPlugins(entries)
                -- 結果表示 (ユーザーの操作待ち) の前にロックを
                -- 解放し、他の自動処理を待たせない。
                finish_auto()
                if #updates == 0 then
                    if #new_plugins > 0 then
                        local names = {}
                        for _, entry in ipairs(new_plugins) do
                            names[#names + 1] = "・" .. entry.fullname
                        end
                        showInfo("新しい自作プラグインがあります:\n"
                            .. table.concat(names, "\n")
                            .. "\n入れる場合はツール→「自作プラグインの更新」"
                            .. "→「更新を確認する」から選んでください。", 8)
                    end
                    return
                end
                local lines = {
                    string.format(
                        "自作プラグインに %d件の更新があります。",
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
                if #new_plugins > 0 then
                    lines[#lines + 1] = ""
                    lines[#lines + 1] = "新しいプラグインも公開されています"
                        .. "（まとめて更新には含まれません）:"
                    for _, entry in ipairs(new_plugins) do
                        lines[#lines + 1] = "・" .. entry.fullname
                    end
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
            end)
            if not ok_cb then
                logger.warn("PluginUpdater: auto check error:",
                    tostring(cb_err))
                if not cancelled then
                    self:recordAutoCheck(auto_check_retry_timestamp(
                        self:autoCheckInterval(), os.time()))
                end
                finish_auto()
            end
        end)
    end
    phase_serial = function()
        if cancelled then return end
        if remaining() <= 0 then
            skip_auto("waited too long for backup/serial lock")
            return
        end
        serial_handle = wait_for_serial(nil, remaining(),
            function()
                if cancelled then
                    release_serial(serial_state.start)
                    return
                end
                lock_start = serial_state.held
                    and serial_state.start or nil
                if run_state.running then
                    skip_auto("manual run in progress")
                    return
                end
                if backup_is_active() then
                    -- ロック待ちの間にバックアップが始まっていた。
                    -- ロックを返してバックアップ待ちへ戻る
                    -- (合計30分の上限は remaining で守る)。
                    backup_loops = backup_loops + 1
                    if lock_start then
                        release_serial(lock_start)
                        lock_start = nil
                    end
                    if remaining() <= 0 or backup_loops > 10 then
                        skip_auto("backup still running")
                        return
                    end
                    if not schedule_in(SERIAL_LOCK_POLL_SECONDS,
                            phase_backup) then
                        skip_auto("could not reschedule")
                    end
                    return
                end
                phase_fetch()
            end,
            function(holder)
                skip_auto("serial lock held by "
                    .. tostring(holder and holder.owner))
            end)
    end
    phase_backup = function()
        if cancelled then return end
        if remaining() <= 0 then
            skip_auto("waited too long for backup")
            return
        end
        -- 進捗表示は出さず静かに待つ。自動バックアップ
        -- (起動20秒後) と重ならないよう、未実施なら完了を
        -- 待ってから直列ロックの順番待ちへ進む。ロックを
        -- 持ったままバックアップを待つと、他の自動処理まで
        -- 止めてしまうため、この順序にする。
        wait_handle = wait_for_backup(nil, remaining(), phase_serial)
    end
    phase_backup()
end

-- 更新一覧を表示する。更新できる項目をタップすると確認のうえ更新。
-- 未導入のものは「新しく入れる」として分け、「すべて更新する」には
-- 含めない (勝手に入れない)。
function PluginUpdater:showUpdateList(entries, source, order)
    local items = {}
    local updatable = {}
    local installable = {}
    for _, entry in ipairs(ordered_entries(entries, order)) do
        local installed_version, installed =
            self:installedVersion(entry.name)
        local decision = decide_update(
            installed_version, entry.version, installed)
        local status
        if decision == "update" then
            status = string.format("%s → %s（更新あり）",
                installed_version, entry.version)
            updatable[#updatable + 1] = entry
        elseif decision == "not_installed" then
            status = string.format("新しく入れる（最新 %s）",
                entry.version)
            installable[#installable + 1] = entry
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
    local all_new = #entries > 0
    for _, entry in ipairs(entries) do
        local _, installed = self:installedVersion(entry.name)
        if installed then all_new = false end
    end
    local lines = { all_new and "次のプラグインを新しく入れますか？"
        or "次のプラグインを更新しますか？" }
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
    if not all_new then
        lines[#lines + 1] = "更新前にバックアップを取ります。"
    end
    lines[#lines + 1] = "入れた後はKOReaderの再起動が必要です。"
    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = all_new and "入れる" or "更新する",
        ok_callback = function()
            self:runInstall(entries, source)
        end,
    })
end

function PluginUpdater:runInstall(entries, source)
    local ctx = self:beginStaged("更新中…")
    if not ctx then return end
    -- バックアップと重ならないよう、開始前に完了を待つ
    local started_install = false
    local wait_handle = wait_for_backup(ctx.progress, 600, function()
        if started_install then return end
        started_install = true
        if ctx.cancelled then ctx.finish() return end
        if not schedule_in(0.05, function() end) then end
        -- 本体は下の next_plugin 開始へ進む
        ctx._backup_wait_done = true
        if ctx._start_install then ctx._start_install() end
    end)
    ctx.cancel_fn = function()
        if wait_handle then wait_handle.abort() end
        ctx.finish()
        showInfo("更新を中止しました。もう一度実行できます。", 4)
    end
    local done_list, failed = {}, {}
    local index = 0
    local function finish_all()
        ctx.finish()
        local lines = {}
        if #done_list > 0 then
            lines[#lines + 1] = "完了しました:"
            for _, entry in ipairs(done_list) do
                lines[#lines + 1] = string.format("・%s %s",
                    entry.fullname, entry.version)
            end
        end
        if #failed > 0 then
            lines[#lines + 1] = "失敗しました:"
            for _, message in ipairs(failed) do
                lines[#lines + 1] = "・" .. message
            end
        end
        if #done_list == 0 then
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
    end
    local function next_plugin()
        serial_heartbeat()
        index = index + 1
        if index > #entries or ctx.cancelled then
            if ctx.cancelled and index <= #entries then
                failed[#failed + 1] = "中止しました（残り "
                    .. tostring(#entries - index + 1) .. "件）"
            end
            finish_all()
            return
        end
        local entry = entries[index]
        local handle = self:installUpdateAsync(entry, source,
            function(label)
                ctx.progress(string.format("%d / %d 件目\n%s",
                    index, #entries, label))
            end,
            function(ok, err)
                ctx.cancel_fn = nil
                if ok then
                    done_list[#done_list + 1] = entry
                else
                    failed[#failed + 1] = entry.fullname
                        .. ": " .. tostring(err)
                end
                -- 次のプラグインへ進む前にUIへ制御を戻す
                if not schedule_in(0.05, next_plugin) then
                    finish_all()
                end
            end)
        ctx.cancel_fn = function()
            if handle and handle.abort then handle.abort() end
        end
    end
    ctx._start_install = function()
        if not schedule_in(0.05, next_plugin) then
            ctx.finish()
            showInfo("処理の予約に失敗しました。もう一度お試しください。", 6)
        end
    end
    if ctx._backup_wait_done then ctx._start_install() end
end

function PluginUpdater:promptRestore()
    local essential = self:essentialErrorText()
    if essential then showInfo(essential, 6) return end
    local items = {}
    -- 既知プラグインに加え、バックアップフォルダにある
    -- それ以外のプラグインも戻せるようにする。
    local restore_targets = {}
    local restore_seen = {}
    for _, allow in ipairs(ALLOWLIST) do
        restore_targets[#restore_targets + 1] = allow
        restore_seen[allow.name] = true
    end
    local backup_dir = self:backupDir()
    if backup_dir and is_dir(backup_dir) then
        local ok, iter, dir_obj = pcall(lfs.dir, backup_dir)
        if ok and iter then
            for entry in iter, dir_obj do
                local name = entry:match("^([%w_%-]+)%.koplugin%.bak%-")
                if name and not restore_seen[name] then
                    restore_seen[name] = true
                    restore_targets[#restore_targets + 1] =
                        { name = name, fullname = name }
                end
            end
        end
    end
    for _, allow in ipairs(restore_targets) do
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
    looks_like_html = looks_like_html,
    is_legacy_drive_url = is_legacy_drive_url,
    legacy_setting_keys = LEGACY_SETTING_KEYS,
    allowlist = ALLOWLIST,
    ordered_entries = ordered_entries,
    collect_new_plugins = collect_new_plugins,
    default_manifest_url = DEFAULT_MANIFEST_URL,
    should_auto_check = should_auto_check,
    auto_check_retry_timestamp = auto_check_retry_timestamp,
    auto_check_intervals = AUTO_CHECK_INTERVALS,
    default_auto_check_enabled = DEFAULT_AUTO_CHECK_ENABLED,
    default_auto_check_interval = DEFAULT_AUTO_CHECK_INTERVAL,
    auto_check_delay_seconds = AUTO_CHECK_DELAY_SECONDS,
    auto_check_deadline_seconds = AUTO_CHECK_DEADLINE_SECONDS,
    manual_manifest_deadline_seconds =
        MANUAL_MANIFEST_DEADLINE_SECONDS,
    zip_download_deadline_seconds = ZIP_DOWNLOAD_DEADLINE_SECONDS,
    max_manifest_bytes = MAX_MANIFEST_BYTES,
    max_zip_bytes = MAX_ZIP_BYTES,
    max_extract_entries = MAX_EXTRACT_ENTRIES,
    max_extract_bytes = MAX_EXTRACT_BYTES,
    fetch_url = fetch_url,
    async_http_get = async_http_get,
    backup_state = backup_state,
    backup_is_active = backup_is_active,
    wait_for_backup = wait_for_backup,
    serial_lock_path = serial_lock_path,
    read_serial_lock = read_serial_lock,
    try_acquire_serial = try_acquire_serial,
    serial_heartbeat = serial_heartbeat,
    release_serial = release_serial,
    wait_for_serial = wait_for_serial,
    is_serial_held = function() return serial_state.held end,
    serial_lock_owner = SERIAL_LOCK_OWNER,
    serial_lock_stale_seconds = SERIAL_LOCK_STALE_SECONDS,
    serial_lock_poll_seconds = SERIAL_LOCK_POLL_SECONDS,
    serial_lock_wait_max_seconds = SERIAL_LOCK_WAIT_MAX_SECONDS,
    extract_zip = extract_zip,
    defer = defer,
    insert_into_tools = insert_into_tools,
    is_running = function() return run_state.running end,
}

return PluginUpdater
