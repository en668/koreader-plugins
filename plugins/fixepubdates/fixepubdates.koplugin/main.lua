--[[--
EPUBの異常な更新日時を検出・修正する単体プラグイン

SDカード (FAT32/exFAT) に保存したEPUBの更新日時が、未来の日付や
1997年のような初期値などの異常値になることがある (Bigme B6 等の
Android端末で、再起動したタイミングでたまに気づく、という報告)。
本プラグインは対象フォルダ配下のEPUBを走査し、
「1日以上未来」「2000年より前」「日時が読めない/初期値」を
異常として検出する。正常な日時は記録しておき、異常になった
場合は記録していた日時へ戻す。記録が無い場合のみ現在時刻へ直す。
正常な日時のファイル自体には触らない。
起動時チェックは既定で「通知のみ」(異常があるときだけ知らせ、
正常なときは何も出さない)。自動修正・オフも選べる。
実行中はモーダル表示で操作できず、進み具合を表示する。

他のプラグインへの依存はない。対象フォルダはホームフォルダ、
追加で指定したフォルダ、開いている本のフォルダ。

@module koplugin.FixEpubDates
--]]--

local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local ok_input, InputContainer = pcall(require, "ui/widget/container/inputcontainer")
if not ok_input then InputContainer = nil end
local ok_progressbar, ProgressbarDialog = pcall(require, "ui/widget/progressbardialog")
if not ok_progressbar then ProgressbarDialog = nil end
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
-- 日時記録用。読めない環境でも従来どおり現在時刻への修正は使えるよう、
-- 必須にはしない。
local ok_datastorage, DataStorage = pcall(require, "datastorage")
if not ok_datastorage then DataStorage = nil end
local ok_luasettings, LuaSettings = pcall(require, "luasettings")
if not ok_luasettings then LuaSettings = nil end
local ok_util, util = pcall(require, "util")
if not ok_util then util = nil end

local FixEpubDates = WidgetContainer:extend{
    name = "fixepubdates",
    is_doc_only = false, -- ファイルブラウザでも読書中でも使える
}

do
    local function insert_into_tools(order)
        if type(order) ~= "table" or type(order.tools) ~= "table" then return end
        for _, key in ipairs(order.tools) do
            if key == "fix_epub_dates" then return end
        end
        table.insert(order.tools, "fix_epub_dates")
    end
    local ok_r, reader_order = pcall(require, "ui/elements/reader_menu_order")
    if ok_r then insert_into_tools(reader_order) end
    local ok_f, fm_order = pcall(require, "ui/elements/filemanager_menu_order")
    if ok_f then insert_into_tools(fm_order) end
end

function FixEpubDates:init()
    self.ui.menu:registerToMainMenu(self)
    self:maybeStartupDateCheck()
end

function FixEpubDates:addToMainMenu(menu_items)
    menu_items.fix_epub_dates = {
        text = "EPUBの異常な日時を修正",
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = "異常な日時を検出のみ（修正しない）",
                callback = function() self:confirmDateFix(false) end,
            },
            {
                text = "異常な日時を検出して修正する",
                callback = function() self:confirmDateFix(true) end,
            },
            {
                text_func = function()
                    local mode = self:dateCheckMode()
                    local label = mode == "auto" and "自動で修正"
                        or mode == "notify" and "通知のみ"
                        or "オフ"
                    return "起動時チェック: " .. label
                end,
                sub_item_table = {
                    {
                        text = "オフ",
                        checked_func = function()
                            return self:dateCheckMode() == "off"
                        end,
                        callback = function() self:setDateCheckMode("off") end,
                    },
                    {
                        text = "通知のみ（確認してから修正）",
                        checked_func = function()
                            return self:dateCheckMode() == "notify"
                        end,
                        callback = function() self:setDateCheckMode("notify") end,
                    },
                    {
                        text = "自動で修正",
                        checked_func = function()
                            return self:dateCheckMode() == "auto"
                        end,
                        callback = function() self:setDateCheckMode("auto") end,
                    },
                },
            },
            {
                text = "記録した日時をリセット",
                callback = function() self:confirmResetDateRecords() end,
            },
            {
                text = "走査対象フォルダを表示",
                callback = function() self:showRoots() end,
            },
            {
                text = "対象フォルダを追加",
                callback = function() self:addCustomRoot() end,
            },
            {
                text = "追加した対象フォルダを解除",
                callback = function() self:clearCustomRoots() end,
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


----------------------------------------------------------------------
-- 実行中の入力ロック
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

function FixEpubDates:showInputShield()
    if self._input_shield or not InputShield then return end
    local ok, shield = pcall(function() return InputShield:new{} end)
    if ok and shield then
        self._input_shield = shield
        UIManager:show(shield)
    else
        logger.warn("FixEpubDates: input shield unavailable", shield)
    end
end

function FixEpubDates:hideInputShield()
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
-- InfoMessage を差し替えて「何冊中何冊・何%・書籍名」を表示する。
-- 処理は1冊 (または1チャンク) ごとに UIManager:nextTick で
-- 区切るので、表示が更新され画面が固まらない。
-- どちらもモーダルで、タップしても消えず下の画面も操作できない。
----------------------------------------------------------------------

local ProgressReporter = {}
ProgressReporter.__index = ProgressReporter

-- total が nil の場合は件数だけを表示する (履歴Pullなど総数不明時)
function ProgressReporter:new(title, total, unit)
    local self = setmetatable({
        title = title, total = total, unit = unit or "冊",
        done = 0, label = nil, dialog = nil, last_shown = 0,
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
        lines[#lines + 1] = string.format("%d / %d %s（%d%%）",
            self.done, self.total, self.unit, self:percent() or 0)
    else
        lines[#lines + 1] = string.format("%d %s 処理済み", self.done, self.unit)
    end
    if self.label and self.label ~= "" then
        lines[#lines + 1] = self.label
    end
    return table.concat(lines, "\n")
end

function ProgressReporter:render(force)
    local now = os.time()
    -- e-ink の再描画を抑えるため、InfoMessage 方式は1秒に1回まで。
    -- ただし最初と最後 (done == total) は必ず表示する。
    if not force and not ProgressbarDialog
            and now == self.last_shown
            and self.done ~= self.total then
        return
    end
    self.last_shown = now
    if ProgressbarDialog and self.total and self.total > 0 then
        if not self.dialog then
            local ok, dialog = pcall(function()
                return ProgressbarDialog:new{
                    title = self.title,
                    subtitle = string.format("全 %d %s", self.total, self.unit),
                    progress_max = self.total,
                    refresh_time_seconds = 1,
                    modal = true, -- タップを下の画面へ通さない
                }
            end)
            if ok and dialog then
                self.dialog = dialog
                self.is_progressbar = true
                dialog:show()
            end
        end
        if self.dialog then
            pcall(function() self.dialog:reportProgress(self.done) end)
            return
        end
    end
    if self.dialog then
        UIManager:close(self.dialog)
        self.dialog = nil
        self.is_progressbar = false
    end
    self.dialog = InfoMessage:new{
        text = self:text(),
        dismissable = false, -- タップ/キーで消えない
        modal = true,
    }
    UIManager:show(self.dialog)
end

-- done 件まで終わったことと、次に処理する対象の名前を伝える
function ProgressReporter:update(done, label)
    if done == self.done and label == self.label then return end
    self.done = done
    self.label = label
    self:render(false)
end

function ProgressReporter:close()
    if self.dialog then
        if self.is_progressbar and self.dialog.close then
            pcall(function() self.dialog:close() end)
        else
            UIManager:close(self.dialog)
        end
        self.dialog = nil
        self.is_progressbar = false
    end
end

----------------------------------------------------------------------

----------------------------------------------------------------------
-- EPUBの異常な日時 (mtime) の検出と修正
--
-- Bigme B6 等の Android 端末で SDカード (FAT32/exFAT) に保存した
-- EPUB の更新日時が、未来の日付や 1997年 のような異常値になる
-- ことがある。同期・ダウンロード系のアプリが日時を明示的に
-- 設定しない場合、日時は端末/ファイルシステム任せになり、
-- 同期アプリが元の日時を保持しようとして失敗したり、
-- FAT のローカル時刻解釈がずれたりすると異常値が残りうる。
-- KOReader のファイル情報表示は lfs.attributes の modification を
-- そのまま表示する (filemanagerbookinfo.lua)。
--
-- 正常な日時は settings/fixepubdates_dates.lua に記録する。
-- 主キーは正規化したパス。移動・改名にも追えるよう、補助情報として
-- partial_md5、ファイル名、サイズも保存する。題名・著者はEPUBを
-- 開いてメタデータを読む必要があり走査が重くなるため使わない。
-- 異常時は記録日時を優先し、記録が無い場合だけ現在時刻へ直す。
--
-- 記録日時への復元は lfs.touch(path, target, target) で明示指定する。
-- 任意の日時を指定する utime は Android の外部ストレージで
-- 権限エラー (EPERM) になりやすいが、記録がある場合に現在時刻へ
-- 勝手に落とすことはしない。記録が無い場合の現在時刻修正では、
-- まず lfs.touch(path) (引数なし = 現在時刻) を試し、次に明示指定する。
-- SDカード上で実際に効くかは端末依存のため、直せなかった件数を
-- 正直に表示する。
----------------------------------------------------------------------

local DATE_FIX_MIN_TIME = 946684800 -- 2000-01-01T00:00:00Z
local DATE_FIX_FUTURE_GRACE = 86400 -- 未来判定の猶予 (時差・FATの丸め対策)
local DATE_FIX_MAX_SCAN = 30000
local DATE_FIX_MAX_DEPTH = 12
local DATE_RECORD_FILE = "fixepubdates_dates.lua"
local DATE_RECORD_MAX = 60000
local DATE_RECORD_MISSING_RETENTION = 180 * 86400
local DATE_RECORD_TOLERANCE = 2 -- FATの2秒単位の丸めを許容する

-- 異常な mtime か。戻り値: boolean, 理由文字列
function FixEpubDates:abnormalMtime(mtime, now)
    now = now or os.time()
    if type(mtime) ~= "number" or mtime ~= mtime then
        return true, "日時が読めない"
    end
    if mtime <= 0 then
        return true, "日時が初期値"
    end
    if mtime < DATE_FIX_MIN_TIME then
        return true, "2000年より前"
    end
    if mtime > now + DATE_FIX_FUTURE_GRACE then
        return true, "未来の日付"
    end
    return false
end

local function format_mtime(mtime)
    if type(mtime) ~= "number" or mtime <= 0 or mtime > 4102444800 then
        return "不明 (" .. tostring(mtime) .. ")"
    end
    local ok, text = pcall(os.date, "%Y-%m-%d %H:%M", mtime)
    return (ok and text) or tostring(mtime)
end

----------------------------------------------------------------------
-- 正常な日時の記録
--
-- 記録は settings/fixepubdates_dates.lua に保存する。
-- records[正規化パス] = {
--   path, mtime, size, name, hash, recorded_at, last_seen
-- }
-- 正常な日時だけを記録し、異常値では決して上書きしない。
-- 内容が同じ (partial_md5 とサイズが同じ) のに日時だけが記録と
-- 大きく違う場合は、未来/過去へのずれとして復元対象にする。
-- 内容が変わった正常な更新は新しい日時で記録を更新する。
----------------------------------------------------------------------

local function basename(path)
    return type(path) == "string" and path:match("([^/]+)$") or path
end

local function valid_record_mtime(self, mtime, now)
    return type(mtime) == "number" and not self:abnormalMtime(mtime, now)
end

function FixEpubDates:dateRecordPath()
    if not DataStorage or type(DataStorage.getSettingsDir) ~= "function" then
        return nil
    end
    local ok, dir = pcall(function() return DataStorage:getSettingsDir() end)
    if not ok or type(dir) ~= "string" or dir == "" then return nil end
    return dir:gsub("/+$", "") .. "/" .. DATE_RECORD_FILE
end

function FixEpubDates:loadDateRecords(force)
    if self._date_records and not force then
        return self._date_records
    end
    local records = {}
    self._date_records = records
    self._date_records_settings = nil
    self._date_records_dirty = false
    self._date_records_load_failed = false
    if not LuaSettings or type(LuaSettings.open) ~= "function" then
        self._date_records_load_failed = true
        return records
    end
    local path = self:dateRecordPath()
    if not path then
        self._date_records_load_failed = true
        return records
    end
    local ok, settings = pcall(LuaSettings.open, LuaSettings, path)
    if not ok or not settings then
        logger.warn("FixEpubDates: date records open failed", settings)
        self._date_records_load_failed = true
        return records
    end
    self._date_records_settings = settings
    local ok_read, raw = pcall(function()
        return settings:readSetting("records")
    end)
    if not ok_read then
        logger.warn("FixEpubDates: date records read failed", raw)
        self._date_records_load_failed = true
        return records
    end
    if raw == nil then return records end
    if type(raw) ~= "table" then
        logger.warn("FixEpubDates: date records are not a table")
        self._date_records_load_failed = true
        return records
    end
    local now = os.time()
    for key, raw_record in pairs(raw) do
        if type(key) == "string" and key ~= ""
                and type(raw_record) == "table"
                and valid_record_mtime(self, raw_record.mtime, now) then
            local last_seen = type(raw_record.last_seen) == "number"
                and raw_record.last_seen or nil
            local recorded_at = type(raw_record.recorded_at) == "number"
                and raw_record.recorded_at or nil
            if not last_seen and not recorded_at then
                last_seen = now
                self._date_records_dirty = true
            end
            records[key] = {
                path = type(raw_record.path) == "string"
                    and raw_record.path ~= "" and raw_record.path or key,
                mtime = raw_record.mtime,
                size = type(raw_record.size) == "number"
                    and raw_record.size >= 0 and raw_record.size or nil,
                name = type(raw_record.name) == "string"
                    and raw_record.name ~= "" and raw_record.name
                    or basename(key),
                hash = type(raw_record.hash) == "string"
                    and raw_record.hash ~= "" and #raw_record.hash <= 128
                    and raw_record.hash or nil,
                recorded_at = recorded_at,
                last_seen = last_seen,
            }
        end
    end
    return records
end

function FixEpubDates:saveDateRecords()
    if not self._date_records_dirty then return true end
    if self._date_records_load_failed
            or not self._date_records_settings then
        return false
    end
    local ok, err = pcall(function()
        self._date_records_settings:saveSetting("version", 1)
        self._date_records_settings:saveSetting(
            "records", self._date_records or {})
        self._date_records_settings:saveSetting("updated_at", os.time())
        self._date_records_settings:flush()
    end)
    if not ok then
        logger.warn("FixEpubDates: save date records failed", err)
        return false
    end
    self._date_records_dirty = false
    return true
end

function FixEpubDates:dateRecordCount()
    local records = self:loadDateRecords()
    local count = 0
    for _ in pairs(records) do count = count + 1 end
    return count
end

local function hash_size_key(hash, size)
    if type(hash) ~= "string" or hash == "" or type(size) ~= "number" then
        return nil
    end
    return hash .. "\0" .. tostring(size)
end

local function name_size_key(name, size)
    if type(name) ~= "string" or name == "" or type(size) ~= "number" then
        return nil
    end
    return name .. "\0" .. tostring(size)
end

-- 移動・改名した本を引くための索引。走査開始時と、正常な本の
-- 記録が終わった後の異常解決時に作り直す。
function FixEpubDates:buildDateRecordIndexes()
    local by_hash, by_name = {}, {}
    for key, record in pairs(self:loadDateRecords()) do
        local hk = hash_size_key(record.hash, record.size)
        if hk then
            by_hash[hk] = by_hash[hk] or {}
            table.insert(by_hash[hk], key)
        end
        local nk = name_size_key(record.name, record.size)
        if nk then
            by_name[nk] = by_name[nk] or {}
            table.insert(by_name[nk], key)
        end
    end
    self._date_record_by_hash = by_hash
    self._date_record_by_name = by_name
end

function FixEpubDates:partialHash(path)
    if not util or type(util.partialMD5) ~= "function" then return nil end
    self._hash_computations = (self._hash_computations or 0) + 1
    local ok, hash = pcall(util.partialMD5, path)
    if ok and type(hash) == "string" and hash ~= "" and #hash <= 128 then
        return hash
    end
    return nil
end

-- 記録候補の中から使う1件を選ぶ。同じ日時なら最新確認のものを、
-- 日時が割れている場合は曖昧として nil を返す (誤復元防止)。
-- ただし require_unique=false の場合は最新確認のものを優先する。
function FixEpubDates:chooseDateRecord(keys, now, require_unique)
    if type(keys) ~= "table" or #keys == 0 then return nil end
    local records = self:loadDateRecords()
    local best_key, best_record, distinct_mtime = nil, nil, nil
    local ambiguous = false
    for _, key in ipairs(keys) do
        local record = records[key]
        if record and valid_record_mtime(self, record.mtime, now) then
            if distinct_mtime == nil then
                distinct_mtime = record.mtime
            elseif math.abs(record.mtime - distinct_mtime)
                    > DATE_RECORD_TOLERANCE then
                ambiguous = true
            end
            local seen = record.last_seen or record.recorded_at or 0
            local best_seen = best_record
                and (best_record.last_seen or best_record.recorded_at or 0)
                or -1
            if not best_record or seen > best_seen then
                best_key, best_record = key, record
            end
        end
    end
    if require_unique and ambiguous then return nil end
    return best_record, best_key
end

-- 異常な本について、記録日時を探す。
-- 優先順位: 同じパス > partial_md5+サイズ > ファイル名+サイズ (一意な場合)
function FixEpubDates:findRecordedDate(item, now)
    now = now or os.time()
    local records = self:loadDateRecords()
    local key = canonical(item.path)
    local record = key and records[key]
    if record and valid_record_mtime(self, record.mtime, now) then
        return record.mtime, key, "path"
    end
    if not self._date_record_by_hash then
        self:buildDateRecordIndexes()
    end
    local hash = item.hash
    if not hash and next(self._date_record_by_hash) ~= nil then
        hash = self:partialHash(item.path)
    end
    item.hash = hash
    local hk = hash_size_key(hash, item.size)
    if hk then
        local found, found_key = self:chooseDateRecord(
            self._date_record_by_hash[hk], now, false)
        if found then return found.mtime, found_key, "hash" end
    end
    local nk = name_size_key(item.name, item.size)
    if nk then
        local found, found_key = self:chooseDateRecord(
            self._date_record_by_name[nk], now, true)
        if found then return found.mtime, found_key, "name" end
    end
    return nil
end

-- 正常な日時を記録する。異常値はここでは決して受け付けない。
-- hash は新規・内容変更が疑われる場合だけ計算済みのものを渡す。
function FixEpubDates:recordNormalDate(path, name, mtime, size, hash, now)
    now = now or os.time()
    if self:abnormalMtime(mtime, now) then return false end
    local records = self:loadDateRecords()
    local key = canonical(path) or path
    local existing = records[key]
    if existing
            and math.abs((existing.mtime or 0) - mtime)
                <= DATE_RECORD_TOLERANCE
            and existing.size == size
            and existing.name == name
            and (not hash or existing.hash == hash) then
        -- 同じ記録の確認だけなら、保存を毎回走らせないよう
        -- last_seen は1日に1回程度だけ更新する。
        if not existing.last_seen or now - existing.last_seen >= 86400 then
            existing.last_seen = now
            self._date_records_dirty = true
        end
        return true
    end
    records[key] = {
        path = key,
        mtime = mtime,
        size = size,
        name = name,
        hash = hash or (existing and existing.size == size
            and existing.hash or nil),
        recorded_at = existing and existing.mtime == mtime
            and existing.recorded_at or now,
        last_seen = now,
    }
    self._date_records_dirty = true
    return true
end

-- 走査で見つけたEPUBを分類する。
-- 戻り値: 異常なら item テーブル、正常なら nil。
-- 正常な日時はこの中で記録する。異常値では記録を上書きしない。
function FixEpubDates:classifyAndRecordFile(path, name, mtime, size, now)
    now = now or os.time()
    local records = self:loadDateRecords()
    local key = canonical(path) or path
    local existing = records[key]
    local bad, reason = self:abnormalMtime(mtime, now)
    if bad then
        return {
            path = path, name = name, mtime = mtime, size = size,
            reason = reason,
        }
    end

    local hash
    local needs_hash = not existing
        or existing.size ~= size
        or math.abs((existing.mtime or 0) - mtime) > DATE_RECORD_TOLERANCE
        or not existing.hash
    if needs_hash then
        hash = self:partialHash(path)
    else
        hash = existing.hash
    end

    if existing and valid_record_mtime(self, existing.mtime, now)
            and math.abs(mtime - existing.mtime) > DATE_RECORD_TOLERANCE
            and existing.size == size and existing.hash and hash
            and existing.hash == hash then
        -- 内容は同じなのに日時だけ未来/過去へずれている。
        return {
            path = path, name = name, mtime = mtime, size = size,
            hash = hash, reason = "記録した日時と異なる",
            recorded_mtime = existing.mtime, record_key = key,
        }
    end

    if not existing and hash then
        -- 移動してきた本で、元の場所の記録と内容が同じなのに
        -- 日時だけずれている場合も復元対象にする。
        -- 元の場所にも本が残っている場合は複製とみなし対象にしない。
        if not self._date_record_by_hash then
            self:buildDateRecordIndexes()
        end
        local hk = hash_size_key(hash, size)
        local keys = hk and self._date_record_by_hash[hk]
        if keys then
            local missing_keys = {}
            for _, old_key in ipairs(keys) do
                if old_key ~= key and not is_file(old_key) then
                    table.insert(missing_keys, old_key)
                end
            end
            local old_record, old_key =
                self:chooseDateRecord(missing_keys, now, false)
            if old_record and math.abs(mtime - old_record.mtime)
                    > DATE_RECORD_TOLERANCE then
                return {
                    path = path, name = name, mtime = mtime, size = size,
                    hash = hash, reason = "記録した日時と異なる",
                    recorded_mtime = old_record.mtime,
                    record_key = old_key,
                }
            end
        end
    end

    self:recordNormalDate(path, name, mtime, size, hash, now)
    return nil
end

-- 異常な本すべてについて、記録日時で直すか現在時刻で直すか決める。
function FixEpubDates:resolveRecordedDates(abnormal, now)
    now = now or os.time()
    -- 走査中に記録した正常な複製からも引けるよう索引を作り直す。
    self:buildDateRecordIndexes()
    local recorded_count, now_count = 0, 0
    for _, item in ipairs(abnormal) do
        if not item.recorded_mtime then
            local recorded_mtime, record_key =
                self:findRecordedDate(item, now)
            item.recorded_mtime = recorded_mtime
            item.record_key = record_key
        end
        if item.recorded_mtime
                and valid_record_mtime(self, item.recorded_mtime, now) then
            item.fix_source = "record"
            recorded_count = recorded_count + 1
        else
            item.recorded_mtime = nil
            item.record_key = nil
            item.fix_source = "now"
            now_count = now_count + 1
        end
    end
    return recorded_count, now_count
end

local function path_under_root(path, root)
    if path == root then return true end
    local prefix = root == "/" and "/" or root .. "/"
    return path:sub(1, #prefix) == prefix
end

-- 記録が肥大化しないよう整理する。
-- 走査対象配下で長期間見当たらない記録と、上限を超えた古い記録を消す。
-- 今回の異常な本の復元元になっている記録は消さない。
function FixEpubDates:pruneDateRecords(roots, seen_keys, protected_keys,
        truncated, now)
    now = now or os.time()
    local records = self:loadDateRecords()
    local canonical_roots = {}
    for _, root in ipairs(roots or {}) do
        table.insert(canonical_roots, canonical(root) or root)
    end
    if not truncated then
        for key, record in pairs(records) do
            if not seen_keys[key] and not protected_keys[key] then
                local under_root = false
                for _, root in ipairs(canonical_roots) do
                    if path_under_root(key, root) then
                        under_root = true
                        break
                    end
                end
                local last_seen = record.last_seen or record.recorded_at or 0
                if under_root and not is_file(key)
                        and now - last_seen
                            >= DATE_RECORD_MISSING_RETENTION then
                    records[key] = nil
                    self._date_records_dirty = true
                end
            end
        end
    end
    local count = 0
    for _ in pairs(records) do count = count + 1 end
    if count > DATE_RECORD_MAX then
        local candidates = {}
        for key, record in pairs(records) do
            if not seen_keys[key] and not protected_keys[key] then
                table.insert(candidates, {
                    key = key,
                    last_seen = record.last_seen or record.recorded_at or 0,
                })
            end
        end
        table.sort(candidates, function(a, b)
            return a.last_seen < b.last_seen
        end)
        for _, candidate in ipairs(candidates) do
            if count <= DATE_RECORD_MAX then break end
            records[candidate.key] = nil
            count = count - 1
            self._date_records_dirty = true
        end
    end
end

-- 修正に成功した本の記録を現在の場所・日時へそろえる。
-- 移動元の記録は、元の場所に本が無ければ移行として消す。
function FixEpubDates:updateRecordAfterFix(item, actual_mtime, source, now)
    now = now or os.time()
    local records = self:loadDateRecords()
    local key = canonical(item.path) or item.path
    local record_mtime = actual_mtime
    if source == "record" and item.recorded_mtime
            and math.abs((actual_mtime or 0) - item.recorded_mtime)
                > DATE_RECORD_TOLERANCE then
        -- ファイルシステム側で時差分ずれて書かれた場合も、
        -- 本来の記録日時は保持して次回も同じ日時へ戻せるようにする。
        record_mtime = item.recorded_mtime
    end
    if not valid_record_mtime(self, record_mtime, now) then return end
    local hash = item.hash or self:partialHash(item.path)
    records[key] = {
        path = key,
        mtime = record_mtime,
        size = item.size,
        name = item.name,
        hash = hash,
        recorded_at = now,
        last_seen = now,
    }
    self._date_records_dirty = true
    if item.record_key and item.record_key ~= key
            and not is_file(item.record_key) then
        records[item.record_key] = nil
    end
end

function FixEpubDates:confirmResetDateRecords()
    if self._running then
        showInfo("日時の検出・修正を実行中です。終わるまでお待ちください。", 3)
        return
    end
    self:loadDateRecords(true)
    local count = self:dateRecordCount()
    if count == 0 and not self._date_records_load_failed then
        showInfo("記録した日時はまだありません。\n"
            .. "正常な日時のEPUBを走査すると記録されます。", 5)
        return
    end
    UIManager:show(ConfirmBox:new{
        text = "記録した日時（" .. count .. " 冊分）を\n"
            .. "すべてリセットしますか？\n\n"
            .. "EPUBファイル自体は変更されません。\n"
            .. "リセット後は、正常な日時を再び走査して\n"
            .. "記録するまで、異常な日時は現在時刻へ修正されます。",
        ok_text = "リセットする",
        ok_callback = function()
            self._date_records = {}
            self._date_records_dirty = true
            local saved = false
            if self._date_records_load_failed then
                -- 壊れた記録ファイルは削除して作り直せるようにする。
                local path = self:dateRecordPath()
                if path and os.remove then
                    local ok_remove = os.remove(path)
                    saved = ok_remove or not is_file(path)
                end
                if saved then
                    self._date_records_load_failed = false
                    self._date_records_settings = nil
                    self._date_records_dirty = false
                    self:loadDateRecords(true)
                end
            else
                saved = self:saveDateRecords()
            end
            self._date_record_by_hash = nil
            self._date_record_by_name = nil
            if saved then
                showInfo("記録した日時をリセットしました。", 3)
            else
                showInfo("記録した日時をリセットできませんでした。", 5)
            end
        end,
    })
end

-- 1ファイルの異常な日時を直す。記録日時があればそれを優先し、
-- 無い場合だけ現在時刻へ直す。
-- 戻り値: ok, changed, source ("record"/"now"/"none"), actual_mtime
function FixEpubDates:fixAbnormalMtime(path, now, recorded_mtime)
    now = now or os.time()
    local mtime = lfs.attributes(path, "modification")
    local current_bad = self:abnormalMtime(mtime, now)
    local discrepancy = recorded_mtime
        and valid_record_mtime(self, recorded_mtime, now)
        and type(mtime) == "number"
        and math.abs(mtime - recorded_mtime) > DATE_RECORD_TOLERANCE
    if not current_bad and not discrepancy then
        return true, false, "none", mtime
    end
    if type(lfs.touch) ~= "function" then
        return false, false, recorded_mtime and "record" or "now", mtime
    end
    if recorded_mtime
            and valid_record_mtime(self, recorded_mtime, now) then
        -- 記録がある場合は記録日時だけを指定する。
        -- 失敗しても現在時刻へは落とさない。
        pcall(function()
            return lfs.touch(path, recorded_mtime, recorded_mtime)
        end)
        mtime = lfs.attributes(path, "modification")
        if type(mtime) == "number"
                and not self:abnormalMtime(mtime, os.time())
                and math.abs(mtime - recorded_mtime) <= 86400 then
            return true, true, "record", mtime
        end
        logger.warn("FixEpubDates: recorded mtime restore failed",
            path, recorded_mtime, mtime)
        return false, false, "record", mtime
    end
    -- 記録が無い場合のみ現在時刻へ。まず引数なし
    -- (Android外部ストレージでも通りやすい形)、次に明示指定を試す。
    pcall(function() return lfs.touch(path) end)
    mtime = lfs.attributes(path, "modification")
    if self:abnormalMtime(mtime, os.time()) then
        pcall(function() return lfs.touch(path, now, now) end)
        mtime = lfs.attributes(path, "modification")
    end
    if self:abnormalMtime(mtime, os.time()) then
        logger.warn("FixEpubDates: mtime fix failed", path, mtime)
        return false, false, "now", mtime
    end
    return true, true, "now", mtime
end

-- 走査対象フォルダ: ホームフォルダ、追加で指定したフォルダ、
-- 開いている本のフォルダ。重複と存在しないものは除く。
function FixEpubDates:customRoots()
    local roots = G_reader_settings:readSetting("fixepubdates_roots")
    if type(roots) ~= "table" then return {} end
    local out = {}
    for _, dir in ipairs(roots) do
        if type(dir) == "string" and dir ~= "" then
            table.insert(out, dir)
        end
    end
    return out
end

function FixEpubDates:dateFixRoots()
    local roots, seen = {}, {}
    local function add(dir)
        if type(dir) ~= "string" or dir == "" then return end
        dir = dir:gsub("/+$", "")
        if dir == "" then dir = "/" end
        local key = canonical(dir)
        if not seen[key] and is_dir(dir) then
            seen[key] = true
            table.insert(roots, dir)
        end
    end
    add(G_reader_settings:readSetting("home_dir"))
    for _, dir in ipairs(self:customRoots()) do add(dir) end
    local current_file = self.ui.document and self.ui.document.file
    if current_file then add(current_file:match("^(.*)/[^/]+$")) end
    return roots
end

-- 対象フォルダを追加する (PathChooser が使える環境のみ)。
-- ホームフォルダ外 (SDカードの別フォルダ等) を走査したい場合用。
function FixEpubDates:addCustomRoot()
    local ok, PathChooser = pcall(require, "ui/widget/pathchooser")
    if not ok or not PathChooser then
        showInfo("このKOReaderではフォルダ選択が使えません。\n"
            .. "ホームフォルダを設定して使ってください。", 6)
        return
    end
    local start = G_reader_settings:readSetting("home_dir")
    if not is_dir(start) then start = "/" end
    local chooser = PathChooser:new{
        title = "対象フォルダを追加",
        select_directory = true,
        select_file = false,
        show_files = false,
        path = start,
        onConfirm = function(dir)
            if type(dir) ~= "string" or dir == "" then return end
            dir = dir:gsub("/+$", "")
            if dir == "" then dir = "/" end
            local roots = self:customRoots()
            for _, existing in ipairs(roots) do
                if canonical(existing) == canonical(dir) then
                    showInfo("そのフォルダは既に対象に入っています。\n" .. dir, 4)
                    return
                end
            end
            table.insert(roots, dir)
            G_reader_settings:saveSetting("fixepubdates_roots", roots)
            showInfo("対象フォルダを追加しました。\n" .. dir, 4)
        end,
    }
    UIManager:show(chooser)
end

function FixEpubDates:clearCustomRoots()
    local roots = self:customRoots()
    if #roots == 0 then
        showInfo("追加した対象フォルダはありません。", 3)
        return
    end
    UIManager:show(ConfirmBox:new{
        text = "追加した対象フォルダ（" .. #roots .. " 件）を\n"
            .. "すべて解除しますか？\n"
            .. "ホームフォルダと開いている本のフォルダは\n"
            .. "引き続き対象になります。",
        ok_text = "解除する",
        ok_callback = function()
            G_reader_settings:saveSetting("fixepubdates_roots", {})
            showInfo("追加した対象フォルダを解除しました。", 3)
        end,
    })
end

function FixEpubDates:showRoots()
    local roots = self:dateFixRoots()
    if #roots == 0 then
        showInfo("走査するフォルダが決まっていません。\n"
            .. "ホームフォルダを設定するか、\n"
            .. "「対象フォルダを追加」で指定してください。", 6)
        return
    end
    local lines = { "走査対象フォルダ:" }
    for _, dir in ipairs(roots) do
        table.insert(lines, "・" .. dir)
    end
    showInfo(table.concat(lines, "\n"))
end

function FixEpubDates:confirmDateFix(fix_mode)
    if self._running then
        showInfo("日時の検出・修正を実行中です。終わるまでお待ちください。", 3)
        return
    end
    local roots = self:dateFixRoots()
    if #roots == 0 then
        showInfo("走査するフォルダが決まっていません。\n"
            .. "ファイルブラウザでホームフォルダを設定するか、\n"
            .. "「対象フォルダを追加」で指定してください。", 6)
        return
    end
    local lines = {
        "EPUBの更新日時が異常な値（未来の日付、2000年より前、",
        "1997年のような初期値など）になっていないか調べます。",
        "正常な日時は記録しておき、異常になった場合は",
        "記録していた日時へ戻します。",
        "",
        "対象フォルダ:",
    }
    for _, dir in ipairs(roots) do
        table.insert(lines, "・" .. dir)
    end
    table.insert(lines, "")
    if fix_mode then
        table.insert(lines, "異常な日時が見つかったら、内容を確認してから")
        table.insert(lines, "記録した日時へ修正します。記録が無い本だけ")
        table.insert(lines, "現在時刻へ修正します。この画面ではまだ直しません。")
        table.insert(lines, "※ 日時を変えると、同期アプリが「更新された」と")
        table.insert(lines, "　 判断して再同期する場合があります。")
    else
        table.insert(lines, "検出のみで、ファイルの修正はしません。")
        table.insert(lines, "正常な日時の記録だけ更新します。")
    end
    table.insert(lines, "正常な日時のファイル自体には触りません。")
    table.insert(lines, "実行中は画面を操作できません。")
    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = fix_mode and "検出する" or "検出のみ",
        ok_callback = function() self:runDateFix(fix_mode, roots) end,
    })
end

function FixEpubDates:runDateFix(fix_mode, roots, opts)
    opts = opts or {}
    self._running = true
    -- ファイルブラウザ側と読書画面側で別インスタンスが動くため、
    -- 走査のたびに記録を読み直して古いキャッシュで上書きしない。
    self:loadDateRecords(true)
    self:buildDateRecordIndexes()
    if not opts.quiet_scan then self:showInputShield() end
    local finished = false
    local record_save_failed = false
    local function finish(text)
        if finished then return end
        finished = true
        -- 中止・エラー経路でも、走査中に記録した正常な日時は保存する。
        if self._date_records_dirty and not self:saveDateRecords() then
            record_save_failed = true
        end
        self._running = false
        self:hideInputShield()
        if text and record_save_failed then
            text = text .. "\n\n※ 日時の記録を保存できませんでした。"
        end
        if text then showInfo(text) end
    end
    local function guard(fn)
        return function(...)
            local ok, err = pcall(fn, ...)
            if not ok then
                logger.warn("FixEpubDates: date fix error", err)
                finish("日時の検出・修正中にエラーが発生しました。\n"
                    .. "もう一度実行してください。")
            end
        end
    end

    local now = os.time()
    local scanned, abnormal, truncated = 0, {}, false
    local recorded_candidates, now_candidates = 0, 0
    local seen_files, seen_dirs = {}, {}
    local stack = {}
    for i = #roots, 1, -1 do
        table.insert(stack, { dir = roots[i], depth = 0 })
    end

    local function summary_lines()
        local lines = {
            string.format("EPUB %d 冊を調べました。", scanned),
            string.format("異常な日時: %d 冊", #abnormal),
        }
        if #abnormal > 0 then
            table.insert(lines, string.format(
                "記録した日時で修正: %d 冊／記録なし（現在時刻）: %d 冊",
                recorded_candidates, now_candidates))
        end
        local shown = math.min(#abnormal, 5)
        for i = 1, shown do
            local item = abnormal[i]
            if item.fix_source == "record" and item.recorded_mtime then
                table.insert(lines, string.format(
                    "・%s（%s、%s → 記録 %s）",
                    item.name, format_mtime(item.mtime), item.reason,
                    format_mtime(item.recorded_mtime)))
            else
                table.insert(lines, string.format(
                    "・%s（%s、%s → 記録なし）",
                    item.name, format_mtime(item.mtime), item.reason))
            end
        end
        if #abnormal > shown then
            table.insert(lines, string.format("…ほか %d 冊", #abnormal - shown))
        end
        if truncated then
            table.insert(lines, "※ 件数が多いため途中で打ち切りました。")
        end
        return lines
    end

    local function fixPhase()
        local progress = ProgressReporter:new(
            "異常な日時を修正中…", #abnormal, "冊")
        local index = 1
        local fixed_recorded, fixed_now, failed = 0, 0, 0
        local function step()
            local budget = 20
            while index <= #abnormal and budget > 0 do
                local item = abnormal[index]
                progress:update(index - 1, item.name)
                local ok, changed, source, actual_mtime =
                    self:fixAbnormalMtime(
                        item.path, os.time(), item.recorded_mtime)
                if ok and changed then
                    if source == "record" then
                        fixed_recorded = fixed_recorded + 1
                    else
                        fixed_now = fixed_now + 1
                    end
                    self:updateRecordAfterFix(
                        item, actual_mtime, source, os.time())
                elseif ok and not changed then
                    -- 走査後に正常へ戻っていた場合は記録だけそろえる。
                    local attr = lfs.attributes(item.path)
                    if attr then
                        self:recordNormalDate(item.path, item.name,
                            attr.modification, attr.size, item.hash,
                            os.time())
                    end
                elseif not ok then
                    failed = failed + 1
                end
                index = index + 1
                budget = budget - 1
            end
            progress:update(index - 1,
                abnormal[index] and abnormal[index].name)
            if index <= #abnormal then
                UIManager:nextTick(guard(step))
                return
            end
            progress:close()
            if self._date_records_dirty
                    and not self:saveDateRecords() then
                record_save_failed = true
            end
            local lines = summary_lines()
            table.insert(lines, "")
            table.insert(lines, string.format(
                "記録した日時で修正: %d 冊", fixed_recorded))
            table.insert(lines, string.format(
                "記録が無く現在時刻で修正: %d 冊", fixed_now))
            if failed > 0 then
                table.insert(lines, string.format(
                    "直せなかった本: %d 冊", failed))
                table.insert(lines,
                    "SDカード側で日時の変更が許可されていない")
                table.insert(lines,
                    "可能性があります（端末・保存場所依存）。")
                if fixed_recorded == 0 and recorded_candidates > 0 then
                    table.insert(lines,
                        "記録日時への復元は現在時刻への変更より")
                    table.insert(lines,
                        "許可されない場合があります。")
                end
            end
            finish(table.concat(lines, "\n"))
        end
        step()
    end

    local function afterScan()
        recorded_candidates, now_candidates =
            self:resolveRecordedDates(abnormal, now)
        local protected_keys = {}
        for _, item in ipairs(abnormal) do
            if item.record_key then protected_keys[item.record_key] = true end
        end
        self:pruneDateRecords(
            roots, seen_files, protected_keys, truncated, now)
        if self._date_records_dirty and not self:saveDateRecords() then
            record_save_failed = true
        end
        local lines = summary_lines()
        if opts.startup and #abnormal == 0 then
            finish(nil) -- 起動時チェックで異常なしなら何も出さない
            return
        end
        if opts.auto_fix and #abnormal > 0 then
            self:showInputShield()
            fixPhase()
            return
        end
        if not fix_mode then
            table.insert(lines, "")
            table.insert(lines,
                "検出のみのため、ファイルの修正はしていません。")
            table.insert(lines, "正常な日時の記録は更新しました。")
            if #abnormal > 0 then
                table.insert(lines,
                    "直す場合は「異常な日時を検出して修正する」を")
                table.insert(lines, "実行してください。")
            end
            finish(table.concat(lines, "\n"))
            return
        end
        if #abnormal == 0 then
            table.insert(lines, "")
            table.insert(lines, "直す必要のある本はありませんでした。")
            table.insert(lines, "正常な日時は記録しました。")
            finish(table.concat(lines, "\n"))
            return
        end
        -- 修正はファイル日時を変えるため、結果を見せて改めて確認する
        self:hideInputShield()
        UIManager:show(ConfirmBox:new{
            dismissable = false,
            text = (opts.startup
                    and "起動時チェックで異常な日時が見つかりました。\n\n" or "")
                .. table.concat(lines, "\n") .. "\n\n"
                .. "記録がある本は記録した日時へ、記録が無い本は\n"
                .. "現在時刻へ修正しますか？\n"
                .. "本文や読書位置には影響しません。\n"
                .. "※ 同期アプリが「更新された」と判断して\n"
                .. "　 再同期する場合があります。\n"
                .. "修正中は画面を操作できません。",
            ok_text = "修正する",
            cancel_text = "中止",
            other_buttons = { {
                {
                    text = "検出のみで終了",
                    callback = function()
                        finish(table.concat(lines, "\n")
                            .. "\n\n検出のみのため、ファイルの修正はしていません。"
                            .. "\n正常な日時の記録は更新しました。")
                    end,
                },
            } },
            ok_callback = guard(function()
                self:showInputShield()
                fixPhase()
            end),
            cancel_callback = function()
                finish("中止しました。修正はしていません。")
            end,
        })
    end

    local progress
    if not opts.quiet_scan then
        progress = ProgressReporter:new(
            "EPUBの日時を調べています…", nil, "冊")
    end
    local function scanStep()
        local budget = 200
        -- 初回記録時の partial_md5 計算で画面が固まらないよう、
        -- 1回の処理で計算する件数にも上限を設ける。
        local hash_start = self._hash_computations or 0
        while #stack > 0 and budget > 0
                and (self._hash_computations or 0) - hash_start < 20 do
            local top = stack[#stack]
            if not top.iter then
                local key = canonical(top.dir)
                if seen_dirs[key] then
                    table.remove(stack)
                else
                    seen_dirs[key] = true
                    local ok, iter, dir_obj = pcall(lfs.dir, top.dir)
                    if ok and iter then
                        top.iter, top.dir_obj = iter, dir_obj
                    else
                        table.remove(stack)
                    end
                end
            else
                local entry = top.iter(top.dir_obj)
                budget = budget - 1
                if entry == nil then
                    table.remove(stack)
                elseif entry ~= "." and entry ~= ".." then
                    local full = top.dir .. "/" .. entry
                    local attr = lfs.attributes(full)
                    local mode = attr and attr.mode
                    if mode == "directory" then
                        if top.depth < DATE_FIX_MAX_DEPTH
                                and entry:sub(1, 1) ~= "."
                                and not entry:match("%.sdr$") then
                            table.insert(stack,
                                { dir = full, depth = top.depth + 1 })
                        end
                    elseif mode == "file"
                            and entry:lower():match("%.epub$") then
                        local key = canonical(full)
                        if not seen_files[key] then
                            seen_files[key] = true
                            if scanned >= DATE_FIX_MAX_SCAN then
                                truncated = true
                                stack = {}
                                break
                            end
                            scanned = scanned + 1
                            local item = self:classifyAndRecordFile(
                                full, entry, attr.modification,
                                attr.size, now)
                            if item then
                                table.insert(abnormal, item)
                            end
                        end
                    end
                end
            end
        end
        if progress then progress:update(scanned, nil) end
        if #stack > 0 then
            UIManager:nextTick(guard(scanStep))
            return
        end
        if progress then progress:close() end
        afterScan()
    end
    local ok_dispatch, dispatch_err = pcall(guard(scanStep))
    if not ok_dispatch then
        logger.warn("FixEpubDates: date fix dispatch error", dispatch_err)
        if progress then progress:close() end
        finish("日時の検出を開始できませんでした。\nもう一度実行してください。")
    end
end



-- 起動時チェックの設定: "off" / "notify" (既定) / "auto"
-- 再起動のたびに日時が異常になる端末向け。既定は通知のみで、
-- 勝手に全ファイルを書き換えることはしない。
function FixEpubDates:dateCheckMode()
    local mode = G_reader_settings:readSetting("fixepubdates_date_check")
    if mode == "off" or mode == "auto" or mode == "notify" then
        return mode
    end
    return "notify"
end

function FixEpubDates:setDateCheckMode(mode)
    G_reader_settings:saveSetting("fixepubdates_date_check", mode)
    local label = mode == "auto" and "自動で修正"
        or mode == "notify" and "通知のみ" or "オフ"
    showInfo("起動時チェックを「" .. label .. "」にしました。", 3)
end

local startup_date_check_done = false
function FixEpubDates:maybeStartupDateCheck()
    if startup_date_check_done then return end
    startup_date_check_done = true
    if self:dateCheckMode() == "off" then return end
    -- 起動直後は画面が安定していないため少し待つ。読書画面と
    -- ファイルブラウザの両方で init されても1回だけ実行する。
    UIManager:scheduleIn(5, function()
        if self._running then return end
        local mode = self:dateCheckMode()
        if mode == "off" then return end
        local roots = self:dateFixRoots()
        if #roots == 0 then return end
        self:runDateFix(true, roots, {
            startup = true,
            quiet_scan = true,
            auto_fix = mode == "auto",
        })
    end)
end


return FixEpubDates
