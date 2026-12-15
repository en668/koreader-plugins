--[[--
Readest進捗・履歴を全書籍一括同期する追加プラグイン

Readest公式プラグイン (readest.koplugin) の手動進捗同期は
「開いている本」だけが対象。本プラグインは、公式プラグインの
モジュール (readest_syncauth / readest_syncconfig) を require して
認証・APIクライアント・書籍識別 (meta_hash) をそのまま再利用し、
書籍の進捗 (configs) と読書履歴
(読書統計: ページ単位の読書イベント) を一括で Push / Pull する。
通常の一括同期の対象は、前回の一括同期が成功した時刻以降に
開いた書籍だけ (初回は開いたことのある全書籍)。全書籍を
対象にしたい場合は「全書籍を強制同期」を使う。
実行中は処理の進み具合 (何冊中何冊・パーセント) を、
終わるまで消えないポップアップで表示する。

- 認証情報は公式プラグインの設定 (settings.reader.lua の
  readest_sync) を公式モジュールに渡すだけで、本プラグインは
  パスワードやトークンを保存・表示・送信しない。
- Push: 各書籍のサイドカー (.sdr) に保存された読書位置から
  config を組み立て、公式クライアントの pushChanges で
  まとめて送る (50冊ずつ)。
- Pull: 書籍ごとに公式クライアントの pullChanges
  (type=configs) で取得し、ローカルより進んでいる場合だけ
  サイドカーの読書位置へ反映する (後戻り防止)。
- 両方向: Pull して、ローカルの方が進んでいた書籍だけ Push する。
- 履歴: 公式モジュール readest_syncstats の collectSince /
  applyRemote を再利用し、statistics.sqlite3 のページ単位
  読書イベント (読書時間・読んだページ・最終読書日時) を
  公式と同じカーソル方式で同期する。KOReaderの「履歴」
  (最近開いた本の一覧の並び) 自体はサーバーに送る経路が
  無いため同期されない。
- ライブラリの重複整理: pullBooks で取得したライブラリ行を
  meta_hash (タイトル+著者+識別子) とタイトル/著者/形式で
  グループ化し、重複を検出する。削除する場合は公式
  librarywidget の「ライブラリから削除 (ファイルは保持)」と
  同じ手順 (deleteCloudFiles でクラウドファイル削除 →
  deleted_at の墓標を pushBook) を候補ごとに実行する。
  端末のファイルは消さない。削除前に、進んだ進捗と読書状態を
  残す1冊へ引き継ぐ。ハイライト/メモは引き継がない
  (サーバー側に消した書籍のhashで残る)。
- ライブラリから取り込む: 公式 library.syncbooks の pullBooks で
  Readestクラウドライブラリの書籍一覧 (進捗・読書状態を含む) を
  取得し、ローカル書籍と hash で照合する。ローカルにある本は
  進捗 (configs)・読書状態・最終読書日時を反映し、読書統計は
  全件Pullして statistics.sqlite3 へ取り込む (ローカルに無い本の
  統計も保持され、後でダウンロード/開いたときに totals に出る)。
  ローカルに無い本は、確認のうえ公式 downloadBook で
  ダウンロードしてから同じ反映を行うこともできる。

- 読書位置の控え: 連載Web小説のEPUBを再生成して同じパスへ
  上書きすると hash が変わり、位置が初期化されることがある。
  題名＋著者 (+シリーズ巻数) をキーに最も進んだ位置を端末内へ
  控え、開いたときに大幅に後退していたら復元する
  (同じパスなら自動、違うパスなら確認ダイアログ)。
  復元は xpointer 優先。章追加で xpointer が無効/ずれた場合は
  控えの章タイトルで目次を検索し、章内相対位置へ戻す。
  それも無理なら絶対ページ数へ戻す。判定理由は診断に残す。
EPUBの異常な更新日時の検出・修正は、単体プラグイン
fixepubdates.koplugin へ分離した (本プラグインには含まれない)。

公式プラグインが無い・古くて内部モジュールが使えない場合は
エラーを表示して何もしない。

ライセンス: Readest は AGPL-3.0。本プラグインは公式コードを
複製せず、インストール済み公式モジュールを呼び出すだけだが、
互換性のため AGPL-3.0 で配布する。

@module koplugin.ReadestBulkSync
--]]--

local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Event = require("ui/event")
local ok_luasettings, LuaSettings = pcall(require, "luasettings")
if not ok_luasettings then LuaSettings = nil end
local DocSettings = require("docsettings")
local InfoMessage = require("ui/widget/infomessage")
local ok_input, InputContainer = pcall(require, "ui/widget/container/inputcontainer")
if not ok_input then InputContainer = nil end
local NetworkMgr = require("ui/network/manager")
local ok_progressbar, ProgressbarDialog = pcall(require, "ui/widget/progressbardialog")
if not ok_progressbar then ProgressbarDialog = nil end
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")

local ReadestBulkSync = WidgetContainer:extend{
    name = "readestbulksync",
    is_doc_only = false, -- ファイルブラウザでも読書中でも使える
}

do
    local function insert_into_tools(order)
        if type(order) ~= "table" or type(order.tools) ~= "table" then return end
        for _, key in ipairs(order.tools) do
            if key == "readest_bulk_sync" then return end
        end
        table.insert(order.tools, "readest_bulk_sync")
    end
    local ok_r, reader_order = pcall(require, "ui/elements/reader_menu_order")
    if ok_r then insert_into_tools(reader_order) end
    local ok_f, fm_order = pcall(require, "ui/elements/filemanager_menu_order")
    if ok_f then insert_into_tools(fm_order) end
end

function ReadestBulkSync:init()
    self.ui.menu:registerToMainMenu(self)
end

function ReadestBulkSync:addToMainMenu(menu_items)
    menu_items.readest_bulk_sync = {
        text = "Readest進捗・履歴を一括同期",
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = "両方向（進んでいる方を優先）",
                callback = function() self:confirmAndRun("both") end,
            },
            {
                text = "Push（この端末 → Readest）",
                callback = function() self:confirmAndRun("push") end,
            },
            {
                text = "Pull（Readest → この端末）",
                callback = function() self:confirmAndRun("pull") end,
            },
            {
                text = "全書籍を強制同期（絞り込みなし・両方向）",
                callback = function() self:confirmAndRun("both", true) end,
            },
            {
                text = "前回同期時刻をリセット（次回は全書籍）",
                callback = function() self:confirmResetLastBulkSync() end,
            },
            {
                text = "Readestライブラリの重複を整理",
                sub_item_table = {
                    {
                        text = "重複を検出のみ（削除しない）",
                        callback = function() self:confirmDedupe(false) end,
                    },
                    {
                        text = "重複を検出して削除する",
                        callback = function() self:confirmDedupe(true) end,
                    },
                },
            },
            {
                text = "題名＋著者で読書位置を守る",
                sub_item_table = {
                    {
                        text = "位置の控えを一括保存",
                        callback = function() self:confirmBackupPositions() end,
                    },
                    {
                        text = "開いている本の位置を控えから復元",
                        callback = function() self:checkRestoreOnOpen(true) end,
                    },
                    {
                        text = "全書籍の位置を控えから復元（閉じている本）",
                        callback = function() self:confirmRestorePositions() end,
                    },
                    {
                        text = "位置復元の診断を表示",
                        callback = function() self:showPositionDiagnostic() end,
                    },
                },
            },
            {
                text = "Readestライブラリから履歴を取り込む",
                sub_item_table = {
                    {
                        text = "履歴だけ取り込む（ダウンロードしない）",
                        callback = function() self:confirmLibraryImport(false) end,
                    },
                    {
                        text = "未ダウンロードの本もダウンロードして取り込む",
                        callback = function() self:confirmLibraryImport(true) end,
                    },
                },
            },
        },
    }
end

local function showInfo(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

local function is_file(path)
    return path and lfs.attributes(path, "mode") == "file"
end

local function is_dir(path)
    return path and lfs.attributes(path, "mode") == "directory"
end

local function canonical(path)
    if not path then return nil end
    local real = ffiutil.realpath and ffiutil.realpath(path)
    return real or path
end

----------------------------------------------------------------------
-- 公式プラグインの読み込み
----------------------------------------------------------------------

-- 戻り値: SyncAuth, SyncConfig, readest_path, SyncStats(nil可)
-- 失敗時は nil, 理由
function ReadestBulkSync:loadOfficial()
    if self._official then
        return self._official.auth, self._official.config,
            self._official.path, self._official.stats
    end
    local parent = self.path and self.path:match("^(.*)/[^/]+$")
    local readest_path = parent and (parent .. "/readest.koplugin")
    if not readest_path
            or not is_file(readest_path .. "/readest_syncauth.lua")
            or not is_file(readest_path .. "/readest_syncconfig.lua")
            or not is_file(readest_path .. "/readest-sync-api.json") then
        return nil, "Readest公式プラグイン (readest.koplugin) が"
            .. "同じ plugins フォルダに見つかりません。"
    end
    if not package.path:find(readest_path, 1, true) then
        package.path = package.path .. ";" .. readest_path .. "/?.lua"
    end
    local ok_auth, SyncAuth = pcall(require, "readest_syncauth")
    local ok_config, SyncConfig = pcall(require, "readest_syncconfig")
    if not ok_auth or not ok_config
            or type(SyncAuth) ~= "table"
            or type(SyncAuth.getAuthenticatedClient) ~= "function"
            or type(SyncConfig) ~= "table"
            or type(SyncConfig.computeMetadataHashInfo) ~= "function" then
        logger.warn("ReadestBulkSync: official modules unavailable", SyncAuth, SyncConfig)
        return nil, "Readest公式プラグインの内部モジュールを読み込めませんでした。\n"
            .. "公式プラグインを最新版に更新してから再試行してください。"
    end
    -- 履歴 (読書統計) 同期モジュールは新しい公式プラグインにだけある。
    -- 無くても進捗同期は続行し、履歴は未同期として報告する。
    local SyncStats
    if is_file(readest_path .. "/readest_syncstats.lua") then
        local ok_stats, mod = pcall(require, "readest_syncstats")
        if ok_stats and type(mod) == "table"
                and type(mod.collectSince) == "function"
                and type(mod.applyRemote) == "function" then
            SyncStats = mod
        else
            logger.warn("ReadestBulkSync: syncstats unavailable", mod)
        end
    end
    self._official = {
        auth = SyncAuth, config = SyncConfig,
        path = readest_path, stats = SyncStats,
    }
    return SyncAuth, SyncConfig, readest_path, SyncStats
end

function ReadestBulkSync:getSettings()
    local settings = G_reader_settings:readSetting("readest_sync")
    if type(settings) == "table" then return settings end
    return nil
end

----------------------------------------------------------------------
-- 一括同期の対象絞り込み (前回成功以降に開いた本だけ)
--
-- 前回の一括同期が最後まで成功した実行の「開始時刻」を、
-- この端末の G_reader_settings にだけ保存する。次回は、
-- KOReaderの履歴 (ReadHistory.hist の time = 最後に開いた/
-- 閉じた時刻) がその時刻以降の本だけを対象にする。
--
-- 前回時刻は端末ごとに持つ (他端末へは引き継がない):
-- 共有すると、別端末で開いたのにまだPushしていない本が、
-- 他端末の同期時刻より前に開いたという理由で対象から外れ、
-- 取りこぼすため。各端末は自分の前回成功時刻より後に
-- 開いた本を対象にし、記録が無い初回は全書籍が対象になる。
-- 設定ファイルごと別端末へ復元された場合に備え、記録には
-- 端末識別のハッシュを付け、識別が合わない記録は無効として
-- 初回扱い (全書籍対象) にする。Readest経由でも同期しない。
--
-- - 履歴に無く最終オープン日時が分からない本は、取りこぼし
--   防止のため対象に含める (安全側)。
-- - 現在開いている本は常に対象に含める。
-- - 失敗・中断・一部失敗の場合は時刻を更新しないため、
--   次回も同じ範囲が対象になり、取りこぼさない。
-- - 履歴 (読書統計) は書籍で絞らず、従来どおり公式の
--   カーソル方式で差分だけを同期する。
-- - 「前回同期時刻をリセット」で記録を消せば、次回は
--   全書籍が対象になる (取りこぼし回復用)。
----------------------------------------------------------------------

local LAST_SUCCESS_KEY = "readestbulksync_last_success"

-- この端末を識別する文字列のハッシュ (生の識別子は保存しない)。
-- 機種名・シリアル (取れる端末のみ)・ホーム/データフォルダから作る。
local function device_fingerprint()
    local parts = {}
    local ok_device, Device = pcall(require, "device")
    if ok_device and type(Device) == "table" then
        if type(Device.model) == "string" then
            table.insert(parts, Device.model)
        end
        if type(Device.serial) == "string" and Device.serial ~= "" then
            table.insert(parts, Device.serial)
        end
    end
    local ok_home, home_dir = pcall(function()
        return G_reader_settings:readSetting("home_dir")
    end)
    if ok_home and type(home_dir) == "string" then
        table.insert(parts, home_dir)
    end
    local ok_data, data_dir = pcall(function()
        return DataStorage:getDataDir()
    end)
    if ok_data and type(data_dir) == "string" then
        table.insert(parts, data_dir)
    end
    local text = table.concat(parts, "|")
    local hash = 5381
    for i = 1, #text do
        hash = (hash * 33 + text:byte(i)) % 4294967296
    end
    return string.format("%08x", hash)
end

function ReadestBulkSync:lastBulkSyncAt()
    local ok, value = pcall(function()
        return G_reader_settings:readSetting(LAST_SUCCESS_KEY)
    end)
    if ok and type(value) == "table"
            and type(value.at) == "number" and value.at > 0
            and value.device == device_fingerprint() then
        return value.at
    end
    -- 記録なし、または別端末の記録 (設定復元時) は初回扱い
    return nil
end

function ReadestBulkSync:saveLastBulkSyncAt(timestamp)
    local ok, err = pcall(function()
        G_reader_settings:saveSetting(LAST_SUCCESS_KEY, {
            at = timestamp,
            device = device_fingerprint(),
        })
        if G_reader_settings.flush then
            G_reader_settings:flush()
        end
    end)
    if not ok then
        logger.warn("ReadestBulkSync: save last success failed", err)
    end
    return ok
end

function ReadestBulkSync:confirmResetLastBulkSync()
    if self._running then
        showInfo("一括同期を実行中です。終わるまでお待ちください。", 3)
        return
    end
    local last_success = self:lastBulkSyncAt()
    if not last_success then
        showInfo("この端末には前回同期時刻の記録がありません。\n"
            .. "次回の一括同期は全書籍が対象です。", 5)
        return
    end
    UIManager:show(ConfirmBox:new{
        text = string.format(
            "この端末の前回同期時刻（%s）の記録を消しますか？\n\n"
            .. "次回の一括同期は全書籍が対象になります。\n"
            .. "他の端末の記録には影響しません。",
            os.date("%Y-%m-%d %H:%M", last_success)),
        ok_text = "リセットする",
        ok_callback = function()
            local ok, err = pcall(function()
                if G_reader_settings.delSetting then
                    G_reader_settings:delSetting(LAST_SUCCESS_KEY)
                else
                    G_reader_settings:saveSetting(LAST_SUCCESS_KEY, nil)
                end
                if G_reader_settings.flush then
                    G_reader_settings:flush()
                end
            end)
            if ok then
                showInfo("前回同期時刻をリセットしました。\n"
                    .. "次回の一括同期は全書籍が対象です。", 5)
            else
                logger.warn("ReadestBulkSync: reset last success failed", err)
                showInfo("リセットできませんでした。\n" .. tostring(err), 6)
            end
        end,
    })
end

-- 一括同期が通信無応答で永久ロックにならないための判定。
-- run() が実行中セッションを持ち、ウォッチドッグが中断したら
-- 以後の非同期コールバックは処理を続けない。
function ReadestBulkSync:_bulkAborted()
    return self._active_bulk_sync
        and self._active_bulk_sync.aborted or false
end

-- 公式設定から認証済みクライアントを得る。失敗時は nil, 理由
function ReadestBulkSync:getClient()
    local SyncAuth, _SyncConfig, readest_path_or_err = self:loadOfficial()
    if not SyncAuth then return nil, readest_path_or_err end
    local settings = G_reader_settings:readSetting("readest_sync")
    if type(settings) ~= "table" or settings.auth_required
            or not settings.user_id
            or (not settings.access_token and not settings.refresh_token) then
        return nil, "Readestにログインしていません。\n"
            .. "先にツール → Readest からログインしてください。"
    end
    local client = SyncAuth:getAuthenticatedClient(settings, readest_path_or_err)
    if not client then
        return nil, "Readestの認証クライアントを作成できませんでした。"
    end
    return client
end

-- ライブラリ取り込み用の公式モジュール (library.syncbooks /
-- library.librarystore / library.readingstatus) を読み込む。
-- 古い公式プラグインには無い場合があるため、機能検出して
-- 無ければ理由を返し、何もしない。
-- 戻り値: { syncbooks, store_class, readingstatus(nil可),
--           SyncAuth, SyncConfig, path, settings } / nil, 理由
function ReadestBulkSync:loadLibraryOfficial()
    local SyncAuth, SyncConfig, readest_path = self:loadOfficial()
    if not SyncAuth then return nil, SyncConfig end
    local settings = self:getSettings()
    if type(settings) ~= "table" or settings.auth_required
            or not settings.user_id
            or (not settings.access_token and not settings.refresh_token) then
        return nil, "Readestにログインしていません。\n"
            .. "先にツール → Readest からログインしてください。"
    end
    if not is_file(readest_path .. "/library/syncbooks.lua")
            or not is_file(readest_path .. "/library/librarystore.lua") then
        return nil, "お使いのReadest公式プラグインにはライブラリ機能がありません。\n"
            .. "公式プラグインを最新版に更新してから再試行してください。"
    end
    local ok_books, syncbooks = pcall(require, "library.syncbooks")
    local ok_store, LibraryStore = pcall(require, "library.librarystore")
    if not ok_books or type(syncbooks) ~= "table"
            or type(syncbooks.pullBooks) ~= "function"
            or type(syncbooks.downloadBook) ~= "function"
            or not ok_store or type(LibraryStore) ~= "table"
            or type(LibraryStore.new) ~= "function" then
        logger.warn("ReadestBulkSync: library modules unavailable", syncbooks, LibraryStore)
        return nil, "Readest公式プラグインのライブラリ機能を読み込めませんでした。\n"
            .. "公式プラグインを最新版に更新してから再試行してください。"
    end
    local readingstatus
    if is_file(readest_path .. "/library/readingstatus.lua") then
        local ok_rs, mod = pcall(require, "library.readingstatus")
        if ok_rs and type(mod) == "table"
                and type(mod.reconcile) == "function"
                and type(mod.parse_modified_ms) == "function" then
            readingstatus = mod
        end
    end
    return {
        syncbooks = syncbooks,
        store_class = LibraryStore,
        readingstatus = readingstatus,
        auth = SyncAuth,
        config = SyncConfig,
        path = readest_path,
        settings = settings,
    }
end

-- 公式ライブラリの書籍インデックス (readest_library.sqlite3) を開く。
-- 公式ライブラリ画面が開いていればその接続を共有し (閉じない)、
-- そうでなければ自分で開いて、終わったら閉じる。
-- 戻り値: store, own_store(boolean) / nil, 理由
function ReadestBulkSync:openLibraryStore(lib)
    local ok_widget, LibraryWidget = pcall(require, "library.librarywidget")
    if ok_widget and type(LibraryWidget) == "table"
            and LibraryWidget._store
            and LibraryWidget._current_user == lib.settings.user_id
            and LibraryWidget._store.db then
        return LibraryWidget._store, false
    end
    local ok, store = pcall(function()
        return lib.store_class.new({
            user_id = lib.settings.user_id,
            db_path = DataStorage:getSettingsDir() .. "/readest_library.sqlite3",
        })
    end)
    if not ok or not store or not store.db
            or type(store.listBooks) ~= "function" then
        logger.warn("ReadestBulkSync: library store unavailable", store)
        return nil, "Readestライブラリの索引を開けませんでした。"
    end
    return store, true
end

----------------------------------------------------------------------
-- 対象書籍の収集 (履歴 + docsettings + ホーム配下の .sdr + 現在の本)
----------------------------------------------------------------------

local function doc_path_from_sidecar(sidecar_file)
    local ok, settings = pcall(DocSettings.openSettingsFile, sidecar_file)
    if ok and settings and settings.data and type(settings.data.doc_path) == "string" then
        return settings.data.doc_path
    end
    return nil
end

local function is_metadata_file(name)
    return name:match("^metadata%..+%.lua$") ~= nil
end

local MAX_ENTRIES = 30000
local MAX_DEPTH = 10

local function scan_dir(root, only_sdr_dirs, add, state)
    if not is_dir(root) then return end
    local stack = { { path = root, depth = 0 } }
    while #stack > 0 do
        local item = table.remove(stack)
        local dir, depth = item.path, item.depth
        local ok, iter, dir_obj = pcall(lfs.dir, dir)
        if ok then
            for entry in iter, dir_obj do
                if entry ~= "." and entry ~= ".." then
                    state.count = state.count + 1
                    if state.count > MAX_ENTRIES then
                        state.truncated = true
                        return
                    end
                    local full = dir .. "/" .. entry
                    local mode = lfs.attributes(full, "mode")
                    if mode == "directory" then
                        if entry:match("%.sdr$") then
                            local ok2, iter2, dir_obj2 = pcall(lfs.dir, full)
                            if ok2 then
                                for name in iter2, dir_obj2 do
                                    if is_metadata_file(name) then
                                        local doc_path = doc_path_from_sidecar(full .. "/" .. name)
                                        if doc_path then add(doc_path) end
                                    end
                                end
                            end
                        elseif depth < MAX_DEPTH and entry:sub(1, 1) ~= "." then
                            table.insert(stack, { path = full, depth = depth + 1 })
                        end
                    elseif mode == "file" and not only_sdr_dirs and is_metadata_file(entry) then
                        local doc_path = doc_path_from_sidecar(full)
                        if doc_path then add(doc_path) end
                    end
                end
            end
        end
    end
end

-- 履歴 (ReadHistory.hist) から「ファイル → 最後に開いた時刻」の
-- 対応表を作る。hist の各項目は { file = ..., time = ... } で、
-- time は本を開いたときと閉じたときに更新される。
function ReadestBulkSync:historyLastOpenMap()
    local map = {}
    local ok_hist, ReadHistory = pcall(require, "readhistory")
    if ok_hist and ReadHistory and type(ReadHistory.hist) == "table" then
        for _, item in ipairs(ReadHistory.hist) do
            if type(item) == "table"
                    and type(item.file) == "string"
                    and type(item.time) == "number" and item.time > 0 then
                local key = canonical(item.file)
                if not map[key] or item.time > map[key] then
                    map[key] = item.time
                end
            end
        end
    end
    return map
end

function ReadestBulkSync:collectTargets()
    local seen, candidates = {}, {}
    local state = { count = 0, truncated = false }
    local function add(path)
        if type(path) ~= "string" or path == "" then return end
        local key = canonical(path)
        if not seen[key] then
            seen[key] = true
            table.insert(candidates, path)
        end
    end

    local ok_hist, ReadHistory = pcall(require, "readhistory")
    if ok_hist and ReadHistory and type(ReadHistory.hist) == "table" then
        for _, item in ipairs(ReadHistory.hist) do
            if type(item) == "table" then add(item.file) end
        end
    end
    scan_dir(DataStorage:getDocSettingsDir(), false, add, state)
    scan_dir(DataStorage:getDocSettingsHashDir(), false, add, state)
    local home_dir = G_reader_settings:readSetting("home_dir")
    if home_dir and is_dir(home_dir) then
        scan_dir(home_dir, true, add, state)
    end
    local current_file = self.ui.document and self.ui.document.file
    if current_file then add(current_file) end

    local targets, missing, no_sidecar = {}, 0, 0
    for _, path in ipairs(candidates) do
        if not is_file(path) then
            missing = missing + 1
        elseif not DocSettings:hasSidecarFile(path) then
            no_sidecar = no_sidecar + 1
        else
            table.insert(targets, path)
        end
    end
    table.sort(targets)
    return targets, missing, no_sidecar, state.truncated
end

----------------------------------------------------------------------
-- 書籍ごとの情報 (サイドカーから)
----------------------------------------------------------------------

-- 戻り値: info テーブル / nil, 理由
function ReadestBulkSync:bookInfo(file, SyncConfig)
    local current_file = self.ui.document and self.ui.document.file
    local is_current = current_file and canonical(file) == canonical(current_file)
    local doc_settings
    if is_current then
        doc_settings = self.ui.doc_settings
    else
        local ok, ds = pcall(function() return DocSettings:open(file) end)
        if not ok or not ds then return nil, "設定ファイルを開けません" end
        doc_settings = ds
    end
    local data = doc_settings.data or {}

    local book_hash = data.partial_md5_checksum
    if not book_hash then
        local ok, md5 = pcall(util.partialMD5, file)
        if ok and md5 then
            book_hash = md5
            data.partial_md5_checksum = md5
        end
    end
    if not book_hash then return nil, "書籍を識別できません" end

    local sync_state = data.readest_sync or {}
    local meta_hash = sync_state.meta_hash_v1
    if not meta_hash then
        local ok, info = pcall(function()
            return SyncConfig:computeMetadataHashInfo(data.doc_props, data.doc_path or file)
        end)
        if ok and info and info.meta_hash then
            meta_hash = info.meta_hash
            sync_state.meta_hash_v1 = meta_hash
            data.readest_sync = sync_state
        end
    end
    if not meta_hash then return nil, "書籍を識別できません" end

    local page, percent, xpointer
    if is_current then
        page = self.ui:getCurrentPage()
        local total = self.ui.document:getPageCount()
        percent = (total and total > 0 and page) and (page / total) or data.percent_finished
        if self.ui.rolling then
            local ok, xp = pcall(function() return self.ui.rolling:getLastProgress() end)
            if ok then xpointer = xp end
        end
        xpointer = xpointer or data.last_xpointer
    else
        page = data.last_page
        percent = data.percent_finished
        xpointer = data.last_xpointer
    end
    if not page and not xpointer then
        return nil, "読書位置がありません"
    end

    local title = data.doc_props and data.doc_props.title
    if type(title) ~= "string" or title == "" then
        title = file:match("([^/]+)$") or file
    end
    return {
        file = file,
        title = title,
        doc_settings = doc_settings,
        is_current = is_current and true or false,
        book_hash = book_hash,
        meta_hash = meta_hash,
        page = page,
        percent = percent,
        xpointer = xpointer,
        sync_state = sync_state,
    }
end

local function saveSyncState(info)
    local ok, err = pcall(function()
        info.doc_settings:saveSetting("readest_sync", info.sync_state)
        info.doc_settings:flush()
    end)
    if not ok then logger.warn("ReadestBulkSync: save sync state failed", info.file, err) end
end

-- 公式 SyncConfig:getCurrentBookConfig と同じ形の config を作る。
-- 開いていない本は総ページ数が分からないため、percent から逆算する
-- (reflowable 形式では xpointer が正確な位置を担う)。
local function buildConfig(info)
    local page = info.page or 1
    local total = page
    if info.percent and info.percent > 0 and page > 0 then
        total = math.max(page, math.floor(page / info.percent + 0.5))
    end
    local now = os.time() * 1000
    local clock = info.sync_state.config_clock
    if type(clock) ~= "number" or clock < now or clock >= now + 1000 then
        clock = now - 1
    end
    return {
        bookHash = info.book_hash,
        metaHash = info.meta_hash,
        progress = { page, total },
        xpointer = info.xpointer or "",
        updatedAt = clock + 1,
    }
end

local function remotePercent(config)
    local progress = config and config.progress
    local page, total
    if type(progress) == "table" then
        page, total = tonumber(progress[1]), tonumber(progress[2])
    elseif type(progress) == "string" then
        local p, t = progress:match("^%[%s*(%d+)%s*,%s*(%d+)%s*%]$")
        page, total = tonumber(p), tonumber(t)
    end
    if page and total and total > 0 then
        return page / total, page, total
    end
    return nil
end



----------------------------------------------------------------------
-- 同期中の入力ロック
--
-- ProgressbarDialog はモーダルではなく入力ハンドラも持たないため、
-- そのままではタップが下の画面 (読書画面/ファイルブラウザ) に
-- 届いて操作できてしまう。InfoMessage も既定ではタップで消える。
-- 対策として:
--  1. 進捗ダイアログ自体を modal = true にする (UIManager は
--     モーダルより下のウィジェットへイベントを渡さない)。
--     InfoMessage は dismissable = false でタップ/キーで消えなくする。
--  2. 実行全体を通して、透明な全画面 InputShield (modal = true) を
--     表示し、ジェスチャとキー入力を吸収する。フェーズの切り替えで
--     ダイアログが一瞬無い間も操作を受け付けない。
-- 解除は完了・エラーいずれの経路でも finish() で必ず行う。
----------------------------------------------------------------------

local InputShield
if InputContainer then
    InputShield = InputContainer:extend{
        modal = true,
    }
    function InputShield:handleEvent(event)
        -- ユーザー入力だけを吸収する。Show/CloseWidget 等の
        -- ライフサイクルイベントは通常どおり処理させる。
        if event and (event.handler == "Gesture"
                or event.handler == "KeyPress") then
            return true
        end
        return InputContainer.handleEvent(self, event)
    end
end

function ReadestBulkSync:showInputShield()
    if self._input_shield or not InputShield then return end
    local ok, shield = pcall(function() return InputShield:new{} end)
    if ok and shield then
        self._input_shield = shield
        UIManager:show(shield)
    else
        logger.warn("ReadestBulkSync: input shield unavailable", shield)
    end
end

function ReadestBulkSync:hideInputShield()
    if self._input_shield then
        local shield = self._input_shield
        self._input_shield = nil
        pcall(function() UIManager:close(shield) end)
    end
end

----------------------------------------------------------------------
-- 進捗表示
--
-- ProgressbarDialog があればバー＋パーセント表示、無ければ
-- InfoMessage で「何冊中何冊・何%・書籍名」を表示する。
-- どちらもモーダルで、タップ/キーで消えず、timeout も付けない
-- (InfoMessage の timeout は nil なら自動で消えない)。
--
-- ポップアップが途中で消えて見えないための作り:
--  - 1回の実行では同じ ProgressReporter を使い回し、フェーズ
--    切り替え (準備 → Pull → Push → 履歴) では setPhase で
--    中身だけを替える。フェーズごとに閉じて開き直さない。
--  - ダイアログを作り替える必要がある場合 (バー⇔メッセージ、
--    総数・タイトルの変更) は、新しい方を先に表示してから
--    古い方を閉じる。表示が無い瞬間を作らない。
--  - 総数が後から分かる場合 (履歴Push) は setTotal で替える。
--    以前は total を直接代入していたため、最初に出した
--    InfoMessage が残ったままバーへ切り替わらなかった。
-- 処理は1冊 (または1チャンク) ごとに UIManager:nextTick で
-- 区切るので、表示が更新され画面が固まらない。
-- last_activity はウォッチドッグ (通信無応答の中断判定) 用。
----------------------------------------------------------------------

local ProgressReporter = {}
ProgressReporter.__index = ProgressReporter

-- total が nil の場合は件数だけを表示する (履歴Pullなど総数不明時)
function ProgressReporter:new(title, total, unit)
    local self = setmetatable({
        title = title, total = total, unit = unit or "冊",
        done = 0, label = nil, dialog = nil, last_shown = 0,
        last_activity = os.time(), closed = false,
    }, ProgressReporter)
    self:render(true)
    return self
end

function ProgressReporter:percent()
    if not self.total or self.total <= 0 then return nil end
    return math.floor(self.done * 100 / self.total + 0.5)
end

function ProgressReporter:text()
    local lines = { self.title }
    if self.total then
        local percent = self:percent() or 0
        local filled = math.floor(percent / 10 + 0.5)
        lines[#lines + 1] = string.rep("■", filled)
            .. string.rep("□", 10 - filled)
        lines[#lines + 1] = string.format("%d / %d %s（%d%%）",
            self.done, self.total, self.unit, percent)
    else
        lines[#lines + 1] = string.format("%d %s 処理済み", self.done, self.unit)
    end
    if self.label and self.label ~= "" then
        lines[#lines + 1] = self.label
    end
    lines[#lines + 1] = "終わるまでお待ちください"
    return table.concat(lines, "\n")
end

function ProgressReporter:_closeDialog(dialog, is_progressbar)
    if not dialog then return end
    if is_progressbar and dialog.close then
        pcall(function() dialog:close() end)
    else
        pcall(function() UIManager:close(dialog) end)
    end
end

function ProgressReporter:render(force)
    if self.closed then return end
    local now = os.time()
    local want_bar = ProgressbarDialog and self.total and self.total > 0
    if want_bar and self.dialog and self.is_progressbar
            and self.dialog_title == self.title
            and self.dialog_total == self.total
            and self.dialog_unit == self.unit then
        -- 同じバーを使い回す (閉じ直さない)
        pcall(function() self.dialog:reportProgress(self.done) end)
        self.last_shown = now
        return
    end
    if not want_bar and not force and self.dialog
            and not self.is_progressbar
            and now == self.last_shown
            and self.done ~= self.total then
        -- e-ink の再描画を抑えるため、メッセージ方式は1秒に1回まで。
        -- ただし最初と最後 (done == total) は必ず表示する。
        return
    end
    self.last_shown = now
    local old_dialog, old_is_bar = self.dialog, self.is_progressbar
    if want_bar then
        local ok, dialog = pcall(function()
            return ProgressbarDialog:new{
                title = self.title,
                subtitle = string.format("全 %d %s・終わるまでお待ちください",
                    self.total, self.unit),
                progress_max = self.total,
                refresh_time_seconds = 1,
                modal = true, -- タップを下の画面へ通さない
            }
        end)
        if ok and dialog then
            self.dialog = dialog
            self.is_progressbar = true
            self.dialog_title = self.title
            self.dialog_total = self.total
            self.dialog_unit = self.unit
            dialog:show()
            -- 新しい表示が出てから古い方を閉じる (空白の瞬間を作らない)
            self:_closeDialog(old_dialog, old_is_bar)
            pcall(function() dialog:reportProgress(self.done) end)
            return
        end
        -- バーが作れない場合はメッセージ方式へ落とす
    end
    local dialog = InfoMessage:new{
        text = self:text(),
        timeout = nil, -- 自動で消えない
        dismissable = false, -- タップ/キーで消えない
        modal = true,
    }
    self.dialog = dialog
    self.is_progressbar = false
    self.dialog_title = nil
    self.dialog_total = nil
    self.dialog_unit = nil
    UIManager:show(dialog)
    self:_closeDialog(old_dialog, old_is_bar)
end

-- フェーズ切り替え。ダイアログは閉じずに中身だけ替える。
function ProgressReporter:setPhase(title, total, unit)
    self.title = title
    self.total = total
    self.unit = unit or "冊"
    self.done = 0
    self.label = nil
    self.last_activity = os.time()
    self:render(true)
end

-- 総数が後から分かった場合に替える (履歴Pushなど)
function ProgressReporter:setTotal(total)
    self.last_activity = os.time()
    if total ~= self.total then
        self.total = total
        self:render(true)
    end
end

-- done 件まで終わったことと、次に処理する対象の名前を伝える
function ProgressReporter:update(done, label)
    self.last_activity = os.time()
    if done == self.done and label == self.label then return end
    self.done = done
    self.label = label
    self:render(false)
end

function ProgressReporter:close()
    self.closed = true
    if self.dialog then
        self:_closeDialog(self.dialog, self.is_progressbar)
        self.dialog = nil
        self.is_progressbar = false
    end
end

----------------------------------------------------------------------
-- 題名＋著者で読書位置を守る (位置消失の回避策)
--
-- 位置が消える経路:
--  連載Web小説のEPUBを定期的に再生成して同じパスへ上書きすると、
--  中身 (partial_md5 = hash) が変わる。KOReaderの書籍設定
--  (docsettings) はファイルパス/hashに紐づくため、hashが変わると
--  別書籍扱いになり、新しいサイドカーで最初からになることがある。
--  Readest公式プラグインも hash で識別するため、新しいhashの
--  レコードには進捗が無く、Pullで空/古い進捗が来ることもある。
--
-- 回避策:
--  題名＋著者 (+シリーズ巻数) をキーに、読書位置の控えを
--  端末内の設定ファイルへ保存する。控えは「最も進んだ位置」を
--  保持し、後退した位置では上書きしない。
--  本を開いたとき、控えより大幅に後退していたら復元する。
--  同じファイルパス＋同じ題名著者 (EPUB更新の本命ケース) なら
--  自動復元し、パスが違う場合は確認ダイアログを出す。
--  復元は xpointer 優先 (話数が増えても章構成が同じなら有効)。
--  xpointer が新ファイルで無効なら、進捗率ではなく絶対ページ数へ
--  フォールバックする (総ページ数が増えるため進捗率換算は
--  読み過ぎ方向にずれる)。
----------------------------------------------------------------------

local POSITION_BACKUP_FILE = "readestbulksync_positions.lua"
local RESTORE_MIN_BACKUP_PERCENT = 0.03 -- 控えがこれ未満なら復元しない
local RESTORE_MIN_DIFF = 0.05           -- これ以上後退していたら復元対象
local CAPTURE_INTERVAL = 30             -- 読書中の控え保存の最短間隔 (秒)

local function normalize_text(value)
    if type(value) == "table" then
        local parts = {}
        for _, v in ipairs(value) do
            if type(v) == "string" and v ~= "" then
                table.insert(parts, v)
            end
        end
        value = table.concat(parts, ", ")
    end
    if type(value) ~= "string" then return "" end
    local s = value:gsub("　", " ")
    s = s:gsub("%s+", " ")
    s = s:match("^%s*(.-)%s*$") or ""
    return s:lower()
end

-- 題名＋著者 (+シリーズ巻数) のキー。巻数が取れる場合は含めるので、
-- 題名が同じ別巻は別キーになる。題名自体に巻数が入っている場合も
-- キーが分かれる。
local function position_key(title, authors, series_index)
    local t = normalize_text(title)
    if t == "" then return nil end
    local a = normalize_text(authors)
    local idx = ""
    if series_index ~= nil and tostring(series_index) ~= "" then
        idx = tostring(series_index)
    end
    return t .. "\31" .. a .. "\31" .. idx
end

-- 章タイトル比較用の正規化: 空白・記号の揺れを吸収する
local function normalize_chapter_title(value)
    local t = normalize_text(value)
    t = t:gsub("[%s%p]", "")
    return t
end

-- 章タイトルから話数らしき数字を取り出す (第123話 / 123話 / 第123章 等)
local function episode_number(title)
    if type(title) ~= "string" then return nil end
    local n = title:match("第%s*(%d+)%s*[話章回節]") or title:match("(%d+)%s*[話章回節]")
    return n and tonumber(n) or nil
end

-- 現在の目次エントリ一覧。ReaderToc:fillToc() で self.ui.toc.toc に
-- { title, page, depth, ... } が入る (公式 readertoc.lua)。
function ReadestBulkSync:tocEntries()
    local toc = self.ui and self.ui.toc
    if not toc then return nil end
    if type(toc.fillToc) == "function" then
        pcall(function() toc:fillToc() end)
    end
    if type(toc.toc) == "table" and #toc.toc > 0 then
        return toc.toc
    end
    return nil
end

-- ページ位置から章の手がかりを作る。目次が無い本では nil。
local function chapter_clue_from_toc(entries, page, total_pages)
    if type(entries) ~= "table" or type(page) ~= "number" then
        return nil
    end
    local index
    for i, entry in ipairs(entries) do
        if type(entry.page) == "number" and entry.page <= page then
            index = i
        elseif type(entry.page) == "number" and entry.page > page then
            break
        end
    end
    if not index then return nil end
    local entry = entries[index]
    local next_page
    for i = index + 1, #entries do
        if type(entries[i].page) == "number"
                and entries[i].page > entry.page then
            next_page = entries[i].page
            break
        end
    end
    local chapter_end = next_page and (next_page - 1) or total_pages
    local length
    if chapter_end and chapter_end >= entry.page then
        length = chapter_end - entry.page + 1
    end
    local pages_done = page - entry.page
    return {
        title = entry.title,
        index = index,
        depth = entry.depth,
        page_start = entry.page,
        page_end = chapter_end,
        length = length,
        pages_done = pages_done,
        percent = (length and length > 0)
            and math.min(1, pages_done / length) or nil,
        toc_count = #entries,
        episode = episode_number(entry.title),
    }
end

function ReadestBulkSync:currentChapterClue(page, total_pages)
    return chapter_clue_from_toc(self:tocEntries(), page, total_pages)
end

-- 控えの章タイトルに合う目次エントリを探す。
-- 完全一致 (正規化後) → 話数一致 (一意な場合のみ) → 部分一致 (一意のみ)。
-- 戻り値: entry, index, 一致の種類 / nil
local function find_chapter_entry(entries, chapter)
    if type(entries) ~= "table" or not chapter
            or type(chapter.title) ~= "string" then
        return nil
    end
    local target = normalize_chapter_title(chapter.title)
    if target == "" then return nil end
    for i, entry in ipairs(entries) do
        if normalize_chapter_title(entry.title) == target then
            return entry, i, "exact"
        end
    end
    local ep = chapter.episode or episode_number(chapter.title)
    if ep then
        local found, found_index, count = nil, nil, 0
        for i, entry in ipairs(entries) do
            if episode_number(entry.title) == ep then
                found, found_index, count = entry, i, count + 1
            end
        end
        if count == 1 then return found, found_index, "episode" end
    end
    local found, found_index, count = nil, nil, 0
    for i, entry in ipairs(entries) do
        local t = normalize_chapter_title(entry.title)
        if t ~= "" and (t:find(target, 1, true)
                or target:find(t, 1, true)) then
            found, found_index, count = entry, i, count + 1
        end
    end
    if count == 1 then return found, found_index, "partial" end
    return nil
end

function ReadestBulkSync:loadPositionBackups()
    if self._position_backups then return self._position_backups end
    local positions = {}
    if LuaSettings then
        local ok, settings = pcall(function()
            return LuaSettings:open(
                DataStorage:getSettingsDir() .. "/" .. POSITION_BACKUP_FILE)
        end)
        if ok and settings then
            self._position_settings = settings
            local ok_read, data = pcall(function()
                return settings:readSetting("positions")
            end)
            if ok_read and type(data) == "table" then
                positions = data
            end
        end
    end
    self._position_backups = positions
    return positions
end

function ReadestBulkSync:savePositionBackups()
    if not self._position_settings then
        self:loadPositionBackups()
    end
    if not self._position_settings then return false end
    local ok, err = pcall(function()
        self._position_settings:saveSetting(
            "positions", self._position_backups or {})
        self._position_settings:flush()
    end)
    if not ok then
        logger.warn("ReadestBulkSync: save position backups failed", err)
    end
    return ok
end

-- 控えを1件記録する。最も進んだ位置を保持し、後退では上書きしない
-- (位置が初期化された状態で閉じても控えが消えないため)。
-- 戻り値: 更新したか (boolean)
function ReadestBulkSync:capturePositionRecord(record, force)
    if not record or not record.key then return false end
    if type(record.percent) ~= "number" or record.percent <= 0 then
        return false
    end
    local positions = self:loadPositionBackups()
    local existing = positions[record.key]
    if existing and not force
            and type(existing.percent) == "number"
            and record.percent < existing.percent - 0.001 then
        return false
    end
    -- 章の手がかりが無い記録 (閉じている本の一括保存等) で、
    -- 位置がほぼ同じなら既存の章情報を失わない。
    -- 大きく進んだのに章情報が無い場合は古い章を捨てる。
    if existing and existing.chapter and not record.chapter then
        if type(existing.percent) == "number"
                and record.percent <= existing.percent + 0.01 then
            record.chapter = existing.chapter
        end
    end
    record.updated_at = os.time()
    if existing and existing.declined_hash
            and existing.hash == record.hash then
        record.declined_hash = existing.declined_hash
    end
    positions[record.key] = record
    return true
end

-- docsettings のデータから控えレコードを作る
local function record_from_data(file, data, override)
    data = data or {}
    local props = data.doc_props or {}
    local title = props.title
    if type(title) ~= "string" or title == "" then
        title = file and file:match("([^/]+)$") or nil
        if title then title = title:gsub("%.[^.]+$", "") end
    end
    local key = position_key(title, props.authors, props.series_index)
    if not key then return nil end
    override = override or {}
    return {
        key = key,
        title = title,
        authors = props.authors,
        series = props.series,
        series_index = props.series_index,
        percent = override.percent or data.percent_finished,
        page = override.page or data.last_page,
        total_pages = override.total_pages or data.doc_pages,
        xpointer = override.xpointer or data.last_xpointer,
        chapter = override.chapter,
        file = file,
        hash = data.partial_md5_checksum,
    }
end

-- 開いている本の現在位置を控える
function ReadestBulkSync:captureCurrentPosition(force)
    if not self.ui.document or not self.ui.doc_settings then
        return false
    end
    local file = self.ui.document.file
    local page = self.ui:getCurrentPage()
    local total = self.ui.document:getPageCount()
    local percent = (total and total > 0 and page)
        and (page / total) or nil
    local xpointer
    if self.ui.rolling then
        local ok, xp = pcall(function()
            return self.ui.rolling:getLastProgress()
        end)
        if ok then xpointer = xp end
    end
    local record = record_from_data(file, self.ui.doc_settings.data, {
        percent = percent,
        page = page,
        total_pages = total,
        xpointer = xpointer,
        chapter = self:currentChapterClue(page, total),
    })
    if record and not record.hash then
        local ok, md5 = pcall(util.partialMD5, file)
        if ok then record.hash = md5 end
    end
    if self:capturePositionRecord(record, force) then
        return self:savePositionBackups()
    end
    return false
end

-- 指定ファイル群 (省略時は開いたことのある全書籍) の位置を控える。
-- 戻り値: 更新件数, 対象件数
function ReadestBulkSync:backupAllPositions(files)
    if not files then
        files = self:collectTargets()
    end
    local current_file = self.ui.document and self.ui.document.file
    local updated = 0
    for _, file in ipairs(files) do
        local record
        if current_file and canonical(file) == canonical(current_file) then
            -- 開いている本は現在位置で控える (保存は後でまとめて)
            local page = self.ui:getCurrentPage()
            local total = self.ui.document:getPageCount()
            local xpointer
            if self.ui.rolling then
                local ok, xp = pcall(function()
                    return self.ui.rolling:getLastProgress()
                end)
                if ok then xpointer = xp end
            end
            record = record_from_data(
                file, self.ui.doc_settings.data, {
                    percent = (total and total > 0 and page)
                        and (page / total) or nil,
                    page = page,
                    total_pages = total,
                    xpointer = xpointer,
                    chapter = self:currentChapterClue(page, total),
                })
        else
            local ok, ds = pcall(function()
                return DocSettings:open(file)
            end)
            if ok and ds then
                record = record_from_data(file, ds.data)
            end
        end
        if record and self:capturePositionRecord(record) then
            updated = updated + 1
        end
    end
    if updated > 0 then self:savePositionBackups() end
    return updated, #files
end

-- 開いている本に対応する控えと現在位置を返す
function ReadestBulkSync:currentPositionBackup()
    if not self.ui.document or not self.ui.doc_settings then
        return nil
    end
    local file = self.ui.document.file
    local props = self.ui.doc_props
        or (self.ui.doc_settings.data
            and self.ui.doc_settings.data.doc_props) or {}
    local key = position_key(
        props.title, props.authors, props.series_index)
    if not key then return nil end
    local backup = self:loadPositionBackups()[key]
    if not backup then return nil end
    local page = self.ui:getCurrentPage()
    local total = self.ui.document:getPageCount()
    local percent = (total and total > 0 and page)
        and (page / total) or 0
    local hash = self.ui.doc_settings.data
        and self.ui.doc_settings.data.partial_md5_checksum
    if not hash then
        local ok, md5 = pcall(util.partialMD5, file)
        if ok then hash = md5 end
    end
    return backup, {
        file = file,
        page = page,
        total_pages = total,
        percent = percent,
        hash = hash,
        chapter = self:currentChapterClue(page, total),
    }
end

-- 復元すべきか判定する。force は手動復元 (しきい値を緩める)。
-- 戻り値: 判定, 理由 (診断表示用)
-- 一部だけ初期化されるケースに備え、5%後退だけでなく
-- 「先頭付近に戻っている」「同じパスでhashが変わり2%以上後退」
-- 「章が控えより前の章に戻っている」も初期化とみなす。
local function should_restore(backup, current, force)
    if not backup or type(backup.percent) ~= "number" then
        return false, "控えに位置がありません"
    end
    if backup.percent < RESTORE_MIN_BACKUP_PERCENT and not force then
        return false, "控えの進捗が小さいため対象外"
    end
    local diff = backup.percent - (current.percent or 0)
    if force then
        if diff > 0.001 then return true, "手動復元" end
        return false, "現在位置が控えより後退していません"
    end
    if backup.declined_hash and current.hash
            and backup.declined_hash == current.hash then
        return false, "このファイルでは復元しない設定です"
    end
    if diff >= RESTORE_MIN_DIFF then
        return true, string.format("進捗が%.1f%%後退", diff * 100)
    end
    if type(current.page) == "number" and current.page <= 2
            and diff >= 0.01 then
        return true, "先頭付近に戻っています（初期化の疑い）"
    end
    local same_path = backup.file and current.file
        and canonical(backup.file) == canonical(current.file)
    local hash_changed = backup.hash and current.hash
        and backup.hash ~= current.hash
    if same_path and hash_changed and diff >= 0.02 then
        return true, "同じパスでファイルが更新され、進捗が後退"
    end
    local bc, cc = backup.chapter, current.chapter
    if bc and cc and type(bc.index) == "number"
            and type(cc.index) == "number"
            and cc.index < bc.index and diff >= 0.01 then
        return true, string.format(
            "章が後退（控え:%s / 現在:%s）",
            tostring(bc.title), tostring(cc.title))
    end
    return false, string.format(
        "後退が小さいため対象外（差%.1f%%）", diff * 100)
end

-- 控えの位置へジャンプする。
-- 1. xpointer (章タイトルと矛盾しない場合のみ。章追加で
--    DocFragment番号がずれると別章を指すことがあるため)
-- 2. 章タイトルで目次を検索し、章内相対位置へ
-- 3. 絶対ページ数 4. 進捗率
-- 戻り値: 使った方法, 診断テーブル / nil, 診断テーブル
function ReadestBulkSync:applyRestoreToCurrent(backup)
    local diag = {}
    if not self.ui.document then return nil, diag end
    local method
    local entries = self:tocEntries()
    if type(backup.xpointer) == "string" and backup.xpointer ~= ""
            and self.ui.rolling then
        -- 新ファイルで xpointer が有効か確認する
        local ok, page = pcall(function()
            return self.ui.document:getPageFromXPointer(backup.xpointer)
        end)
        if ok and type(page) == "number" and page > 1 then
            diag.xpointer_page = page
            -- xpointer の指す章が控えの章と違うなら、章追加で
            -- ずれたものとして使わない
            local shifted = false
            if backup.chapter and backup.chapter.title and entries then
                local clue = chapter_clue_from_toc(
                    entries, page, self.ui.document:getPageCount())
                if clue and clue.title
                        and normalize_chapter_title(clue.title)
                            ~= normalize_chapter_title(backup.chapter.title)
                        and not (backup.chapter.episode
                            and episode_number(clue.title)
                                == backup.chapter.episode) then
                    shifted = true
                    diag.xpointer_chapter = clue.title
                end
            end
            if shifted then
                diag.xpointer = "章がずれているため不使用"
            else
                diag.xpointer = "有効"
                local ok_goto = pcall(function()
                    self.ui:handleEvent(
                        Event:new("GotoXPointer", backup.xpointer))
                end)
                if ok_goto then method = "xpointer" end
            end
        else
            diag.xpointer = "無効（章構成の変化の疑い）"
        end
    else
        diag.xpointer = "控えなし"
    end
    if not method and backup.chapter and entries then
        local entry, index, match_kind =
            find_chapter_entry(entries, backup.chapter)
        if entry and type(entry.page) == "number" then
            diag.chapter_match = match_kind
            diag.chapter_found = entry.title
            -- 章の終わり (次の目次項目の直前) を求め、章内相対位置を適用
            local total = self.ui.document:getPageCount()
            local next_page
            for i = index + 1, #entries do
                if type(entries[i].page) == "number"
                        and entries[i].page > entry.page then
                    next_page = entries[i].page
                    break
                end
            end
            local chapter_end = next_page and (next_page - 1) or total
            local target = entry.page
            local rel = backup.chapter.percent
            if type(rel) ~= "number"
                    and type(backup.chapter.pages_done) == "number" then
                target = entry.page + backup.chapter.pages_done
            elseif type(rel) == "number" and chapter_end
                    and chapter_end >= entry.page then
                target = entry.page
                    + math.floor(rel * (chapter_end - entry.page + 1))
            end
            if chapter_end then
                target = math.min(target, chapter_end)
            end
            if total and total > 0 then
                target = math.max(1, math.min(target, total))
            end
            diag.chapter_target_page = target
            local ok_goto = pcall(function()
                self.ui:handleEvent(Event:new("GotoPage", target))
            end)
            if ok_goto then method = "chapter" end
        else
            diag.chapter_match = "目次に同じ章が見つかりません"
        end
    end
    if not method and type(backup.page) == "number" and backup.page > 1 then
        -- 話数が増えて総ページ数が変わるため、進捗率換算ではなく
        -- 絶対ページ数へ戻す (追加分は後ろに付く前提)
        local total = self.ui.document:getPageCount()
        local target = backup.page
        if total and total > 0 then
            target = math.min(target, total)
        end
        local ok_goto = pcall(function()
            self.ui:handleEvent(Event:new("GotoPage", target))
        end)
        if ok_goto then method = "page" end
    end
    if not method and type(backup.percent) == "number"
            and backup.percent > 0 then
        local ok_goto = pcall(function()
            self.ui:handleEvent(
                Event:new("GotoPercent", backup.percent * 100))
        end)
        if ok_goto then method = "percent" end
    end
    diag.method = method
    if not method then return nil, diag end

    -- 閉じる前に落ちても残るよう、サイドカーへも書き戻す
    local ds = self.ui.doc_settings
    if ds then
        pcall(function()
            if method == "xpointer" then
                ds:saveSetting("last_xpointer", backup.xpointer)
            end
            local page = self.ui:getCurrentPage()
            local total = self.ui.document:getPageCount()
            if page then ds:saveSetting("last_page", page) end
            if total and total > 0 and page then
                ds:saveSetting("percent_finished", page / total)
            elseif backup.percent then
                ds:saveSetting("percent_finished", backup.percent)
            end
            ds:flush()
        end)
    end
    return method, diag
end

-- 復元判定の診断を保存する (「なぜ一部だけ初期化されるか」の
-- 切り分け用)。直近1件だけを控えファイルに残す。
function ReadestBulkSync:savePositionDiagnostic(diag)
    self._last_position_diag = diag
    logger.info("ReadestBulkSync position check:",
        diag and diag.summary or "")
    if not self._position_settings then
        self:loadPositionBackups()
    end
    if self._position_settings then
        pcall(function()
            self._position_settings:saveSetting("last_diagnostic", diag)
            self._position_settings:flush()
        end)
    end
end

function ReadestBulkSync:showPositionDiagnostic()
    local diag = self._last_position_diag
    if not diag then
        if not self._position_settings then
            self:loadPositionBackups()
        end
        if self._position_settings then
            local ok, data = pcall(function()
                return self._position_settings:readSetting(
                    "last_diagnostic")
            end)
            if ok and type(data) == "table" then diag = data end
        end
    end
    if not diag then
        showInfo("まだ診断記録がありません。\n"
            .. "本を開くと自動で判定して記録します。", 5)
        return
    end
    showInfo(diag.summary or "診断記録が空です。")
end

local METHOD_LABEL = {
    xpointer = "正確な位置（xpointer）",
    chapter = "章タイトル＋章内位置",
    page = "絶対ページ数",
    percent = "進捗率",
}

-- 本を開いたとき / 手動で、控えから復元するか確認する。
-- 同じパス＋同じ題名著者 (EPUB更新) なら自動復元、
-- パスが違う場合は誤復元を避けるため確認ダイアログを出す。
function ReadestBulkSync:checkRestoreOnOpen(force)
    if self._running then return end
    local backup, current = self:currentPositionBackup()
    if not backup then
        self:savePositionDiagnostic({
            at = os.time(),
            summary = "位置復元の診断\n"
                .. "控え: なし（この題名＋著者の控えが未作成）\n"
                .. "判定: 復元しません。先に「位置の控えを一括保存」"
                .. "を実行するか、一度読んで閉じてください。",
        })
        if force then
            showInfo("この本の位置の控えがありません。\n"
                .. "先に「位置の控えを一括保存」を実行するか、\n"
                .. "一度読んで閉じると控えが作られます。", 5)
        end
        return
    end
    local same_path = backup.file and current.file
        and canonical(backup.file) == canonical(current.file)
    local hash_changed = backup.hash and current.hash
        and backup.hash ~= current.hash
    local function diag_summary(decision, reason, extra)
        local lines = {
            "位置復元の診断: " .. tostring(backup.title or ""),
            string.format("控え: %.1f%% / %s",
                (backup.percent or 0) * 100,
                backup.chapter and backup.chapter.title or "章情報なし"),
            string.format("現在: %.1f%% / %s",
                (current.percent or 0) * 100,
                current.chapter and current.chapter.title or "章情報なし"),
            "ファイル: " .. (same_path and "同じパス" or "違うパス")
                .. "、hash: " .. (hash_changed and "変化あり（更新された）"
                    or "変化なし"),
            "判定: " .. decision .. "（" .. tostring(reason) .. "）",
        }
        if extra then lines[#lines + 1] = extra end
        return table.concat(lines, "\n")
    end
    local restore, reason = should_restore(backup, current, force)
    if not restore then
        self:savePositionDiagnostic({
            at = os.time(),
            summary = diag_summary("復元しません", reason),
        })
        if force then
            showInfo(string.format(
                "控えの位置（%.1f%%）より現在位置（%.1f%%）が\n"
                .. "後退していないため、復元しませんでした。\n（%s）",
                (backup.percent or 0) * 100,
                (current.percent or 0) * 100, reason), 5)
        end
        return
    end

    local function do_restore()
        local method, diag = self:applyRestoreToCurrent(backup)
        local extra = string.format("xpointer: %s%s",
            tostring(diag and diag.xpointer),
            diag and diag.xpointer_chapter
                and ("（指していた章: " .. diag.xpointer_chapter .. "）")
                or "")
        if diag and diag.chapter_match then
            extra = extra .. "\n章の一致: " .. tostring(diag.chapter_match)
                .. (diag.chapter_found
                    and ("（" .. diag.chapter_found .. "）") or "")
        end
        if method then
            extra = extra .. "\n復元方法: "
                .. (METHOD_LABEL[method] or method)
            self:savePositionDiagnostic({
                at = os.time(),
                summary = diag_summary("復元しました", reason, extra),
            })
            showInfo(string.format(
                "読書位置を控えから復元しました（%.1f%%付近、%s）。",
                (backup.percent or 0) * 100,
                METHOD_LABEL[method] or method), 3)
            -- 復元後の位置を新しいhashでも控え直す
            self:captureCurrentPosition()
        else
            self:savePositionDiagnostic({
                at = os.time(),
                summary = diag_summary("復元できませんでした", reason, extra),
            })
            showInfo("控えの位置へ復元できませんでした。\n"
                .. "診断はメニューの「位置復元の診断を表示」で見られます。", 5)
        end
    end

    if same_path and not force then
        -- EPUB更新で初期化された本命ケース: 自動復元
        do_restore()
        return
    end
    UIManager:show(ConfirmBox:new{
        text = string.format(
            "「%s」の読書位置が控えより後退しています。\n\n"
            .. "控え: %.1f%%（%s）\n現在: %.1f%%\n\n"
            .. "控えの位置へ復元しますか？",
            backup.title or "",
            (backup.percent or 0) * 100,
            backup.updated_at
                and os.date("%Y-%m-%d %H:%M", backup.updated_at) or "日時不明",
            (current.percent or 0) * 100),
        ok_text = "復元する",
        ok_callback = do_restore,
        cancel_text = "復元しない",
        cancel_callback = function()
            self:savePositionDiagnostic({
                at = os.time(),
                summary = diag_summary(
                    "復元しません", "ユーザーが復元しないを選択"),
            })
            -- 同じファイルでは次回から聞かない
            if current.hash then
                backup.declined_hash = current.hash
                self:savePositionBackups()
            end
        end,
    })
end

-- 閉じている書籍のサイドカーへ控えを書き戻す (一括同期の前に
-- 呼ぶことで、新しいhashのレコードへも進んだ位置がPushされる)。
-- 戻り値: 復元件数, 対象件数
function ReadestBulkSync:restoreClosedPositions(files)
    if not files then
        files = self:collectTargets()
    end
    local current_file = self.ui.document and self.ui.document.file
    local positions = self:loadPositionBackups()
    local restored = 0
    for _, file in ipairs(files) do
        if not (current_file
                and canonical(file) == canonical(current_file)) then
            local ok, ds = pcall(function()
                return DocSettings:open(file)
            end)
            if ok and ds then
                local data = ds.data or {}
                local props = data.doc_props or {}
                local key = position_key(
                    props.title, props.authors, props.series_index)
                local backup = key and positions[key]
                local current_percent = data.percent_finished or 0
                if backup and type(backup.percent) == "number"
                        and backup.percent >= RESTORE_MIN_BACKUP_PERCENT
                        and backup.percent - current_percent
                            >= RESTORE_MIN_DIFF then
                    local ok_save = pcall(function()
                        if type(backup.xpointer) == "string"
                                and backup.xpointer ~= "" then
                            ds:saveSetting("last_xpointer", backup.xpointer)
                        end
                        if type(backup.page) == "number" then
                            ds:saveSetting("last_page", backup.page)
                        end
                        ds:saveSetting("percent_finished", backup.percent)
                        ds:flush()
                    end)
                    if ok_save then restored = restored + 1 end
                end
            end
        end
    end
    return restored, #files
end

----------------------------------------------------------------------
-- 位置の控え: イベントフック
----------------------------------------------------------------------

function ReadestBulkSync:onReaderReady()
    -- 開いた直後の位置を控える (後退していれば控えは上書きされない)
    pcall(function() self:captureCurrentPosition() end)
    UIManager:scheduleIn(0.5, function()
        local ok, err = pcall(function() self:checkRestoreOnOpen(false) end)
        if not ok then
            logger.warn("ReadestBulkSync: restore check failed", err)
        end
    end)
    return false
end

function ReadestBulkSync:onPageUpdate()
    -- 読書中も定期的に控え、EPUB更新直前の位置が残るようにする
    local now = os.time()
    if self._last_capture_at
            and now - self._last_capture_at < CAPTURE_INTERVAL then
        return false
    end
    self._last_capture_at = now
    pcall(function() self:captureCurrentPosition() end)
    return false
end

function ReadestBulkSync:onCloseDocument()
    pcall(function() self:captureCurrentPosition() end)
    return false
end

function ReadestBulkSync:onSuspend()
    pcall(function() self:captureCurrentPosition() end)
    return false
end

----------------------------------------------------------------------
-- 位置の控え: 手動メニュー (モーダル＋進捗表示)
----------------------------------------------------------------------

function ReadestBulkSync:runPositionTask(title, worker, summary_format)
    if self._running then
        showInfo("処理を実行中です。終わるまでお待ちください。", 3)
        return
    end
    local files = self:collectTargets()
    if #files == 0 then
        showInfo("対象の書籍が見つかりませんでした。", 5)
        return
    end
    self._running = true
    self:showInputShield()
    local progress = ProgressReporter:new(title, #files, "冊")
    local index = 1
    local total_done = 0
    local function finish(text)
        progress:close()
        self._running = false
        self:hideInputShield()
        showInfo(text)
    end
    local function step()
        local ok, err = pcall(function()
            if index > #files then
                finish(string.format(summary_format, total_done, #files))
                return
            end
            local file = files[index]
            progress:update(index - 1, file:match("([^/]+)$"))
            index = index + 1
            total_done = total_done + (worker(file) or 0)
            progress:update(index - 1,
                files[index] and files[index]:match("([^/]+)$"))
            UIManager:nextTick(step)
        end)
        if not ok then
            logger.warn("ReadestBulkSync: position task error", err)
            finish("処理中にエラーが発生しました。")
        end
    end
    step()
end

function ReadestBulkSync:confirmBackupPositions()
    UIManager:show(ConfirmBox:new{
        text = "開いたことのある全書籍の読書位置を、\n"
            .. "題名＋著者をキーに控えとして保存します。\n\n"
            .. "控えは最も進んだ位置を保持し、後退した位置では\n"
            .. "上書きされません。EPUBを更新して位置が初期化\n"
            .. "されても、次に開いたときに復元できます。\n"
            .. "処理中は画面を操作できません。",
        ok_text = "保存する",
        ok_callback = function()
            self:runPositionTask(
                "位置の控えを保存中…",
                function(file)
                    local updated = self:backupAllPositions({ file })
                    return updated
                end,
                "位置の控えを保存しました。\n更新: %d 冊 / 対象: %d 冊")
        end,
    })
end

function ReadestBulkSync:confirmRestorePositions()
    UIManager:show(ConfirmBox:new{
        text = "閉じている全書籍について、控えより大幅に\n"
            .. "後退している読書位置を控えから復元します。\n\n"
            .. "進んでいる書籍は上書きしません。\n"
            .. "開いている本は対象外です\n"
            .. "（「開いている本の位置を控えから復元」を使ってください）。\n"
            .. "処理中は画面を操作できません。",
        ok_text = "復元する",
        ok_callback = function()
            self:runPositionTask(
                "位置を控えから復元中…",
                function(file)
                    local restored = self:restoreClosedPositions({ file })
                    return restored
                end,
                "位置を復元しました。\n復元: %d 冊 / 対象: %d 冊")
        end,
    })
end


----------------------------------------------------------------------
-- Push (50冊ずつまとめて)
----------------------------------------------------------------------

local PUSH_CHUNK = 50

function ReadestBulkSync:pushInfos(client, infos, done, progress)
    local counts = { success = 0, failed = 0 }
    local index = 1
    local function step()
        if self:_bulkAborted() then return end
        if index > #infos then
            done(counts)
            return
        end
        if progress then
            progress:update(index - 1, infos[index] and infos[index].title)
        end
        local chunk, configs = {}, {}
        for i = index, math.min(index + PUSH_CHUNK - 1, #infos) do
            local info = infos[i]
            local config = buildConfig(info)
            info._pushed_updated_at = config.updatedAt
            table.insert(chunk, info)
            table.insert(configs, config)
        end
        index = index + #chunk
        local ok, err = pcall(function()
            client:pushChanges(
                { books = {}, notes = {}, configs = configs },
                function(success, _response, _status)
                    if self:_bulkAborted() then return end
                    if success then
                        counts.success = counts.success + #chunk
                        for _, info in ipairs(chunk) do
                            info.sync_state.config_clock = info._pushed_updated_at
                            info.sync_state.last_synced_at_config = os.time()
                            saveSyncState(info)
                        end
                    else
                        counts.failed = counts.failed + #chunk
                    end
                    if progress then progress:update(index - 1) end
                    UIManager:nextTick(step)
                end)
        end)
        if not ok then
            logger.warn("ReadestBulkSync: pushChanges error", err)
            counts.failed = counts.failed + #chunk
            if progress then progress:update(index - 1) end
            UIManager:nextTick(step)
        end
    end
    step()
end

----------------------------------------------------------------------
-- Pull (1冊ずつ、後戻り防止つき)
----------------------------------------------------------------------

-- cb(result) result: "applied" | "local_ahead" | "no_remote" |
--                    "skipped_current" | "failed"
function ReadestBulkSync:pullOne(client, info, cb)
    if info.is_current then
        -- 開いている本へは公式プラグインの Pull を使う方が安全
        cb("skipped_current")
        return
    end
    local ok, err = pcall(function()
        client:pullChanges(
            { since = 0, type = "configs", book = info.book_hash, meta_hash = info.meta_hash },
            function(success, response, _status)
                if not success then
                    cb("failed")
                    return
                end
                local data = type(response) == "table" and response.configs
                local config = data and data[1]
                if not config then
                    cb("no_remote")
                    return
                end
                local remote_percent, remote_page = remotePercent(config)
                local local_percent = info.percent or 0
                if remote_percent and remote_percent < local_percent - 0.001 then
                    cb("local_ahead")
                    return
                end
                -- 反映: xpointer / ページ / percent をサイドカーへ
                local ds = info.doc_settings
                if type(config.xpointer) == "string" and config.xpointer ~= "" then
                    ds:saveSetting("last_xpointer", config.xpointer)
                end
                if remote_page then
                    ds:saveSetting("last_page", remote_page)
                end
                if remote_percent then
                    ds:saveSetting("percent_finished", remote_percent)
                end
                if type(config.updatedAt) == "number" then
                    info.sync_state.config_clock = config.updatedAt
                end
                info.sync_state.last_synced_at_config = os.time()
                saveSyncState(info)
                cb("applied")
            end)
    end)
    if not ok then
        logger.warn("ReadestBulkSync: pullChanges error", err)
        cb("failed")
    end
end

function ReadestBulkSync:pullInfos(client, infos, done, progress)
    local counts = {
        applied = 0, local_ahead = 0, no_remote = 0,
        skipped_current = 0, failed = 0,
    }
    local local_ahead_infos = {}
    local index = 1
    local function step()
        if self:_bulkAborted() then return end
        if index > #infos then
            done(counts, local_ahead_infos)
            return
        end
        local info = infos[index]
        if progress then progress:update(index - 1, info.title) end
        index = index + 1
        self:pullOne(client, info, function(result)
            if self:_bulkAborted() then return end
            counts[result] = (counts[result] or 0) + 1
            if result == "local_ahead" or result == "no_remote" then
                table.insert(local_ahead_infos, info)
            end
            if progress then
                progress:update(index - 1,
                    infos[index] and infos[index].title)
            end
            UIManager:nextTick(step)
        end)
    end
    step()
end


----------------------------------------------------------------------
-- 履歴 (読書統計) 同期
--
-- 公式 readest_syncstats の collectSince / applyRemote を再利用し、
-- 公式と同じカーソル (stats_push_cursor / stats_pull_cursor) と
-- チャンク分割で送受信する。公式の push/pull には完了コールバックが
-- 無いため、進捗表示と完了サマリのために送信ループだけこちらで回す。
-- 対象は statistics.sqlite3 のページ単位読書イベント全部
-- (読書時間・読んだページ・最終読書日時)。KOReaderの「履歴」
-- 一覧の並びや読了状態そのものはサーバー側に経路が無く対象外。
----------------------------------------------------------------------

local STATS_PUSH_CHUNK = 500 -- 公式と同じ (start_time を跨いで割らない)
local STATS_PULL_PAGE = 1000 -- 公式と同じ

-- done(result) result: { status = "ok"|"unsupported"|"failed",
--                         pushed = 件数, pulled = 件数 }
function ReadestBulkSync:pushStats(client, progress, done)
    local _auth, _config, _path, SyncStats = self:loadOfficial()
    local settings = self:getSettings()
    if not SyncStats or not settings then
        done({ status = "unsupported", pushed = 0 })
        return
    end
    local cursor = settings.stats_push_cursor or 0
    local ok, books, pages = pcall(function()
        return SyncStats:collectSince(cursor)
    end)
    if not ok or type(pages) ~= "table" then
        logger.warn("ReadestBulkSync: collectSince failed", books)
        done({ status = "failed", pushed = 0 })
        return
    end
    if #pages == 0 then
        done({ status = "ok", pushed = 0 })
        return
    end
    local book_by_hash = {}
    for _, b in ipairs(books or {}) do book_by_hash[b.book_hash] = b end
    if progress then progress:setTotal(#pages) end

    local pushed = 0
    local function pushFrom(i)
        if self:_bulkAborted() then return end
        if i > #pages then
            done({ status = "ok", pushed = pushed })
            return
        end
        local last = math.min(i + STATS_PUSH_CHUNK - 1, #pages)
        while last < #pages
                and pages[last + 1].start_time == pages[last].start_time do
            last = last + 1
        end
        local chunk_pages, chunk_books, seen = {}, {}, {}
        for j = i, last do
            local page = pages[j]
            table.insert(chunk_pages, page)
            local b = page.book_hash and book_by_hash[page.book_hash]
            if b and not seen[page.book_hash] then
                seen[page.book_hash] = true
                table.insert(chunk_books, b)
            end
        end
        if progress then
            local b = chunk_books[1]
            progress:update(pushed, b and b.title)
        end
        local ok_push, err = pcall(function()
            client:pushChanges(
                { books = {}, notes = {}, configs = {},
                  statBooks = chunk_books, statPages = chunk_pages },
                function(success, _body, _status)
                    if self:_bulkAborted() then return end
                    if not success then
                        done({ status = "failed", pushed = pushed })
                        return
                    end
                    pushed = pushed + #chunk_pages
                    settings.stats_push_cursor = pages[last].start_time
                    G_reader_settings:saveSetting("readest_sync", settings)
                    if progress then progress:update(pushed) end
                    UIManager:nextTick(function() pushFrom(last + 1) end)
                end)
        end)
        if not ok_push then
            logger.warn("ReadestBulkSync: stats push error", err)
            done({ status = "failed", pushed = pushed })
        end
    end
    pushFrom(1)
end

-- since_override を渡すとカーソル位置によらずそこから取得する
-- (ライブラリ取り込みでは 0 = 全件。applyRemote は和集合なので
-- 既存の統計が二重になることはない)。
function ReadestBulkSync:pullStats(client, progress, done, since_override)
    local _auth, _config, _path, SyncStats = self:loadOfficial()
    local settings = self:getSettings()
    if not SyncStats or not settings then
        done({ status = "unsupported", pulled = 0 })
        return
    end
    local pulled = 0
    local function pullFrom(since)
        if self:_bulkAborted() then return end
        local ok_pull, err = pcall(function()
            client:pullChanges(
                { since = since, type = "stats", book = "",
                  meta_hash = "", limit = STATS_PULL_PAGE },
                function(success, response, _status)
                    if self:_bulkAborted() then return end
                    if not success then
                        done({ status = "failed", pulled = pulled })
                        return
                    end
                    local stat_books = response and response.statBooks or {}
                    local stat_pages = response and response.statPages or {}
                    local st = self.ui.statistics
                    local live_book_id = st and st.id_curr_book or nil
                    local ok_apply, apply_err = pcall(function()
                        SyncStats:applyRemote(stat_books, stat_pages, live_book_id)
                    end)
                    if not ok_apply then
                        logger.warn("ReadestBulkSync: applyRemote failed", apply_err)
                        done({ status = "failed", pulled = pulled })
                        return
                    end
                    pulled = pulled + #stat_pages
                    local newest = since
                    for _, page in ipairs(stat_pages) do
                        local u = tonumber(page.updated_at_ms) or 0
                        if u > newest then newest = u end
                    end
                    if newest > since then
                        settings.stats_pull_cursor = newest
                        G_reader_settings:saveSetting("readest_sync", settings)
                    end
                    if progress then
                        local b = stat_books[1]
                        progress:update(pulled, b and b.title)
                    end
                    if #stat_pages >= STATS_PULL_PAGE and newest > since then
                        UIManager:nextTick(function() pullFrom(newest) end)
                        return
                    end
                    done({ status = "ok", pulled = pulled })
                end)
        end)
        if not ok_pull then
            logger.warn("ReadestBulkSync: stats pull error", err)
            done({ status = "failed", pulled = pulled })
        end
    end
    pullFrom(since_override or settings.stats_pull_cursor or 0)
end

-- 方向に応じて履歴を同期する。both は Pull → Push (和集合になる)。
-- progress を渡された場合はそのポップアップを使い回し、閉じない
-- (一括同期全体で1つのポップアップを出し続けるため)。
function ReadestBulkSync:syncStats(client, mode, done, progress)
    local result = { pushed = 0, pulled = 0, status = "ok" }
    local own_progress = not progress
    progress = progress or ProgressReporter:new("履歴（読書統計）を同期中…", nil, "件")
    local function finish()
        if own_progress then progress:close() end
        done(result)
    end
    local function doPush()
        progress:setPhase("履歴（読書統計）をPush中…", nil, "件")
        self:pushStats(client, progress, function(r)
            if self:_bulkAborted() then return end
            result.pushed = r.pushed or 0
            if r.status ~= "ok" then result.status = r.status end
            finish()
        end)
    end
    local function doPull(next_step)
        progress:setPhase("履歴（読書統計）をPull中…", nil, "件")
        self:pullStats(client, progress, function(r)
            if self:_bulkAborted() then return end
            result.pulled = r.pulled or 0
            if r.status ~= "ok" then result.status = r.status end
            if next_step then next_step() else finish() end
        end)
    end
    if mode == "push" then
        doPush()
    elseif mode == "pull" then
        doPull(nil)
    else
        doPull(doPush)
    end
end

local function statsSummary(result)
    if not result then return "" end
    if result.status == "unsupported" then
        return "\n履歴: 公式プラグインが古いため未同期"
            .. "（公式を最新版にすると同期できます）"
    end
    local parts = {}
    if result.pulled and result.pulled > 0 then
        table.insert(parts, string.format("Pull %d 件", result.pulled))
    end
    if result.pushed and result.pushed > 0 then
        table.insert(parts, string.format("Push %d 件", result.pushed))
    end
    if #parts == 0 then
        parts = { "新しい履歴なし" }
    end
    local text = "\n履歴（読書統計）: " .. table.concat(parts, " / ")
    if result.status == "failed" then
        text = text .. "\n※ 履歴同期は途中で失敗しました（次回続きから再開します）"
    end
    return text
end

----------------------------------------------------------------------
-- 実行
--
-- 通常モード (両方向/Push/Pull) の対象は、前回の一括同期が
-- 成功した時刻以降に開いた本だけ。初回は全書籍。
-- force_all (全書籍を強制同期) は絞り込みなしで全書籍。
-- どちらも成功したら前回成功時刻を更新する。
--
-- ポップアップは対象確認の間も、同期の準備・進捗・履歴の
-- 全フェーズを通して1つを出し続け、終わるまで消えない。
-- 確認ダイアログを出すときだけ進捗ポップアップを閉じる
-- (ユーザーの判断待ちのため)。
----------------------------------------------------------------------

function ReadestBulkSync:confirmAndRun(mode, force_all)
    if self._running then
        showInfo("一括同期を実行中です。終わるまでお待ちください。", 3)
        return
    end
    local _SyncAuth, SyncConfig, err = self:loadOfficial()
    if not _SyncAuth then
        showInfo(err, 6)
        return
    end
    local client, client_err = self:getClient()
    if not client then
        showInfo(client_err, 6)
        return
    end

    -- 対象確認の間もポップアップを出す。走査は同期処理で
    -- 画面が固まるため、表示が描画されてから nextTick で行う。
    self._running = true
    self:showInputShield()
    local progress = ProgressReporter:new("対象の書籍を確認中…", nil, "冊")
    UIManager:nextTick(function()
        local ok, scan_err = pcall(function()
            self:_confirmAndRunScan(mode, force_all, SyncConfig, progress)
        end)
        if not ok then
            logger.warn("ReadestBulkSync: target scan error", scan_err)
            progress:close()
            self._running = false
            self:hideInputShield()
            showInfo("対象の書籍の確認中にエラーが発生しました。\n"
                .. tostring(scan_err), 6)
        end
    end)
end

function ReadestBulkSync:_confirmAndRunScan(mode, force_all, SyncConfig, progress)
    local targets, missing, no_sidecar, truncated = self:collectTargets()
    local last_success = not force_all and self:lastBulkSyncAt() or nil
    local last_open_map = last_success and self:historyLastOpenMap() or {}
    local current_file = self.ui.document and self.ui.document.file
    local current_key = current_file and canonical(current_file)

    -- 前回成功以降に開いた本だけに絞る (判定できない本と
    -- 現在開いている本は安全側で含める)
    local included, filtered_out, unknown_included = {}, 0, 0
    for _, file in ipairs(targets) do
        if not last_success then
            table.insert(included, file)
        else
            local key = canonical(file)
            local last_open = last_open_map[key]
            if key == current_key then
                table.insert(included, file)
            elseif last_open and last_open >= last_success then
                table.insert(included, file)
            elseif not last_open then
                unknown_included = unknown_included + 1
                table.insert(included, file)
            else
                filtered_out = filtered_out + 1
            end
        end
    end

    local infos, skipped = {}, 0
    for _, file in ipairs(included) do
        local info = self:bookInfo(file, SyncConfig)
        if info then
            table.insert(infos, info)
        else
            skipped = skipped + 1
        end
    end

    -- ここから先はユーザーの判断待ち / 結果表示なので、
    -- 進捗ポップアップと入力ロックを解除する
    progress:close()
    self._running = false
    self:hideInputShield()

    if #infos == 0 then
        if last_success and filtered_out > 0 then
            showInfo(string.format(
                "この端末で前回の一括同期（%s）以降に開いた本がないため、\n"
                .. "同期する対象がありません。\n\n"
                .. "全書籍を同期したい場合は\n"
                .. "「全書籍を強制同期（絞り込みなし・両方向）」\n"
                .. "を使ってください。",
                os.date("%Y-%m-%d %H:%M", last_success)), 6)
        else
            showInfo("対象の書籍が見つかりませんでした。\n"
                .. "（開いたことのある書籍の進捗が見つかりません）", 5)
        end
        return
    end

    local mode_text = {
        both = "両方向（進んでいる方を優先）で同期します。",
        push = "この端末の進捗をReadestへ送ります。\n"
            .. "※ 他の端末で進めた位置より古い進捗を送ると、\n"
            .. "　 サーバー側の位置が後戻りする可能性があります。",
        pull = "Readestの進捗をこの端末へ取り込みます。\n"
            .. "※ この端末の方が進んでいる書籍は上書きしません。",
    }
    local lines = {}
    if force_all then
        lines[#lines + 1] = string.format(
            "開いたことのある書籍 %d 冊すべて（絞り込みなし）の", #infos)
    elseif last_success then
        lines[#lines + 1] = string.format(
            "この端末で前回の一括同期（%s）以降に開いた書籍 %d 冊の",
            os.date("%Y-%m-%d %H:%M", last_success), #infos)
    else
        lines[#lines + 1] = string.format(
            "初回のため、開いたことのある書籍 %d 冊すべての", #infos)
    end
    lines[#lines + 1] = "読書進捗と、読書履歴（読書統計）を"
    lines[#lines + 1] = mode_text[mode]
    lines[#lines + 1] = ""
    if filtered_out > 0 then
        lines[#lines + 1] = string.format(
            "前回以前に開いた %d 冊は対象外です。", filtered_out)
    end
    if unknown_included > 0 then
        lines[#lines + 1] = string.format(
            "最後に開いた日時が分からない %d 冊は対象に含めています。",
            unknown_included)
    end
    lines[#lines + 1] = "開いている本はPull対象外です（公式プラグインの"
    lines[#lines + 1] = "Pull reading progress now を使ってください）。"
    lines[#lines + 1] = "同期が終わるまで進捗ポップアップは消えず、"
    lines[#lines + 1] = "画面は操作できません。"
    if skipped > 0 then
        table.insert(lines, string.format("識別できない等の理由で除外: %d 冊", skipped))
    end
    if missing > 0 then
        table.insert(lines, string.format("ファイルが見つからず除外: %d 冊", missing))
    end
    if truncated then
        table.insert(lines, "※ 書籍数が多いため探索を途中で打ち切りました。")
    end

    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = "同期する",
        ok_callback = function()
            self:run(mode, infos, { force_all = force_all })
        end,
    })
end

-- 通信がこの秒数まったく進まなかったら中断する
-- (公式クライアントのコールバックが返らない場合の永久ロック防止)
local BULK_SYNC_STALL_TIMEOUT = 180

function ReadestBulkSync:run(mode, infos, opts)
    opts = opts or {}
    if NetworkMgr:willRerunWhenOnline(function()
            self:run(mode, infos, opts)
        end) then
        return
    end
    local client, err = self:getClient()
    if not client then
        showInfo(err, 6)
        return
    end
    self._running = true
    -- 終わるまで操作できないよう入力をロックする
    self:showInputShield()
    -- 準備・進捗・履歴の全フェーズで同じポップアップを使い回す
    local progress = ProgressReporter:new(
        "同期の準備中…（位置の控え）", #infos, "冊")
    local session = {
        aborted = false,
        started_at = os.time(),
        progress = progress,
    }
    self._active_bulk_sync = session

    local finished = false
    local watchdog
    local function finish(text, success)
        if finished then return end
        finished = true
        if watchdog then
            pcall(function() UIManager:unschedule(watchdog) end)
            watchdog = nil
        end
        if success then
            -- 次回は今回の開始時刻以降に開いた本だけが対象になる。
            -- 開始時刻を使うことで、同期中に開いた本を取りこぼさない。
            self:saveLastBulkSyncAt(session.started_at)
            text = text
                .. "\n次回は今回以降に開いた本だけが対象になります。"
        else
            -- 失敗・中断・一部失敗では前回成功時刻を更新しない
            text = text
                .. "\n前回同期時刻は更新していないため、"
                .. "次回も同じ範囲が対象になります。"
        end
        -- Pullで進んだ位置も控えに残す (ポップアップ表示中に処理)
        pcall(function()
            local files = {}
            for _, info in ipairs(infos) do table.insert(files, info.file) end
            self:backupAllPositions(files)
        end)
        progress:close()
        self._running = false
        if self._active_bulk_sync == session then
            self._active_bulk_sync = nil
        end
        self:hideInputShield()
        showInfo(text)
    end

    -- 進捗が止まったまま通信が返らない場合は中断してロックを解く。
    -- 中断後に遅れて返ってきたコールバックは _bulkAborted() で
    -- 弾かれるため、裏で同期が続いたりポップアップが戻ったりしない。
    watchdog = function()
        if finished then return end
        if os.time() - progress.last_activity > BULK_SYNC_STALL_TIMEOUT then
            session.aborted = true
            logger.warn("ReadestBulkSync: bulk sync stalled, aborting")
            finish(string.format(
                "通信が %d 秒以上返らないため、一括同期を中断しました。\n"
                .. "ネットワークを確認して、もう一度実行してください。",
                BULK_SYNC_STALL_TIMEOUT), false)
            return
        end
        UIManager:scheduleIn(15, watchdog)
    end
    UIManager:scheduleIn(15, watchdog)

    -- 非同期コールバック内の例外でもロックが残らないよう包む
    local function guard(fn)
        return function(...)
            if finished or session.aborted then return end
            local ok, guard_err = pcall(fn, ...)
            if not ok then
                logger.warn("ReadestBulkSync: sync error", guard_err)
                finish("同期中にエラーが発生しました。\n"
                    .. tostring(guard_err), false)
            end
        end
    end

    -- 進捗 (configs) の後に履歴 (読書統計) を同期して、まとめて報告する。
    -- config_failed が 0 で履歴も失敗していなければ成功として
    -- 前回成功時刻を更新する (履歴が公式プラグインの古さで
    -- 未同期の場合は、進捗が済んでいるため成功扱い)。
    local function withStats(config_text, config_failed)
        local ok, stats_err = pcall(function()
            self:syncStats(client, mode, guard(function(stats_result)
                local success = (config_failed or 0) == 0
                    and stats_result.status ~= "failed"
                finish(config_text .. statsSummary(stats_result), success)
            end), progress)
        end)
        if not ok then
            logger.warn("ReadestBulkSync: stats sync error", stats_err)
            finish(config_text
                .. "\n履歴: 同期中にエラーが発生しました", false)
        end
    end

    local function dispatch()
        if mode == "push" then
            progress:setPhase("読書進捗をPush中…", #infos, "冊")
            self:pushInfos(client, infos, guard(function(counts)
                withStats(string.format(
                    "Push完了\n成功: %d 冊\n失敗: %d 冊",
                    counts.success, counts.failed), counts.failed)
            end), progress)
        elseif mode == "pull" then
            progress:setPhase("読書進捗をPull中…", #infos, "冊")
            self:pullInfos(client, infos, guard(function(counts)
                withStats(string.format(
                    "Pull完了\n反映: %d 冊\nこの端末の方が進んでいる: %d 冊\n"
                    .. "サーバーに進捗なし: %d 冊\n開いている本のため除外: %d 冊\n失敗: %d 冊",
                    counts.applied, counts.local_ahead, counts.no_remote,
                    counts.skipped_current, counts.failed), counts.failed)
            end), progress)
        else -- both
            progress:setPhase("読書進捗をPull中…（両方向 1/2）", #infos, "冊")
            self:pullInfos(client, infos, guard(function(counts, local_ahead_infos)
                local function report(push_counts)
                    local failed = counts.failed
                        + (push_counts and push_counts.failed or 0)
                    withStats(string.format(
                        "両方向同期完了\nPull反映: %d 冊\nPush成功: %d 冊\n"
                        .. "開いている本のためPull除外: %d 冊\n失敗: %d 冊",
                        counts.applied,
                        push_counts and push_counts.success or 0,
                        counts.skipped_current,
                        failed), failed)
                end
                if #local_ahead_infos > 0 then
                    progress:setPhase("読書進捗をPush中…（両方向 2/2）",
                        #local_ahead_infos, "冊")
                    self:pushInfos(client, local_ahead_infos,
                        guard(function(push_counts)
                            report(push_counts)
                        end), progress)
                else
                    report(nil)
                end
            end), progress)
        end
    end

    -- 同期前に位置の控えを取り、初期化された書籍は控えから
    -- 戻してから同期する (新しいhashへも進んだ位置がPushされる)。
    -- ポップアップが出たまま1冊ずつ進める。
    local prep_index = 1
    local function prepare()
        if finished or session.aborted then return end
        if prep_index > #infos then
            local ok_dispatch, dispatch_err = pcall(dispatch)
            if not ok_dispatch then
                logger.warn("ReadestBulkSync: dispatch error", dispatch_err)
                finish("同期を開始できませんでした。\n"
                    .. tostring(dispatch_err), false)
            end
            return
        end
        local info = infos[prep_index]
        progress:update(prep_index - 1, info.title)
        local ok_prep, prep_err = pcall(function()
            self:backupAllPositions({ info.file })
            self:restoreClosedPositions({ info.file })
            -- 復元した位置を同期対象にも反映する
            if not info.is_current then
                local ok_ds, ds = pcall(function()
                    return DocSettings:open(info.file)
                end)
                if ok_ds and ds and ds.data then
                    info.doc_settings = ds
                    info.percent = ds.data.percent_finished or info.percent
                    info.page = ds.data.last_page or info.page
                    info.xpointer = ds.data.last_xpointer or info.xpointer
                end
            end
        end)
        if not ok_prep then
            logger.warn("ReadestBulkSync: prepare error", info.file, prep_err)
        end
        prep_index = prep_index + 1
        progress:update(prep_index - 1,
            infos[prep_index] and infos[prep_index].title)
        UIManager:nextTick(prepare)
    end
    prepare()
end


----------------------------------------------------------------------
-- Readestライブラリから履歴を取り込む
--
-- 公式 library.syncbooks.pullBooks でクラウドライブラリの書籍一覧
-- (進捗 progress_lib・読書状態 reading_status・更新日時を含む) を
-- 公式の索引 (readest_library.sqlite3) へ取得し、ローカル書籍と
-- hash (partial_md5) で照合する。
--  - ローカルにある本: 進捗 (configs) をPull反映し、読書状態
--    (読了/放棄) と最終読書日時を KOReader 側 (summary.status /
--    「履歴」一覧) へ反映する。開いたことのない本でも、サイドカーを
--    作って反映するので、次に開いたときその位置から読める。
--  - ローカルに無い本: 読書統計は全件Pullで statistics.sqlite3 に
--    保持される (後でダウンロード/開いたときに読書時間等が出る)。
--    希望すれば公式 downloadBook でファイルもダウンロードしてから
--    同じ反映を行う。
-- 書籍ファイルがクラウドに無いレコード (uploaded_at 無し) は公式
-- ライブラリ一覧に出ないため対象外。
----------------------------------------------------------------------

local function parseProgressLib(progress_lib)
    if type(progress_lib) ~= "string" or progress_lib == "" then return nil end
    local page, total = progress_lib:match("^%[%s*(%d+)%s*,%s*(%d+)%s*%]$")
    page, total = tonumber(page), tonumber(total)
    if page and total and total > 0 then
        return page / total, page, total
    end
    return nil
end

-- ローカルで開いたことのある書籍の hash -> ファイルパス対応表。
-- ライブラリ索引に file_path が無い本でも、同じファイルが端末に
-- あればダウンロードせずに照合できるようにする。
function ReadestBulkSync:localHashMap()
    local map = {}
    local targets = self:collectTargets()
    for _, file in ipairs(targets) do
        local hash
        local ok, ds = pcall(function() return DocSettings:open(file) end)
        if ok and ds and ds.data then
            hash = ds.data.partial_md5_checksum
        end
        if not hash then
            local ok_md5, md5 = pcall(util.partialMD5, file)
            if ok_md5 then hash = md5 end
        end
        if hash and not map[hash] then map[hash] = file end
    end
    return map
end

-- ライブラリの1行 (ローカルにファイルがあるもの) から、
-- pullInfos / 反映処理で使える info を作る。開いたことが無く
-- サイドカーが無い本でもよい (反映時に作られる)。
function ReadestBulkSync:libraryInfo(row, SyncConfig)
    local file = row.file_path
    if not file or not is_file(file) then return nil end
    local current_file = self.ui.document and self.ui.document.file
    local is_current = current_file and canonical(file) == canonical(current_file)
    local doc_settings
    if is_current then
        doc_settings = self.ui.doc_settings
    else
        local ok, ds = pcall(function() return DocSettings:open(file) end)
        if not ok or not ds then return nil end
        doc_settings = ds
    end
    local data = doc_settings.data or {}
    local sync_state = data.readest_sync or {}
    local meta_hash = row.meta_hash or sync_state.meta_hash_v1
    if not meta_hash and data.doc_props then
        local ok, info = pcall(function()
            return SyncConfig:computeMetadataHashInfo(data.doc_props, file)
        end)
        if ok and info and info.meta_hash then meta_hash = info.meta_hash end
    end
    local lib_percent, lib_page = parseProgressLib(row.progress_lib)
    local page = is_current and self.ui:getCurrentPage()
        or data.last_page or lib_page
    local percent = data.percent_finished or lib_percent
    return {
        file = file,
        title = row.title or file:match("([^/]+)$") or file,
        doc_settings = doc_settings,
        is_current = is_current and true or false,
        book_hash = row.hash,
        meta_hash = meta_hash,
        page = page,
        percent = percent,
        xpointer = data.last_xpointer,
        sync_state = sync_state,
        library_row = row,
    }
end

-- ライブラリ行の読書状態・進捗をサイドカーへ反映する。
-- 読書状態は公式 library.readingstatus の判定 (新しい方を優先、
-- 読了/放棄/未読の「意図的な状態」だけ) に従う。
-- 戻り値: status_applied, progress_applied (boolean)
function ReadestBulkSync:applyLibraryRow(info, readingstatus)
    local row = info.library_row
    local ds = info.doc_settings
    local data = ds.data or {}
    local changed = false
    local status_applied, progress_applied = false, false

    if not data.partial_md5_checksum and row.hash then
        data.partial_md5_checksum = row.hash
        changed = true
    end
    if not data.doc_props and row.title then
        data.doc_props = { title = row.title, authors = row.author }
        changed = true
    end

    if readingstatus and row.reading_status and not info.is_current then
        local summary = data.summary or {}
        local ko_ts = readingstatus.parse_modified_ms(summary.modified) or 0
        local ok, r = pcall(function()
            return readingstatus.reconcile(
                { reading_status = row.reading_status,
                  reading_status_updated_at = row.reading_status_updated_at },
                { status = summary.status, ts = ko_ts },
                os.time() * 1000)
        end)
        if ok and r and r.write_ko then
            summary.status = r.ko_status
            if r.ts and r.ts > 0 then
                summary.modified = os.date("%Y-%m-%d", math.floor(r.ts / 1000))
            end
            data.summary = summary
            changed = true
            status_applied = true
        end
    end

    -- configs Pull で反映できなかった分を、ライブラリ行の進捗で補う
    -- (進んでいる場合だけ。開いている本は公式Pullに任せる)。
    local lib_percent, lib_page = parseProgressLib(row.progress_lib)
    -- info.percent はライブラリ進捗で初期化されている場合があるため、
    -- サイドカー側の現在値とだけ比べる
    local current_percent = data.percent_finished or 0
    if lib_percent and not info.is_current
            and lib_percent > current_percent + 0.001 then
        data.last_page = lib_page
        data.percent_finished = lib_percent
        changed = true
        progress_applied = true
    end

    if changed then
        local ok, err = pcall(function()
            ds:saveSetting("partial_md5_checksum", data.partial_md5_checksum)
            if data.doc_props then ds:saveSetting("doc_props", data.doc_props) end
            if data.summary then ds:saveSetting("summary", data.summary) end
            if data.last_page then ds:saveSetting("last_page", data.last_page) end
            if data.percent_finished then
                ds:saveSetting("percent_finished", data.percent_finished)
            end
            ds:flush()
        end)
        if not ok then
            logger.warn("ReadestBulkSync: apply library row failed", info.file, err)
            return false, false
        end
    end
    return status_applied, progress_applied
end

-- 最終読書日時を KOReader の「履歴」一覧へ反映する。
-- 既存の履歴より新しい場合だけ、その日時で登録/移動する。
-- 戻り値: 反映した冊数
function ReadestBulkSync:applyLibraryHistory(infos)
    local ok_hist, ReadHistory = pcall(require, "readhistory")
    if not ok_hist or not ReadHistory
            or type(ReadHistory.addItem) ~= "function"
            or type(ReadHistory.hist) ~= "table" then
        return 0
    end
    local now = os.time()
    local applied = 0
    for _, info in ipairs(infos) do
        local row = info.library_row
        local lib_percent, lib_page = parseProgressLib(row.progress_lib)
        local has_read_signal = (lib_page and lib_page > 1)
            or (lib_percent and lib_percent > 0)
            or row.reading_status == "reading"
            or row.reading_status == "finished"
            or row.reading_status == "abandoned"
        local ts_ms = row.last_read_at
            or (has_read_signal and row.updated_at or nil)
        local ts = ts_ms and math.floor(ts_ms / 1000) or nil
        if ts and ts > 0 and not info.is_current then
            if ts > now then ts = now end
            local index = ReadHistory["getIndexByFile"]
                and ReadHistory:getIndexByFile(canonical(info.file))
            local existing_time = index and ReadHistory.hist[index]
                and ReadHistory.hist[index].time
            if not existing_time or ts > existing_time then
                local ok = pcall(function()
                    return ReadHistory:addItem(info.file, ts, true)
                end)
                if ok then applied = applied + 1 end
            end
        end
    end
    if applied > 0 then
        pcall(function()
            if ReadHistory._reduce then ReadHistory:_reduce() end
            if ReadHistory._flush then ReadHistory:_flush() end
        end)
    end
    return applied
end

-- ローカルに無いライブラリ書籍を公式 downloadBook で順に取得する。
function ReadestBulkSync:downloadLibraryRows(lib, store, rows, download_dir, progress, done)
    local counts = { success = 0, failed = 0 }
    local index = 1
    local function step()
        if index > #rows then
            done(counts)
            return
        end
        local row = rows[index]
        if progress then progress:update(index - 1, row.title) end
        index = index + 1
        local last_mb = -1
        local ok, err = pcall(function()
            lib.syncbooks.downloadBook(row, {
                sync_auth = lib.auth,
                sync_path = lib.path,
                settings = lib.settings,
                download_dir = download_dir,
                on_progress = function(bytes)
                    local mb = math.floor((bytes or 0) / 1048576)
                    if progress and mb ~= last_mb then
                        last_mb = mb
                        progress:update(index - 2,
                            string.format("%s（%d MB）", row.title or "", mb))
                    end
                end,
            }, function(success, path_or_err, _status)
                if success and type(path_or_err) == "string" then
                    row.file_path = path_or_err
                    row.local_present = 1
                    pcall(function()
                        store:upsertBook({
                            hash = row.hash, title = row.title,
                            local_present = 1, file_path = path_or_err,
                        })
                    end)
                    counts.success = counts.success + 1
                else
                    logger.warn("ReadestBulkSync: download failed",
                        row.title, path_or_err)
                    counts.failed = counts.failed + 1
                end
                if progress then
                    progress:update(index - 1,
                        rows[index] and rows[index].title)
                end
                UIManager:nextTick(step)
            end)
        end)
        if not ok then
            logger.warn("ReadestBulkSync: downloadBook error", err)
            counts.failed = counts.failed + 1
            UIManager:nextTick(step)
        end
    end
    step()
end

function ReadestBulkSync:confirmLibraryImport(want_download)
    if self._running then
        showInfo("一括同期を実行中です。終わるまでお待ちください。", 3)
        return
    end
    local lib, err = self:loadLibraryOfficial()
    if not lib then
        showInfo(err, 6)
        return
    end
    local download_dir = lib.settings.library_download_dir
        or G_reader_settings:readSetting("home_dir")
    if want_download and (not download_dir or download_dir == "") then
        showInfo("ダウンロード先が決まっていません。\n"
            .. "ファイルブラウザでホームフォルダを設定するか、\n"
            .. "Readestライブラリでダウンロード先を設定してください。", 6)
        return
    end
    local lines = {
        "Readestライブラリ（クラウド）の書籍一覧を取得して、",
        "進捗・読書状態・読書履歴（読書統計）を取り込みます。",
        "",
        "・この端末にある本: 進捗と読了状態、最終読書日時を反映",
        "・この端末に無い本: 読書統計だけ保持"
            .. (want_download and "し、ファイルもダウンロード" or ""),
        "・読書統計は全件取得します（件数が多いと時間がかかります）",
        "・進捗は後戻りさせません。開いている本は対象外です",
        "同期が終わるまで画面は操作できません。",
    }
    if want_download then
        table.insert(lines, "ダウンロード対象の冊数は、ライブラリ取得後に")
        table.insert(lines, "確認ダイアログでお知らせします（容量は事前に分かりません）。")
        table.insert(lines, "保存先: " .. download_dir)
    end
    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = "取り込む",
        ok_callback = function()
            self:runLibraryImport(want_download, download_dir)
        end,
    })
end

function ReadestBulkSync:runLibraryImport(want_download, download_dir)
    if NetworkMgr:willRerunWhenOnline(function()
            self:runLibraryImport(want_download, download_dir)
        end) then
        return
    end
    local lib, lib_err = self:loadLibraryOfficial()
    if not lib then
        showInfo(lib_err, 6)
        return
    end
    local store, own_store_or_err = self:openLibraryStore(lib)
    if not store then
        showInfo(own_store_or_err, 6)
        return
    end
    local own_store = own_store_or_err == true
    local client, client_err = self:getClient()
    if not client then
        if own_store then pcall(function() store:close() end) end
        showInfo(client_err, 6)
        return
    end

    self._running = true
    self:showInputShield()

    local finished = false
    local function finish(text)
        if finished then return end
        finished = true
        self._running = false
        self:hideInputShield()
        if own_store then pcall(function() store:close() end) end
        if text then showInfo(text) end
    end
    local function guard(fn)
        return function(...)
            local ok, err = pcall(fn, ...)
            if not ok then
                logger.warn("ReadestBulkSync: library import error", err)
                finish("ライブラリ取り込み中にエラーが発生しました。\n"
                    .. "もう一度実行してください。")
            end
        end
    end

    -- ライブラリ行をローカルファイルと照合して分類する
    local function classify(rows)
        local hash_map = self:localHashMap()
        local local_rows, downloadable = {}, {}
        for _, row in ipairs(rows) do
            local mapped = row.hash and hash_map[row.hash]
            if mapped and is_file(mapped)
                    and (row.file_path ~= mapped or row.local_present ~= 1) then
                row.file_path = mapped
                row.local_present = 1
                pcall(function()
                    store:upsertBook({
                        hash = row.hash, title = row.title,
                        local_present = 1, file_path = mapped,
                    })
                end)
            end
            if row.file_path and is_file(row.file_path) then
                table.insert(local_rows, row)
            elseif row.uploaded_at then
                table.insert(downloadable, row)
            end
        end
        return local_rows, downloadable
    end

    local download_counts = { success = 0, failed = 0 }
    local library_total = 0
    local cloud_only = 0

    -- ダウンロード後 (またはダウンロードなし) の反映フェーズ
    local function applyPhase()
        local rows = store:listBooks({})
        local local_rows, downloadable = classify(rows)
        cloud_only = #downloadable
        local infos, pullable, no_meta = {}, {}, 0
        for _, row in ipairs(local_rows) do
            local info = self:libraryInfo(row, lib.config)
            if info then
                table.insert(infos, info)
                if info.meta_hash then
                    table.insert(pullable, info)
                else
                    no_meta = no_meta + 1
                end
            end
        end

        local function afterConfig(counts)
            local status_applied, progress_applied = 0, 0
            for _, info in ipairs(infos) do
                local s, p = self:applyLibraryRow(info, lib.readingstatus)
                if s then status_applied = status_applied + 1 end
                if p then progress_applied = progress_applied + 1 end
            end
            local history_applied = self:applyLibraryHistory(infos)
            local progress = ProgressReporter:new(
                "履歴（読書統計）を全件Pull中…", nil, "件")
            -- ライブラリ起点の取り込みなので、カーソルによらず全件取得する
            self:pullStats(client, progress, guard(function(stats_result)
                progress:close()
                local lines = {
                    "Readestライブラリから取り込み完了",
                    string.format("ライブラリ: %d 冊（この端末にある本 %d 冊）",
                        library_total, #infos),
                }
                if download_counts.success > 0 or download_counts.failed > 0 then
                    table.insert(lines, string.format(
                        "ダウンロード: 成功 %d 冊 / 失敗 %d 冊",
                        download_counts.success, download_counts.failed))
                end
                if cloud_only > 0 then
                    table.insert(lines, string.format(
                        "この端末に無い本: %d 冊（読書統計だけ保持）", cloud_only))
                end
                table.insert(lines, string.format(
                    "進捗反映: %d 冊（うちライブラリ進捗から %d 冊）",
                    counts.applied + progress_applied, progress_applied))
                table.insert(lines, string.format(
                    "読書状態（読了など）反映: %d 冊", status_applied))
                table.insert(lines, string.format(
                    "「履歴」一覧へ反映: %d 冊", history_applied))
                if counts.skipped_current > 0 then
                    table.insert(lines, string.format(
                        "開いている本のため進捗除外: %d 冊", counts.skipped_current))
                end
                if no_meta > 0 then
                    table.insert(lines, string.format(
                        "識別情報が無く進捗取得できなかった本: %d 冊", no_meta))
                end
                if counts.failed > 0 then
                    table.insert(lines, string.format(
                        "進捗取得失敗: %d 冊", counts.failed))
                end
                finish(table.concat(lines, "\n")
                    .. statsSummary({
                        status = stats_result.status,
                        pulled = stats_result.pulled,
                        pushed = 0,
                    }))
            end), 0)
        end

        if #pullable > 0 then
            local progress = ProgressReporter:new(
                "ライブラリ書籍の進捗をPull中…", #pullable, "冊")
            self:pullInfos(client, pullable, guard(function(counts)
                progress:close()
                afterConfig(counts)
            end), progress)
        else
            afterConfig({
                applied = 0, local_ahead = 0, no_remote = 0,
                skipped_current = 0, failed = 0,
            })
        end
    end

    local function afterLibraryPull()
        local rows = store:listBooks({})
        library_total = #rows
        local _local_rows, downloadable = classify(rows)
        if want_download and #downloadable > 0 then
            -- 冊数が分かった時点で改めて確認する (容量は事前に不明)
            self:hideInputShield()
            UIManager:show(ConfirmBox:new{
                dismissable = false,
                text = string.format(
                    "Readestライブラリ %d 冊のうち、\n"
                    .. "この端末に無い本が %d 冊あります。\n\n"
                    .. "ダウンロードして履歴・進捗も反映しますか？\n"
                    .. "保存先: %s\n"
                    .. "※ 合計容量は事前に分かりません。\n"
                    .. "　 同期中は画面を操作できません。",
                    library_total, #downloadable, download_dir),
                ok_text = "ダウンロード",
                cancel_text = "中止",
                other_buttons = { {
                    {
                        text = "履歴だけ取り込む",
                        callback = guard(function()
                            self:showInputShield()
                            applyPhase()
                        end),
                    },
                } },
                ok_callback = guard(function()
                    self:showInputShield()
                    local progress = ProgressReporter:new(
                        "ライブラリ書籍をダウンロード中…",
                        #downloadable, "冊")
                    self:downloadLibraryRows(lib, store, downloadable,
                        download_dir, progress, guard(function(counts)
                            progress:close()
                            download_counts = counts
                            applyPhase()
                        end))
                end),
                cancel_callback = function()
                    finish("取り込みを中止しました。\n"
                        .. "（ライブラリ一覧の取得だけ完了しています）")
                end,
            })
        else
            applyPhase()
        end
    end

    local ok_dispatch, dispatch_err = pcall(function()
        local progress = ProgressReporter:new(
            "Readestライブラリを取得中…", nil, "冊")
        local function doPull()
            lib.syncbooks.pullBooks({
                sync_auth = lib.auth,
                sync_path = lib.path,
                settings = lib.settings,
                store = store,
            }, guard(function(success, msg, _status)
                progress:close()
                if not success then
                    finish("Readestライブラリの取得に失敗しました。\n"
                        .. tostring(msg or "")
                        .. "\n公式プラグインでログイン状態を確認してください。")
                    return
                end
                afterLibraryPull()
            end))
        end
        -- pullBooks は access_token がある前提で判定するため、
        -- 先に公式の仕組みでトークンを新しくしておく
        if type(lib.auth.withFreshToken) == "function" then
            lib.auth:withFreshToken(lib.settings, lib.path, guard(function(ok)
                if not ok then
                    progress:close()
                    finish("Readestのログインが切れているようです。\n"
                        .. "先にツール → Readest からログインしてください。")
                    return
                end
                doPull()
            end))
        else
            doPull()
        end
    end)
    if not ok_dispatch then
        logger.warn("ReadestBulkSync: library import dispatch error", dispatch_err)
        finish("ライブラリ取り込みを開始できませんでした。\n"
            .. "もう一度実行してください。")
    end
end


----------------------------------------------------------------------
-- Readestライブラリの重複を整理
--
-- 重複が生じる経路: 公式プラグインの書籍識別は partial_md5
-- (hash) だけがキー (librarystore の主キー、Add to Readest の
-- 重複判定も hash のみ)。同じ本でもファイルを作り直す
-- (Web小説の再ダウンロード/再生成、再エクスポート等) と
-- hash が変わり、タイトル・著者・meta_hash が同じ別レコードが
-- Push books / Add to Readest / Upload で登録されてしまう。
-- 逆に同一ファイル (同じ hash) は1行に統合されるため、
-- ライブラリ行同士の hash 一致は重複判定に使えない。
--
-- 判定: 形式が同じで、meta_hash (タイトル+著者+識別子の
-- ハッシュ) が一致するか、タイトル+著者が一致するものを
-- 同じ本とみなす。ただし両方に meta_hash があって異なる
-- 場合は、タイトルが同じでも別物 (別巻・別版) として扱う。
--
-- 削除: 公式 librarywidget の「Remove from Library, Keep File」
-- と同じ手順を候補ごとに実行する。
--   1. syncbooks.deleteCloudFiles でクラウドのファイル
--      (本文・表紙) を削除
--   2. deleted_at の墓標を索引へ書き、syncbooks.pushBook で
--      サーバーへ送る (他の端末でも表示されなくなる)
-- 端末のファイルは消さない。墓標はソフト削除で、同じ
-- ファイルを Add to Readest し直すと復活するが、クラウドの
-- ファイルは消えているため再アップロードが必要。
-- 進捗 (configs)・ハイライト/メモ (notes)・読書統計は
-- 公式の削除でもサーバーから消されず、消した書籍の hash で
-- 残る。削除前に進んだ進捗と読書状態は残す1冊へ引き継ぐが、
-- ハイライト/メモは引き継がない。
----------------------------------------------------------------------

local function normalizeText(s)
    if type(s) ~= "string" then return "" end
    s = s:lower()
    s = s:gsub("%s+", " ")
    s = s:gsub("^ ", ""):gsub(" $", "")
    return s
end

local function rowPercent(row)
    local percent = parseProgressLib(row.progress_lib)
    return percent or 0
end

local function statusRank(status)
    if status == "finished" then return 3 end
    if status == "reading" then return 2 end
    if status == "abandoned" then return 1 end
    return 0
end

-- 残す1冊の選定基準 (優先順):
-- クラウドにファイルがある > 端末にファイルがある >
-- 進捗が進んでいる > 読書状態 (読了>読書中>放棄) >
-- 最終読書日時が新しい > 更新日時が新しい > 登録が古い
local function keeperBetter(a, b)
    local a_cloud = (a.uploaded_at or a.cloud_present == 1) and 1 or 0
    local b_cloud = (b.uploaded_at or b.cloud_present == 1) and 1 or 0
    if a_cloud ~= b_cloud then return a_cloud > b_cloud end
    local a_local = (a.file_path and is_file(a.file_path)) and 1 or 0
    local b_local = (b.file_path and is_file(b.file_path)) and 1 or 0
    if a_local ~= b_local then return a_local > b_local end
    local a_pct, b_pct = rowPercent(a), rowPercent(b)
    if math.abs(a_pct - b_pct) > 0.001 then return a_pct > b_pct end
    local a_rank, b_rank = statusRank(a.reading_status), statusRank(b.reading_status)
    if a_rank ~= b_rank then return a_rank > b_rank end
    local a_read, b_read = a.last_read_at or 0, b.last_read_at or 0
    if a_read ~= b_read then return a_read > b_read end
    local a_upd, b_upd = a.updated_at or 0, b.updated_at or 0
    if a_upd ~= b_upd then return a_upd > b_upd end
    local a_cre, b_cre = a.created_at or math.huge, b.created_at or math.huge
    if a_cre ~= b_cre then return a_cre < b_cre end
    return tostring(a.hash) < tostring(b.hash)
end

local function sameFormat(a, b)
    local fa, fb = normalizeText(a.format), normalizeText(b.format)
    return fa == "" or fb == "" or fa == fb
end

-- ライブラリ行の配列から重複グループ (2冊以上) を返す。
-- 各グループは行の配列。タイトル順に並べる。
function ReadestBulkSync:findDuplicateGroups(rows)
    local parent = {}
    for i = 1, #rows do parent[i] = i end
    local function find(i)
        while parent[i] ~= i do
            parent[i] = parent[parent[i]]
            i = parent[i]
        end
        return i
    end
    local function union(i, j)
        local ri, rj = find(i), find(j)
        if ri ~= rj then parent[rj] = ri end
    end
    local function bucketize(key_fn, can_union)
        local buckets = {}
        for i, row in ipairs(rows) do
            local key = key_fn(row)
            if key then
                buckets[key] = buckets[key] or {}
                table.insert(buckets[key], i)
            end
        end
        for _key, indices in pairs(buckets) do
            for x = 1, #indices do
                for y = x + 1, #indices do
                    local a, b = rows[indices[x]], rows[indices[y]]
                    if a.hash ~= b.hash and sameFormat(a, b)
                            and can_union(a, b) then
                        union(indices[x], indices[y])
                    end
                end
            end
        end
    end
    -- meta_hash 一致は同一書籍の強い証拠
    bucketize(function(row)
        if row.meta_hash and row.meta_hash ~= "" then
            return "meta:" .. row.meta_hash
        end
        return nil
    end, function() return true end)
    -- タイトル+著者一致。両方に meta_hash があって異なる場合は
    -- 別巻・別版の可能性があるため統合しない
    bucketize(function(row)
        local title = normalizeText(row.title)
        if title == "" then return nil end
        return "title:" .. title .. "|" .. normalizeText(row.author)
    end, function(a, b)
        if a.meta_hash and a.meta_hash ~= ""
                and b.meta_hash and b.meta_hash ~= "" then
            return a.meta_hash == b.meta_hash
        end
        return true
    end)

    local by_root = {}
    for i, row in ipairs(rows) do
        local root = find(i)
        by_root[root] = by_root[root] or {}
        table.insert(by_root[root], row)
    end
    local groups = {}
    for _root, group in pairs(by_root) do
        if #group >= 2 then table.insert(groups, group) end
    end
    table.sort(groups, function(a, b)
        return normalizeText(a[1].title) < normalizeText(b[1].title)
    end)
    return groups
end

-- グループごとに残す1冊と削除候補を決める。
-- 開いている本を含むグループは、安全のため丸ごと除外する。
function ReadestBulkSync:planDedupe(rows)
    local current_file = self.ui.document and self.ui.document.file
    local current_canonical = current_file and canonical(current_file)
    local plan = { groups = {}, candidates = 0, skipped_current = 0 }
    for _, group in ipairs(self:findDuplicateGroups(rows)) do
        local has_current = false
        if current_canonical then
            for _, row in ipairs(group) do
                if row.file_path
                        and canonical(row.file_path) == current_canonical then
                    has_current = true
                    break
                end
            end
        end
        if has_current then
            plan.skipped_current = plan.skipped_current + 1
        else
            local keeper = group[1]
            for i = 2, #group do
                if keeperBetter(group[i], keeper) then keeper = group[i] end
            end
            local candidates = {}
            for _, row in ipairs(group) do
                if row ~= keeper then table.insert(candidates, row) end
            end
            plan.candidates = plan.candidates + #candidates
            table.insert(plan.groups, {
                title = keeper.title or group[1].title or "(無題)",
                keeper = keeper,
                candidates = candidates,
                total = #group,
            })
        end
    end
    return plan
end

local function dedupePlanText(plan, library_total)
    local lines = {
        string.format("Readestライブラリ %d 冊の中に、重複が %d 組（削除候補 %d 冊）ありました。",
            library_total, #plan.groups, plan.candidates),
        "残す基準: クラウドにファイルがある本 > 進捗が進んでいる本 >",
        "読了/読書中の本 > 最近読んだ本、の順で1冊だけ残します。",
        "",
    }
    local shown = math.min(#plan.groups, 12)
    for i = 1, shown do
        local g = plan.groups[i]
        table.insert(lines, string.format("・%s ×%d（残す進捗 %d%%、消す %d 冊）",
            g.title, g.total,
            math.floor(rowPercent(g.keeper) * 100 + 0.5), #g.candidates))
    end
    if #plan.groups > shown then
        table.insert(lines, string.format("…ほか %d 組", #plan.groups - shown))
    end
    if plan.skipped_current > 0 then
        table.insert(lines, string.format(
            "※ 開いている本を含む %d 組は除外しました。", plan.skipped_current))
    end
    return table.concat(lines, "\n")
end

function ReadestBulkSync:confirmDedupe(delete_mode)
    if self._running then
        showInfo("一括同期を実行中です。終わるまでお待ちください。", 3)
        return
    end
    local lib, err = self:loadLibraryOfficial()
    if not lib then
        showInfo(err, 6)
        return
    end
    if delete_mode and (type(lib.syncbooks.deleteCloudFiles) ~= "function"
            or type(lib.syncbooks.pushBook) ~= "function") then
        showInfo("お使いのReadest公式プラグインには削除機能がありません。\n"
            .. "公式プラグインを最新版に更新するか、\n"
            .. "「重複を検出のみ」で確認してください。", 6)
        return
    end
    local lines = {
        "Readestライブラリ（クラウド）の書籍一覧を取得して、",
        "同じ本が複数登録されていないか調べます。",
        "",
        "判定: 形式が同じで、タイトル+著者+識別子の識別情報",
        "（meta_hash）か、タイトル+著者が一致するもの。",
        "ファイルを作り直すと別レコードになるため、それを拾います。",
    }
    if delete_mode then
        table.insert(lines, "")
        table.insert(lines, "重複が見つかったら、内容を確認してから削除します。")
        table.insert(lines, "この画面ではまだ削除しません。")
    else
        table.insert(lines, "")
        table.insert(lines, "検出のみで、削除はしません。")
    end
    table.insert(lines, "同期が終わるまで画面は操作できません。")
    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = delete_mode and "検出する" or "検出のみ",
        ok_callback = function() self:runDedupe(delete_mode) end,
    })
end

function ReadestBulkSync:runDedupe(delete_mode)
    if NetworkMgr:willRerunWhenOnline(function()
            self:runDedupe(delete_mode)
        end) then
        return
    end
    local lib, lib_err = self:loadLibraryOfficial()
    if not lib then
        showInfo(lib_err, 6)
        return
    end
    local store, own_store_or_err = self:openLibraryStore(lib)
    if not store then
        showInfo(own_store_or_err, 6)
        return
    end
    local own_store = own_store_or_err == true
    local client, client_err = self:getClient()
    if not client then
        if own_store then pcall(function() store:close() end) end
        showInfo(client_err, 6)
        return
    end

    self._running = true
    self:showInputShield()

    local finished = false
    local function finish(text)
        if finished then return end
        finished = true
        self._running = false
        self:hideInputShield()
        if own_store then pcall(function() store:close() end) end
        if text then showInfo(text) end
    end
    local function guard(fn)
        return function(...)
            local ok, err = pcall(fn, ...)
            if not ok then
                logger.warn("ReadestBulkSync: dedupe error", err)
                finish("重複整理中にエラーが発生しました。\n"
                    .. "もう一度実行してください。")
            end
        end
    end

    local opts = {
        sync_auth = lib.auth,
        sync_path = lib.path,
        settings = lib.settings,
        store = store,
    }

    -- 削除前に、消す側の進んだ進捗・読書状態を残す1冊へ引き継ぐ。
    -- done(merged:boolean)
    local function mergeIntoKeeper(group, done)
        local keeper = group.keeper
        local best_row, best_percent = keeper, rowPercent(keeper)
        local merged_status, status_rank = keeper.reading_status,
            statusRank(keeper.reading_status)
        local last_read = keeper.last_read_at or 0
        for _, row in ipairs(group.candidates) do
            local pct = rowPercent(row)
            if pct > best_percent + 0.001 then
                best_row, best_percent = row, pct
            end
            local rank = statusRank(row.reading_status)
            if rank > status_rank then
                merged_status, status_rank = row.reading_status, rank
            end
            if (row.last_read_at or 0) > last_read then
                last_read = row.last_read_at
            end
        end
        local progress_changed = best_row ~= keeper
        local status_changed = merged_status ~= keeper.reading_status
        if not progress_changed and not status_changed
                and last_read == (keeper.last_read_at or 0) then
            done(false)
            return
        end

        local function applyAndPush(xpointer, page, total)
            local now = math.floor(os.time() * 1000)
            local merged = {}
            for k, v in pairs(keeper) do merged[k] = v end
            if progress_changed and page and total then
                merged.progress_lib = string.format("[%d,%d]", page, total)
            end
            if status_changed then
                merged.reading_status = merged_status
                merged.reading_status_updated_at = now
            end
            merged.last_read_at = last_read > 0 and last_read or nil
            merged.updated_at = now
            pcall(function()
                store:upsertBook({
                    hash = keeper.hash, title = keeper.title,
                    progress_lib = merged.progress_lib,
                    reading_status = merged.reading_status,
                    reading_status_updated_at = merged.reading_status_updated_at,
                    last_read_at = merged.last_read_at,
                    updated_at = now,
                })
            end)
            local function pushRow()
                local ok, err = pcall(function()
                    lib.syncbooks.pushBook(merged, opts, guard(function()
                        done(true)
                    end))
                end)
                if not ok then
                    logger.warn("ReadestBulkSync: keeper push error", err)
                    done(true)
                end
            end
            if progress_changed and page and total and keeper.meta_hash then
                -- 正確な位置 (xpointer) ごと、残す本の進捗として送る
                local ok, err = pcall(function()
                    client:pushChanges(
                        { books = {}, notes = {}, configs = { {
                            bookHash = keeper.hash,
                            metaHash = keeper.meta_hash,
                            progress = { page, total },
                            xpointer = xpointer or "",
                            updatedAt = now,
                        } } },
                        function() pushRow() end)
                end)
                if not ok then
                    logger.warn("ReadestBulkSync: keeper config push error", err)
                    pushRow()
                end
            else
                pushRow()
            end
        end

        if progress_changed then
            -- 消す側の正確な位置 (xpointer) を取得して引き継ぐ。
            -- 取得できなくても、ライブラリ行の進捗で引き継ぐ。
            local _pct, lib_page, lib_total =
                parseProgressLib(best_row.progress_lib)
            local ok, err = pcall(function()
                client:pullChanges(
                    { since = 0, type = "configs", book = best_row.hash,
                      meta_hash = best_row.meta_hash or keeper.meta_hash or "" },
                    guard(function(success, response, _status)
                        local config = success and type(response) == "table"
                            and response.configs and response.configs[1]
                        if config then
                            local _rp, rpage, rtotal = remotePercent(config)
                            applyAndPush(config.xpointer,
                                rpage or lib_page, rtotal or lib_total)
                        else
                            applyAndPush(nil, lib_page, lib_total)
                        end
                    end))
            end)
            if not ok then
                logger.warn("ReadestBulkSync: dedupe config pull error", err)
                applyAndPush(nil, lib_page, lib_total)
            end
        else
            applyAndPush(nil, nil, nil)
        end
    end

    -- 候補1冊を公式の手順で削除する。端末のファイルは消さない。
    -- cb(success:boolean)
    local function deleteCandidate(row, cb)
        local function tombstone()
            local now = math.floor(os.time() * 1000)
            local keep_local = row.file_path and is_file(row.file_path)
            pcall(function()
                store:upsertBook({
                    hash = row.hash,
                    title = row.title,
                    cloud_present = 0,
                    local_present = keep_local and 1 or 0,
                    deleted_at = now,
                    _force_cloud_present = true,
                    _clear_fields = { "uploaded_at" },
                })
            end)
            local tomb = {}
            for k, v in pairs(row) do tomb[k] = v end
            tomb.deleted_at = now
            tomb.updated_at = now
            tomb.uploaded_at = nil
            local ok, err = pcall(function()
                lib.syncbooks.pushBook(tomb, opts, guard(function(success)
                    cb(success and true or false)
                end))
            end)
            if not ok then
                logger.warn("ReadestBulkSync: tombstone push error", err)
                cb(false)
            end
        end
        if row.cloud_present == 1 or row.uploaded_at then
            local ok, err = pcall(function()
                lib.syncbooks.deleteCloudFiles(row, opts,
                    guard(function(success)
                        if success then
                            tombstone()
                        else
                            -- クラウドファイルを消せなかった本は
                            -- 墓標も送らない (中途半端に隠さない)
                            cb(false)
                        end
                    end))
            end)
            if not ok then
                logger.warn("ReadestBulkSync: deleteCloudFiles error", err)
                cb(false)
            end
        else
            tombstone()
        end
    end

    local function deletePhase(plan)
        local counts = { deleted = 0, failed = 0, merged = 0 }
        local progress = ProgressReporter:new(
            "重複書籍を削除中…", plan.candidates, "冊")
        local group_index, cand_index = 1, 1
        local done_count = 0
        local function stepGroup()
            if group_index > #plan.groups then
                progress:close()
                finish(string.format(
                    "重複整理完了\n重複: %d 組（残した本 %d 冊）\n"
                    .. "削除成功: %d 冊\n削除失敗: %d 冊\n"
                    .. "進捗・状態を引き継いだ組: %d 組\n\n"
                    .. "端末のファイルは消していません。\n"
                    .. "消した本のハイライト・メモは引き継がれていません。",
                    #plan.groups, #plan.groups,
                    counts.deleted, counts.failed, counts.merged))
                return
            end
            local group = plan.groups[group_index]
            progress:update(done_count, group.title)
            mergeIntoKeeper(group, guard(function(merged)
                if merged then counts.merged = counts.merged + 1 end
                cand_index = 1
                local function stepCand()
                    if cand_index > #group.candidates then
                        group_index = group_index + 1
                        UIManager:nextTick(stepGroup)
                        return
                    end
                    local row = group.candidates[cand_index]
                    progress:update(done_count, row.title)
                    cand_index = cand_index + 1
                    deleteCandidate(row, guard(function(success)
                        if success then
                            counts.deleted = counts.deleted + 1
                        else
                            counts.failed = counts.failed + 1
                        end
                        done_count = done_count + 1
                        progress:update(done_count,
                            group.candidates[cand_index]
                            and group.candidates[cand_index].title)
                        UIManager:nextTick(stepCand)
                    end))
                end
                stepCand()
            end))
        end
        stepGroup()
    end

    local function afterLibraryPull()
        local rows = store:listBooks({})
        local plan = self:planDedupe(rows)
        if #plan.groups == 0 then
            local text = string.format(
                "Readestライブラリ %d 冊に、重複は見つかりませんでした。",
                #rows)
            if plan.skipped_current > 0 then
                text = text .. string.format(
                    "\n※ 開いている本を含む %d 組は除外しました。",
                    plan.skipped_current)
            end
            finish(text)
            return
        end
        local plan_text = dedupePlanText(plan, #rows)
        if not delete_mode then
            finish(plan_text .. "\n\n検出のみのため、削除はしていません。\n"
                .. "消す場合は「重複を検出して削除する」を実行してください。")
            return
        end
        -- 削除は取り消しにくいため、検出結果を見せて改めて確認する
        self:hideInputShield()
        UIManager:show(ConfirmBox:new{
            dismissable = false,
            text = plan_text .. "\n\n"
                .. "削除候補のクラウドファイル（本文・表紙）を消し、\n"
                .. "ライブラリからも外します。端末のファイルは消しません。\n"
                .. "進んだ進捗と読書状態は残す本へ引き継ぎますが、\n"
                .. "ハイライト・メモは引き継がれません。\n"
                .. "※ クラウドファイルの削除は取り消せません\n"
                .. "（同じファイルを再登録・再アップロードすれば戻せます）。\n"
                .. "削除中は画面を操作できません。",
            ok_text = "削除する",
            cancel_text = "中止",
            other_buttons = { {
                {
                    text = "検出のみで終了",
                    callback = function()
                        finish(plan_text
                            .. "\n\n検出のみのため、削除はしていません。")
                    end,
                },
            } },
            ok_callback = guard(function()
                self:showInputShield()
                deletePhase(plan)
            end),
            cancel_callback = function()
                finish("重複整理を中止しました。\n削除はしていません。")
            end,
        })
    end

    local ok_dispatch, dispatch_err = pcall(function()
        local progress = ProgressReporter:new(
            "Readestライブラリを取得中…", nil, "冊")
        local function doPull()
            lib.syncbooks.pullBooks({
                sync_auth = lib.auth,
                sync_path = lib.path,
                settings = lib.settings,
                store = store,
            }, guard(function(success, msg, _status)
                progress:close()
                if not success then
                    finish("Readestライブラリの取得に失敗しました。\n"
                        .. tostring(msg or "")
                        .. "\n公式プラグインでログイン状態を確認してください。")
                    return
                end
                afterLibraryPull()
            end))
        end
        if type(lib.auth.withFreshToken) == "function" then
            lib.auth:withFreshToken(lib.settings, lib.path, guard(function(ok)
                if not ok then
                    progress:close()
                    finish("Readestのログインが切れているようです。\n"
                        .. "先にツール → Readest からログインしてください。")
                    return
                end
                doPull()
            end))
        else
            doPull()
        end
    end)
    if not ok_dispatch then
        logger.warn("ReadestBulkSync: dedupe dispatch error", dispatch_err)
        finish("重複整理を開始できませんでした。\nもう一度実行してください。")
    end
end



return ReadestBulkSync
