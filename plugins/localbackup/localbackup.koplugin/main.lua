--[[--
ローカルバックアップ (localbackup.koplugin)

KOReaderの設定・ユーザープラグイン・フォント・読書履歴/統計・
書籍設定・スタイル調整・検索プラグイン設定などを、端末内の
フォルダへzip形式でバックアップし、復元もできる自作プラグイン。
あわせて、同一Wi-Fi内のKOReader端末同士で読書位置・読書履歴・
読書統計と、検索プラグインの著者一覧・著書一覧設定を双方向同期する
Wi-Fi同期機能も内蔵する (旧 lansync.koplugin を統合)。
文字の大きさ・余白などの表示設定と書籍ファイル自体は同期しない。
最後に読んだ日の共有記録 (settings/fixepubdates_lastread.lua) は
「読書履歴・統計」カテゴリでバックアップするが、端末ごとの記録の
ためWi-Fi同期には含めない。

バックアップ:
  - 対象はカテゴリごとに選べる。電子書籍ファイル自体は既定では
    含めない (選べばホームフォルダ配下の本も含める)。
  - 保存先は既定で <データフォルダ>/backups/ (変更可能)。
    ファイル名は localbackup-YYYYMMDD-HHMMSS.zip。
  - 保持数 (最新N件、既定5件) を設定でき、超えた分は古いものから
    自動削除する。手動と自動の通常バックアップを合算して数え、
    復元前スナップショットは別枠 (最新3件) で数える。
  - 1日1回の自動バックアップ (既定オン): 起動の少し後に、その日
    まだバックアップ (手動含む) が無ければ自動で取る。失敗時は
    画面に出さず記録だけ残し、その日は再試行しない。
  - 対象収集とzip作成は段階的に進め、合間にUIへ制御を戻す。
    自動バックアップ時は手動時よりスライスを短く・間隔を広くして
    起動直後の占有率を下げる (手動時の速さは変えない)。
    手動時は進捗表示をタップすると中止でき、中止・失敗時は
    作成中の一時ファイルを消す。自動バックアップは進捗表示も
    入力ロックも出さず、完了通知と定期リマインダーは読書中なら
    本を閉じた後まで保留して読書を中断しない。途中で落ちて
    残った一時ファイルは、次回起動時や次回バックアップ時に
    掃除する。
  - zip作成・展開はKOReader公式の ffi/archiver
    (Archiver.Writer / Reader、2025.08以降) を使う。
    古いKOReaderでは ffi/zipwriter (作成) と
    Device:unpackArchive (展開) へフォールバックする。
  - 復元はバックアップ一覧から選び、カテゴリを絞った部分復元が
    できる。復元前に現在の状態のスナップショット
    (snapshot-YYYYMMDD-HHMMSS.zip、最新3件保持) を自動で作る。
  - 定期リマインダー: 前回バックアップから設定日数経つと、
    起動時に知らせる。1日1回の自動バックアップがオンの間は
    自動で取るため、リマインダーは出さない。

Wi-Fi同期:
  - 手動実行のみ (自動常駐はしない)。片方の端末で「受付を開始」し、
    もう片方で「同期相手を探して同期」する。
  - 相手の発見はTCP接続走査を主経路とし、UDPブロードキャスト＋
    ユニキャスト走査と受付側の存在通知を補助に使う
    (UDPが届かない環境でもTCPで見つけられるようにするため)。
    見つからない場合はIP直接入力へ誘導する。
    本体の同期はTCPでJSONを1往復する。KOReader同梱のLuaSocket
    (socket / socket.tcp4 / socket.udp4) と rapidjson を使う。
    LuaSocket 3 の socket.tcp()/udp() はアドレスファミリー未確定で、
    bind("*")/setsockname("*") でIPv6側に決まるとIPv4宛て送信が
    解決失敗し受付もIPv4で待ち受けないため、IPv4専用を使う。
  - 認証はペアリングコード (両端末で同じ数字を設定)。通信は
    暗号化されないため、自宅などの信頼できるWi-Fiでのみ使うこと。
  - 読書履歴は本ごとに最終読書日時の新しい方を採用し、並びは
    最終読書日時順にする。端末にファイルが無い本・まだ開いて
    いない本も履歴に残し、冊数を両端末で揃える。対応付けは
    ホーム・履歴フォルダの祖先・検索プラグイン索引 (あれば) 等を
    走査し、パス末尾・ファイル名の表記ゆれ (全角/半角・記号・
    拡張子違い) でも照合するため、DriveSync先がホーム外でも
    実ファイルへ付け替える。どうしても見つからない本だけ
    「削除済」表示 (薄く表示され選択できない) で残るが、
    Wi-Fi同期メニューで残さない設定にもできる。同じ本で実ファイル
    のある履歴と削除済履歴が重複した場合は、削除済側を消して
    通常側へ統合する (最終読書日時は新しい方、冊数は水増ししない)。読書統計はページ単位イベント
    (statistics.sqlite3 の page_stat_data) を和集合で統合し、
    同じ本・同じページ・同じ開始時刻のイベントは重複排除する
    (duration は大きい方)。統計DBが無い端末では統計だけ飛ばす。
  - 競合解決: 読書位置は進んでいる方、著者履歴は新しい方、
    手動順・並び順モードは著者ごとに統合し競合時は
    booksearch_order.lua の更新日時が新しい端末側を採用する。
  - 本の識別は partial_md5 → 題名＋著者 → ファイル名 の順。
  - 同期設定キーと通信プロトコルは旧 lansync と互換のため、
    ペアリングコードや端末名はそのまま引き継がれる。

zip内レイアウト:
  localbackup/manifest.txt          … 作成日時・対象カテゴリ等
  localbackup/<カテゴリ>/<相対パス>  … 各ファイル
復元時はカテゴリごとの配置先 (データフォルダ / ホームフォルダ)
へ上書き展開する。バックアップに無いファイルは消さない。

@module koplugin.LocalBackup
--]]

-- 読み込み時のrequireが1つでも失敗すると、PluginLoaderはこの
-- プラグインを有効一覧にも無効一覧にも入れず、プラグイン管理からも
-- 消えてしまう。そのため読み込み時はすべてpcallで守り、失敗した
-- モジュールはダミーに差し替えて、少なくともプラグインとして
-- 表示・登録される状態を保証する (他の自作プラグインと同じ対策)。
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
-- 同期だけに必要なモジュール。欠けてもバックアップは使えるよう分ける。
local sync_essential_errors = {}
-- essential: true=バックアップ必須、"sync"=Wi-Fi同期だけ必須
local function safe_require(name, essential)
    local ok, mod = pcall(require, name)
    if ok and mod ~= nil then return mod end
    load_errors[#load_errors + 1] = name
    if essential == true then
        essential_errors[#essential_errors + 1] = name
    elseif essential == "sync" then
        sync_essential_errors[#sync_essential_errors + 1] = name
    end
    return stub_module()
end

-- 無ければ nil でよいモジュール (呼び出し側で有無を見る)
local function optional_require(name)
    local ok, mod = pcall(require, name)
    if ok and mod ~= nil then return mod end
    return nil
end

local logger = safe_require("logger")
if type(logger.warn) ~= "function" then
    logger = { warn = function() end, info = function() end,
        dbg = function() end, err = function() end }
end
local ConfirmBox = safe_require("ui/widget/confirmbox", true)
local DataStorage = safe_require("datastorage", true)
local DocSettings = safe_require("docsettings", "sync")
local InfoMessage = safe_require("ui/widget/infomessage", true)
local InputDialog = safe_require("ui/widget/inputdialog", true)
local LuaSettings = safe_require("luasettings", "sync")
local InputContainer = optional_require(
    "ui/widget/container/inputcontainer")
local Menu = safe_require("ui/widget/menu", true)
-- device は frontend/device.lua なので require("device")。
local Device = safe_require("device", true)
local Screen = (type(Device) == "table" and type(Device.screen) == "table")
    and Device.screen or stub_module()
local UIManager = safe_require("ui/uimanager", true)
local WidgetContainer = safe_require("ui/widget/container/widgetcontainer", true)
local lfs = safe_require("libs/libkoreader-lfs", true)
-- LuaSocket / rapidjson はKOReader同梱。無い環境では同期だけ使えない。
local socket = optional_require("socket")
-- IPv4専用ソケットを作る。LuaSocket 3 の socket.tcp()/udp() は
-- アドレスファミリー未確定のオブジェクトで、内部ソケットが
-- 無効な間は setoption が必ず失敗し、bind("*")/setsockname("*")
-- でIPv6側に決まるとIPv4宛て sendto が
-- "hostname nor servname provided, or not known" で全滅し、
-- TCP受付もIPv6のみ待ち受けてIPv4の相手が無応答になる
-- (実機診断 v1.2.3)。tcp4()/udp4() があれば必ずそちらを使う。
local function new_socket(kind)
    if not socket then return nil, "socket unavailable" end
    local make = socket[kind .. "4"] or socket[kind]
    if make then return make() end
    return nil, "socket." .. kind .. "4/" .. kind .. " unavailable"
end
local function new_tcp_socket() return new_socket("tcp") end
local function new_udp_socket() return new_socket("udp") end
local json = nil
for _, name in ipairs({ "rapidjson", "dkjson", "json" }) do
    local ok, mod = pcall(require, name)
    if ok and type(mod) == "table" and mod.encode and mod.decode then
        json = mod
        break
    end
end
if #load_errors > 0 then
    logger.warn("LocalBackup: modules failed to load:",
        table.concat(load_errors, ", "))
end

local LocalBackup = WidgetContainer:extend{
    name = "localbackup",
    is_doc_only = false,
}

local SETTING_FOLDER = "localbackup_folder"
local SETTING_KEEP = "localbackup_keep"
local SETTING_CATEGORIES = "localbackup_categories"
local SETTING_REMINDER_DAYS = "localbackup_reminder_days"
local SETTING_LAST_BACKUP = "localbackup_last_backup"
local SETTING_LAST_REMIND = "localbackup_last_remind"
local SETTING_AUTO_DAILY = "localbackup_auto_daily"
local SETTING_LAST_AUTO_ATTEMPT = "localbackup_last_auto_attempt"
-- Wi-Fi同期用。旧 lansync と同じキーを使い、設定を引き継ぐ。
local SYNC_PORT = 47123
local SYNC_PROTOCOL = 1
local SYNC_MAX_PAYLOAD = 8 * 1024 * 1024
local SETTING_SYNC_CODE = "lansync_pairing_code"
local SETTING_SYNC_DEVICE_NAME = "lansync_device_name"
local SETTING_SYNC_LAST = "lansync_last_sync"
local SETTING_SYNC_LAST_PEER = "lansync_last_peer_ip"
local SETTING_SYNC_KEEP_MISSING = "lansync_history_keep_missing"
local SEARCH_KEY_WIRE = "__search__"
local SEARCH_KEY_LOCAL = "\0search"

local DEFAULT_KEEP = 5
-- 1日1回の自動バックアップ。既定オンで、起動の少し後に実行する。
local DEFAULT_AUTO_DAILY = true
local AUTO_BACKUP_DELAY_SECONDS = 20
-- ファイルマネージャと読書画面の両方でinitが呼ばれても、
-- 自動バックアップは1回の起動で1度だけにするための共有状態。
local auto_backup_state = { scheduled = false, done = false, retries = 0 }
-- ファイルマネージャと読書画面の両インスタンスで共有する実行状態。
-- バックアップ系の重い処理を同時に2つ走らせないため。
local backup_job_state = { running = false, tmp_cleaned = false }
local SNAPSHOT_KEEP = 3
local BACKUP_PREFIX = "localbackup-"
local SNAPSHOT_PREFIX = "snapshot-"

-- バックアップ対象カテゴリ。default は既定で含めるかどうか。
local CATEGORIES = {
    { id = "settings", label = "設定", default = true },
    { id = "plugins", label = "ユーザープラグイン", default = true },
    { id = "fonts", label = "フォント", default = true },
    { id = "history", label = "読書履歴・統計", default = true },
    { id = "booksettings", label = "書籍設定（進捗・栞）", default = true },
    { id = "style", label = "スタイル調整・パッチ", default = true },
    { id = "booksearch", label = "検索プラグイン設定（著者・著書一覧）", default = true },
    { id = "books", label = "電子書籍ファイル（ホーム配下）", default = false },
}
local CATEGORY_BY_ID = {}
for _, cat in ipairs(CATEGORIES) do
    CATEGORY_BY_ID[cat.id] = cat
end

local BOOK_EXTENSIONS = {
    epub = true, pdf = true, mobi = true, azw = true, azw3 = true,
    cbz = true, cbr = true, fb2 = true, txt = true, html = true,
    htm = true, docx = true, rtf = true, chm = true, djvu = true,
    xps = true, zip = true,
}

----------------------------------------------------------------------
-- 純粋関数・ファイル操作の土台
----------------------------------------------------------------------

local function defer(fn)
    if UIManager.nextTick then
        local ok = pcall(UIManager.nextTick, UIManager, fn)
        if ok then return end
    end
    fn()
end

-- 段階実行の時刻とスライス管理。コルーチンの中でだけ効き、
-- 同期的に呼ばれた場合は何もしない (従来どおり一気に進む)。
local function now_seconds()
    if socket and socket.gettime then
        local ok, t = pcall(socket.gettime)
        if ok and type(t) == "number" then return t end
    end
    return os.clock()
end

-- 段階実行のペース。手動は従来どおり 40ms 実行 / 20ms 休止
-- (占有率 約67%)。自動バックアップだけ 20ms 実行 / 50ms 休止
-- (占有率 約29%) にして、起動直後の読書操作へ譲る。
-- 1ファイルごとの強制休止はやめ、スライス内ではまとめて処理する
-- ため、ファイル数が多くても休止回数で所要時間が膨らまない。
local PACING_MANUAL = { slice = 0.04, gap = 0.02, progress = 0.5 }
local PACING_AUTO = { slice = 0.02, gap = 0.05, progress = 1.0 }
local pacing = PACING_MANUAL
local slice_deadline = nil
local slice_counter = 0

-- スライスの上限を超えたらUIへ制御を戻す。
-- force は回数間引きだけを省き、スライス上限は守る。
-- immediate のときだけ上限前でも必ず戻す (置き換え直前の中止確認)。
-- 戻り値: 中止が要求されていたら true。
local function maybe_yield(force, immediate)
    local co, is_main = coroutine.running()
    if not co or is_main then return false end
    slice_counter = slice_counter + 1
    if not force and slice_counter < 50 then return false end
    slice_counter = 0
    local now = now_seconds()
    if not immediate and slice_deadline and now < slice_deadline then
        return false
    end
    local cancelled = coroutine.yield()
    slice_deadline = now_seconds() + pacing.slice
    return cancelled == true
end

local function showInfo(text, timeout)
    UIManager:show(InfoMessage:new{
        text = text,
        timeout = timeout or 4,
    })
end

----------------------------------------------------------------------
-- 読書中判定と通知の保留
--
-- プラグインはファイルブラウザ側と読書画面側で別インスタンスに
-- なるため、読書中かどうかはモジュール共有フラグで持つ
-- (init で ui.document があれば読書中、onReaderReady で true、
-- onCloseDocument で false)。自動処理の通知・確認は読書中に
-- 出さず保留し、本を閉じた数秒後に、読書中でないことを
-- 再確認してから表示する (次の本を開いていたらさらに保留)。
-- scheduleIn が使えない場合は保留したまま、次回の
-- onCloseDocument / init (ファイルブラウザ側) で表示を試みる。
----------------------------------------------------------------------

local reading_state = { reading = false, pending = {}, generation = 0 }

local function is_reading()
    return reading_state.reading == true
end

local function flush_pending_notices()
    while #reading_state.pending > 0 and not is_reading() do
        local fn = table.remove(reading_state.pending, 1)
        local ok, err = pcall(fn)
        if not ok then
            logger.warn("LocalBackup: deferred notice failed", err)
        end
    end
    return #reading_state.pending
end

local function schedule_pending_flush(delay)
    if #reading_state.pending == 0 or is_reading() then return end
    if UIManager.scheduleIn then
        reading_state.generation = reading_state.generation + 1
        local generation = reading_state.generation
        local ok = pcall(UIManager.scheduleIn, UIManager,
            delay or 3, function()
                -- 後から張り直した予約があればそちらに任せる
                -- (本を閉じてすぐ次の本を開き、また閉じた場合等)
                if generation ~= reading_state.generation then
                    return
                end
                flush_pending_notices()
            end)
        if ok then return end
    end
    -- scheduleIn が無い/失敗した場合は、この呼び出し
    -- (onCloseDocument / ファイルブラウザ側 init) で直接試みる
    flush_pending_notices()
end

-- 読書中なら保留し、そうでなければすぐ実行する。
-- 戻り値: すぐ実行したら true、保留したら false。
local function defer_until_not_reading(fn)
    if is_reading() then
        reading_state.pending[#reading_state.pending + 1] = fn
        return false
    end
    fn()
    return true
end

local function shallow_copy(t)
    local out = {}
    for k, v in pairs(t or {}) do out[k] = v end
    return out
end

-- 読書履歴モジュール/リスト (読めなければ nil)
local function read_history_module()
    local ok, ReadHistory = pcall(require, "readhistory")
    if ok and ReadHistory and type(ReadHistory.hist) == "table" then
        return ReadHistory
    end
    return nil
end
local function read_history_hist()
    local ReadHistory = read_history_module()
    return ReadHistory and ReadHistory.hist or nil
end

local function normalize_dir(dir)
    if type(dir) ~= "string" or dir == "" then return nil end
    dir = dir:gsub("/+$", "")
    if dir == "" then dir = "/" end
    return dir
end

local function is_dir(path)
    if type(path) ~= "string" then return false end
    local attr = lfs.attributes(path)
    return attr ~= nil and attr.mode == "directory"
end

local function is_file(path)
    if type(path) ~= "string" then return false end
    local attr = lfs.attributes(path)
    return attr ~= nil and attr.mode == "file"
end

local function ensure_dir(path)
    if is_dir(path) then return true end
    local parent = path:match("^(.*)/[^/]+$")
    if parent and parent ~= "" and not is_dir(parent) then
        if not ensure_dir(parent) then return false end
    end
    local ok = pcall(lfs.mkdir, path)
    return ok and is_dir(path)
end

local function remove_tree(path)
    local cancelled = false
    local function recurse(target)
        if cancelled then return end
        local attr = lfs.attributes(target)
        if not attr then return end
        if attr.mode ~= "directory" then
            os.remove(target)
            return
        end
        local ok, iter, dir_obj = pcall(lfs.dir, target)
        if ok and iter then
            for name in iter, dir_obj do
                if maybe_yield() then
                    cancelled = true
                    return
                end
                if name ~= "." and name ~= ".." then
                    recurse(target .. "/" .. name)
                    if cancelled then return end
                end
            end
        end
        lfs.rmdir(target)
    end
    recurse(path)
    return not cancelled and lfs.attributes(path) == nil
end

local function format_size(bytes)
    bytes = tonumber(bytes) or 0
    if bytes < 1024 then
        return string.format("%d B", bytes)
    elseif bytes < 1024 * 1024 then
        return string.format("%.1f KB", bytes / 1024)
    elseif bytes < 1024 * 1024 * 1024 then
        return string.format("%.1f MB", bytes / (1024 * 1024))
    end
    return string.format("%.2f GB", bytes / (1024 * 1024 * 1024))
end

-- zip内の相対パスとして安全か (絶対パス・親参照でないか)。
local function safe_relpath(rel)
    if type(rel) ~= "string" or rel == "" then return nil end
    local path = rel:gsub("\\", "/")
    if path:sub(1, 1) == "/" or path:match("^%a:") then return nil end
    for part in path:gmatch("[^/]+") do
        if part == ".." then return nil end
    end
    return path
end

-- zipエントリ名を (カテゴリ, 相対パス) に分解する。
-- 想定外のエントリは nil。
local function parse_entry(entry_path)
    if type(entry_path) ~= "string" then return nil end
    local cat, rel = entry_path:match("^localbackup/([^/]+)/(.+)$")
    if not cat or not CATEGORY_BY_ID[cat] then return nil end
    rel = safe_relpath(rel)
    if not rel then return nil end
    return cat, rel
end

-- カテゴリと相対パスから復元先の絶対パスを決める。
local function dest_for(cat, rel, data_dir, home_dir)
    if cat == "books" then
        if not home_dir then return nil end
        return home_dir .. "/" .. rel
    end
    if cat == "booksettings" and rel:sub(1, 4) == "sdr/" then
        if not home_dir then return nil end
        return home_dir .. "/" .. rel:sub(5)
    end
    if not data_dir then return nil end
    return data_dir .. "/" .. rel
end

-- バックアップファイル名から種類と日時表示を取り出す。
local function parse_backup_name(filename)
    if type(filename) ~= "string" then return nil end
    local kind, stamp = filename:match("^(localbackup)%-(%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d)")
    if not kind then
        kind, stamp = filename:match("^(snapshot)%-(%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d)")
    end
    if not kind then return nil end
    local y, mo, d, h, mi, s = stamp:match(
        "^(%d%d%d%d)(%d%d)(%d%d)%-(%d%d)(%d%d)(%d%d)$")
    local label = string.format("%s-%s-%s %s:%s:%s", y, mo, d, h, mi, s)
    return kind, label
end

-- 保持数ローテーション: 新しい順に並んだ一覧から、削除対象を返す。
-- keep が 0 以下なら無制限 (削除なし)。
local function rotation_targets(sorted_newest_first, keep)
    local targets = {}
    if not keep or keep <= 0 then return targets end
    for i = keep + 1, #sorted_newest_first do
        targets[#targets + 1] = sorted_newest_first[i]
    end
    return targets
end

-- リマインダーを出すべきか。last_backup / now は epoch秒。
local function reminder_due(last_backup, now, days)
    if not days or days <= 0 then return false end
    if not last_backup then return false end
    return (now - last_backup) >= days * 86400
end

-- 1日1回の自動バックアップを実行すべきか。
-- last_backup_date / last_attempt_date / today は "YYYY-MM-DD"
-- (無ければ nil)。その日に手動でも自動でもバックアップ済みなら
-- 実行しない。自動実行に失敗した日も再試行しない (起動のたびに
-- 重い処理を繰り返して読書を邪魔しないため)。
local function auto_backup_due(enabled, last_backup_date,
        last_attempt_date, today)
    if not enabled then return false end
    if type(today) ~= "string" or today == "" then return false end
    if last_attempt_date == today then return false end
    if last_backup_date == today then return false end
    return true
end

----------------------------------------------------------------------
-- 設定
----------------------------------------------------------------------

function LocalBackup:dataDir()
    local ok, dir = pcall(function() return DataStorage:getDataDir() end)
    if ok then return normalize_dir(dir) end
    return nil
end

function LocalBackup:homeDir()
    local dir = G_reader_settings:readSetting("home_dir")
    return normalize_dir(dir)
end

function LocalBackup:backupFolder()
    local folder = normalize_dir(
        G_reader_settings:readSetting(SETTING_FOLDER))
    if folder then return folder end
    local data_dir = self:dataDir()
    if data_dir then return data_dir .. "/backups" end
    return nil
end

function LocalBackup:keepCount()
    local keep = tonumber(G_reader_settings:readSetting(SETTING_KEEP))
    if keep == nil then return DEFAULT_KEEP end
    return keep
end

function LocalBackup:selectedCategories()
    local saved = G_reader_settings:readSetting(SETTING_CATEGORIES)
    local selected = {}
    for _, cat in ipairs(CATEGORIES) do
        if type(saved) == "table" and saved[cat.id] ~= nil then
            selected[cat.id] = saved[cat.id] and true or false
        else
            selected[cat.id] = cat.default
        end
    end
    return selected
end

function LocalBackup:setCategorySelected(id, value)
    local selected = self:selectedCategories()
    selected[id] = value and true or false
    G_reader_settings:saveSetting(SETTING_CATEGORIES, selected)
end

function LocalBackup:reminderDays()
    return tonumber(G_reader_settings:readSetting(SETTING_REMINDER_DAYS)) or 0
end

function LocalBackup:autoDailyEnabled()
    local value = G_reader_settings:readSetting(SETTING_AUTO_DAILY)
    if value == nil then return DEFAULT_AUTO_DAILY end
    return value == true
end

function LocalBackup:setAutoDailyEnabled(enabled)
    G_reader_settings:saveSetting(SETTING_AUTO_DAILY, enabled == true)
    if enabled then
        -- 次回起動時に必ず実行できるよう、前回の試行記録を消す
        G_reader_settings:saveSetting(SETTING_LAST_AUTO_ATTEMPT, nil)
    end
end

-- 必須モジュール不足の表示 (scope: 使えない範囲の名前)
local function essential_error_text(scope, ...)
    local failed = {}
    for _, list in ipairs({ ... }) do
        for _, name in ipairs(list) do
            failed[#failed + 1] = name
        end
    end
    if #failed == 0 then return nil end
    return "必須モジュールを読み込めなかったため、"
        .. scope .. "は使えません。\n"
        .. "読み込みに失敗したモジュール: "
        .. table.concat(failed, ", ")
end

function LocalBackup:essentialErrorText()
    return essential_error_text("このプラグイン", essential_errors)
end

----------------------------------------------------------------------
-- 対象ファイルの収集
----------------------------------------------------------------------

-- ディレクトリ配下を再帰的に集める。
-- opts: { max_depth, skip_dir(name, path), skip_file(name, path),
--         only_ext(table), exclude_prefix, max_results }
-- 戻り値: { {src=絶対パス, rel=baseからの相対パス, size}, ... }
local function walk(base, opts)
    opts = opts or {}
    local results = {}
    local cancelled = false
    local function recurse(dir, rel_prefix, depth)
        if cancelled then return end
        if opts.max_results and #results >= opts.max_results then
            return
        end
        local ok, iter, dir_obj = pcall(lfs.dir, dir)
        if not ok or not iter then return end
        for name in iter, dir_obj do
            if maybe_yield() then
                cancelled = true
                return
            end
            if name ~= "." and name ~= ".." then
                local path = dir .. "/" .. name
                local rel = rel_prefix == "" and name
                    or (rel_prefix .. "/" .. name)
                local attr = lfs.attributes(path)
                if attr and attr.mode == "directory" then
                    local skip = opts.skip_dir
                        and opts.skip_dir(name, path)
                    if not skip
                            and (not opts.max_depth
                                or depth < opts.max_depth) then
                        recurse(path, rel, depth + 1)
                    end
                elseif attr and attr.mode == "file" then
                    local skip = false
                    if opts.skip_file and opts.skip_file(name, path) then
                        skip = true
                    end
                    if opts.only_ext then
                        local ext = name:match("%.([^.]+)$")
                        if not ext
                                or not opts.only_ext[ext:lower()] then
                            skip = true
                        end
                    end
                    if opts.exclude_prefix
                            and path:sub(1, #opts.exclude_prefix + 1)
                                == opts.exclude_prefix .. "/" then
                        skip = true
                    end
                    if not skip and not (opts.max_results
                            and #results >= opts.max_results) then
                        results[#results + 1] = {
                            src = path, rel = rel,
                            size = attr.size or 0,
                        }
                    end
                end
            end
        end
    end
    if is_dir(base) then
        recurse(base, "", 1)
    end
    return results, cancelled
end

local function add_file(list, src, rel)
    local attr = lfs.attributes(src)
    if attr and attr.mode == "file" then
        list[#list + 1] = { src = src, rel = rel, size = attr.size or 0 }
        return true
    end
    return false
end

-- カテゴリごとの対象収集。戻り値: files, notes(注意書きの配列)
function LocalBackup:collectCategory(cat_id, progress)
    local data_dir = self:dataDir()
    local home_dir = self:homeDir()
    local backup_folder = self:backupFolder()
    local files = {}
    local notes = {}
    if not data_dir then
        return files, { "データフォルダが取得できません。" }
    end
    local cancelled = false
    local function prefix_walk(subdir, opts)
        if cancelled then return end
        opts = opts or {}
        opts.exclude_prefix = backup_folder
        local walked, walk_cancelled = walk(
            data_dir .. "/" .. subdir, opts)
        if walk_cancelled then cancelled = true end
        for _, f in ipairs(walked) do
            files[#files + 1] = {
                src = f.src, rel = subdir .. "/" .. f.rel, size = f.size,
            }
        end
    end

    if cat_id == "settings" then
        -- settings配下 (統計DBは「読書履歴・統計」側で扱う)
        prefix_walk("settings", {
            skip_file = function(name)
                -- booksearch_order.lua は「検索プラグイン設定」、
                -- fixepubdates_lastread.lua (最後に読んだ日の共有記録)
                -- は「読書履歴・統計」カテゴリで扱い二重保存しない。
                -- booksearch_index.lua (索引) は再作成できるため含めない
                return name:match("^statistics%.sqlite3") ~= nil
                    or name == "booksearch_order.lua"
                    or name == "fixepubdates_lastread.lua"
                    or name == "booksearch_index.lua"
                    or name:match("%.tmp$") ~= nil
                    or name:match("%.part$") ~= nil
            end,
        })
        add_file(files, data_dir .. "/defaults.persistent.lua",
            "defaults.persistent.lua")
    elseif cat_id == "plugins" then
        prefix_walk("plugins", {
            skip_dir = function(name)
                -- 更新プラグインの退避など、ドット始まりは除く
                return name:sub(1, 1) == "."
            end,
            skip_file = function(name)
                return name:match("%.tmp$") ~= nil
            end,
        })
    elseif cat_id == "fonts" then
        prefix_walk("fonts")
    elseif cat_id == "history" then
        -- 最後に読んだ日の共有記録もここで保存する。書き手は
        -- EPUBの異常な日時を修正プラグインで、無ければ何もしない
        -- (add_file が不在を飛ばす)。復元先は通常経路で
        -- settings/fixepubdates_lastread.lua へ戻る。
        for _, rel in ipairs({
            "history.lua", "settings/history.lua",
            "settings/statistics.sqlite3",
            "settings/statistics.sqlite3-wal",
            "settings/statistics.sqlite3-shm",
            "settings/fixepubdates_lastread.lua",
        }) do
            add_file(files, data_dir .. "/" .. rel, rel)
        end
    elseif cat_id == "booksettings" then
        prefix_walk("docsettings")
        prefix_walk("hashdocsettings")
        if home_dir and is_dir(home_dir) then
            -- ホーム配下の .sdr フォルダ (書籍ごとの設定)
            local sdr_files, sdr_cancelled = walk(home_dir, {
                max_depth = 8,
                exclude_prefix = backup_folder,
                skip_dir = function(name, path)
                    -- .sdr の中だけを対象にしたいので、.sdr 以外の
                    -- 深い階層も辿るが、隠しフォルダは除く
                    if name:sub(1, 1) == "." and name ~= ".sdr"
                            and not name:match("%.sdr$") then
                        return true
                    end
                    return false
                end,
            })
            if sdr_cancelled then cancelled = true end
            for _, f in ipairs(sdr_files) do
                if f.rel:match("%.sdr/") then
                    files[#files + 1] = {
                        src = f.src, rel = "sdr/" .. f.rel, size = f.size,
                    }
                end
            end
        else
            notes[#notes + 1] =
                "ホームフォルダ未設定のため、.sdr は対象外です。"
        end
    elseif cat_id == "booksearch" then
        -- 著者一覧・著書一覧の設定 (手動順、並び順モード、著者履歴)。
        -- 索引 booksearch_index.lua は再スキャンで再作成できるため含めない。
        if not add_file(files,
                data_dir .. "/settings/booksearch_order.lua",
                "settings/booksearch_order.lua") then
            notes[#notes + 1] =
                "検索プラグインの設定ファイルがまだありません。"
        end
    elseif cat_id == "style" then
        prefix_walk("styletweaks")
        prefix_walk("patches")
    elseif cat_id == "books" then
        if home_dir and is_dir(home_dir) then
            local book_files, books_cancelled = walk(home_dir, {
                max_depth = 8,
                only_ext = BOOK_EXTENSIONS,
                exclude_prefix = backup_folder,
                skip_dir = function(name)
                    return name:match("%.sdr$") ~= nil
                        or name:sub(1, 1) == "."
                end,
            })
            if books_cancelled then cancelled = true end
            for _, f in ipairs(book_files) do
                files[#files + 1] = f
            end
        else
            notes[#notes + 1] =
                "ホームフォルダ未設定のため、本は対象外です。"
        end
    end
    return files, notes, cancelled
end

-- 選択カテゴリ全体の収集。戻り値: plan, total_size, notes, cancelled
-- plan = { {cat=id, files={...}}, ... } (ファイルのあるものだけ)
function LocalBackup:collectPlan(selected, progress)
    local plan = {}
    local total_size = 0
    local notes = {}
    local cancelled = false
    for _, cat in ipairs(CATEGORIES) do
        if selected[cat.id] then
            if progress then
                progress("対象ファイルを集めています…\n" .. cat.label)
            end
            local files, cat_notes, cat_cancelled =
                self:collectCategory(cat.id, progress)
            if cat_cancelled then cancelled = true end
            for _, note in ipairs(cat_notes) do
                notes[#notes + 1] = note
            end
            if #files > 0 then
                plan[#plan + 1] = { cat = cat.id, files = files }
                for _, f in ipairs(files) do
                    total_size = total_size + (f.size or 0)
                end
            end
            if cancelled then break end
            if maybe_yield(true) then cancelled = true break end
        end
    end
    return plan, total_size, notes, cancelled
end

----------------------------------------------------------------------
-- zip作成・展開 (公式 ffi/archiver、古い版はフォールバック)
----------------------------------------------------------------------

local function read_file(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local content = fh:read("*a")
    fh:close()
    return content
end

-- plan の内容を zip_path へ書き出す。progress(done, total, label)。
-- 段階実行中は1ファイルごと (時間スライス) にUIへ制御を戻し、
-- 中止要求があれば writer を閉じて nil, "cancelled" を返す。
-- ただし1ファイル分の圧縮自体は分割できないため、大きな
-- フォントや本ではその1件の間だけ画面が止まることがある。
-- 戻り値: true / nil, error
local function write_zip(zip_path, plan, manifest_text, progress)
    local total = 0
    for _, group in ipairs(plan) do
        total = total + #group.files
    end
    local done = 0
    local last_report = 0
    local function report(label)
        done = done + 1
        local now = os.time()
        if progress and (done == total or now ~= last_report) then
            last_report = now
            progress(done, total, label)
        end
    end

    -- 書き手の違い (archiver / 旧zipwriter) はアダプタに閉じ込め、
    -- ファイルを回す処理は1つにする。
    -- adapter: { add_manifest(text)->err|nil,
    --            add_file(entry, f)->err|nil, close() }
    local adapter
    local ok_arc, Archiver = pcall(require, "ffi/archiver")
    if ok_arc and Archiver and Archiver.Writer then
        local writer = Archiver.Writer:new()
        if not writer:open(zip_path, "zip") then
            return nil, "zipを作成できません: " .. tostring(writer.err)
        end
        adapter = {
            add_manifest = function(text)
                if not writer:addFileFromMemory(
                        "localbackup/manifest.txt", text) then
                    return "マニフェストを書けません: "
                        .. tostring(writer.err)
                end
            end,
            add_file = function(entry, f)
                writer:addPath(entry, f.src, false)
                -- addPath の戻り値は正常終了時も false になる版が
                -- あるため、err の有無で判定する
                if writer.err then
                    return "ファイルを入れられません: " .. f.src
                        .. " (" .. tostring(writer.err) .. ")"
                end
            end,
            close = function() pcall(function() writer:close() end) end,
        }
    else
        -- 古いKOReader向けフォールバック (ffi/zipwriter)。
        -- add(entry_path, content) 形式のため、ファイル内容を
        -- メモリへ読む。大きな本を含む場合は注意。
        local ok_zw, ZipWriter = pcall(require, "ffi/zipwriter")
        if not (ok_zw and ZipWriter) then
            return nil, "このKOReaderにはzip作成の手段がありません。"
        end
        local zip = ZipWriter:new{}
        if not zip:open(zip_path) then
            return nil, "zipを作成できません。"
        end
        adapter = {
            add_manifest = function(text)
                zip:add("localbackup/manifest.txt", text)
            end,
            add_file = function(entry, f)
                local content = read_file(f.src)
                if content == nil then
                    return "ファイルを読めません: " .. f.src
                end
                zip:add(entry, content)
            end,
            close = function() pcall(function() zip:close() end) end,
        }
    end

    local fail_err
    if manifest_text then
        fail_err = adapter.add_manifest(manifest_text)
    end
    if not fail_err then
        for _, group in ipairs(plan) do
            for _, f in ipairs(group.files) do
                local entry = "localbackup/" .. group.cat .. "/" .. f.rel
                fail_err = adapter.add_file(entry, f)
                if fail_err then break end
                report(f.rel)
                if maybe_yield(true) then
                    fail_err = "cancelled"
                    break
                end
            end
            if fail_err then break end
        end
    end
    adapter.close()
    if fail_err then return nil, fail_err end
    return true
end

-- zipを読み手として開く。archiver が無い環境では nil, nil を返し、
-- 呼び出し側が旧方式 (一時フォルダへ展開) へ回る。
-- 戻り値: arc / nil, error (error が nil なら archiver 自体が無い)
local function open_zip_reader(zip_path)
    local ok_arc, Archiver = pcall(require, "ffi/archiver")
    if not (ok_arc and Archiver and Archiver.Reader) then
        return nil, nil
    end
    local arc = Archiver.Reader:new()
    if not arc:open(zip_path) then
        local err = arc.err
        pcall(function() arc:close() end)
        return nil, "zipを開けません: " .. tostring(err)
    end
    return arc
end

-- 古いKOReader向け: zipを一時フォルダへ展開する。
-- 成功時は true (片付けは呼び出し側)、失敗時は nil, error。
local function unpack_to_staging(zip_path, staging, fail_text)
    if not (Device and type(Device.unpackArchive) == "function") then
        return nil, nil -- 展開手段自体が無い
    end
    remove_tree(staging)
    if not ensure_dir(staging) then
        return nil, "一時フォルダを作れません。"
    end
    local ok, result = pcall(Device.unpackArchive, Device,
        zip_path, staging, false)
    if not ok or not result then
        remove_tree(staging)
        return nil, fail_text
    end
    return true
end

-- 展開済み一時フォルダ内のカテゴリ別ファイル一覧。
-- selected があればそのカテゴリだけ。
-- 戻り値: { {cat, rel, src, size} }, cancelled
local function staged_entries(staging, selected)
    local entries = {}
    for _, cat in ipairs(CATEGORIES) do
        if not selected or selected[cat.id] then
            local base = staging .. "/localbackup/" .. cat.id
            local walked, walk_cancelled = walk(base)
            if walk_cancelled then return entries, true end
            for _, f in ipairs(walked) do
                entries[#entries + 1] = {
                    cat = cat.id, rel = f.rel, src = f.src,
                    size = f.size,
                }
            end
        end
    end
    return entries, false
end

-- zipの中身を調べる。戻り値: entries, categories_present / nil, error
-- entries = { {path, cat, rel, size}, ... } (ファイルのみ)
local function inspect_zip(zip_path)
    local arc, arc_err = open_zip_reader(zip_path)
    if arc then
        local entries = {}
        local present = {}
        for entry in arc:iterate() do
            if maybe_yield() then
                pcall(function() arc:close() end)
                return nil, "cancelled"
            end
            if entry.mode == "file" then
                local cat, rel = parse_entry(entry.path)
                if cat then
                    entries[#entries + 1] = {
                        path = entry.path, cat = cat, rel = rel,
                        size = entry.size or 0,
                    }
                    present[cat] = true
                end
            end
        end
        pcall(function() arc:close() end)
        return entries, present
    end
    if arc_err then return nil, arc_err end
    -- 古いKOReader向け: 一時フォルダへ展開して中身を調べる
    local staging = zip_path .. ".inspect-staging"
    local unpacked, unpack_err = unpack_to_staging(
        zip_path, staging, "zipを開けません。")
    if not unpacked then
        return nil, unpack_err
            or "このKOReaderではzipの中身を確認できません。"
    end
    local staged, staged_cancelled = staged_entries(staging)
    if staged_cancelled then
        remove_tree(staging)
        return nil, "cancelled"
    end
    local entries = {}
    local present = {}
    for _, e in ipairs(staged) do
        entries[#entries + 1] = {
            path = "localbackup/" .. e.cat .. "/" .. e.rel,
            cat = e.cat, rel = e.rel, size = e.size,
        }
        present[e.cat] = true
    end
    remove_tree(staging)
    return entries, present
end

-- 選択カテゴリのエントリを復元先へ展開する。
-- 戻り値: restored_count, skipped / nil, error
function LocalBackup:extractSelected(zip_path, selected, progress)
    local data_dir = self:dataDir()
    local home_dir = self:homeDir()
    local arc, arc_err = open_zip_reader(zip_path)
    if arc then
        local restored = 0
        local skipped = 0
        local fail_err
        local last_report = 0
        for entry in arc:iterate() do
            if maybe_yield() then
                pcall(function() arc:close() end)
                return nil, "cancelled"
            end
            if entry.mode == "file" then
                local cat, rel = parse_entry(entry.path)
                if cat and selected[cat] then
                    local dest = dest_for(cat, rel, data_dir, home_dir)
                    if not dest then
                        skipped = skipped + 1
                    else
                        local parent = dest:match("^(.*)/[^/]+$")
                        if parent then ensure_dir(parent) end
                        if arc:extractToPath(entry.path, dest) then
                            restored = restored + 1
                            local now = os.time()
                            if progress and now ~= last_report then
                                last_report = now
                                progress(restored, rel)
                            end
                        else
                            fail_err = "展開に失敗しました: " .. entry.path
                                .. " (" .. tostring(arc.err) .. ")"
                            break
                        end
                    end
                end
            end
        end
        pcall(function() arc:close() end)
        if fail_err then return nil, fail_err end
        return restored, skipped
    end
    if arc_err then return nil, arc_err end

    -- 古いKOReader向け: 一時フォルダへ全展開してから選んでコピー
    local staging = (data_dir or "/tmp") .. "/localbackup-staging"
    local unpacked, unpack_err = unpack_to_staging(
        zip_path, staging, "zipの展開に失敗しました。")
    if not unpacked then
        return nil, unpack_err
            or "このKOReaderにはzip展開の手段がありません。"
    end
    local staged, staged_cancelled =
        staged_entries(staging, selected)
    if staged_cancelled then
        remove_tree(staging)
        return nil, "cancelled"
    end
    local restored = 0
    local skipped = 0
    for _, e in ipairs(staged) do
        local dest = dest_for(e.cat, e.rel, data_dir, home_dir)
        if not dest then
            skipped = skipped + 1
        else
            local parent = dest:match("^(.*)/[^/]+$")
            if parent then ensure_dir(parent) end
            local content = read_file(e.src)
            local fh = content and io.open(dest, "wb")
            if fh then
                fh:write(content)
                fh:close()
                restored = restored + 1
            else
                skipped = skipped + 1
            end
        end
    end
    remove_tree(staging)
    return restored, skipped
end

----------------------------------------------------------------------
-- バックアップ一覧・ローテーション
----------------------------------------------------------------------

-- 保存先のバックアップ一覧 (新しい順)。
-- 戻り値: { {path, name, kind, label, size, mtime}, ... }
function LocalBackup:listBackups()
    local folder = self:backupFolder()
    local list = {}
    if not folder or not is_dir(folder) then return list end
    local ok, iter, dir_obj = pcall(lfs.dir, folder)
    if not ok or not iter then return list end
    for name in iter, dir_obj do
        if name:match("%.zip$") then
            local kind, label = parse_backup_name(name)
            if kind then
                local path = folder .. "/" .. name
                local attr = lfs.attributes(path)
                list[#list + 1] = {
                    path = path, name = name, kind = kind, label = label,
                    size = attr and attr.size or 0,
                    mtime = attr and attr.modification or 0,
                }
            end
        end
    end
    table.sort(list, function(a, b)
        if a.mtime ~= b.mtime then return a.mtime > b.mtime end
        return a.name > b.name
    end)
    return list
end

-- 途中で落ちて残った作成中一時ファイル (localbackup-*.zip.tmp /
-- snapshot-*.zip.tmp) と展開用一時フォルダを掃除する。
-- 実行中のバックアップがある間は、その一時ファイルを消さないよう
-- 何もしない (except_path を指定した場合はそれ以外を消す)。
-- 戻り値: 消した件数
function LocalBackup:cleanupStaleTmp(except_path)
    if backup_job_state.running and not except_path then return 0 end
    local folder = self:backupFolder()
    local deleted = 0
    if folder and is_dir(folder) then
        local ok, iter, dir_obj = pcall(lfs.dir, folder)
        if ok and iter then
            local names = {}
            for name in iter, dir_obj do names[#names + 1] = name end
            for _, name in ipairs(names) do
                local path = folder .. "/" .. name
                if path ~= except_path and (
                        name:match("^localbackup%-.*%.zip%.tmp$")
                        or name:match("^snapshot%-.*%.zip%.tmp$")) then
                    if os.remove(path) then
                        deleted = deleted + 1
                    end
                elseif path ~= except_path
                        and name:match("%.zip%.inspect%-staging$") then
                    if remove_tree(path) then
                        deleted = deleted + 1
                    end
                end
            end
        end
    end
    local data_dir = self:dataDir()
    if data_dir then
        local staging = data_dir .. "/localbackup-staging"
        if staging ~= except_path and is_dir(staging) then
            if remove_tree(staging) then deleted = deleted + 1 end
        end
    end
    if deleted > 0 then
        logger.warn("LocalBackup: cleaned stale tmp files:", deleted)
    end
    return deleted
end

function LocalBackup:pruneBackups()
    local keep = self:keepCount()
    local backups = {}
    local snapshots = {}
    for _, item in ipairs(self:listBackups()) do
        if item.kind == "snapshot" then
            snapshots[#snapshots + 1] = item
        else
            backups[#backups + 1] = item
        end
    end
    local deleted = 0
    for _, item in ipairs(rotation_targets(backups, keep)) do
        if os.remove(item.path) then deleted = deleted + 1 end
    end
    for _, item in ipairs(rotation_targets(snapshots, SNAPSHOT_KEEP)) do
        if os.remove(item.path) then deleted = deleted + 1 end
    end
    -- 残骸の一時ファイルもついでに掃除する (実行中は除く)
    self:cleanupStaleTmp()
    return deleted
end

local function unique_path(folder, prefix)
    local stamp = os.date("%Y%m%d-%H%M%S")
    local path = folder .. "/" .. prefix .. stamp .. ".zip"
    local n = 2
    while is_file(path) or is_file(path .. ".tmp") do
        path = folder .. "/" .. prefix .. stamp .. "-" .. n .. ".zip"
        n = n + 1
    end
    return path
end

local function build_manifest(kind, plan, total_size)
    local lines = {
        "localbackup_manifest=1",
        "kind=" .. kind,
        "created=" .. os.date("%Y-%m-%d %H:%M:%S"),
        "total_size=" .. tostring(total_size),
    }
    for _, group in ipairs(plan) do
        lines[#lines + 1] = string.format("category.%s=%d",
            group.cat, #group.files)
    end
    return table.concat(lines, "\n") .. "\n"
end

----------------------------------------------------------------------
-- 実行中の入力ロックと進捗表示 (他の自作プラグインと同じ方式)
----------------------------------------------------------------------

local InputShield
if InputContainer then
    InputShield = InputContainer:extend{
        modal = true,
        on_cancel = nil,
    }
    function InputShield:init()
        -- 全画面タップで中止を受け付ける (進捗表示の上に重ねる)
        if self.registerTouchZones then
            pcall(function()
                self:registerTouchZones({
                    {
                        id = "localbackup_cancel_tap",
                        ges = "tap",
                        screen_zone = {
                            ratio_x = 0, ratio_y = 0,
                            ratio_w = 1, ratio_h = 1,
                        },
                        handler = function()
                            if self.on_cancel then
                                self.on_cancel()
                            end
                            return true
                        end,
                    },
                })
            end)
        end
    end
    function InputShield:handleEvent(event)
        if event and (event.handler == "Gesture"
                or event.handler == "KeyPress") then
            return true
        end
        return InputContainer.handleEvent(self, event)
    end
end

function LocalBackup:showInputShield(on_cancel)
    if self._input_shield then
        if on_cancel then self._input_shield.on_cancel = on_cancel end
        return
    end
    if not InputShield then return end
    local ok, shield = pcall(function()
        return InputShield:new{ on_cancel = on_cancel }
    end)
    if ok and shield then
        self._input_shield = shield
        UIManager:show(shield)
    end
end

-- 進捗ダイアログより上に置き直してタップ中止を受け付ける。
function LocalBackup:raiseInputShield()
    if not self._input_shield then return end
    local shield = self._input_shield
    pcall(function() UIManager:close(shield) end)
    pcall(function() UIManager:show(shield) end)
end

function LocalBackup:hideInputShield()
    if self._input_shield then
        local shield = self._input_shield
        self._input_shield = nil
        pcall(function() UIManager:close(shield) end)
    end
end

function LocalBackup:showProgress(label, force)
    local now = now_seconds()
    if not force and self._progress_dialog
            and self._progress_shown_at
            and now - self._progress_shown_at < pacing.progress then
        return
    end
    self._progress_shown_at = now
    self:hideProgress()
    self._progress_dialog = InfoMessage:new{
        text = label
            .. "\n画面をタップすると中止できます。",
        dismissable = false,
        modal = true,
    }
    UIManager:show(self._progress_dialog)
    self:raiseInputShield()
    pcall(function() UIManager:forceRePaint() end)
end

function LocalBackup:hideProgress()
    if self._progress_dialog then
        local dialog = self._progress_dialog
        self._progress_dialog = nil
        pcall(function() UIManager:close(dialog) end)
    end
end

-- 重い処理を段階的に進める。work はコルーチンの中で動き、
-- maybe_yield() の区切りでUIへ制御を戻す。画面タップで中止を
-- 要求でき、work 側は区切りで中止を受け取って後片付けする。
-- done(result, err, cancelled)。err == "cancelled" の場合は
-- cancelled が true になる。opts.auto のときは自動用ペース
-- (短いスライス・広い間隔) で進め、進捗ダイアログも入力
-- シールドも出さない (読書中のタップで中止されたりページ送り
-- が塞がれたりしない)。自動実行が「すでに実行中」で始まれ
-- ない場合もポップアップは出さない。手動実行の進捗・中止・
-- 実行中通知は従来どおり。
function LocalBackup:runWithProgress(title, work, done, opts)
    local silent = opts and opts.auto and true or false
    if self._running or backup_job_state.running then
        if not silent then
            showInfo("すでに実行中です。", 3)
        end
        return false
    end
    self._running = true
    backup_job_state.running = true
    pacing = (opts and opts.auto) and PACING_AUTO or PACING_MANUAL
    local cancelled = false
    local finished = false
    local function request_cancel()
        if finished or cancelled then return end
        cancelled = true
        if not silent then
            self:showProgress("中止しています…", true)
        end
    end
    if not silent then
        self:showInputShield(request_cancel)
        self:showProgress(title, true)
    end
    local co = coroutine.create(function()
        return work(function(label, force)
            if not silent then
                self:showProgress(label, force)
            end
        end)
    end)
    local function finish(result, err)
        if finished then return end
        finished = true
        self:hideProgress()
        self:hideInputShield()
        self._running = false
        backup_job_state.running = false
        slice_deadline = nil
        pacing = PACING_MANUAL
        -- 中止・エラー・再予約失敗で残った一時ファイルを掃除する
        pcall(function() self:cleanupStaleTmp() end)
        local was_cancelled = cancelled or err == "cancelled"
        if was_cancelled then
            done(nil, "cancelled", true)
        else
            done(result, err, false)
        end
    end
    local function step()
        if finished then return end
        slice_deadline = now_seconds() + pacing.slice
        local ok, result, err = coroutine.resume(co, cancelled)
        if not ok then
            finish(nil, tostring(result))
            return
        end
        if coroutine.status(co) == "dead" then
            finish(result, err)
            return
        end
        -- 次のスライスを少し間を空けて予約する。予約に全部
        -- 失敗したら、止まったままにせずエラーで終わらせる
        -- (作成中の一時ファイルは次回掃除される)。
        local scheduled = false
        if UIManager.scheduleIn then
            scheduled = pcall(UIManager.scheduleIn, UIManager,
                pacing.gap, step)
        end
        if not scheduled and UIManager.nextTick then
            scheduled = pcall(UIManager.nextTick, UIManager, step)
        end
        if not scheduled then
            finish(nil, "処理の再予約に失敗しました (scheduleIn)")
        end
    end
    defer(step)
    return true
end

----------------------------------------------------------------------
-- バックアップ実行
----------------------------------------------------------------------

-- selected カテゴリを kind ("localbackup"/"snapshot") で保存する。
-- 収集・圧縮とも段階実行 (runWithProgress のコルーチン内) で
-- 進み、中止時は一時ファイルを消して nil, "cancelled" を返す。
-- 戻り値: path, file_count / nil, error
function LocalBackup:createBackup(selected, kind, progress)
    local folder = self:backupFolder()
    if not folder then
        return nil, "保存先フォルダが取得できません。"
    end
    if not ensure_dir(folder) then
        return nil, "保存先フォルダを作れません:\n" .. folder
    end
    -- 前回途中で落ちて残った一時ファイルを先に掃除する
    self:cleanupStaleTmp(folder .. "/.keep-current")
    local prefix = kind == "snapshot" and SNAPSHOT_PREFIX or BACKUP_PREFIX
    local zip_path = unique_path(folder, prefix)
    local tmp_path = zip_path .. ".tmp"
    -- 収集の段階から作成中と分かるよう、一時ファイルを先に作る。
    -- Koofr更新・自作プラグイン更新はこの一時ファイルと
    -- localbackup_last_backup / localbackup_last_auto_attempt を
    -- 見て、バックアップ完了後20秒待つ形になっているため、
    -- 名前と記録の付け方は変えない。
    local marker = io.open(tmp_path, "wb")
    if not marker then
        return nil, "バックアップファイルを作成できません:\n" .. tmp_path
    end
    marker:close()
    progress("対象ファイルを集めています…")
    local plan, total_size, _notes, collect_cancelled =
        self:collectPlan(selected, progress)
    if collect_cancelled then
        os.remove(tmp_path)
        return nil, "cancelled"
    end
    if #plan == 0 then
        os.remove(tmp_path)
        return nil, "バックアップ対象のファイルがありません。"
    end
    local manifest = build_manifest(kind, plan, total_size)
    progress("バックアップ中…")
    local ok, err = write_zip(tmp_path, plan, manifest,
        function(done, total, label)
            local percent = total > 0
                and math.floor(done * 100 / total + 0.5) or 100
            progress(string.format(
                "バックアップ中… %d / %d件 (%d%%)\n%s",
                done, total, percent, label), done == total)
        end)
    if not ok then
        os.remove(tmp_path)
        return nil, err
    end
    progress("保存しています…")
    if maybe_yield(true, true) then
        os.remove(tmp_path)
        return nil, "cancelled"
    end
    if not os.rename(tmp_path, zip_path) then
        os.remove(tmp_path)
        return nil, "バックアップファイルを作成できません:\n" .. zip_path
    end
    if kind ~= "snapshot" then
        -- 保持数の掃除で落ちても記録が実ファイルと合うよう、
        -- 置き換え直後に最終バックアップ時刻を記録する
        G_reader_settings:saveSetting(SETTING_LAST_BACKUP, os.time())
    end
    local file_count = 0
    for _, group in ipairs(plan) do
        file_count = file_count + #group.files
    end
    return zip_path, file_count
end

local function any_category_selected(selected)
    for _, cat in ipairs(CATEGORIES) do
        if selected[cat.id] then return true end
    end
    return false
end
local function plan_file_count(plan)
    local count = 0
    for _, group in ipairs(plan) do
        count = count + #group.files
    end
    return count
end
-- 手動・自動で共通のバックアップ実行 (runWithProgress の work)
local function backup_work(self, selected)
    return function(progress)
        local path, count_or_err = self:createBackup(
            selected, "localbackup", progress)
        if not path then return nil, count_or_err end
        local deleted = self:pruneBackups()
        return { path = path, count = count_or_err,
            deleted = deleted }
    end
end

function LocalBackup:confirmAndBackup()
    local essential = self:essentialErrorText()
    if essential then showInfo(essential, 6) return end
    local selected = self:selectedCategories()
    if not any_category_selected(selected) then
        showInfo("バックアップ対象が選ばれていません。\n"
            .. "「バックアップ対象」から選んでください。", 5)
        return
    end
    self:runWithProgress("対象ファイルを集めています…", function(progress)
        local plan, total_size, notes, cancelled =
            self:collectPlan(selected, progress)
        if cancelled then return nil, "cancelled" end
        return { plan = plan, total_size = total_size, notes = notes }
    end, function(result, err, cancelled)
        if cancelled then
            showInfo("バックアップを中止しました。", 4)
            return
        end
        if err then
            showInfo("対象の収集に失敗しました。\n" .. tostring(err), 6)
            return
        end
        if #result.plan == 0 then
            showInfo("バックアップ対象のファイルがありません。", 5)
            return
        end
        local lines = { "この内容でバックアップしますか？", "" }
        for _, group in ipairs(result.plan) do
            lines[#lines + 1] = string.format("・%s: %d件",
                CATEGORY_BY_ID[group.cat].label, #group.files)
        end
        local file_count = plan_file_count(result.plan)
        lines[#lines + 1] = string.format("合計 %d件 / %s",
            file_count, format_size(result.total_size))
        lines[#lines + 1] = "保存先: " .. tostring(self:backupFolder())
        for _, note in ipairs(result.notes) do
            lines[#lines + 1] = "※" .. note
        end
        UIManager:show(ConfirmBox:new{
            text = table.concat(lines, "\n"),
            ok_text = "バックアップする",
            cancel_text = "キャンセル",
            ok_callback = function()
                self:doBackup(selected)
            end,
        })
    end)
end

function LocalBackup:doBackup(selected)
    self:runWithProgress("バックアップ中…",
        backup_work(self, selected),
        function(result, err, cancelled)
            if cancelled then
                showInfo("バックアップを中止しました。", 4)
                return
            end
            if err then
                showInfo("バックアップに失敗しました。\n" .. tostring(err), 8)
                return
            end
            G_reader_settings:saveSetting(SETTING_LAST_BACKUP, os.time())
            local text = string.format(
                "バックアップが完了しました。\n%d件\n%s",
                result.count, result.path)
            if result.deleted > 0 then
                text = text .. string.format(
                    "\n古いバックアップを%d件削除しました。", result.deleted)
            end
            showInfo(text, 6)
        end)
end

----------------------------------------------------------------------
-- 復元
----------------------------------------------------------------------

-- 全画面メニューの共通形
local function show_fullscreen_menu(title, items)
    local menu
    menu = Menu:new{
        title = title,
        item_table = items,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        close_callback = function() UIManager:close(menu) end,
    }
    UIManager:show(menu)
    return menu
end

function LocalBackup:showRestoreList()
    local essential = self:essentialErrorText()
    if essential then showInfo(essential, 6) return end
    local list = self:listBackups()
    if #list == 0 then
        showInfo("バックアップがまだありません。\n保存先: "
            .. tostring(self:backupFolder()), 5)
        return
    end
    local items = {}
    for _, item in ipairs(list) do
        local kind_label = item.kind == "snapshot"
            and "復元前スナップショット" or "バックアップ"
        items[#items + 1] = {
            text = string.format("%s  %s  (%s)",
                item.label, kind_label, format_size(item.size)),
            callback = function()
                self:prepareRestore(item)
            end,
        }
    end
    show_fullscreen_menu("復元するバックアップを選ぶ", items)
end

function LocalBackup:prepareRestore(item)
    self:runWithProgress("バックアップの中身を確認中…", function()
        local entries, present_or_err = inspect_zip(item.path)
        if not entries then return nil, present_or_err end
        return { entries = entries, present = present_or_err }
    end, function(result, err, cancelled)
        if cancelled then
            showInfo("確認を中止しました。", 4)
            return
        end
        if err then
            showInfo("バックアップを確認できませんでした。\n"
                .. tostring(err), 8)
            return
        end
        if #result.entries == 0 then
            showInfo("このバックアップには復元できる"
                .. "ファイルがありません。", 5)
            return
        end
        self:showRestoreCategorySelect(item, result.present)
    end)
end

function LocalBackup:showRestoreCategorySelect(item, present)
    local selected = {}
    for _, cat in ipairs(CATEGORIES) do
        if present[cat.id] then selected[cat.id] = true end
    end
    local menu
    local function build_items()
        local items = {}
        for _, cat in ipairs(CATEGORIES) do
            if present[cat.id] then
                items[#items + 1] = {
                    text = (selected[cat.id] and "☑ " or "☐ ")
                        .. cat.label,
                    callback = function()
                        selected[cat.id] = not selected[cat.id]
                        menu:switchItemTable(
                            "復元する項目を選ぶ", build_items(), 1)
                    end,
                }
            end
        end
        items[#items + 1] = {
            text = "この項目で復元する",
            callback = function()
                UIManager:close(menu)
                self:confirmRestore(item, selected)
            end,
        }
        return items
    end
    menu = show_fullscreen_menu("復元する項目を選ぶ", build_items())
end

function LocalBackup:confirmRestore(item, selected)
    local labels = {}
    for _, cat in ipairs(CATEGORIES) do
        if selected[cat.id] then labels[#labels + 1] = cat.label end
    end
    if #labels == 0 then
        showInfo("復元する項目が選ばれていません。", 4)
        return
    end
    local text = string.format(
        "%s のバックアップから復元しますか？\n\n項目: %s\n\n"
        .. "現在のファイルは上書きされます。"
        .. "復元前に現在の状態のスナップショットを自動で作るため、"
        .. "あとから戻すこともできます。",
        item.label, table.concat(labels, "、"))
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = "復元する",
        cancel_text = "キャンセル",
        ok_callback = function()
            self:doRestore(item, selected)
        end,
    })
end

function LocalBackup:doRestore(item, selected)
    self:runWithProgress("復元前スナップショットを作成中…",
        function(progress)
            local snapshot_path, snapshot_err = self:createBackup(
                selected, "snapshot", progress)
            if not snapshot_path then
                return nil, "スナップショットを作れなかったため、"
                    .. "復元を中止しました。\n" .. tostring(snapshot_err)
            end
            progress("復元中…")
            local restored, skipped_or_err = self:extractSelected(
                item.path, selected, function(count, label)
                    progress(string.format("復元中… %d件\n%s",
                        count, label))
                end)
            if not restored then
                return nil, tostring(skipped_or_err)
                    .. "\nスナップショット: " .. snapshot_path
            end
            self:pruneBackups()
            return {
                restored = restored,
                skipped = skipped_or_err or 0,
                snapshot_path = snapshot_path,
            }
        end, function(result, err, cancelled)
            if cancelled then
                showInfo("復元を中止しました。\n"
                    .. "途中まで戻したファイルがある場合は、"
                    .. "復元前スナップショットから戻せます。", 8)
                return
            end
            if err then
                showInfo("復元に失敗しました。\n" .. tostring(err), 8)
                return
            end
            local text = string.format(
                "復元が完了しました。%d件を戻しました。\n"
                .. "反映にはKOReaderの再起動が必要です。\n"
                .. "今すぐ再起動しますか？",
                result.restored)
            if result.skipped > 0 then
                text = text .. string.format(
                    "\n※%d件は配置先が決められず戻せませんでした。",
                    result.skipped)
            end
            UIManager:show(ConfirmBox:new{
                text = text,
                ok_text = "今すぐ再起動",
                cancel_text = "あとで",
                ok_callback = function()
                    if UIManager.restartKOReader then
                        return UIManager:restartKOReader()
                    end
                    showInfo("自動再起動できませんでした。\n"
                        .. "KOReaderを手動で再起動してください。", 6)
                end,
            })
        end)
end

----------------------------------------------------------------------
-- 保存先・保持数・リマインダーの設定UI
----------------------------------------------------------------------

-- 1行入力ダイアログの共通形。確定時は前後空白を除いた文字列を
-- on_submit へ渡す (閉じてから呼ぶ)。
local function prompt_text(opts)
    local dialog
    dialog = InputDialog:new{
        title = opts.title,
        input = opts.input or "",
        input_hint = opts.input_hint,
        description = opts.description,
        buttons = {
            {
                {
                    text = "キャンセル",
                    id = "close",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = opts.ok_text or "保存",
                    is_enter_default = true,
                    callback = function()
                        local value = dialog:getInputText() or ""
                        value = value:match("^%s*(.-)%s*$") or ""
                        UIManager:close(dialog)
                        opts.on_submit(value)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function LocalBackup:promptFolder()
    local essential = self:essentialErrorText()
    if essential then showInfo(essential, 6) return end
    local ok, PathChooser = pcall(require, "ui/widget/pathchooser")
    if not ok or not PathChooser then
        prompt_text{
            title = "保存先フォルダのパス",
            input = self:backupFolder() or "",
            input_hint = "/sdcard/koreader/backups",
            description = "バックアップzipを保存するフォルダのパスを"
                .. "入力してください。",
            on_submit = function(path)
                if path ~= "" then self:saveFolder(path) end
            end,
        }
        return
    end
    local start = self:backupFolder() or self:homeDir()
    if not is_dir(start) then start = "/" end
    local chooser = PathChooser:new{
        title = "保存先フォルダを選ぶ",
        select_directory = true,
        select_file = false,
        show_files = false,
        path = start,
        onConfirm = function(dir)
            if type(dir) == "string" and dir ~= "" then
                self:saveFolder(dir)
            end
        end,
    }
    UIManager:show(chooser)
end

function LocalBackup:saveFolder(dir)
    dir = normalize_dir(dir)
    if not dir then return end
    if not ensure_dir(dir) then
        showInfo("フォルダを作れません:\n" .. dir, 5)
        return
    end
    G_reader_settings:saveSetting(SETTING_FOLDER, dir)
    showInfo("保存先を設定しました。\n" .. dir, 4)
end

function LocalBackup:showStatus()
    local last = tonumber(
        G_reader_settings:readSetting(SETTING_LAST_BACKUP))
    local list = self:listBackups()
    local backup_count = 0
    for _, item in ipairs(list) do
        if item.kind ~= "snapshot" then
            backup_count = backup_count + 1
        end
    end
    local keep = self:keepCount()
    local lines = {
        "保存先: " .. tostring(self:backupFolder()),
        string.format("バックアップ: %d件（保持数: %s）",
            backup_count, keep <= 0 and "無制限" or (keep .. "件")),
        "最終バックアップ: " .. (last
            and os.date("%Y-%m-%d %H:%M", last) or "まだありません"),
        "1日1回の自動バックアップ: "
            .. (self:autoDailyEnabled() and "オン" or "オフ"),
    }
    showInfo(table.concat(lines, "\n"), 8)
end

----------------------------------------------------------------------
-- Wi-Fi同期 (旧 lansync.koplugin を統合)
-- 同期するのは読書位置・読書履歴・読書統計と著者一覧・著書一覧設定。
-- 表示設定と書籍ファイルは同期しない。
----------------------------------------------------------------------

-- 題名・著者の照合用正規化 (booksearch と同じ考え方の簡易版:
-- 小文字化と空白除去。全角/かな変換はしない)
local function normalize(text)
    if type(text) ~= "string" then return "" end
    local out = text:lower():gsub("%s+", "")
    out = out:gsub("\227\128\128", "") -- 全角空白
    return out
end

local function filename_of(path)
    if type(path) ~= "string" then return "" end
    return path:match("([^/\\]+)$") or path
end


-- ファイル名照合用の強い正規化。全角英数記号→半角、半角カナ→
-- 全角カナ、小文字化し、空白・記号・句読点を落とす。
-- DriveSync等で全角/半角や記号だけ違うファイル名でも一致させる。
local HALFWIDTH_KANA = {
    [0xFF66]="ヲ",[0xFF67]="ァ",[0xFF68]="ィ",[0xFF69]="ゥ",
    [0xFF6A]="ェ",[0xFF6B]="ォ",[0xFF6C]="ャ",[0xFF6D]="ュ",
    [0xFF6E]="ョ",[0xFF6F]="ッ",[0xFF70]="ー",[0xFF71]="ア",
    [0xFF72]="イ",[0xFF73]="ウ",[0xFF74]="エ",[0xFF75]="オ",
    [0xFF76]="カ",[0xFF77]="キ",[0xFF78]="ク",[0xFF79]="ケ",
    [0xFF7A]="コ",[0xFF7B]="サ",[0xFF7C]="シ",[0xFF7D]="ス",
    [0xFF7E]="セ",[0xFF7F]="ソ",[0xFF80]="タ",[0xFF81]="チ",
    [0xFF82]="ツ",[0xFF83]="テ",[0xFF84]="ト",[0xFF85]="ナ",
    [0xFF86]="ニ",[0xFF87]="ヌ",[0xFF88]="ネ",[0xFF89]="ノ",
    [0xFF8A]="ハ",[0xFF8B]="ヒ",[0xFF8C]="フ",[0xFF8D]="ヘ",
    [0xFF8E]="ホ",[0xFF8F]="マ",[0xFF90]="ミ",[0xFF91]="ム",
    [0xFF92]="メ",[0xFF93]="モ",[0xFF94]="ヤ",[0xFF95]="ユ",
    [0xFF96]="ヨ",[0xFF97]="ラ",[0xFF98]="リ",[0xFF99]="ル",
    [0xFF9A]="レ",[0xFF9B]="ロ",[0xFF9C]="ワ",[0xFF9D]="ン",
}
local function utf8_codepoints(text)
    local cps, i, n = {}, 1, #text
    while i <= n do
        local b = text:byte(i)
        local cp, len
        if b < 0x80 then cp, len = b, 1
        elseif b >= 0xC2 and b < 0xE0 and i + 1 <= n then
            cp = (b - 0xC0) * 0x40 + (text:byte(i + 1) - 0x80); len = 2
        elseif b >= 0xE0 and b < 0xF0 and i + 2 <= n then
            cp = (b - 0xE0) * 0x1000
                + (text:byte(i + 1) - 0x80) * 0x40
                + (text:byte(i + 2) - 0x80); len = 3
        elseif b >= 0xF0 and b < 0xF5 and i + 3 <= n then
            cp = (b - 0xF0) * 0x40000
                + (text:byte(i + 1) - 0x80) * 0x1000
                + (text:byte(i + 2) - 0x80) * 0x40
                + (text:byte(i + 3) - 0x80); len = 4
        else cp, len = b, 1 end
        cps[#cps + 1] = { cp = cp, raw = text:sub(i, i + len - 1) }
        i = i + len
    end
    return cps
end

local function normalize_filename_key(text)
    if type(text) ~= "string" then return "" end
    local out = {}
    for _, item in ipairs(utf8_codepoints(text)) do
        local cp = item.cp
        if cp >= 0xFF01 and cp <= 0xFF5E then cp = cp - 0xFEE0 end
        if HALFWIDTH_KANA[cp] then
            out[#out + 1] = HALFWIDTH_KANA[cp]
        elseif cp >= 0x41 and cp <= 0x5A then
            out[#out + 1] = string.char(cp + 0x20)
        elseif (cp >= 0x30 and cp <= 0x39)
                or (cp >= 0x61 and cp <= 0x7A) then
            out[#out + 1] = string.char(cp)
        elseif cp >= 0x80
                and not (cp >= 0x2000 and cp <= 0x206F) -- 句読点類
                and not (cp >= 0x3000 and cp <= 0x303F) -- 、。「」等
                and not (cp >= 0xFE30 and cp <= 0xFE6F)
                and cp ~= 0xFF65 and cp ~= 0x30FB then -- ・
            out[#out + 1] = item.raw
        end
        -- 空白・ASCII記号・句読点は落とす
    end
    return table.concat(out)
end

-- 拡張子を除いたファイル名の照合キー (拡張子違いでも一致)
local function filename_stem_key(filename)
    if type(filename) ~= "string" then return "" end
    local stem = filename:gsub("%.[^.]+$", "")
    return normalize_filename_key(stem)
end

local function path_components(path)
    local parts = {}
    if type(path) ~= "string" then return parts end
    for part in path:gmatch("[^/\\]+") do
        parts[#parts + 1] = part
    end
    return parts
end

-- パス末尾 n 要素の照合キー (フォルダ名＋ファイル名等)。
-- 端末で保存先の前半が違っても末尾が同じなら一致する。
local function path_suffix_key(path, n)
    local parts = path_components(path)
    if #parts < n then return "" end
    local keys = {}
    for i = #parts - n + 1, #parts do
        keys[#keys + 1] = normalize_filename_key(parts[i])
    end
    local key = table.concat(keys, "/")
    if key:gsub("/", "") == "" then return "" end
    return key
end

-- 候補パス群から、相手パスの末尾と最も長く一致するものを選ぶ。
-- 同点なら浅いパス、次に辞書順 (決定的に選ぶ)。
local function choose_candidate(candidates, remote_path)
    if type(candidates) ~= "table" or #candidates == 0 then
        return nil
    end
    local remote = path_components(remote_path or "")
    local best, best_score = nil, -1
    for _, cand in ipairs(candidates) do
        local parts = path_components(cand)
        local score = 0
        while score < #parts and score < #remote
                and normalize_filename_key(parts[#parts - score])
                    == normalize_filename_key(
                        remote[#remote - score]) do
            score = score + 1
        end
        if score > best_score
                or (score == best_score and best
                    and (#parts < #path_components(best)
                        or (#parts == #path_components(best)
                            and cand < best))) then
            best, best_score = cand, score
        end
    end
    return best
end

-- 走査ルートとして妥当な祖先か。浅すぎる場所
-- (/storage/emulated/0 等) は走査が巨大になるため祖先としては
-- 使わない (履歴フォルダ自体は深さによらず使う)。
local SHALLOW_ROOTS = {
    ["/"] = true, ["/storage"] = true, ["/storage/emulated"] = true,
    ["/storage/emulated/0"] = true, ["/sdcard"] = true,
    ["/mnt"] = true, ["/data"] = true, ["/data/media"] = true,
    ["/data/media/0"] = true,
}
local function is_scannable_ancestor(dir)
    if type(dir) ~= "string" then return false end
    if SHALLOW_ROOTS[dir] then return false end
    return #path_components(dir) >= 2
end

-- 読書位置エントリの識別キー。hash優先、次に題名＋著者、最後にファイル名。
local function position_key(entry)
    if type(entry) ~= "table" then return nil end
    if type(entry.hash) == "string" and entry.hash ~= "" then
        return "hash:" .. entry.hash
    end
    local title = normalize(entry.title)
    if title ~= "" then
        return "ta:" .. title .. "\n" .. normalize(entry.authors)
    end
    local fn = normalize(entry.filename)
    if fn ~= "" then return "file:" .. fn end
    return nil
end

local function valid_position(entry)
    if type(entry) ~= "table" then return false end
    if not position_key(entry) then return false end
    local pct = tonumber(entry.percent)
    local xp = entry.xpointer
    if pct == nil and type(xp) ~= "string" then return false end
    if pct ~= nil and (pct < 0 or pct > 1) then return false end
    return true
end

-- 2つの位置のうち採用する方を返す。進んでいる方、ほぼ同じなら新しい方。
local function pick_position(a, b)
    if not valid_position(a) then return b end
    if not valid_position(b) then return a end
    local pa = tonumber(a.percent) or 0
    local pb = tonumber(b.percent) or 0
    if math.abs(pa - pb) > 0.001 then
        return pa > pb and a or b
    end
    local ta = tonumber(a.updated_at) or 0
    local tb = tonumber(b.updated_at) or 0
    if ta ~= tb then return ta > tb and a or b end
    -- 同点なら xpointer のある方
    if type(a.xpointer) == "string" and type(b.xpointer) ~= "string" then
        return a
    end
    return b
end

-- 位置・履歴・統計の統合で共通の集計 (どちら側にあったか)
local function new_merge_stats()
    return { local_only = 0, remote_only = 0, both = 0, invalid = 0 }
end
local function count_merge_side(stats, side)
    if side == "local" then
        stats.local_only = stats.local_only + 1
    elseif side == "remote" then
        stats.remote_only = stats.remote_only + 1
    else
        stats.both = stats.both + 1
    end
end
local function add_both_sides(add, local_list, remote_list)
    for _, e in ipairs(local_list or {}) do add(e, "local") end
    for _, e in ipairs(remote_list or {}) do add(e, "remote") end
end

-- 位置リスト同士を統合する。戻り値: 統合リスト, 統計
local function merge_positions(local_list, remote_list)
    local by_key, order = {}, {}
    local stats = new_merge_stats()
    local function add(entry, side)
        if not valid_position(entry) then
            stats.invalid = stats.invalid + 1
            return
        end
        local key = position_key(entry)
        if by_key[key] then
            by_key[key].entry = pick_position(by_key[key].entry, entry)
            if by_key[key].side ~= side then
                by_key[key].side = "both"
            end
        else
            by_key[key] = { entry = entry, side = side }
            order[#order + 1] = key
        end
    end
    add_both_sides(add, local_list, remote_list)
    local merged = {}
    for _, key in ipairs(order) do
        merged[#merged + 1] = by_key[key].entry
        count_merge_side(stats, by_key[key].side)
    end
    return merged, stats
end


-- 読書履歴エントリの妥当性 (識別キーと最終読書日時があること)
local function valid_history(entry)
    if type(entry) ~= "table" then return false end
    if not position_key(entry) then return false end
    local t = tonumber(entry.time)
    return t ~= nil and t > 0
end

-- 履歴エントリが「ファイルなし (削除済表示)」側かどうか。
-- 収集時に付けた missing フラグと、仮パス (.localbackup-history)
-- の両方で判定する (旧版相手から来たエントリにも効く)。
local function history_entry_missing(entry)
    if type(entry) ~= "table" then return false end
    if entry.missing == true or entry.file_exists == false then
        return true
    end
    return type(entry.path) == "string"
        and entry.path:find("/%.localbackup%-history/") ~= nil
end

local function history_title_keys(entry)
    local keys = {}
    if type(entry) ~= "table" then return keys end
    local k1 = normalize_filename_key(entry.title)
    if k1 ~= "" then keys[k1] = true end
    local k2 = filename_stem_key(entry.title)
    if k2 ~= "" then keys[k2] = true end
    return keys
end

local function history_authors_compatible(a, b)
    local ka = normalize_filename_key(a and a.authors)
    local kb = normalize_filename_key(b and b.authors)
    return ka == "" or kb == "" or ka == kb
end

-- 2つの履歴エントリが同じ本かどうか。hash一致、題名＋著者
-- (表記ゆれ吸収)、ファイル名 (表記ゆれ・拡張子違い吸収) で判定。
-- ファイル名だけの一致は、片方がファイルなし (削除済) の場合か
-- 題名・著者が矛盾しない場合に限る (同名の別本を潰さないため)。
local function same_history_book(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    if a.hash and b.hash and a.hash == b.hash then return true end
    local a_missing = history_entry_missing(a)
    local b_missing = history_entry_missing(b)
    local one_missing = a_missing ~= b_missing
    local title_a = history_title_keys(a)
    local title_b = history_title_keys(b)
    local title_match = false
    for k in pairs(title_a) do
        if title_b[k] then title_match = true break end
    end
    local file_a = normalize_filename_key(a.filename)
    local file_b = normalize_filename_key(b.filename)
    local stem_a = filename_stem_key(a.filename)
    local stem_b = filename_stem_key(b.filename)
    local file_match = (file_a ~= "" and file_a == file_b)
        or (stem_a ~= "" and stem_a == stem_b)
    -- 題名が相手のファイル名 (拡張子除く) と一致する形
    -- (削除済側は題名がファイル名になっていることが多い)
    local cross_match = (stem_b ~= "" and title_a[stem_b])
        or (stem_a ~= "" and title_b[stem_a])
    if title_match and history_authors_compatible(a, b) then
        -- 題名一致でも、両方に別々のhashがあり著者も違うなら別本
        if a.hash and b.hash and a.hash ~= b.hash
                and not history_authors_compatible(a, b) then
            return false
        end
        return true
    end
    if file_match or cross_match then
        if one_missing then return true end
        if title_match or cross_match then
            return history_authors_compatible(a, b)
        end
        -- 両方実ファイルありでファイル名だけ同じ場合は、
        -- 題名がどちらか欠けている時だけ同じ本とみなす
        if next(title_a) == nil or next(title_b) == nil then
            return true
        end
    end
    return false
end

-- 履歴リスト同士を統合する。本ごとに新しい方を採用し、
-- 最終読書日時の新しい順に並べる。識別キーが端末で違う
-- (片方だけ partial_md5 が取れている等) 場合や、同じ本で
-- 実ファイルのある履歴と「削除済」履歴が重複している場合も、
-- 同じ本として1冊に統合する (削除済側は消え、最終読書日時は
-- 新しい方を残す。冊数は水増ししない)。
-- 戻り値: 統合リスト, 統計 (duplicates_cleaned = 重複掃除件数)
local function merge_history(local_list, remote_list)
    local items = {}
    local stats = new_merge_stats()
    stats.duplicates_cleaned = 0
    local function find_existing(entry)
        local best, best_score = nil, -1
        for _, item in ipairs(items) do
            local cur = item.entry
            if same_history_book(entry, cur) then
                -- hash一致を最優先、次に実ファイルのある方
                local score = 0
                if entry.hash and cur.hash
                        and entry.hash == cur.hash then
                    score = score + 2
                end
                if not history_entry_missing(cur) then
                    score = score + 1
                end
                if score > best_score then
                    best, best_score = item, score
                end
            end
        end
        return best
    end
    local function add(entry, side)
        if not valid_history(entry) then
            stats.invalid = stats.invalid + 1
            return
        end
        local cur = find_existing(entry)
        if cur then
            local cur_missing = history_entry_missing(cur.entry)
            local entry_missing = history_entry_missing(entry)
            if cur.side == side or cur_missing ~= entry_missing then
                -- 同じ端末内の重複、または通常＋削除済の重複
                stats.duplicates_cleaned =
                    stats.duplicates_cleaned + 1
            end
            -- 実ファイルのある方を土台にし、欠けた識別情報は
            -- もう一方から補う。最終読書日時は新しい方。
            local base, other
            if cur_missing and not entry_missing then
                base, other = entry, cur.entry
            elseif entry_missing and not cur_missing then
                base, other = cur.entry, entry
            elseif (tonumber(entry.time) or 0)
                    > (tonumber(cur.entry.time) or 0) then
                base, other = entry, cur.entry
            else
                base, other = cur.entry, entry
            end
            local merged_entry = shallow_copy(other)
            for k, v in pairs(base) do
                if v ~= nil and v ~= "" then merged_entry[k] = v end
            end
            merged_entry.time = math.max(
                tonumber(cur.entry.time) or 0,
                tonumber(entry.time) or 0)
            merged_entry.missing = cur_missing and entry_missing
                or nil
            merged_entry.file_exists = nil
            cur.entry = merged_entry
            if cur.side ~= side then cur.side = "both" end
        else
            items[#items + 1] = { entry = entry, side = side }
        end
    end
    add_both_sides(add, local_list, remote_list)
    local merged = {}
    for _, v in ipairs(items) do
        merged[#merged + 1] = v.entry
        count_merge_side(stats, v.side)
    end
    table.sort(merged, function(a, b)
        return (tonumber(a.time) or 0) > (tonumber(b.time) or 0)
    end)
    return merged, stats
end

-- 読書統計の本キー (hash優先、次に題名＋著者)
local function stat_book_key(book)
    if type(book) ~= "table" then return nil end
    if type(book.hash) == "string" and book.hash ~= "" then
        return "hash:" .. book.hash
    end
    local title = normalize(book.title)
    if title ~= "" then
        return "ta:" .. title .. "\n" .. normalize(book.authors)
    end
    return nil
end

local function valid_stat_event(ev)
    if type(ev) ~= "table" then return false end
    if not stat_book_key(ev) then return false end
    local page = tonumber(ev.page)
    local start = tonumber(ev.start_time)
    local dur = tonumber(ev.duration)
    return page ~= nil and page >= 0 and start ~= nil and start > 0
        and dur ~= nil and dur >= 0
end

-- 統計イベント同士を統合する。同じ本・同じページ・同じ開始時刻は
-- 同一イベントとして重複排除し、duration は大きい方を残す。
-- 戻り値: 統合リスト, 統計
local function merge_stats(local_list, remote_list)
    local by_key = {}
    local stats = new_merge_stats()
    local function add(ev, side)
        if not valid_stat_event(ev) then
            stats.invalid = stats.invalid + 1
            return
        end
        local key = stat_book_key(ev) .. "\n"
            .. tostring(math.floor(tonumber(ev.page))) .. "\n"
            .. tostring(math.floor(tonumber(ev.start_time)))
        local cur = by_key[key]
        if cur then
            if (tonumber(ev.duration) or 0)
                    > (tonumber(cur.entry.duration) or 0) then
                cur.entry = ev
            end
            if cur.side ~= side then cur.side = "both" end
        else
            by_key[key] = { entry = ev, side = side }
        end
    end
    add_both_sides(add, local_list, remote_list)
    local merged = {}
    for _, v in pairs(by_key) do
        merged[#merged + 1] = v.entry
        count_merge_side(stats, v.side)
    end
    table.sort(merged, function(a, b)
        return (tonumber(a.start_time) or 0) < (tonumber(b.start_time) or 0)
    end)
    return merged, stats
end

local function deep_equal(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return a == b end
    for k, v in pairs(a) do
        if not deep_equal(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

-- booksearch設定の統合。
-- local_data / remote_data: {orders, sort_modes, author_history,
--   author_history_seq, author_list_sort_mode}
-- local_mtime / remote_mtime: booksearch_order.lua の更新日時
local function merge_booksearch(local_data, remote_data,
        local_mtime, remote_mtime)
    local_data = type(local_data) == "table" and local_data or {}
    remote_data = type(remote_data) == "table" and remote_data or {}
    local remote_newer = (tonumber(remote_mtime) or 0)
        > (tonumber(local_mtime) or 0)
    local merged = {
        orders = {}, sort_modes = {}, author_history = {},
    }
    local stats = { authors = 0, conflicts = 0 }
    -- 手動順: 著者ごとに統合、競合は新しいファイル側
    local seen = {}
    for _, side in ipairs({ local_data, remote_data }) do
        for key in pairs(type(side.orders) == "table" and side.orders or {}) do
            seen[key] = true
        end
    end
    for key in pairs(seen) do
        local l = type(local_data.orders) == "table"
            and local_data.orders[key] or nil
        local r = type(remote_data.orders) == "table"
            and remote_data.orders[key] or nil
        if l and r and not deep_equal(l, r) then
            stats.conflicts = stats.conflicts + 1
            merged.orders[key] = remote_newer and r or l
        else
            merged.orders[key] = l or r
        end
        stats.authors = stats.authors + 1
    end
    -- 並び順モード: キーごとに統合、競合は新しいファイル側
    local mode_keys = {}
    for _, side in ipairs({ local_data, remote_data }) do
        for key in pairs(type(side.sort_modes) == "table"
                and side.sort_modes or {}) do
            mode_keys[key] = true
        end
    end
    for key in pairs(mode_keys) do
        local l = type(local_data.sort_modes) == "table"
            and local_data.sort_modes[key] or nil
        local r = type(remote_data.sort_modes) == "table"
            and remote_data.sort_modes[key] or nil
        if l and r and l ~= r then
            merged.sort_modes[key] = remote_newer and r or l
        else
            merged.sort_modes[key] = l or r
        end
    end
    -- 著者履歴: 著者ごとに新しい方
    local hist_keys = {}
    for _, side in ipairs({ local_data, remote_data }) do
        for key in pairs(type(side.author_history) == "table"
                and side.author_history or {}) do
            hist_keys[key] = true
        end
    end
    for key in pairs(hist_keys) do
        local l = type(local_data.author_history) == "table"
            and local_data.author_history[key] or nil
        local r = type(remote_data.author_history) == "table"
            and remote_data.author_history[key] or nil
        if l and r then
            local lt = type(l) == "table"
                and (tonumber(l.last_opened) or 0) or 0
            local rt = type(r) == "table"
                and (tonumber(r.last_opened) or 0) or 0
            if lt ~= rt then
                merged.author_history[key] = lt > rt and l or r
            else
                local ls = type(l) == "table" and (tonumber(l.seq) or 0) or 0
                local rs = type(r) == "table" and (tonumber(r.seq) or 0) or 0
                merged.author_history[key] = ls >= rs and l or r
            end
        else
            merged.author_history[key] = l or r
        end
    end
    merged.author_history_seq = math.max(
        tonumber(local_data.author_history_seq) or 0,
        tonumber(remote_data.author_history_seq) or 0)
    if local_data.author_list_sort_mode
            and remote_data.author_list_sort_mode
            and local_data.author_list_sort_mode
                ~= remote_data.author_list_sort_mode then
        merged.author_list_sort_mode = remote_newer
            and remote_data.author_list_sort_mode
            or local_data.author_list_sort_mode
    else
        merged.author_list_sort_mode = local_data.author_list_sort_mode
            or remote_data.author_list_sort_mode or "name"
    end
    return merged, stats
end

-- 送受信用に検索キーを変換する (JSONキーに \0 を入れないため)
local function booksearch_convert_key(data, from_key, to_key)
    if type(data) ~= "table" then return data end
    local out = shallow_copy(data)
    if type(data.sort_modes) == "table" then
        local modes = {}
        for k, v in pairs(data.sort_modes) do
            modes[k == from_key and to_key or k] = v
        end
        out.sort_modes = modes
    end
    return out
end
local function booksearch_to_wire(data)
    return booksearch_convert_key(data, SEARCH_KEY_LOCAL, SEARCH_KEY_WIRE)
end
local function booksearch_from_wire(data)
    return booksearch_convert_key(data, SEARCH_KEY_WIRE, SEARCH_KEY_LOCAL)
end

local function valid_code(code)
    return type(code) == "string" and code:match("^%d%d%d%d%d?%d?%d?%d?$") ~= nil
end

local function code_matches(expected, given)
    if not valid_code(expected) or type(given) ~= "string" then
        return false
    end
    return expected == given
end

----------------------------------------------------------------------
-- Wi-Fi同期: ローカルデータの収集と適用
----------------------------------------------------------------------

function LocalBackup:syncEssentialErrorText()
    local essential = essential_error_text("Wi-Fi同期",
        essential_errors, sync_essential_errors)
    if essential then return essential end
    if not socket or not (socket.tcp4 or socket.tcp)
            or not (socket.udp4 or socket.udp) then
        return "LuaSocket (socket) が使えないため同期できません。"
    end
    if not json then
        return "JSONモジュール (rapidjson等) が使えないため同期できません。"
    end
    return nil
end

function LocalBackup:pairingCode()
    local code = G_reader_settings:readSetting(SETTING_SYNC_CODE)
    if valid_code(code) then return code end
    math.randomseed(os.time() + math.floor((os.clock() or 0) * 1000))
    code = string.format("%06d", math.random(0, 999999))
    G_reader_settings:saveSetting(SETTING_SYNC_CODE, code)
    return code
end

function LocalBackup:deviceName()
    local name = G_reader_settings:readSetting(SETTING_SYNC_DEVICE_NAME)
    if type(name) == "string" and name ~= "" then return name end
    local ok, model = pcall(function() return Device.model end)
    if ok and type(model) == "string" and model ~= "" then
        return model
    end
    return "KOReader端末"
end

function LocalBackup:settingsDir()
    local ok, dir = pcall(function() return DataStorage:getSettingsDir() end)
    if ok and type(dir) == "string" and dir ~= "" then return dir end
    local ok2, data = pcall(function() return DataStorage:getDataDir() end)
    if ok2 and type(data) == "string" then return data .. "/settings" end
    return nil
end

function LocalBackup:booksearchPath()
    local dir = self:settingsDir()
    return dir and (dir .. "/booksearch_order.lua") or nil
end

function LocalBackup:readBooksearch()
    local path = self:booksearchPath()
    local data = {
        orders = {}, sort_modes = {}, author_history = {},
        author_history_seq = 0, author_list_sort_mode = "name",
    }
    local mtime = 0
    if path and is_file(path) then
        local attr = lfs.attributes(path)
        mtime = attr and attr.modification or 0
        local ok, settings = pcall(LuaSettings.open, LuaSettings, path)
        if ok and settings then
            for _, key in ipairs({ "orders", "sort_modes",
                    "author_history", "author_history_seq",
                    "author_list_sort_mode" }) do
                local ok_read, value = pcall(function()
                    return settings:readSetting(key)
                end)
                if ok_read and value ~= nil then data[key] = value end
            end
        end
    end
    return data, mtime
end

function LocalBackup:writeBooksearch(data)
    local path = self:booksearchPath()
    if not path then return false, "設定フォルダが取得できません" end
    local ok, settings = pcall(LuaSettings.open, LuaSettings, path)
    if not ok or not settings then
        return false, "booksearch_order.lua を開けません"
    end
    local ok_write, err = pcall(function()
        settings:saveSetting("orders", data.orders or {})
        settings:saveSetting("sort_modes", data.sort_modes or {})
        settings:saveSetting("author_history", data.author_history or {})
        settings:saveSetting("author_history_seq",
            math.floor(tonumber(data.author_history_seq) or 0))
        settings:saveSetting("author_list_sort_mode",
            data.author_list_sort_mode or "name")
        settings:flush()
    end)
    if not ok_write then return false, tostring(err) end
    return true
end

local function doc_path_from_sidecar(sidecar_file)
    local ok, settings = pcall(DocSettings.openSettingsFile, sidecar_file)
    if ok and settings and settings.data
            and type(settings.data.doc_path) == "string" then
        return settings.data.doc_path
    end
    return nil
end

local function is_metadata_file(name)
    return name:match("^metadata%..+%.lua$") ~= nil
end

-- 対象書籍パスを集める (履歴 + docsettings + ホーム配下.sdr + 現在の本)
function LocalBackup:collectBookPaths()
    local seen, candidates = {}, {}
    local history_time = {}
    local function add(path)
        if type(path) ~= "string" or path == "" then return end
        if not seen[path] then
            seen[path] = true
            candidates[#candidates + 1] = path
        end
    end
    local hist = read_history_hist()
    if hist then
        for _, item in ipairs(hist) do
            if type(item) == "table" then
                add(item.file)
                if type(item.file) == "string"
                        and type(item.time) == "number" then
                    history_time[item.file] = item.time
                end
            end
        end
    end
    local count = 0
    local function scan(root, only_sdr)
        if not is_dir(root) then return end
        local stack = { { path = root, depth = 0 } }
        while #stack > 0 do
            local item = table.remove(stack)
            local ok, iter, dir_obj = pcall(lfs.dir, item.path)
            if ok then
                for entry in iter, dir_obj do
                    if entry ~= "." and entry ~= ".." then
                        count = count + 1
                        if count > 30000 then return end
                        local full = item.path .. "/" .. entry
                        local mode = lfs.attributes(full, "mode")
                        if mode == "directory" then
                            if entry:match("%.sdr$") then
                                local ok2, iter2, obj2 = pcall(lfs.dir, full)
                                if ok2 then
                                    for name in iter2, obj2 do
                                        if is_metadata_file(name) then
                                            add(doc_path_from_sidecar(
                                                full .. "/" .. name))
                                        end
                                    end
                                end
                            elseif item.depth < 8
                                    and entry:sub(1, 1) ~= "." then
                                stack[#stack + 1] = {
                                    path = full, depth = item.depth + 1 }
                            end
                        elseif mode == "file" and not only_sdr
                                and is_metadata_file(entry) then
                            add(doc_path_from_sidecar(full))
                        end
                    end
                end
            end
        end
    end
    local ok_dir, doc_dir = pcall(function()
        return DataStorage:getDocSettingsDir() end)
    if ok_dir then scan(doc_dir, false) end
    local ok_hash, hash_dir = pcall(function()
        return DataStorage:getDocSettingsHashDir() end)
    if ok_hash then scan(hash_dir, false) end
    local home_dir = G_reader_settings:readSetting("home_dir")
    if type(home_dir) == "string" and is_dir(home_dir) then
        scan(home_dir, true)
    end
    local current = self.ui and self.ui.document
        and self.ui.document.file
    if current then add(current) end
    local targets = {}
    for _, path in ipairs(candidates) do
        if is_file(path) then
            local ok_side, has = pcall(function()
                return DocSettings:hasSidecarFile(path) end)
            if ok_side and has then
                targets[#targets + 1] = path
            end
        end
    end
    table.sort(targets)
    return targets, history_time
end

-- 1冊分の位置エントリを作る。表示設定は含めない。
function LocalBackup:positionEntry(file, history_time)
    local current = self.ui and self.ui.document
        and self.ui.document.file
    local is_current = current == file
    local ds
    if is_current and self.ui.doc_settings then
        ds = self.ui.doc_settings
    else
        local ok, opened = pcall(function() return DocSettings:open(file) end)
        if not ok or not opened then return nil end
        ds = opened
    end
    local data = ds.data or {}
    local percent = tonumber(data.percent_finished)
    local xpointer = data.last_xpointer
    if is_current and self.ui.getCurrentPage and self.ui.document then
        local ok_page, page = pcall(function()
            return self.ui:getCurrentPage() end)
        local ok_total, total = pcall(function()
            return self.ui.document:getPageCount() end)
        if ok_page and ok_total and type(page) == "number"
                and type(total) == "number" and total > 0 then
            percent = page / total
        end
        if self.ui.rolling and self.ui.rolling.getLastProgress then
            local ok_xp, xp = pcall(function()
                return self.ui.rolling:getLastProgress() end)
            if ok_xp and type(xp) == "string" then xpointer = xp end
        end
    end
    if percent == nil and type(xpointer) ~= "string" then
        return nil
    end
    local props = type(data.doc_props) == "table" and data.doc_props or {}
    local title = type(props.title) == "string" and props.title ~= ""
        and props.title or filename_of(file)
    return {
        hash = type(data.partial_md5_checksum) == "string"
            and data.partial_md5_checksum or nil,
        title = title,
        authors = type(props.authors) == "string" and props.authors or "",
        filename = filename_of(file),
        percent = percent,
        xpointer = type(xpointer) == "string" and xpointer or nil,
        updated_at = history_time and history_time[file] or 0,
        -- 適用側の対応付け用 (送信されても相手のパスとしては使わない)
        _local_path = file,
    }
end

function LocalBackup:collectPositions()
    local paths, history_time = self:collectBookPaths()
    local entries = {}
    for _, file in ipairs(paths) do
        local entry = self:positionEntry(file, history_time)
        if entry then entries[#entries + 1] = entry end
    end
    return entries
end

-- 統合済み位置をローカルへ適用する。
-- 戻り値: 適用数, 対象外(端末に無い/開いている本)数
function LocalBackup:applyPositions(merged, local_entries)
    local_entries = local_entries or self:collectPositions()
    -- ローカル本の索引: hash / 題名+著者(一意) / ファイル名(一意)
    local by_hash, by_ta, by_file = {}, {}, {}
    local function index(map, key, entry)
        if key == "" then return end
        if map[key] == nil then map[key] = entry
        else map[key] = false end
    end
    for _, entry in ipairs(local_entries) do
        if entry.hash then by_hash[entry.hash] = entry end
        index(by_ta, normalize(entry.title) .. "\n"
            .. normalize(entry.authors), entry)
        index(by_file, normalize(entry.filename), entry)
    end
    local current = self.ui and self.ui.document
        and self.ui.document.file
    local applied, skipped = 0, 0
    for _, entry in ipairs(merged or {}) do
        local local_entry = nil
        if entry.hash and by_hash[entry.hash] then
            local_entry = by_hash[entry.hash]
        end
        if not local_entry then
            local cand = by_ta[normalize(entry.title) .. "\n"
                .. normalize(entry.authors)]
            if cand then local_entry = cand end
        end
        if not local_entry then
            local cand = by_file[normalize(entry.filename)]
            if cand then local_entry = cand end
        end
        if not local_entry or not local_entry._local_path then
            skipped = skipped + 1
        elseif current and local_entry._local_path == current then
            -- 開いている本は上書きしない (閉じる時に戻ってしまうため)
            skipped = skipped + 1
        else
            local winner = pick_position(local_entry, entry)
            if winner == entry
                    and not deep_equal(
                        { percent = local_entry.percent,
                          xpointer = local_entry.xpointer },
                        { percent = entry.percent,
                          xpointer = entry.xpointer }) then
                local ok, ds = pcall(function()
                    return DocSettings:open(local_entry._local_path) end)
                if ok and ds then
                    local ok_write = pcall(function()
                        if type(entry.xpointer) == "string" then
                            ds:saveSetting("last_xpointer", entry.xpointer)
                        end
                        if tonumber(entry.percent) then
                            ds:saveSetting("percent_finished",
                                tonumber(entry.percent))
                        end
                        -- last_page は端末の文字サイズ等で変わるため書かない
                        ds:flush()
                    end)
                    if ok_write then applied = applied + 1
                    else skipped = skipped + 1 end
                else
                    skipped = skipped + 1
                end
            end
        end
    end
    return applied, skipped
end


-- ローカル本の索引を作る (hash / 題名+著者一意 / ファイル名一意)
local function local_book_index(local_entries)
    local by_hash, by_ta, by_file = {}, {}, {}
    local function index(map, key, entry)
        if key == "" then return end
        if map[key] == nil then map[key] = entry
        else map[key] = false end
    end
    for _, entry in ipairs(local_entries or {}) do
        if entry.hash then by_hash[entry.hash] = entry end
        index(by_ta, normalize(entry.title) .. "\n"
            .. normalize(entry.authors), entry)
        index(by_file, normalize(entry.filename), entry)
    end
    return by_hash, by_ta, by_file
end

local function find_local_book(entry, by_hash, by_ta, by_file)
    if entry.hash and by_hash[entry.hash] then
        return by_hash[entry.hash]
    end
    local cand = by_ta[normalize(entry.title) .. "\n"
        .. normalize(entry.authors)]
    if cand then return cand end
    cand = by_file[normalize(entry.filename)]
    if cand then return cand end
    return nil
end

-- 読書履歴 (最近開いた本) を収集する
function LocalBackup:collectHistory(local_entries)
    local by_path = {}
    for _, entry in ipairs(local_entries or {}) do
        if entry._local_path then by_path[entry._local_path] = entry end
    end
    local entries = {}
    local hist = read_history_hist()
    if not hist then return entries end
    for _, item in ipairs(hist) do
        if type(item) == "table" and type(item.file) == "string"
                and type(item.time) == "number" and item.time > 0 then
            local known = by_path[item.file]
            if not known and is_file(item.file) then
                known = self:positionEntry(item.file, nil)
                if not known then
                    -- 進捗が無くても hash/題名だけは拾う
                    -- (相手端末との対応付けに使う)
                    local ok_ds, ds = pcall(function()
                        return DocSettings:open(item.file) end)
                    if ok_ds and ds and type(ds.data) == "table" then
                        local props = type(ds.data.doc_props) == "table"
                            and ds.data.doc_props or {}
                        known = {
                            hash = type(ds.data.partial_md5_checksum)
                                    == "string"
                                and ds.data.partial_md5_checksum or nil,
                            title = type(props.title) == "string"
                                    and props.title ~= ""
                                and props.title or filename_of(item.file),
                            authors = type(props.authors) == "string"
                                and props.authors or "",
                        }
                    end
                end
            end
            entries[#entries + 1] = {
                hash = known and known.hash or nil,
                title = known and known.title or filename_of(item.file),
                authors = known and known.authors or "",
                filename = filename_of(item.file),
                -- 相手端末でファイルが無い場合の履歴エントリ用パス
                -- (末尾のフォルダ名＋ファイル名で対応付けに使う)
                path = item.file,
                -- 実ファイルが無い (削除済表示) エントリかどうか。
                -- 同じ本の通常エントリと重複したらこちらを消す。
                missing = not is_file(item.file) or nil,
                time = math.floor(item.time),
            }
        end
    end
    return entries
end

-- 端末内の書籍ファイルを索引する (まだ開いていない本も履歴へ
-- 対応付けるため)。走査範囲はホーム、既存履歴・開いた本の
-- フォルダとその祖先 (DriveSync先がホーム外で、著者別等の
-- サブフォルダに分かれていても拾えるよう2階層上まで)、
-- 検索プラグインの索引 (あれば。無くても単体で動く) の
-- ルートと登録済みパス。戻り値: {by_file, by_stem, by_suffix2,
-- by_suffix3} いずれもキー→候補パス配列。
function LocalBackup:bookFileIndex(local_entries)
    local roots, seen_root = {}, {}
    local function add_root(dir, is_ancestor)
        dir = normalize_dir(dir)
        if not dir or seen_root[dir] then return end
        if is_ancestor and not is_scannable_ancestor(dir) then
            return
        end
        if is_dir(dir) then
            seen_root[dir] = true
            roots[#roots + 1] = dir
        end
    end
    local function add_root_with_ancestors(dir)
        add_root(dir, false)
        local parent = dir and dir:match("^(.*)/[^/]+$")
        add_root(parent, true)
        local grand = parent and parent:match("^(.*)/[^/]+$")
        add_root(grand, true)
    end
    add_root(self:homeDir(), false)
    local hist = read_history_hist()
    if hist then
        for _, item in ipairs(hist) do
            if type(item) == "table" and type(item.file) == "string"
                    and not item.file:find("/%.localbackup%-history/") then
                add_root_with_ancestors(
                    item.file:match("^(.*)/[^/]+$"))
            end
        end
    end
    for _, entry in ipairs(local_entries or {}) do
        if type(entry._local_path) == "string" then
            add_root_with_ancestors(
                entry._local_path:match("^(.*)/[^/]+$"))
        end
    end
    local current = self.ui and self.ui.document
        and self.ui.document.file
    if type(current) == "string" then
        add_root_with_ancestors(current:match("^(.*)/[^/]+$"))
    end
    -- 検索プラグインの索引があれば、そのルートと登録パスも使う
    -- (任意。索引が無くてもこのプラグイン単体で動作する)
    local indexed_paths = {}
    local settings_dir = self:settingsDir()
    if settings_dir and LuaSettings
            and type(LuaSettings.open) == "function" then
        local ok_idx, idx = pcall(LuaSettings.open, LuaSettings,
            settings_dir .. "/booksearch_index.lua")
        if ok_idx and idx and type(idx.readSetting) == "function" then
            local ok_books, books = pcall(function()
                return idx:readSetting("books") end)
            if ok_books and type(books) == "table" then
                for _, book in ipairs(books) do
                    if type(book) == "table"
                            and type(book.path) == "string" then
                        indexed_paths[#indexed_paths + 1] = book.path
                    end
                end
            end
            local ok_roots, idx_roots = pcall(function()
                return idx:readSetting("roots") end)
            if ok_roots and type(idx_roots) == "table" then
                for _, root in ipairs(idx_roots) do
                    if type(root) == "string" then
                        add_root(root, false)
                    elseif type(root) == "table"
                            and type(root.path) == "string" then
                        add_root(root.path, false)
                    elseif type(root) == "table"
                            and type(root.dir) == "string" then
                        add_root(root.dir, false)
                    end
                end
            end
        end
    end
    local files, seen_file = {}, {}
    local function add_file_path(path)
        if type(path) == "string" and path ~= ""
                and not seen_file[path] and is_file(path) then
            seen_file[path] = true
            files[#files + 1] = path
        end
    end
    for _, path in ipairs(indexed_paths) do add_file_path(path) end
    for _, entry in ipairs(local_entries or {}) do
        add_file_path(entry._local_path)
    end
    for _, root in ipairs(roots) do
        for _, f in ipairs(walk(root, {
            max_depth = 12,
            max_results = 20000,
            only_ext = BOOK_EXTENSIONS,
            exclude_prefix = self:backupFolder(),
            skip_dir = function(name)
                return name:match("%.sdr$") ~= nil
                    or name == ".git"
                    or name == ".localbackup-history"
                    or name == ".thumbnails"
                    or name:match("^%.trash") ~= nil
            end,
        })) do
            add_file_path(f.src)
        end
    end
    local index = { by_file = {}, by_stem = {},
        by_suffix2 = {}, by_suffix3 = {} }
    local function push(map, key, path)
        if key == "" then return end
        if not map[key] then map[key] = {} end
        map[key][#map[key] + 1] = path
    end
    for _, path in ipairs(files) do
        local filename = filename_of(path)
        push(index.by_file, normalize_filename_key(filename), path)
        push(index.by_stem, filename_stem_key(filename), path)
        push(index.by_suffix2, path_suffix_key(path, 2), path)
        push(index.by_suffix3, path_suffix_key(path, 3), path)
    end
    return index
end

-- 統合済み履歴をローカルへ適用する。
-- 端末にファイルが無い本・まだ開いていない本・開いている本も
-- 履歴エントリとして残し、冊数と並びを両端末で揃える。
-- KOReader本体の ReadHistory:addItem(file, ts) は ts 指定時に
-- ファイルが存在しないと何もしないため、hist へ直接入れて
-- _flush する (履歴ファイル自体は無いファイルのエントリを
-- dim/select_enabled=false で保持できる)。
-- 戻り値: 適用(新規/更新)数, 対象外数, 内訳テーブル
function LocalBackup:applyHistory(merged, local_entries)
    local detail = {
        total = #(merged or {}), kept = 0, applied = 0,
        missing_file = 0, missing_skipped = 0, unopened = 0,
        current = 0, rematched = 0, duplicates_cleaned = 0,
        truncated = 0, collision = 0, limit = nil,
        autoremove_missing = false, keep_missing = true,
    }
    local ReadHistory = read_history_module()
    if not ReadHistory then
        return 0, detail.total, detail
    end
    local by_hash, by_ta, by_file = local_book_index(
        local_entries or self:collectPositions())
    local file_index = self:bookFileIndex(
        local_entries or self:collectPositions())
    local keep_missing = G_reader_settings:readSetting(
        SETTING_SYNC_KEEP_MISSING)
    detail.keep_missing = keep_missing ~= false
    local existing_by_path, existing_by_file = {}, {}
    for _, item in ipairs(ReadHistory.hist) do
        if type(item) == "table" and type(item.file) == "string" then
            existing_by_path[item.file] = item
            -- 実ファイルがある履歴だけを対応付け先にする
            -- (「削除済」エントリをそのまま残さないため)
            local key = normalize_filename_key(filename_of(item.file))
            if key ~= "" and is_file(item.file) then
                if existing_by_file[key] == nil then
                    existing_by_file[key] = item
                else
                    existing_by_file[key] = false
                end
            end
        end
    end
    local current = self.ui and self.ui.document
        and self.ui.document.file
    local home_dir = self:homeDir()
    local limit = tonumber(
        G_reader_settings:readSetting("history_size")) or 500
    if limit < 0 then limit = 0 end
    detail.limit = limit
    local ok_auto, autoremove = pcall(function()
        return G_reader_settings:isTrue(
            "autoremove_deleted_items_from_history")
    end)
    detail.autoremove_missing = ok_auto and autoremove or false

    local new_hist, seen_path, added = {}, {}, {}
    for _, entry in ipairs(merged or {}) do
        repeat -- 重複掃除時に break で次へ進むためのブロック
        local local_entry = find_local_book(entry, by_hash, by_ta, by_file)
        local path = local_entry and local_entry._local_path or nil
        local filename = type(entry.filename) == "string"
            and entry.filename ~= "" and entry.filename
            or filename_of(entry.path or "")
        if not path and type(entry.path) == "string"
                and is_file(entry.path) then
            -- 相手と同じ絶対パスに実ファイルがある
            path = entry.path
        end
        if not path then
            -- パス末尾 (フォルダ名＋ファイル名) → ファイル名
            -- (表記ゆれ吸収) → 拡張子違い → 題名、の順で
            -- 実ファイルへ対応付ける。同名候補が複数あっても
            -- 末尾が最も一致するものを選ぶ。
            local cand = choose_candidate(
                    file_index.by_suffix3[path_suffix_key(entry.path, 3)],
                    entry.path)
                or choose_candidate(
                    file_index.by_suffix2[path_suffix_key(entry.path, 2)],
                    entry.path)
                or choose_candidate(
                    file_index.by_file[normalize_filename_key(filename)],
                    entry.path)
                or choose_candidate(
                    file_index.by_stem[filename_stem_key(filename)],
                    entry.path)
                or choose_candidate(
                    file_index.by_stem[normalize_filename_key(entry.title)],
                    entry.path)
            if cand then
                path = cand
                detail.unopened = detail.unopened + 1
            end
        end
        if not path and filename ~= "" then
            local cand = existing_by_file[
                normalize_filename_key(filename)]
            if cand then path = cand.file end
        end
        -- 同じ本の重複掃除: 実ファイルのある履歴と「削除済」
        -- (ファイルなし) 履歴が重複していたら、削除済側を消して
        -- 通常側へ統合する。既に履歴へ入っている重複も、統合結果
        -- から作り直すこの適用で掃除される。最終読書日時は新しい方。
        -- (旧版は対応付け先が同じ実ファイルへ寄った重複を、パス衝突
        -- として仮パスの削除済エントリにしていたのが生成原因)
        do
            local exists_now = path ~= nil and is_file(path)
            local probe = shallow_copy(entry)
            probe.filename = filename
            probe.missing = not exists_now or nil
            local dup = nil
            for _, prev in ipairs(added) do
                if (prev.exists ~= exists_now or prev.path == path)
                        and same_history_book(probe, prev.probe) then
                    dup = prev
                    break
                end
            end
            if dup then
                detail.duplicates_cleaned =
                    detail.duplicates_cleaned + 1
                local time = math.floor(tonumber(entry.time) or 0)
                if time > (tonumber(dup.item.time) or 0) then
                    dup.item.time = time
                    dup.item.mandatory =
                        os.date("%Y-%m-%d %H:%M", time)
                    detail.applied = detail.applied + 1
                end
                if not dup.exists and exists_now then
                    -- 削除済側が先に入っていた場合は実ファイルへ
                    -- 付け替えて通常表示にする
                    dup.item.file = path
                    dup.item.text = filename_of(path)
                    dup.item.dim = false
                    dup.item.select_enabled = true
                    dup.path = path
                    dup.exists = true
                    dup.probe = probe
                    seen_path[path] = dup.item
                    detail.missing_file = detail.missing_file - 1
                end
                break
            end
        end
        if path and is_file(path) then
            -- 既存の「削除済」エントリが実ファイルへ付け替わったか
            local prev = existing_by_path[path]
            if not prev then
                for _, item in ipairs(ReadHistory.hist) do
                    if type(item) == "table"
                            and type(item.file) == "string"
                            and not is_file(item.file)
                            and normalize_filename_key(
                                filename_of(item.file))
                                == normalize_filename_key(filename) then
                        detail.rematched = detail.rematched + 1
                        break
                    end
                end
            end
        end
        if not path and not detail.keep_missing then
            -- 設定で「ファイルが無い本は履歴に残さない」場合。
            -- 既存の削除済エントリも次回同期で掃除される
            -- (new_hist は統合結果から作り直すため)。
            detail.missing_skipped = detail.missing_skipped + 1
            path = false
        end
        if not path and path ~= false then
            -- ファイルが無い本: ホーム配下の想定パスで履歴に残す。
            -- 後からそこへファイルを置けば通常表示に戻る。
            if home_dir and filename ~= "" then
                path = home_dir .. "/" .. filename
            elseif type(entry.path) == "string" and entry.path ~= "" then
                path = entry.path
            else
                path = filename
            end
        end
        if path ~= "" and seen_path[path] and filename ~= "" then
            -- 同じ本の重複は上で掃除済み。ここに来るのは同名の
            -- 別本等でパスが衝突した場合だけなので、冊数を
            -- 揃えるため一意な仮パスで履歴に残す
            local uniq = normalize(entry.hash or entry.title or "")
                :gsub("[^%w%-_]", "")
            if uniq == "" then uniq = tostring(#new_hist + 1) end
            local base_dir = home_dir or "/tmp"
            path = base_dir .. "/.localbackup-history/" .. uniq
                .. "/" .. filename
            if seen_path[path] then
                path = base_dir .. "/.localbackup-history/" .. uniq
                    .. "-" .. tostring(#new_hist + 1) .. "/" .. filename
            end
        end
        if path == false then
            -- ファイルなしを残さない設定で除外 (件数は上で計上)
        elseif path == "" or seen_path[path] then
            detail.collision = detail.collision + 1
        elseif #new_hist >= limit then
            detail.truncated = detail.truncated + 1
        else
            local time = math.floor(tonumber(entry.time) or 0)
            local existing = existing_by_path[path]
            local exists = is_file(path)
            if not exists then
                detail.missing_file = detail.missing_file + 1
            end
            if current and path == current then
                detail.current = detail.current + 1
            end
            if not existing
                    or (tonumber(existing.time) or 0) ~= time then
                detail.applied = detail.applied + 1
            end
            local item = {
                time = time,
                file = path,
                text = filename_of(path),
                dim = not exists,
                mandatory = existing
                        and (tonumber(existing.time) or 0) == time
                        and existing.mandatory
                    or os.date("%Y-%m-%d %H:%M", time),
                select_enabled = exists,
            }
            new_hist[#new_hist + 1] = item
            seen_path[path] = item
            local probe = shallow_copy(entry)
            probe.filename = filename
            probe.missing = not exists or nil
            added[#added + 1] = {
                probe = probe, item = item,
                path = path, exists = exists,
            }
        end
        until true
    end
    -- 重複統合で日時が繰り上がった分も含め、新しい順に並べ直す
    table.sort(new_hist, function(a, b)
        return (tonumber(a.time) or 0) > (tonumber(b.time) or 0)
    end)
    detail.kept = #new_hist
    ReadHistory.hist = new_hist
    if ReadHistory._flush then
        pcall(function() ReadHistory:_flush() end)
    end
    if ReadHistory.ensureLastFile then
        pcall(function() ReadHistory:ensureLastFile() end)
    end
    local skipped = detail.truncated + detail.collision
        + detail.missing_skipped
    return detail.applied, skipped, detail
end

local STATS_MAX_EVENTS = 60000

function LocalBackup:statisticsDbPath()
    local dir = self:settingsDir()
    return dir and (dir .. "/statistics.sqlite3") or nil
end

local function open_statistics_db(path)
    if not path or not is_file(path) then return nil, "統計DBがありません" end
    local ok, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not ok or not SQ3 or type(SQ3.open) ~= "function" then
        return nil, "lua-ljsqlite3 が使えません"
    end
    local ok_conn, conn = pcall(SQ3.open, path)
    if not ok_conn or not conn then
        return nil, "統計DBを開けません: " .. tostring(conn)
    end
    pcall(function() conn:exec("PRAGMA busy_timeout=3000;") end)
    return conn
end

-- 読書統計イベントを収集する。戻り値: {books, events, truncated} or nil, err
function LocalBackup:collectStats()
    local conn, err = open_statistics_db(self:statisticsDbPath())
    if not conn then return nil, err end
    local ok, result = pcall(function()
        local books = {}
        local brows = conn:exec([[
            SELECT id, title, authors, last_open, pages, series, language, md5
            FROM book;]])
        local book_by_id = {}
        if type(brows) == "table" and type(brows.id) == "table" then
            for i = 1, #brows.id do
                local book = {
                    hash = type(brows.md5[i]) == "string"
                        and brows.md5[i] ~= "" and brows.md5[i] or nil,
                    title = type(brows.title[i]) == "string"
                        and brows.title[i] or "",
                    authors = type(brows.authors[i]) == "string"
                        and brows.authors[i] or "",
                    last_open = tonumber(brows.last_open[i]) or 0,
                    pages = tonumber(brows.pages[i]) or 0,
                    series = type(brows.series[i]) == "string"
                        and brows.series[i] or nil,
                    language = type(brows.language[i]) == "string"
                        and brows.language[i] or nil,
                }
                if stat_book_key(book) then
                    books[#books + 1] = book
                    book_by_id[tonumber(brows.id[i])] = book
                end
            end
        end
        local erows = conn:exec(string.format([[
            SELECT id_book, page, start_time, duration, total_pages
            FROM page_stat_data ORDER BY start_time DESC LIMIT %d;]],
            STATS_MAX_EVENTS + 1))
        local events, truncated = {}, false
        if type(erows) == "table" and type(erows.id_book) == "table" then
            if #erows.id_book > STATS_MAX_EVENTS then truncated = true end
            for i = 1, math.min(#erows.id_book, STATS_MAX_EVENTS) do
                local book = book_by_id[tonumber(erows.id_book[i])]
                if book then
                    events[#events + 1] = {
                        hash = book.hash, title = book.title,
                        authors = book.authors,
                        page = tonumber(erows.page[i]) or 0,
                        start_time = tonumber(erows.start_time[i]) or 0,
                        duration = tonumber(erows.duration[i]) or 0,
                        total_pages = tonumber(erows.total_pages[i]) or 0,
                    }
                end
            end
        end
        return { books = books, events = events, truncated = truncated }
    end)
    pcall(function() conn:close() end)
    if not ok then return nil, tostring(result) end
    return result
end

-- 統合済み統計をローカルDBへ適用する。
-- 戻り値: 追加イベント数, 既存(重複)数, ok, err
function LocalBackup:applyStats(merged_events, merged_books)
    if not merged_events or #merged_events == 0 then
        return 0, 0, true, nil
    end
    local conn, err = open_statistics_db(self:statisticsDbPath())
    if not conn then return 0, 0, false, err end
    -- 開いている本は統計プラグインが保持中のため対象外にする
    local current = self.ui and self.ui.document
        and self.ui.document.file
    local current_key = nil
    if current then
        local entry = self:positionEntry(current, nil)
        if entry then current_key = stat_book_key(entry) end
    end
    local inserted, existing = 0, 0
    local ok, apply_err = pcall(function()
        conn:exec("BEGIN TRANSACTION;")
        local book_id_by_key = {}
        local brows = conn:exec(
            "SELECT id, title, authors, md5 FROM book;")
        if type(brows) == "table" and type(brows.id) == "table" then
            for i = 1, #brows.id do
                local key = stat_book_key({
                    hash = type(brows.md5[i]) == "string"
                        and brows.md5[i] ~= "" and brows.md5[i] or nil,
                    title = brows.title[i], authors = brows.authors[i],
                })
                if key and not book_id_by_key[key] then
                    book_id_by_key[key] = tonumber(brows.id[i])
                end
            end
        end
        local book_meta = {}
        for _, book in ipairs(merged_books or {}) do
            local key = stat_book_key(book)
            if key then book_meta[key] = book end
        end
        local insert_book = conn:prepare([[
            INSERT INTO book (title, authors, notes, last_open, highlights,
                pages, series, language, md5, total_read_time,
                total_read_pages) VALUES (?, ?, 0, ?, 0, ?, ?, ?, ?, 0, 0);]])
        local insert_event = conn:prepare([[
            INSERT OR IGNORE INTO page_stat_data
                (id_book, page, start_time, duration, total_pages)
            VALUES (?, ?, ?, ?, ?);]])
        local update_event = conn:prepare([[
            UPDATE page_stat_data SET duration = MAX(duration, ?)
            WHERE id_book = ? AND page = ? AND start_time = ?;]])
        local touched = {}
        for _, ev in ipairs(merged_events) do
            local key = stat_book_key(ev)
            if key and key ~= current_key then
                local id_book = book_id_by_key[key]
                if not id_book then
                    local meta = book_meta[key] or ev
                    insert_book:reset():bind(
                        meta.title or ev.title or "",
                        meta.authors or ev.authors or "",
                        math.floor(tonumber(meta.last_open) or 0),
                        math.floor(tonumber(meta.pages) or 0),
                        meta.series, meta.language, meta.hash or ev.hash):step()
                    id_book = tonumber(conn:rowexec(
                        "SELECT last_insert_rowid();"))
                    book_id_by_key[key] = id_book
                end
                if id_book then
                    touched[id_book] = true
                    insert_event:reset():bind(id_book,
                        math.floor(tonumber(ev.page) or 0),
                        math.floor(tonumber(ev.start_time) or 0),
                        math.floor(tonumber(ev.duration) or 0),
                        math.floor(tonumber(ev.total_pages) or 0)):step()
                    local changes = tonumber(conn:rowexec(
                        "SELECT changes();")) or 0
                    if changes > 0 then
                        inserted = inserted + 1
                    else
                        existing = existing + 1
                        update_event:reset():bind(
                            math.floor(tonumber(ev.duration) or 0),
                            id_book,
                            math.floor(tonumber(ev.page) or 0),
                            math.floor(tonumber(ev.start_time) or 0)):step()
                    end
                end
            end
        end
        insert_book:close()
        insert_event:close()
        update_event:close()
        -- 合計と最終読書日時を再計算する
        for id_book in pairs(touched) do
            local stmt = conn:prepare([[
                UPDATE book SET
                    total_read_time = (SELECT COALESCE(SUM(duration), 0)
                        FROM page_stat_data WHERE id_book = ?),
                    total_read_pages = (SELECT COUNT(*)
                        FROM page_stat_data WHERE id_book = ?),
                    last_open = MAX(COALESCE(last_open, 0),
                        (SELECT COALESCE(MAX(start_time), 0)
                         FROM page_stat_data WHERE id_book = ?))
                WHERE id = ?;]])
            stmt:reset():bind(id_book, id_book, id_book, id_book):step()
            stmt:close()
        end
        conn:exec("COMMIT;")
    end)
    if not ok then
        pcall(function() conn:exec("ROLLBACK;") end)
    end
    pcall(function() conn:close() end)
    return inserted, existing, ok, ok and nil or tostring(apply_err)
end

-- 送信ペイロードを作る (_local_path は除く)
function LocalBackup:buildPayload(local_entries)
    local_entries = local_entries or self:collectPositions()
    local positions = {}
    for _, entry in ipairs(local_entries) do
        local copy = {}
        for k, v in pairs(entry) do
            if k ~= "_local_path" then copy[k] = v end
        end
        positions[#positions + 1] = copy
    end
    local booksearch, mtime = self:readBooksearch()
    local stats_data = self:collectStats()
    return {
        positions = positions,
        history = self:collectHistory(local_entries),
        stats = stats_data,
        booksearch = booksearch_to_wire(booksearch),
        booksearch_mtime = mtime,
    }
end

-- 相手ペイロードと統合してローカルへ適用し、統合結果を返す
function LocalBackup:mergeAndApply(remote_payload)
    remote_payload = type(remote_payload) == "table" and remote_payload or {}
    local local_entries = self:collectPositions()
    local local_payload = self:buildPayload(local_entries)
    local merged_positions, pos_stats = merge_positions(
        local_payload.positions, remote_payload.positions)
    local local_bs, local_mtime = self:readBooksearch()
    local merged_bs, bs_stats = merge_booksearch(
        local_bs, booksearch_from_wire(remote_payload.booksearch),
        local_mtime, remote_payload.booksearch_mtime)
    local applied, skipped = self:applyPositions(
        merged_positions, local_entries)
    local merged_history, hist_stats = merge_history(
        local_payload.history, remote_payload.history)
    local hist_applied, hist_skipped, hist_detail = self:applyHistory(
        merged_history, local_entries)
    hist_detail.duplicates_cleaned =
        (hist_detail.duplicates_cleaned or 0)
        + (hist_stats.duplicates_cleaned or 0)
    local local_stats = type(local_payload.stats) == "table"
        and local_payload.stats or {}
    local remote_stats = type(remote_payload.stats) == "table"
        and remote_payload.stats or {}
    local merged_events, stats_stats = merge_stats(
        local_stats.events, remote_stats.events)
    local merged_books, seen_book = {}, {}
    for _, side in ipairs({ local_stats, remote_stats }) do
        for _, book in ipairs(side.books or {}) do
            local key = stat_book_key(book)
            if key and not seen_book[key] then
                seen_book[key] = book
                merged_books[#merged_books + 1] = book
            elseif key and (tonumber(book.last_open) or 0)
                    > (tonumber(seen_book[key].last_open) or 0) then
                for i, b in ipairs(merged_books) do
                    if stat_book_key(b) == key then
                        merged_books[i] = book
                        break
                    end
                end
                seen_book[key] = book
            end
        end
    end
    local stats_inserted, stats_existing, stats_ok, stats_err =
        self:applyStats(merged_events, merged_books)
    local bs_ok, bs_err = self:writeBooksearch(merged_bs)
    return {
        positions = merged_positions,
        history = merged_history,
        stats = {
            books = merged_books,
            events = merged_events,
            truncated = local_stats.truncated
                or remote_stats.truncated or false,
        },
        booksearch = booksearch_to_wire(merged_bs),
        booksearch_mtime = os.time(),
    }, {
        positions_total = #merged_positions,
        positions_applied = applied,
        positions_skipped = skipped,
        pos_stats = pos_stats,
        -- 重複掃除後の冊数 (水増ししない)
        history_total = (hist_detail.kept or 0) + hist_skipped,
        history_applied = hist_applied,
        history_skipped = hist_skipped,
        history_detail = hist_detail,
        hist_stats = hist_stats,
        stats_total = #merged_events,
        stats_inserted = stats_inserted,
        stats_existing = stats_existing,
        stats_stats = stats_stats,
        stats_ok = stats_ok,
        stats_err = stats_err,
        stats_truncated = local_stats.truncated
            or remote_stats.truncated or false,
        bs_stats = bs_stats,
        booksearch_ok = bs_ok,
        booksearch_err = bs_err,
    }
end

----------------------------------------------------------------------
-- 通信 (UDP発見 + TCP同期)
----------------------------------------------------------------------

local function encode_json(tbl)
    local ok, text = pcall(json.encode, tbl)
    if ok and type(text) == "string" then return text end
    return nil
end

local function decode_json(text)
    if type(text) ~= "string" then return nil end
    local ok, value = pcall(json.decode, text)
    if ok and type(value) == "table" then return value end
    return nil
end

-- 長さヘッダ付きでJSONを送る
local function send_message(conn, tbl)
    local text = encode_json(tbl)
    if not text then return false, "JSON化に失敗しました" end
    if #text > SYNC_MAX_PAYLOAD then
        return false, "同期データが大きすぎます"
    end
    local ok, err = conn:send(string.format("%d\n", #text))
    if not ok then return false, tostring(err) end
    ok, err = conn:send(text)
    if not ok then return false, tostring(err) end
    return true
end

local function receive_message(conn)
    local header, err = conn:receive("*l")
    if not header then return nil, tostring(err) end
    local length = tonumber(header)
    if not length or length <= 0 or length > SYNC_MAX_PAYLOAD then
        return nil, "不正なデータ長です"
    end
    local body, err2 = conn:receive(length)
    if not body then return nil, tostring(err2) end
    local value = decode_json(body)
    if not value then return nil, "JSONを読み取れません" end
    return value
end

-- IPv4文字列を {a,b,c,d} に。形式が違えば nil
local function parse_ipv4(ip)
    if type(ip) ~= "string" then return nil end
    local a, b, c, d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a then return nil end
    a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
    if a > 255 or b > 255 or c > 255 or d > 255 then return nil end
    return { a, b, c, d }
end

-- Wi-Fi等のLANで使われるプライベートIPかどうか
local function is_private_ipv4(ip)
    local o = parse_ipv4(ip)
    if not o then return false end
    if o[1] == 10 then return true end
    if o[1] == 172 and o[2] >= 16 and o[2] <= 31 then return true end
    if o[1] == 192 and o[2] == 168 then return true end
    return false
end

local function subnet_broadcast(ip)
    local o = parse_ipv4(ip)
    if not o then return nil end
    return string.format("%d.%d.%d.255", o[1], o[2], o[3])
end

local function same_subnet24(ip1, ip2)
    local a, b = parse_ipv4(ip1), parse_ipv4(ip2)
    if not a or not b then return false end
    return a[1] == b[1] and a[2] == b[2] and a[3] == b[3]
end

local function now_sec()
    if socket and socket.gettime then
        local ok, t = pcall(socket.gettime)
        if ok and type(t) == "number" then return t end
    end
    return os.time()
end

-- この端末のIP候補を集める。モバイル回線やVPNが既定経路だと
-- 8.8.8.8 向けの送信元は公開IP (例: 178.x.x.x) になり、Wi-Fi側の
-- IPと食い違う。そのためLAN宛ての経路も試し、プライベートIPを
-- 優先して並べる。戻り値: IP文字列の配列 (優先順)
function LocalBackup:localIPCandidates()
    local candidates, seen = {}, {}
    local function add(ip)
        if type(ip) ~= "string" then return end
        if not parse_ipv4(ip) then return end
        if ip == "0.0.0.0" or ip:sub(1, 4) == "127." then return end
        if seen[ip] then return end
        seen[ip] = true
        candidates[#candidates + 1] = ip
    end
    if socket and (socket.udp4 or socket.udp) then
        -- LANのゲートウェイらしき宛先への経路からWi-Fi側IPを拾う
        for _, probe in ipairs({
            "192.168.1.1", "192.168.0.1", "10.0.0.1", "172.16.0.1",
            "8.8.8.8",
        }) do
            pcall(function()
                local udp = new_udp_socket()
                if not udp then return end
                udp:setpeername(probe, 80)
                add((udp:getsockname()))
                udp:close()
            end)
        end
    end
    if socket and socket.dns then
        pcall(function()
            add(socket.dns.toip(socket.dns.gethostname()))
        end)
    end
    -- プライベートIP (192.168系を最優先) を前に、公開IPを後ろへ
    local function rank(ip)
        if ip:sub(1, 8) == "192.168." then return 1 end
        if is_private_ipv4(ip) then return 2 end
        return 3
    end
    table.sort(candidates, function(x, y)
        local rx, ry = rank(x), rank(y)
        if rx ~= ry then return rx < ry end
        return x < y
    end)
    return candidates
end

function LocalBackup:localIP()
    local candidates = self:localIPCandidates()
    return candidates[1]
end

-- 発見パケットの送信先を作る (純粋関数、テスト用)。
-- ブロードキャスト (限定＋サブネット宛て) と、プライベートIPの
-- /24サブネット内全ホストへのユニキャスト。Androidでは
-- ブロードキャスト受信がWi-Fiドライバに落とされることがあるため、
-- ユニキャスト走査を併用する。
local function build_discover_targets(my_ips)
    local broadcasts, unicast = { "255.255.255.255" }, {}
    local seen_bc, seen_uc, own = {}, {}, {}
    seen_bc["255.255.255.255"] = true
    for _, ip in ipairs(my_ips or {}) do own[ip] = true end
    for _, ip in ipairs(my_ips or {}) do
        if is_private_ipv4(ip) then
            local bc = subnet_broadcast(ip)
            if bc and not seen_bc[bc] then
                seen_bc[bc] = true
                broadcasts[#broadcasts + 1] = bc
            end
            local o = parse_ipv4(ip)
            for host = 1, 254 do
                local target = string.format(
                    "%d.%d.%d.%d", o[1], o[2], o[3], host)
                if not own[target] and not seen_uc[target] then
                    seen_uc[target] = true
                    unicast[#unicast + 1] = target
                end
            end
        end
    end
    return broadcasts, unicast
end

-- 接続エラーの種類 (純粋関数、テスト用)
local function classify_connect_error(err)
    local text = tostring(err or ""):lower()
    if text:find("refused", 1, true) then return "refused" end
    if text:find("timeout", 1, true)
            or text:find("timed out", 1, true) then
        return "timeout"
    end
    if text:find("unreachable", 1, true) then return "unreachable" end
    return "other"
end

-- UDP送信。sendtoが失敗しても例外にはならず nil, err が返るため、
-- pcallの成否だけで数えると「送ったつもり」で実際は出ていない
-- 場合を見逃す。戻り値で判定する。
local function udp_sendto(udp, message, ip, port)
    local ok, res, err = pcall(function()
        return udp:sendto(message, ip, port)
    end)
    if ok and res then return true end
    if ok then return false, err end
    return false, res
end

-- UDPソケットのオプションを設定し、成否を文字列で返す (診断用)。
-- Androidではブロードキャスト受信がWi-Fiドライバに落とされる
-- ことがあり (MulticastLock相当の制約はプラグインからは
-- 取得できない)、その場合でもユニキャスト/TCPは通ることが多い。
local function set_udp_options(udp)
    local results = {}
    for _, name in ipairs({ "broadcast", "reuseaddr", "reuseport" }) do
        local ok, res, err = pcall(function()
            return udp:setoption(name, true)
        end)
        if ok and res then
            results[#results + 1] = name .. "=OK"
        else
            results[#results + 1] = name .. "=失敗("
                .. tostring(ok and err or res) .. ")"
        end
    end
    return table.concat(results, ", ")
end

-- 相手を探す。ブロードキャスト＋ユニキャスト走査を繰り返し、
-- 受付側からの存在通知 (lansync_here) も受け取る。
-- 戻り値: peers, diag {my_ips, sent_broadcast, sent_unicast, replies}
function LocalBackup:discoverPeers(timeout_sec)
    local peers, seen = {}, {}
    local my_ips = self:localIPCandidates()
    local diag = {
        my_ips = my_ips, sent_broadcast = 0,
        sent_unicast = 0, replies = 0, invalid = 0,
        send_errors = 0, first_send_error = nil,
        recv_errors = 0, first_recv_error = nil,
        tcp_tried = 0, tcp_connected = 0, tcp_refused = 0,
        tcp_timeout = 0, started = now_sec(),
    }
    local udp = new_udp_socket()
    if not udp then return peers, diag end
    diag.udp_options = set_udp_options(udp)
    -- 受付側の存在通知は SYNC_PORT 宛てブロードキャストで届くため、
    -- 探す側も同じポートで待ち受ける (旧版は空きポートで待っていた
    -- ため存在通知を受け取れなかった)。取れなければ空きポートへ。
    local bind_ok, bind_err = udp:setsockname("0.0.0.0", SYNC_PORT)
    diag.bind_port = SYNC_PORT
    if not bind_ok then
        diag.bind_error = tostring(bind_err)
        bind_ok, bind_err = udp:setsockname("0.0.0.0", 0)
        diag.bind_port = 0
        if not bind_ok then diag.bind_error = tostring(bind_err) end
    end
    diag.bind_ok = bind_ok and true or false
    local message = encode_json({
        type = "lansync_discover", protocol = SYNC_PROTOCOL,
        name = self:deviceName(),
    }) or "lansync_discover"
    local broadcasts, unicast = build_discover_targets(my_ips)
    diag.subnets = {}
    for _, ip in ipairs(my_ips) do
        if is_private_ipv4(ip) then
            diag.subnets[#diag.subnets + 1] = subnet_broadcast(ip)
        end
    end
    local own = {}
    for _, ip in ipairs(my_ips) do own[ip] = true end
    local deadline = now_sec() + (timeout_sec or 6)
    local function send_discover(target, is_broadcast)
        local ok, err = udp_sendto(udp, message, target, SYNC_PORT)
        if ok then
            if is_broadcast then
                diag.sent_broadcast = diag.sent_broadcast + 1
            else
                diag.sent_unicast = diag.sent_unicast + 1
            end
        else
            diag.send_errors = diag.send_errors + 1
            if not diag.first_send_error then
                diag.first_send_error = tostring(err)
            end
        end
        return ok
    end
    local function drain(wait_sec)
        udp:settimeout(wait_sec)
        while true do
            local data, ip, port_or_err = udp:receivefrom()
            if not data then
                if ip and ip ~= "timeout" then
                    diag.recv_errors = diag.recv_errors + 1
                    if not diag.first_recv_error then
                        diag.first_recv_error = tostring(ip)
                    end
                end
                break
            end
            diag.replies = diag.replies + 1
            if ip and not own[ip] and not seen[ip] then
                local value = decode_json(data)
                if not (value and value.type == "lansync_here") then
                    diag.invalid = diag.invalid + 1
                end
                if value and value.type == "lansync_here" then
                    seen[ip] = true
                    peers[#peers + 1] = {
                        ip = ip,
                        name = type(value.name) == "string"
                            and value.name or ip,
                    }
                end
            end
            if now_sec() >= deadline then break end
        end
    end
    -- TCP接続走査 (主経路): 同一/24の各ホストの同期ポートへ
    -- 非ブロッキング接続を並行に試み、つながった相手へ
    -- lansync_probe を送って確認する。UDP発見要求が相手に
    -- 届かない環境 (ブロードキャスト破棄、受付側UDPが読めない等)
    -- でも、TCPが通れば見つけられる。
    local function tcp_probe(conn, ip)
        diag.tcp_connected = diag.tcp_connected + 1
        local name = ip
        conn:settimeout(1.5)
        local sent = send_message(conn, {
            type = "lansync_probe", protocol = SYNC_PROTOCOL,
            name = self:deviceName(),
        })
        if sent then
            local response = receive_message(conn)
            if response and type(response.name) == "string" then
                name = response.name
            end
            -- 旧版は probe にエラー応答を返すが、それでも
            -- 同期ポートで待ち受けている相手だと分かる。
        end
        conn:close()
        if not own[ip] and not seen[ip] then
            seen[ip] = true
            peers[#peers + 1] = { ip = ip, name = name }
        end
    end
    local function tcp_scan()
        if not (socket.tcp4 or socket.tcp) then return end
        local index = 1
        while index <= #unicast and #peers == 0
                and now_sec() < deadline do
            local pending = {}
            for _ = 1, 48 do
                local target = unicast[index]
                if not target then break end
                index = index + 1
                local conn = new_tcp_socket()
                if conn then
                    diag.tcp_tried = diag.tcp_tried + 1
                    conn:settimeout(0)
                    local ok, err = conn:connect(target, SYNC_PORT)
                    if ok then
                        tcp_probe(conn, target)
                    elseif classify_connect_error(err) == "timeout"
                            or tostring(err):find("progress", 1, true)
                            or tostring(err):find("already", 1, true) then
                        pending[#pending + 1]
                            = { conn = conn, ip = target }
                    else
                        if classify_connect_error(err) == "refused" then
                            diag.tcp_refused = diag.tcp_refused + 1
                        end
                        conn:close()
                    end
                end
            end
            if #peers > 0 then
                for _, item in ipairs(pending) do
                    item.conn:close()
                end
                break
            end
            if #pending > 0 then
                local writable = nil
                if socket.select then
                    local write_set = {}
                    for _, item in ipairs(pending) do
                        write_set[#write_set + 1] = item.conn
                    end
                    local wait = math.min(0.7,
                        math.max(0, deadline - now_sec()))
                    local ok, _, sendt = pcall(socket.select,
                        nil, write_set, wait)
                    if ok and type(sendt) == "table" then
                        writable = {}
                        for _, conn in ipairs(sendt) do
                            writable[conn] = true
                        end
                    end
                else
                    drain(0.3)
                end
                for _, item in ipairs(pending) do
                    local connected = false
                    if not writable or writable[item.conn] then
                        local ok_peer, peer_ip = pcall(function()
                            return item.conn:getpeername()
                        end)
                        connected = ok_peer and peer_ip ~= nil
                    end
                    if connected and #peers == 0 then
                        tcp_probe(item.conn, item.ip)
                    else
                        if writable and writable[item.conn] then
                            diag.tcp_refused = diag.tcp_refused + 1
                        else
                            diag.tcp_timeout = diag.tcp_timeout + 1
                        end
                        item.conn:close()
                    end
                end
            end
            -- 送信処理で受信を取りこぼさないよう合間に読む
            drain(0.05)
        end
    end
    -- まずブロードキャストと存在通知を短く待ち、次にTCP走査、
    -- 最後に期限までUDP (ブロードキャスト＋ユニキャスト) を繰り返す
    diag.rounds = 0
    for _, target in ipairs(broadcasts) do
        send_discover(target, true)
    end
    drain(0.4)
    if #peers == 0 then tcp_scan() end
    while #peers == 0 and now_sec() < deadline do
        diag.rounds = diag.rounds + 1
        for _, target in ipairs(broadcasts) do
            send_discover(target, true)
        end
        drain(0.3)
        if #peers > 0 then break end
        if diag.rounds <= 2 then
            local index = 1
            while index <= #unicast and now_sec() < deadline do
                for _ = 1, 32 do
                    local target = unicast[index]
                    if not target then break end
                    index = index + 1
                    send_discover(target, false)
                end
                drain(0.08)
                if #peers > 0 then break end
            end
        end
        if #peers > 0 then break end
        drain(0.5)
    end
    -- 見つかった場合も、他の候補を少しだけ待つ
    if #peers > 0 then drain(0.3) end
    diag.elapsed = now_sec() - diag.started
    udp:close()
    return peers, diag
end

-- クライアント側: 相手へ接続して同期する
function LocalBackup:syncWithPeer(ip)
    local essential = self:syncEssentialErrorText()
    if essential then showInfo(essential, 6) return end
    showInfo("同期中…\n相手: " .. ip, 3)
    pcall(function() UIManager:forceRePaint() end)
    local conn, err = new_tcp_socket()
    if not conn then
        showInfo("接続を作れませんでした。", 5)
        return
    end
    conn:settimeout(8)
    local connect_started = now_sec()
    local ok, connect_err = conn:connect(ip, SYNC_PORT)
    local connect_elapsed = now_sec() - connect_started
    if not ok then
        conn:close()
        local hint
        local err_text = tostring(connect_err)
        if classify_connect_error(connect_err) == "refused" then
            hint = "そのIP・ポートでは待ち受けていませんでした。"
                .. "相手側の受付画面がOK表示でも、IPが違う"
                .. "(Wi-Fi候補でない)、受付の3分を過ぎた、"
                .. "相手が別端末、といった場合にこうなります。"
                .. "受付側のWi-Fi候補IPと残り時間を確認して"
                .. "ください。"
        elseif classify_connect_error(connect_err) == "timeout" then
            hint = "相手に届きませんでした。IPアドレスが合って"
                .. "いるか、同じWi-Fi (同じSSID) か、VPNや"
                .. "モバイル回線が邪魔していないか確認して"
                .. "ください。ルーターのプライバシーセパレーター"
                .. "が有効だと端末同士は通信できません。"
        else
            hint = "相手側で「受付を開始」しているか、同じWi-Fiか"
                .. "確認してください。"
        end
        local my_ip = self:localIP()
        if my_ip and not same_subnet24(my_ip, ip) then
            hint = hint .. "\nこの端末のIP (" .. my_ip .. ") と"
                .. "相手 (" .. ip .. ") が別セグメントのようです。"
        end
        showInfo(string.format(
            "相手に接続できませんでした。\n%s\n"
            .. "宛先: %s:%d / 種類: %s / %.1f秒 / %s",
            hint, ip, SYNC_PORT,
            classify_connect_error(connect_err),
            connect_elapsed, err_text), 10)
        return
    end
    local sent, send_err = send_message(conn, {
        type = "lansync_sync",
        protocol = SYNC_PROTOCOL,
        code = self:pairingCode(),
        name = self:deviceName(),
        payload = self:buildPayload(),
    })
    if not sent then
        conn:close()
        showInfo("送信に失敗しました。\n" .. tostring(send_err), 8)
        return
    end
    local response, recv_err = receive_message(conn)
    conn:close()
    if not response then
        showInfo("相手からの応答を受け取れませんでした。\n"
            .. tostring(recv_err), 8)
        return
    end
    if response.type == "lansync_error" then
        showInfo("同期できませんでした。\n"
            .. tostring(response.message or "相手が拒否しました"), 8)
        return
    end
    if response.type ~= "lansync_result"
            or type(response.payload) ~= "table" then
        showInfo("相手の応答が不正です。", 8)
        return
    end
    local _, stats = self:mergeAndApply(response.payload)
    G_reader_settings:saveSetting(SETTING_SYNC_LAST, os.time())
    G_reader_settings:saveSetting(SETTING_SYNC_LAST_PEER, ip)
    self:showSyncResult(response.name, stats)
end

function LocalBackup:showSyncResult(peer_name, stats)
    local lines = {
        "同期が終わりました。",
        "相手: " .. tostring(peer_name or "不明"),
        string.format("読書位置: 全%d冊（この端末へ適用 %d冊、"
            .. "対象外 %d冊）",
            stats.positions_total, stats.positions_applied,
            stats.positions_skipped),
        string.format("著者・著書一覧設定: 著者%d件を統合",
            stats.bs_stats and stats.bs_stats.authors or 0),
        string.format("読書履歴: 全%d冊（この端末の履歴 %d冊、"
            .. "新規/更新 %d冊、ファイルなし（削除済表示） %d冊、"
            .. "対象外 %d冊）",
            stats.history_total or 0,
            stats.history_detail and stats.history_detail.kept or 0,
            stats.history_applied or 0,
            stats.history_detail
                and stats.history_detail.missing_file or 0,
            stats.history_skipped or 0),
        string.format("読書統計: 全%d件（追加 %d件、重複 %d件）",
            stats.stats_total or 0, stats.stats_inserted or 0,
            stats.stats_existing or 0),
    }
    if stats.history_detail
            and stats.history_detail.truncated > 0 then
        lines[#lines + 1] = string.format(
            "履歴の上限（%d冊）を超えた古い%d冊は入りませんでした。"
            .. "履歴の表示件数を増やすと揃います。",
            stats.history_detail.limit or 0,
            stats.history_detail.truncated)
    end
    if stats.history_detail
            and (stats.history_detail.duplicates_cleaned or 0) > 0 then
        lines[#lines + 1] = string.format(
            "同じ本の重複履歴 %d件を掃除しました"
            .. "（「削除済」表示との重複を含む）。",
            stats.history_detail.duplicates_cleaned)
    end
    if stats.history_detail
            and (stats.history_detail.rematched or 0) > 0 then
        lines[#lines + 1] = string.format(
            "「削除済」だった履歴 %d冊を実ファイルへ付け替えました。",
            stats.history_detail.rematched)
    end
    if stats.history_detail
            and (stats.history_detail.missing_skipped or 0) > 0 then
        lines[#lines + 1] = string.format(
            "ファイルが見つからない %d冊は履歴に入れていません"
            .. "（設定による）。冊数はその分揃いません。",
            stats.history_detail.missing_skipped)
    elseif stats.history_detail
            and (stats.history_detail.missing_file or 0) > 0 then
        lines[#lines + 1] = "ファイルが見つからない本は「削除済」"
            .. "表示で履歴に残しています。Wi-Fi同期メニューの"
            .. "「ファイルが無い本も履歴に残す」を切ると、"
            .. "次回同期で削除済表示は消えます（冊数は揃わなくなります）。"
    end
    if stats.history_detail
            and stats.history_detail.autoremove_missing
            and stats.history_detail.missing_file > 0 then
        lines[#lines + 1] = "「削除された項目を履歴から自動で除く」"
            .. "設定が有効なため、ファイルなしの履歴は再起動時に"
            .. "消える場合があります。"
    end
    if stats.stats_ok == false then
        lines[#lines + 1] = "読書統計は同期できませんでした: "
            .. tostring(stats.stats_err)
    end
    if stats.stats_truncated then
        lines[#lines + 1] = "読書統計が多いため、"
            .. "新しい分だけ同期しました。"
    end
    if not stats.booksearch_ok then
        lines[#lines + 1] = "設定の保存に失敗: "
            .. tostring(stats.booksearch_err)
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "履歴・統計・著者一覧の表示へ反映するには、"
        .. "KOReaderの再起動が必要な場合があります。"
    showInfo(table.concat(lines, "\n"), 10)
end

-- サーバー側: 受付を開始する (非ブロッキングでポーリング)
function LocalBackup:startReceiving()
    local essential = self:syncEssentialErrorText()
    if essential then showInfo(essential, 6) return end
    if self._server then
        showInfo("すでに受付中です。\nIPアドレス: "
            .. table.concat(self:localIPCandidates(), ", ")
            .. "\nポート: " .. SYNC_PORT, 6)
        return
    end
    local server, err = new_tcp_socket()
    if not server then
        showInfo("受付を開始できませんでした。\n"
            .. tostring(err), 8)
        return
    end
    pcall(function() server:setoption("reuseaddr", true) end)
    local ok, bind_err = server:bind("0.0.0.0", SYNC_PORT)
    if not ok then
        server:close()
        showInfo("受付を開始できませんでした (TCP待ち受け失敗)。\n"
            .. tostring(bind_err or err) .. "\n"
            .. "KOReaderを再起動してからもう一度試してください。", 10)
        return
    end
    local listen_ok, listen_err = server:listen(5)
    if not listen_ok then
        server:close()
        showInfo("受付を開始できませんでした (listen失敗)。\n"
            .. tostring(listen_err), 10)
        return
    end
    server:settimeout(0)
    -- 実際に待ち受けているポートを確認する
    local bound_port = SYNC_PORT
    pcall(function()
        local _, port = server:getsockname()
        if type(port) == "number" then bound_port = port end
    end)
    -- 自己接続テスト: 自分のIPv4ポートへ実際に接続して、
    -- listen成功表示だけでなくIPv4で待ち受けているか実測する。
    local self_test_ok, self_test_err = false, nil
    pcall(function()
        local probe, probe_err = new_tcp_socket()
        if not probe then
            self_test_err = tostring(probe_err)
            return
        end
        probe:settimeout(1)
        local conn_ok, conn_err = probe:connect("127.0.0.1", SYNC_PORT)
        if not conn_ok then
            self_test_err = tostring(conn_err)
            probe:close()
            return
        end
        local accepted = server:accept()
        if accepted then accepted:close() end
        -- 接続が成立していれば待ち受けは生きている
        self_test_ok = true
        if not accepted then self_test_err = "accept未確認" end
        probe:close()
    end)
    self._self_test_ok = self_test_ok
    self._self_test_err = self_test_err
    -- 発見要求を受けるUDP。bind失敗を握りつぶさず画面へ出す
    local udp, udp_err = new_udp_socket()
    local udp_ok = false
    local udp_options = nil
    if udp then
        udp_options = set_udp_options(udp)
        local ok2, err2 = udp:setsockname("0.0.0.0", SYNC_PORT)
        if ok2 then
            udp_ok = true
            udp:settimeout(0)
        else
            udp_err = err2
            pcall(function() udp:close() end)
            udp = nil
        end
    end
    self._server = server
    self._udp = udp
    self._udp_ok = udp_ok
    self._udp_options = udp_options
    self._receive_deadline = os.time() + 180
    self._announce_at = 0
    self._poll_error_shown = false
    self._sync_diag = {
        discover = 0, conn = 0, announce = 0, probe = 0,
        udp_recv_errors = 0, udp_send_errors = 0,
        udp_first_error = nil, last_error = nil,
        started = os.time(), last_poll = os.time(),
        last_discover = nil,
    }
    local candidates = self:localIPCandidates()
    local ip_lines = {}
    local has_private = false
    for _, ip in ipairs(candidates) do
        if is_private_ipv4(ip) then
            has_private = true
            ip_lines[#ip_lines + 1] = ip .. " (Wi-Fi候補)"
        else
            ip_lines[#ip_lines + 1] = ip
                .. " (Wi-Fi以外かも: モバイル回線/VPN等)"
        end
    end
    if #ip_lines == 0 then ip_lines[1] = "不明" end
    local warning = ""
    if not has_private then
        warning = "\n※Wi-FiらしいIPが見つかりません。"
            .. "Wi-Fiに接続されているか、VPNやモバイル回線が"
            .. "優先されていないか確認してください。"
    end
    if not self_test_ok then
        warning = warning .. "\n※自己接続テストに失敗しました ("
            .. tostring(self_test_err) .. ")。"
            .. "IPv4で待ち受けできていない可能性があります。"
            .. "KOReaderを完全終了して再起動し、もう一度"
            .. "受付を開始してください。"
    end
    if not udp_ok then
        warning = warning .. "\n※自動発見用UDPの待ち受けに"
            .. "失敗しました (" .. tostring(udp_err) .. ")。"
            .. "相手側ではIPアドレス直接入力を使ってください。"
    end
    local dialog
    dialog = ConfirmBox:new{
        text = string.format(
            "同期の受付中です。\n\n"
            .. "この端末: %s\nIPアドレス:\n%s\n"
            .. "ポート: %d (TCP待ち受け: %s / 自動発見UDP: %s)\n"
            .. "ペアリングコード: %s\n\n"
            .. "もう一方の端末で「同期相手を探して同期」を"
            .. "実行してください。見つからない場合は上の"
            .. "Wi-Fi候補のIPを直接入力してください。\n"
            .. "3分で自動的に受付を終了します。%s",
            self:deviceName(), table.concat(ip_lines, "\n"),
            bound_port,
            self_test_ok and "OK (自己接続確認済み)" or "要確認",
            udp_ok and "OK" or "失敗",
            self:pairingCode(), warning),
        ok_text = "受付をやめる",
        cancel_text = "閉じる（受付は続く）",
        ok_callback = function()
            self:stopReceiving()
            showInfo("受付を終了しました。", 3)
        end,
        cancel_callback = function()
            -- 閉じても受付は続く (ポーリングは止めない)
            self._receive_dialog = nil
            showInfo("受付は続いています (残り約"
                .. math.max(0, (self._receive_deadline or 0)
                    - os.time()) .. "秒)。", 4)
        end,
    }
    self._receive_dialog = dialog
    UIManager:show(dialog)
    self:pollReceiving()
end

function LocalBackup:stopReceiving()
    if self._server then
        pcall(function() self._server:close() end)
        self._server = nil
    end
    if self._udp then
        pcall(function() self._udp:close() end)
        self._udp = nil
    end
    if self._receive_dialog then
        pcall(function() UIManager:close(self._receive_dialog) end)
        self._receive_dialog = nil
    end
end

function LocalBackup:pollReceiving()
    if not self._server then return end
    if os.time() > (self._receive_deadline or 0) then
        self:stopReceiving()
        showInfo("受付時間を過ぎたため終了しました。", 4)
        return
    end
    -- 本体はpcallで守り、エラーが起きても無言で止まらず
    -- 次回ポーリングを必ず予約する (旧版はここで止まると
    -- 待ち受けソケットだけ残って無反応になっていた)
    if self._sync_diag then
        self._sync_diag.last_poll = os.time()
    end
    local ok, err = pcall(function()
        self:_pollReceivingOnce()
    end)
    if not ok then
        logger.warn("LocalBackup: pollReceiving error", err)
        if self._sync_diag then
            self._sync_diag.last_error = tostring(err)
        end
        if not self._poll_error_shown then
            self._poll_error_shown = true
            showInfo("受付中にエラーが起きましたが、受付は"
                .. "続けています。\n" .. tostring(err), 8)
        end
    end
    if self._server and UIManager.scheduleIn then
        UIManager:scheduleIn(0.1, function()
            self:pollReceiving()
        end)
    end
end

function LocalBackup:_pollReceivingOnce()
    -- 発見要求への応答
    if self._udp then
        for _ = 1, 64 do
            local data, ip, port = self._udp:receivefrom()
            if not data then
                if ip and ip ~= "timeout" and self._sync_diag then
                    self._sync_diag.udp_recv_errors
                        = self._sync_diag.udp_recv_errors + 1
                    if not self._sync_diag.udp_first_error then
                        self._sync_diag.udp_first_error
                            = "受信: " .. tostring(ip)
                    end
                end
                break
            end
            local value = decode_json(data)
            if value and value.type == "lansync_discover"
                    and ip and port then
                if self._sync_diag then
                    self._sync_diag.discover
                        = self._sync_diag.discover + 1
                    self._sync_diag.last_discover = os.time()
                end
                local reply = encode_json({
                    type = "lansync_here", protocol = SYNC_PROTOCOL,
                    name = self:deviceName(),
                })
                if reply then
                    -- 取りこぼし対策に2回送る。失敗は記録する
                    for _ = 1, 2 do
                        local sent_ok, sent_err = udp_sendto(
                            self._udp, reply, ip, port)
                        if not sent_ok and self._sync_diag then
                            self._sync_diag.udp_send_errors
                                = self._sync_diag.udp_send_errors + 1
                            if not self._sync_diag.udp_first_error then
                                self._sync_diag.udp_first_error
                                    = "応答送信: " .. tostring(sent_err)
                            end
                        end
                    end
                end
            end
        end
        -- 存在通知: 相手の発見パケットが届かなくても、
        -- こちらから定期的に知らせる (1秒ごと)
        if now_sec() >= (self._announce_at or 0) then
            self._announce_at = now_sec() + 1
            local announce = encode_json({
                type = "lansync_here", protocol = SYNC_PROTOCOL,
                name = self:deviceName(),
            })
            if announce then
                local broadcasts = build_discover_targets(
                    self:localIPCandidates())
                for _, target in ipairs(broadcasts) do
                    local sent_ok, sent_err = udp_sendto(
                        self._udp, announce, target, SYNC_PORT)
                    if sent_ok and self._sync_diag then
                        self._sync_diag.announce
                            = self._sync_diag.announce + 1
                    elseif not sent_ok and self._sync_diag then
                        self._sync_diag.udp_send_errors
                            = self._sync_diag.udp_send_errors + 1
                        if not self._sync_diag.udp_first_error then
                            self._sync_diag.udp_first_error
                                = "存在通知送信: " .. tostring(sent_err)
                        end
                    end
                end
            end
        end
    end
    for _ = 1, 4 do
        local conn = self._server:accept()
        if not conn then break end
        if self:_handleSyncConn(conn) then break end
    end
end

-- 接続1件を処理する。受付を終了したら true を返す。
function LocalBackup:_handleSyncConn(conn)
    if self._sync_diag then
        self._sync_diag.conn = self._sync_diag.conn + 1
    end
    conn:settimeout(10)
    local request, recv_err = receive_message(conn)
    if request and request.type == "lansync_probe" then
        -- 発見用の確認接続。応答して閉じ、受付は続ける
        if self._sync_diag then
            self._sync_diag.probe = self._sync_diag.probe + 1
        end
        send_message(conn, {
            type = "lansync_here", protocol = SYNC_PROTOCOL,
            name = self:deviceName(),
        })
        conn:close()
        return false
    end
    if not request then
        pcall(function()
            send_message(conn, {
                type = "lansync_error",
                message = "データを受け取れませんでした: "
                    .. tostring(recv_err),
            })
        end)
        conn:close()
    elseif request.type ~= "lansync_sync"
            or request.protocol ~= SYNC_PROTOCOL
            or type(request.payload) ~= "table" then
        send_message(conn, {
            type = "lansync_error",
            message = "対応していない同期要求です",
        })
        conn:close()
    elseif not code_matches(self:pairingCode(), request.code) then
        send_message(conn, {
            type = "lansync_error",
            message = "ペアリングコードが合いません。"
                .. "両端末で同じコードを設定してください",
        })
        conn:close()
        showInfo("ペアリングコードが合わない同期要求を"
            .. "拒否しました。", 6)
    else
        local merged, stats = self:mergeAndApply(request.payload)
        send_message(conn, {
            type = "lansync_result",
            protocol = SYNC_PROTOCOL,
            name = self:deviceName(),
            payload = merged,
        })
        conn:close()
        G_reader_settings:saveSetting(SETTING_SYNC_LAST, os.time())
        self:stopReceiving()
        self:showSyncResult(request.name, stats)
        return true
    end
    return false
end

----------------------------------------------------------------------
-- UI
----------------------------------------------------------------------

function LocalBackup:findAndSync()
    local essential = self:syncEssentialErrorText()
    if essential then showInfo(essential, 6) return end
    showInfo("同期相手を探しています…\n"
        .. "相手側で「受付を開始」したまま待ってください。", 8)
    pcall(function() UIManager:forceRePaint() end)
    local peers, diag = self:discoverPeers(12)
    if #peers == 0 then
        local my_ips = diag and diag.my_ips or {}
        local has_private = false
        for _, ip in ipairs(my_ips) do
            if is_private_ipv4(ip) then has_private = true end
        end
        local lines = {
            "相手が見つかりませんでした。",
            "",
            "確認してください:",
            "・相手側で「受付を開始」して3分以内か",
            "・両端末が同じWi-Fi (同じSSID) か",
            "・VPN (AdGuard等) やモバイル回線が優先されて"
                .. "いないか (一時的に切るとつながる場合あり)",
            "・ルーターのプライバシーセパレーターが無効か",
            "※ペアリングコードの不一致では「見つからない」"
                .. "にはなりません (接続後の確認です)。",
            "",
            "この端末のIP: " .. (#my_ips > 0
                and table.concat(my_ips, ", ") or "不明"),
        }
        if not has_private then
            lines[#lines + 1] = "※Wi-FiらしいIPがありません。"
                .. "この端末がモバイル回線/VPN経由になって"
                .. "いる可能性があります。"
        end
        if diag then
            lines[#lines + 1] = string.format(
                "診断: %.1f秒探して、UDP発見要求をブロードキャスト"
                .. "%d件/ユニキャスト%d件送信 (送信失敗%d件%s)、"
                .. "受信%d件 (うち対象外%d件)、待ち受けポート%s",
                diag.elapsed or 0, diag.sent_broadcast or 0,
                diag.sent_unicast or 0, diag.send_errors or 0,
                diag.first_send_error
                    and (": " .. diag.first_send_error) or "",
                diag.replies or 0, diag.invalid or 0,
                diag.bind_ok and tostring(diag.bind_port)
                    or ("失敗: " .. tostring(diag.bind_error)))
            lines[#lines + 1] = string.format(
                "TCP走査: %d件試行、接続%d件、拒否%d件、"
                .. "無応答%d件",
                diag.tcp_tried or 0, diag.tcp_connected or 0,
                diag.tcp_refused or 0, diag.tcp_timeout or 0)
            if diag.udp_options then
                lines[#lines + 1] = "UDPオプション: "
                    .. diag.udp_options
            end
            lines[#lines + 1] = "※IPアドレス末尾の桁数"
                .. " (83と243など) は関係ありません。"
                .. "192.168.0.〜同士なら同じ範囲です。"
            lines[#lines + 1] = "受信0件なら発見要求が相手に"
                .. "届いていないか、応答が戻っていません。"
                .. "受付側の「状態・説明を表示」で発見要求の"
                .. "件数を確認してください (0件なら届いていない、"
                .. "増えていれば応答が戻っていない)。"
        end
        lines[#lines + 1] = ""
        lines[#lines + 1] = "受付側の画面に表示されたWi-Fi候補の"
            .. "IPアドレスを直接入力しても同期できます。"
        UIManager:show(ConfirmBox:new{
            text = table.concat(lines, "\n"),
            ok_text = "IPアドレスを直接入力",
            cancel_text = "閉じる",
            ok_callback = function() self:promptPeerIP() end,
        })
        return
    end
    if #peers == 1 then
        self:syncWithPeer(peers[1].ip)
        return
    end
    local items = {}
    for _, peer in ipairs(peers) do
        local ip = peer.ip
        items[#items + 1] = {
            text = string.format("%s (%s)", peer.name, peer.ip),
            callback = function() self:syncWithPeer(ip) end,
        }
    end
    show_fullscreen_menu("同期相手を選ぶ", items)
end

function LocalBackup:promptPeerIP()
    prompt_text{
        title = "相手のIPアドレス",
        input = G_reader_settings:readSetting(
            SETTING_SYNC_LAST_PEER) or "",
        input_hint = "192.168.1.10",
        description = "受付中の相手端末に表示された"
            .. "Wi-Fi候補のIPアドレス (192.168.〜等) を"
            .. "入力してください。",
        ok_text = "同期する",
        on_submit = function(ip)
            if ip:match("^%d+%.%d+%.%d+%.%d+$") then
                self:syncWithPeer(ip)
            else
                showInfo("IPアドレスの形式が正しくありません。", 5)
            end
        end,
    }
end

function LocalBackup:promptCode()
    prompt_text{
        title = "ペアリングコード",
        input = self:pairingCode(),
        input_hint = "6桁の数字",
        description = "両方の端末で同じ4〜8桁の数字を"
            .. "設定してください。",
        on_submit = function(code)
            if valid_code(code) then
                G_reader_settings:saveSetting(
                    SETTING_SYNC_CODE, code)
                showInfo("ペアリングコードを設定しました。", 4)
            else
                showInfo("4〜8桁の数字で入力してください。", 5)
            end
        end,
    }
end

function LocalBackup:promptDeviceName()
    prompt_text{
        title = "この端末の名前",
        input = self:deviceName(),
        description = "相手を探したときに表示される名前です。",
        on_submit = function(name)
            if name ~= "" then
                G_reader_settings:saveSetting(
                    SETTING_SYNC_DEVICE_NAME, name)
                showInfo("端末名を設定しました。", 4)
            end
        end,
    }
end

function LocalBackup:showSyncStatus()
    local last = tonumber(
        G_reader_settings:readSetting(SETTING_SYNC_LAST))
    local candidates = self:localIPCandidates()
    local lines = {
        "この端末: " .. self:deviceName(),
        "IPアドレス候補: " .. (#candidates > 0
            and table.concat(candidates, ", ") or "不明"),
        "ポート: " .. SYNC_PORT,
        "ペアリングコード: " .. self:pairingCode(),
        "最終同期: " .. (last
            and os.date("%Y-%m-%d %H:%M", last) or "まだありません"),
    }
    local has_private = false
    for _, ip in ipairs(candidates) do
        if is_private_ipv4(ip) then has_private = true end
    end
    if not has_private then
        lines[#lines + 1] = "※Wi-FiらしいIPがありません。"
            .. "モバイル回線/VPN経由の可能性があります。"
    end
    if self._server then
        local diag = self._sync_diag or {}
        lines[#lines + 1] = string.format(
            "受付中: 残り約%d秒 / 発見要求 %d件 / 接続 %d件"
            .. " (確認接続 %d件) / 存在通知 %d件"
            .. " / 自動発見UDP %s",
            math.max(0, (self._receive_deadline or 0) - os.time()),
            diag.discover or 0, diag.conn or 0,
            diag.probe or 0, diag.announce or 0,
            self._udp_ok and "OK" or "失敗")
        lines[#lines + 1] = string.format(
            "最後の受付確認: %d秒前 / 最後に発見要求を受けた時刻: %s",
            diag.last_poll and (os.time() - diag.last_poll) or -1,
            diag.last_discover
                and os.date("%H:%M:%S", diag.last_discover)
                or "まだありません")
        if (diag.udp_recv_errors or 0) > 0
                or (diag.udp_send_errors or 0) > 0 then
            lines[#lines + 1] = string.format(
                "UDPエラー: 受信%d件 / 送信%d件 (%s)",
                diag.udp_recv_errors or 0,
                diag.udp_send_errors or 0,
                tostring(diag.udp_first_error or ""))
        end
        if self._udp_options then
            lines[#lines + 1] = "UDPオプション: "
                .. self._udp_options
        end
        lines[#lines + 1] = "自己接続テスト: "
            .. (self._self_test_ok and "OK"
                or ("失敗 (" .. tostring(self._self_test_err) .. ")"))
        if diag.last_error then
            lines[#lines + 1] = "受付中のエラー: "
                .. tostring(diag.last_error)
        end
    else
        lines[#lines + 1] = "受付中: いいえ"
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "同期するもの: 読書位置、読書履歴、読書統計、著者一覧・著書一覧の設定"
    lines[#lines + 1] = "同期しないもの: 文字の大きさ・余白などの表示設定、本のファイル"
    showInfo(table.concat(lines, "\n"), 12)
end

----------------------------------------------------------------------
-- リマインダー
----------------------------------------------------------------------

-- リマインダーが保留中かどうか (保留中に何度も積まないため)
local reminder_pending = false

function LocalBackup:checkReminder()
    if reminder_pending then return end
    -- 自動バックアップがオンなら自動で取るため知らせない
    if self:autoDailyEnabled() then return end
    local days = self:reminderDays()
    if days <= 0 then return end
    local last = tonumber(
        G_reader_settings:readSetting(SETTING_LAST_BACKUP))
    if not reminder_due(last, os.time(), days) then return end
    local today = os.date("%Y-%m-%d")
    if G_reader_settings:readSetting(SETTING_LAST_REMIND) == today then
        return
    end
    -- 読書中は出さず、本を閉じた後に表示する。その日の
    -- 通知済み記録は、実際に表示した時に付ける (保留中に
    -- バックアップが済んだ・設定が変わった場合は出さない)。
    reminder_pending = true
    defer_until_not_reading(function()
        reminder_pending = false
        if self:autoDailyEnabled() then return end
        local current_days = self:reminderDays()
        if current_days <= 0 then return end
        local current_last = tonumber(
            G_reader_settings:readSetting(SETTING_LAST_BACKUP))
        if not reminder_due(current_last, os.time(),
                current_days) then
            return
        end
        local shown_day = os.date("%Y-%m-%d")
        if G_reader_settings:readSetting(SETTING_LAST_REMIND)
                == shown_day then
            return
        end
        local ok = pcall(function()
            UIManager:show(ConfirmBox:new{
                text = string.format(
                    "前回のバックアップから%d日以上経っています。\n"
                    .. "今すぐバックアップしますか？", current_days),
                ok_text = "今すぐバックアップ",
                cancel_text = "後で",
                ok_callback = function()
                    self:confirmAndBackup()
                end,
            })
        end)
        if ok then
            G_reader_settings:saveSetting(
                SETTING_LAST_REMIND, shown_day)
        end
    end)
end

----------------------------------------------------------------------
-- 1日1回の自動バックアップ
----------------------------------------------------------------------

function LocalBackup:scheduleAutoBackup(delay)
    if auto_backup_state.scheduled or auto_backup_state.done then return end
    if #essential_errors > 0 then return end
    if not self:autoDailyEnabled() then return end
    auto_backup_state.scheduled = true
    local function run()
        auto_backup_state.scheduled = false
        local ok, err = pcall(function() self:runAutoBackup() end)
        if not ok then
            logger.warn("LocalBackup: auto backup failed", err)
        end
    end
    if UIManager.scheduleIn then
        local ok = pcall(UIManager.scheduleIn, UIManager,
            delay or AUTO_BACKUP_DELAY_SECONDS, run)
        if ok then return end
    end
    auto_backup_state.scheduled = false
    defer(run)
end

-- 自動バックアップ本体。その日まだバックアップが無ければ取る。
-- 失敗時は画面に出さず記録だけ残す (読書を邪魔しない)。
-- 保持数を超えた分は、手動・自動を合算して古いものから削除する。
function LocalBackup:runAutoBackup()
    if auto_backup_state.done then return end
    if #essential_errors > 0 then return end
    if not self:autoDailyEnabled() then return end
    if self._running then
        -- 手動バックアップや同期の最中なら少し待って再試行する
        if auto_backup_state.retries < 5 then
            auto_backup_state.retries = auto_backup_state.retries + 1
            self:scheduleAutoBackup(60)
        end
        return
    end
    -- 前回途中で落ちて残った一時ファイルと、保持数を超えた分は
    -- バックアップが要らない日でも掃除する
    pcall(function() self:cleanupStaleTmp() end)
    pcall(function() self:pruneBackups() end)
    local today = os.date("%Y-%m-%d")
    local last = tonumber(
        G_reader_settings:readSetting(SETTING_LAST_BACKUP))
    local last_date = last and os.date("%Y-%m-%d", last) or nil
    local last_attempt = G_reader_settings:readSetting(
        SETTING_LAST_AUTO_ATTEMPT)
    if not auto_backup_due(true, last_date, last_attempt, today) then
        auto_backup_state.done = true
        return
    end
    local selected = self:selectedCategories()
    local any = any_category_selected(selected)
    auto_backup_state.done = true
    -- 失敗してもその日は再試行しないよう、先に試行日を記録する
    G_reader_settings:saveSetting(SETTING_LAST_AUTO_ATTEMPT, today)
    if not any then
        logger.warn("LocalBackup: auto backup skipped:"
            .. " no category selected")
        return
    end
    self:runWithProgress("自動バックアップ中…",
        backup_work(self, selected),
        function(result, err, cancelled)
            if cancelled then
                logger.warn("LocalBackup: auto backup cancelled")
                return
            end
            if err then
                logger.warn("LocalBackup: auto backup failed:",
                    tostring(err))
                return
            end
            G_reader_settings:saveSetting(SETTING_LAST_BACKUP, os.time())
            local text = "自動バックアップが完了しました。"
            if result.deleted > 0 then
                text = text .. string.format(
                    "\n古いバックアップを%d件削除しました。",
                    result.deleted)
            end
            -- 読書中なら完了通知は本を閉じた後まで保留する
            defer_until_not_reading(function()
                showInfo(text, 4)
            end)
        end, { auto = true })
end

----------------------------------------------------------------------
-- メニュー登録
----------------------------------------------------------------------

function LocalBackup:init()
    if self.ui and self.ui.document then
        reading_state.reading = true
    else
        -- ファイルブラウザ側の init。保留中の通知があれば
        -- 表示を試みる (読書中フラグが立っていれば出さない)
        schedule_pending_flush()
    end
    if self.ui and self.ui.menu
            and type(self.ui.menu.registerToMainMenu) == "function" then
        local ok, err = pcall(self.ui.menu.registerToMainMenu,
            self.ui.menu, self)
        if not ok then
            logger.warn("LocalBackup: registerToMainMenu failed", err)
        end
    end
    -- 起動直後の表示を邪魔しないよう少し待ってから確認する
    if UIManager.scheduleIn then
        pcall(function()
            UIManager:scheduleIn(5, function()
                pcall(function() self:checkReminder() end)
            end)
        end)
    end
    -- 前回途中で落ちて残った一時ファイルを起動後に1回だけ掃除する
    if not backup_job_state.tmp_cleaned and UIManager.scheduleIn then
        backup_job_state.tmp_cleaned = true
        pcall(function()
            UIManager:scheduleIn(2, function()
                pcall(function() self:cleanupStaleTmp() end)
            end)
        end)
    end
    -- 1日1回の自動バックアップ (ファイルマネージャと読書画面で
    -- 複数回initされても1度だけ)
    local ok_auto, err_auto = pcall(function()
        self:scheduleAutoBackup()
    end)
    if not ok_auto then
        logger.warn("LocalBackup: scheduleAutoBackup failed", err_auto)
    end
end

function LocalBackup:onReaderReady()
    reading_state.reading = true
end

function LocalBackup:onCloseDocument()
    reading_state.reading = false
    schedule_pending_flush()
end

function LocalBackup:addToMainMenu(menu_items)
    -- 選択肢メニューの共通形。options: { {value, label}, ... }
    local function choice_items(options, is_checked, on_select,
            keep_open)
        local items = {}
        for _, opt in ipairs(options) do
            local value = opt.value
            items[#items + 1] = {
                text = opt.label,
                checked_func = function()
                    return is_checked(value)
                end,
                callback = function() on_select(value) end,
                keep_menu_open = keep_open or nil,
            }
        end
        return items
    end
    local category_options = {}
    for _, cat in ipairs(CATEGORIES) do
        category_options[#category_options + 1] =
            { value = cat.id, label = cat.label }
    end
    local category_items = choice_items(category_options,
        function(id) return self:selectedCategories()[id] end,
        function(id)
            local selected = self:selectedCategories()
            self:setCategorySelected(id, not selected[id])
        end, true)
    local function value_options(values, label_fn)
        local options = {}
        for _, value in ipairs(values) do
            options[#options + 1] =
                { value = value, label = label_fn(value) }
        end
        return options
    end
    local keep_items = choice_items(
        value_options({ 3, 5, 10, 0 }, function(keep)
            return keep == 0 and "無制限" or ("最新" .. keep .. "件")
        end), function(keep) return self:keepCount() == keep end,
        function(keep)
            G_reader_settings:saveSetting(SETTING_KEEP, keep)
            self:pruneBackups()
        end)
    local reminder_items = choice_items(
        value_options({ 0, 3, 7, 14, 30 }, function(days)
            return days == 0 and "知らせない" or (days .. "日ごと")
        end), function(days) return self:reminderDays() == days end,
        function(days)
            G_reader_settings:saveSetting(
                SETTING_REMINDER_DAYS, days)
        end)

    menu_items.local_backup = {
        text = "ローカルバックアップ",
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = "今すぐバックアップ",
                callback = function() self:confirmAndBackup() end,
            },
            {
                text = "バックアップから復元",
                callback = function() self:showRestoreList() end,
            },
            {
                text = "Wi-Fi同期",
                sub_item_table = {
                    {
                        text = "同期相手を探して同期",
                        callback = function() self:findAndSync() end,
                    },
                    {
                        text = "受付を開始（相手から同期）",
                        callback = function() self:startReceiving() end,
                    },
                    {
                        text = "IPアドレスを直接入力して同期",
                        callback = function() self:promptPeerIP() end,
                    },
                    {
                        text_func = function()
                            return "ペアリングコード: "
                                .. self:pairingCode()
                        end,
                        callback = function() self:promptCode() end,
                        keep_menu_open = true,
                    },
                    {
                        text_func = function()
                            return "この端末の名前: "
                                .. self:deviceName()
                        end,
                        callback = function()
                            self:promptDeviceName()
                        end,
                        keep_menu_open = true,
                    },
                    {
                        text = "ファイルが無い本も履歴に残す"
                            .. "（削除済表示・冊数を揃える）",
                        checked_func = function()
                            return G_reader_settings:readSetting(
                                SETTING_SYNC_KEEP_MISSING) ~= false
                        end,
                        callback = function()
                            local cur = G_reader_settings:readSetting(
                                SETTING_SYNC_KEEP_MISSING) ~= false
                            G_reader_settings:saveSetting(
                                SETTING_SYNC_KEEP_MISSING, not cur)
                        end,
                        keep_menu_open = true,
                    },
                    {
                        text = "状態・説明を表示",
                        callback = function()
                            self:showSyncStatus()
                        end,
                        keep_menu_open = true,
                    },
                },
            },
            {
                text = "バックアップ設定",
                sub_item_table = {
                    {
                        text = "バックアップ対象",
                        sub_item_table = category_items,
                    },
                    {
                        text_func = function()
                            return "保存先フォルダ: "
                                .. tostring(self:backupFolder())
                        end,
                        callback = function() self:promptFolder() end,
                        keep_menu_open = true,
                    },
                    {
                        text = "保持数",
                        sub_item_table = keep_items,
                    },
                    {
                        text = "1日1回自動でバックアップ",
                        checked_func = function()
                            return self:autoDailyEnabled()
                        end,
                        callback = function()
                            local enabled = not self:autoDailyEnabled()
                            self:setAutoDailyEnabled(enabled)
                            showInfo(enabled
                                and "1日1回の自動バックアップを"
                                    .. "オンにしました。\n"
                                    .. "次回起動時から、その日まだ"
                                    .. "バックアップが無ければ自動で"
                                    .. "取ります。"
                                or "1日1回の自動バックアップを"
                                    .. "オフにしました。", 4)
                        end,
                        keep_menu_open = true,
                    },
                    {
                        text = "定期リマインダー",
                        sub_item_table = reminder_items,
                    },
                },
            },
            {
                text = "状態を表示",
                callback = function() self:showStatus() end,
                keep_menu_open = true,
            },
        },
    }
end

-- モックテスト用に純粋関数を公開する
LocalBackup._test = {
    parse_entry = parse_entry,
    dest_for = dest_for,
    parse_backup_name = parse_backup_name,
    rotation_targets = rotation_targets,
    reminder_due = reminder_due,
    auto_backup_due = auto_backup_due,
    cleanup_stale_tmp_name = function(name)
        return name:match("^localbackup%-.*%.zip%.tmp$") ~= nil
            or name:match("^snapshot%-.*%.zip%.tmp$") ~= nil
    end,
    default_auto_daily = DEFAULT_AUTO_DAILY,
    pacing_manual = PACING_MANUAL,
    pacing_auto = PACING_AUTO,
    reading = {
        is_reading = is_reading,
        defer_until_not_reading = defer_until_not_reading,
        flush_pending_notices = flush_pending_notices,
        schedule_pending_flush = schedule_pending_flush,
        pending_count = function()
            return #reading_state.pending
        end,
        set_reading = function(on)
            reading_state.reading = on and true or false
        end,
    },
    lastread_rel = "settings/fixepubdates_lastread.lua",
    safe_relpath = safe_relpath,
    format_size = format_size,
    categories = CATEGORIES,
    sync = {
        normalize = normalize,
        normalize_filename_key = normalize_filename_key,
        filename_stem_key = filename_stem_key,
        path_suffix_key = path_suffix_key,
        choose_candidate = choose_candidate,
        is_scannable_ancestor = is_scannable_ancestor,
        position_key = position_key,
        valid_position = valid_position,
        pick_position = pick_position,
        merge_positions = merge_positions,
        merge_history = merge_history,
        same_history_book = same_history_book,
        history_entry_missing = history_entry_missing,
        merge_stats = merge_stats,
        stat_book_key = stat_book_key,
        merge_booksearch = merge_booksearch,
        booksearch_to_wire = booksearch_to_wire,
        booksearch_from_wire = booksearch_from_wire,
        valid_code = valid_code,
        parse_ipv4 = parse_ipv4,
        is_private_ipv4 = is_private_ipv4,
        subnet_broadcast = subnet_broadcast,
        same_subnet24 = same_subnet24,
        build_discover_targets = build_discover_targets,
        classify_connect_error = classify_connect_error,
        udp_sendto = udp_sendto,
        new_tcp_socket = new_tcp_socket,
        new_udp_socket = new_udp_socket,
        code_matches = code_matches,
        deep_equal = deep_equal,
    },
}

return LocalBackup
