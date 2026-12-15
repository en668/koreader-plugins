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
実行中は進捗を表示し、処理は短い時間スライスに分けてUIへ
定期的に制御を戻すため画面は固まらない。画面タップで中止できる。

あわせて、ファイルブラウザ表示の読書進捗 (percent_finished) の
取得し直しも同じ走査で同時に行う。Web小説EPUBを更新して章が
増えると、保存済み percent_finished は開き直すまで古いまま残り、
ブラウザでは100%なのに開くと58%といったずれが出る。また、本体の
アップデート後はEPUBが変わっていなくても、保存済み進捗が100%や
総ページ数1のまま残って開いた画面とずれることがある。本プラグインは
EPUBが前回開いた時から変わっている本 (sidecar の
partial_md5_checksum と現在の partialMD5 の不一致) と、sidecar の
値だけで「ずれている疑い」が分かる本 (進捗100%・総ページ数1・
進捗未保存など) について、保存済み読書位置 (last_xpointer) から
章のサイズ比 (対象章内は文字数比) で進捗を再計算し、大きくずれている場合だけ
percent_finished を直す。読書位置そのものは動かさない。本を開く
(レンダリングする) ことはしないため、開いた時に表示される
ページ比とは数%ずれる場合がある。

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
-- 進捗の取得し直し用。読めない環境では日時修正だけ従来どおり使える。
local ok_docsettings, DocSettings = pcall(require, "docsettings")
if not ok_docsettings then DocSettings = nil end
local ok_archiver, Archiver = pcall(require, "ffi/archiver")
if not ok_archiver then Archiver = nil end
local ok_booklist, BookList = pcall(require, "ui/widget/booklist")
if not ok_booklist then BookList = nil end
local ok_socket, socket = pcall(require, "socket")
if not ok_socket then socket = nil end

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
                text = "異常な日時と進捗を検出のみ（修正しない）",
                callback = function()
                    self:confirmDateFix(false, { do_progress = true })
                end,
            },
            {
                text = "異常な日時と進捗を検出して修正する",
                callback = function()
                    self:confirmDateFix(true, { do_progress = true })
                end,
            },
            {
                text = "異常な日時だけ検出して修正する",
                callback = function()
                    self:confirmDateFix(true, { do_progress = false })
                end,
            },
            {
                text = "進捗だけ取得し直す（全冊再計算）",
                callback = function()
                    self:confirmDateFix(true, {
                        do_dates = false,
                        do_progress = true,
                        progress_force = true,
                    })
                end,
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

-- 長時間処理をUIへ定期的に戻すための時刻と再スケジュール。
-- 本体の UIManager:scheduleIn / nextTick を使う (Trapper の
-- サブプロセス方式は記録テーブル等の受け渡しが重いため使わない)。
local function now_seconds()
    if socket and socket.gettime then
        local ok, t = pcall(socket.gettime)
        if ok and type(t) == "number" then return t end
    end
    return os.clock()
end

local function schedule_next(fn)
    -- nextTick 直後再開だと入力イベントが挟まりにくいため、
    -- わずかに間を空けてUIへ制御を戻す。
    if UIManager.scheduleIn then
        local ok = pcall(UIManager.scheduleIn, UIManager, 0.02, fn)
        if ok then return end
    end
    UIManager:nextTick(fn)
end

-- 1スライスの上限 (秒)。Androidの「応答していない」を避けるため
-- 1回の処理は数十msで切り上げ、進捗表示を更新して次へ回す。
local SLICE_SECONDS = 0.04
local SLICE_SECONDS_QUIET = 0.02 -- 起動時チェック用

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
        on_cancel = nil,
    }
    function InputShield:init()
        -- 全画面タップで中止を受け付ける (進捗表示の上に重ねる)。
        if self.registerTouchZones then
            pcall(function()
                self:registerTouchZones({
                    {
                        id = "fixepubdates_cancel_tap",
                        ges = "tap",
                        screen_zone = {
                            ratio_x = 0, ratio_y = 0,
                            ratio_w = 1, ratio_h = 1,
                        },
                        handler = function()
                            if self.on_cancel then self.on_cancel() end
                            return true
                        end,
                    },
                })
            end)
        end
    end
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

function FixEpubDates:showInputShield(on_cancel)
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
    else
        logger.warn("FixEpubDates: input shield unavailable", shield)
    end
end

-- 進捗ダイアログより上に置き直してタップ中止を受け付ける。
function FixEpubDates:raiseInputShield()
    if not self._input_shield then return end
    local now = now_seconds()
    if self._shield_raised_at and now - self._shield_raised_at < 0.5 then
        return
    end
    self._shield_raised_at = now
    local shield = self._input_shield
    pcall(function() UIManager:close(shield) end)
    pcall(function() UIManager:show(shield) end)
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
        cancelable = false, on_render = nil,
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
    if self.cancelable then
        lines[#lines + 1] = "画面をタップすると中止できます"
    end
    return table.concat(lines, "\n")
end

function ProgressReporter:render(force)
    local now = now_seconds()
    -- 再描画を抑えるため、InfoMessage 方式は0.5秒に1回まで。
    -- ただし最初と最後 (done == total) は必ず表示する。
    if not force and not ProgressbarDialog
            and now - self.last_shown < 0.5
            and self.done ~= self.total then
        return
    end
    self.last_shown = now
    if ProgressbarDialog and self.total and self.total > 0 then
        if not self.dialog then
            local ok, dialog = pcall(function()
                return ProgressbarDialog:new{
                    title = self.title,
                    subtitle = string.format("全 %d %s%s", self.total, self.unit,
                        self.cancelable and "・タップで中止" or ""),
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
            if self.on_render then pcall(self.on_render) end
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
    if self.on_render then pcall(self.on_render) end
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
    -- 同じ走査の中で日時判定と進捗判定が同じ本を二度読まないよう、
    -- 走査中だけ結果を覚える (runDateFix の開始時に消す)。
    if self._hash_cache and self._hash_cache[path] then
        return self._hash_cache[path]
    end
    self._hash_computations = (self._hash_computations or 0) + 1
    local ok, hash = pcall(util.partialMD5, path)
    if ok and type(hash) == "string" and hash ~= "" and #hash <= 128 then
        if self._hash_cache then self._hash_cache[path] = hash end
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

----------------------------------------------------------------------
-- 読書進捗 (percent_finished) の取得し直し
--
-- ファイルブラウザ/CoverBrowser の進捗表示は、BookList.getBookInfo
-- (frontend/ui/widget/booklist.lua) が sidecar (DocSettings) の
-- percent_finished をそのまま読む。percent_finished は本を開いて
-- いる間 ReaderFooter:getBookProgress() = 現在ページ/総ページ数で
-- 再計算され、閉じる時に ReaderRolling:onSaveSettings が保存する。
-- EPUBが外部で更新されて章が増えても、開き直すまでは保存値が
-- 古いまま残る (ブラウザ100%・開くと58% の正体)。doc_pages も
-- ReaderUI が開いた時にだけ更新する。さらに本体アップデートで
-- stable pages (pagemap_doc_pages) や連続表示の percent_finished の
-- 保存方式が変わると、EPUBが変わっていなくても保存済み進捗が
-- 100%・総ページ数1のまま残り、開いた画面 (全体が1ページ扱いで
-- その71%等) とずれることがある。
--
-- ここでは本を開かず (レンダリングせず)、保存済み last_xpointer の
-- 位置をEPUB本文の文字数比へ換算して percent_finished を直す。
-- DocFragment[N] は spine の N-1 番目 (crengine の仕様) なので、
-- その章までの本文文字数 + 章内の位置 / 全文文字数 が進捗になる。
-- ページ比とは画像・章頭の改ページ分だけずれる場合があるため、
-- 全冊は再計算せず、(1) EPUBが前回開いた時から変わっている本
-- (sidecar の partial_md5_checksum と現在の partialMD5 の不一致) と
-- (2) sidecar の値だけで疑いが分かる本 (percent_finished が100%・
-- doc_pages / pagemap_doc_pages が1以下・percent_finished 未保存・
-- 進捗0%なのに位置が序盤でない) だけを再計算し、(2) は大きく
-- (3%以上) ずれている場合だけ直す。読書位置 (last_xpointer) 自体は
-- 絶対に書き換えない。doc_pages はEPUBが変わった本だけ割合で
-- 追随させ、1以下という明らかに壊れた値は消して次に開いた時に
-- 本体に再計算させる (文字数推定で総ページ数を捏造しない)。
----------------------------------------------------------------------

local function utf8_len(s)
    local n = 0
    for i = 1, #s do
        local b = s:byte(i)
        if b < 128 or b >= 192 then n = n + 1 end
    end
    return n
end

local function decode_entities(s)
    s = s:gsub("&#[xX](%x+);", function(hex)
        local code = tonumber(hex, 16)
        if code and code > 0 and code < 128 then
            return string.char(code)
        end
        return "?" -- 文字数だけ合えばよい
    end)
    s = s:gsub("&#(%d+);", function(dec)
        local code = tonumber(dec)
        if code and code > 0 and code < 128 then
            return string.char(code)
        end
        return "?"
    end)
    s = s:gsub("&nbsp;", " "):gsub("&lt;", "<"):gsub("&gt;", ">")
        :gsub("&quot;", '"'):gsub("&apos;", "'"):gsub("&amp;", "&")
    return s
end

-- XHTMLから本文テキストだけを取り出す (body内、script/style除く)
local function xhtml_body_text(html)
    local body = html:match("<[bB][oO][dD][yY][^>]*>(.*)</[bB][oO][dD][yY]>")
        or html
    body = body:gsub("<[sS][cC][rR][iI][pP][tT][^>]*>.-</[sS][cC][rR][iI][pP][tT]>", "")
    body = body:gsub("<[sS][tT][yY][lL][eE][^>]*>.-</[sS][tT][yY][lL][eE]>", "")
    body = body:gsub("<!%-%-.-%-%->", "")
    body = body:gsub("<[^>]*>", "")
    return decode_entities(body)
end

-- xpointer を DocFragment番号 (1始まり) と body以降のステップ列に分ける
-- 例: /body/DocFragment[14]/body/div/h3[17]/text().0
local function parse_xpointer(xp)
    if type(xp) ~= "string" or xp == "" then return nil end
    local fragment = tonumber(xp:match("DocFragment%[(%d+)%]")) or 1
    local rest = xp:match("DocFragment%[%d+%]/(.*)$")
        or xp:match("DocFragment/(.*)$")
    if not rest then
        -- DocFragment が無い形式 (spine 1件の本等): /body/ 以降が
        -- 章内のステップ。ここを空にすると進捗0%と誤判定する。
        rest = xp:match("^/body%[?%d*%]?/(.*)$")
    end
    if not rest then return fragment, {} end
    local steps = {}
    for step in rest:gmatch("[^/]+") do
        table.insert(steps, step)
    end
    -- 先頭の body は起点そのものなので除く
    if steps[1] and steps[1]:match("^body%[?%d*%]?$") then
        table.remove(steps, 1)
    end
    return fragment, steps
end

local VOID_TAGS = {
    br = true, hr = true, img = true, meta = true, link = true,
    input = true, col = true, area = true, base = true, wbr = true,
}

-- XHTMLを簡易ツリー化する。ノードは要素とテキストを順序どおり持ち、
-- text_total に配下の本文文字数を持つ。
local function parse_xhtml_tree(html)
    local root = { name = "#root", children = {}, text_total = 0 }
    local stack = { root }
    local pos, len = 1, #html
    local function add_text(text)
        if text == "" then return end
        text = decode_entities(text)
        local parent = stack[#stack]
        table.insert(parent.children, { kind = "text", text = text })
    end
    while pos <= len do
        local lt = html:find("<", pos, true)
        if not lt then
            add_text(html:sub(pos))
            break
        end
        if lt > pos then add_text(html:sub(pos, lt - 1)) end
        if html:sub(lt, lt + 3) == "<!--" then
            local close = html:find("-->", lt + 4, true)
            pos = close and (close + 3) or (len + 1)
        elseif html:sub(lt, lt + 8) == "<![CDATA[" then
            local close = html:find("]]>", lt + 9, true)
            if close then
                add_text(html:sub(lt + 9, close - 1))
                pos = close + 3
            else
                pos = len + 1
            end
        else
            local gt = html:find(">", lt, true)
            if not gt then break end
            local tag = html:sub(lt + 1, gt - 1)
            pos = gt + 1
            local closing, name = tag:match("^%s*(/?)%s*([%w_%-%.:]+)")
            if name then
                name = name:lower()
                if closing == "/" then
                    -- 対応する開始タグまでスタックを戻す
                    for i = #stack, 2, -1 do
                        if stack[i].name == name then
                            for _ = #stack, i, -1 do
                                table.remove(stack)
                            end
                            break
                        end
                    end
                elseif name ~= "script" and name ~= "style" then
                    local node = {
                        name = name, children = {}, text_total = 0,
                    }
                    local parent = stack[#stack]
                    table.insert(parent.children,
                        { kind = "elem", node = node })
                    if not VOID_TAGS[name]
                            and not tag:match("/%s*$") then
                        table.insert(stack, node)
                    end
                else
                    -- script/style の中身は読み飛ばす
                    local close_pat = "</" .. name .. "%s*>"
                    local _, close_end = html:lower():find(close_pat, pos)
                    pos = close_end and (close_end + 1) or (len + 1)
                end
            end
        end
    end
    local function compute(node)
        local total = 0
        for _, child in ipairs(node.children) do
            if child.kind == "text" then
                child.len = utf8_len(child.text)
                total = total + child.len
            else
                total = total + compute(child.node)
            end
        end
        node.text_total = total
        return total
    end
    compute(root)
    return root
end

local function find_body_node(node)
    if node.name == "body" then return node end
    for _, child in ipairs(node.children) do
        if child.kind == "elem" then
            local found = find_body_node(child.node)
            if found then return found end
        end
    end
    return nil
end

-- 章内での文字オフセット。解決できなければ nil (章頭で概算する)。
local function xhtml_offset_for_steps(html, steps)
    if not steps or #steps == 0 then return 0 end
    local root = parse_xhtml_tree(html)
    local current = find_body_node(root) or root
    local offset = 0
    for si, step in ipairs(steps) do
        local is_last = si == #steps
        local text_index, text_offset =
            step:match("^text%(%)%[(%d+)%]%.(%d+)$")
        if not text_index then
            text_offset = step:match("^text%(%)%.(%d+)$")
            if text_offset then text_index = 1 end
        end
        if text_index then
            text_index = tonumber(text_index)
            text_offset = tonumber(text_offset) or 0
            local seen = 0
            for _, child in ipairs(current.children) do
                if child.kind == "text" then
                    seen = seen + 1
                    if seen == text_index then
                        return offset
                            + math.min(text_offset, child.len or 0)
                    end
                    offset = offset + (child.len or 0)
                else
                    offset = offset + child.node.text_total
                end
            end
            return nil
        end
        local name, index, elem_offset =
            step:match("^([%w_%-%.:]+)%[(%d+)%]%.(%d+)$")
        if not name then
            name, index = step:match("^([%w_%-%.:]+)%[(%d+)%]$")
        end
        if not name then
            name, elem_offset = step:match("^([%w_%-%.:]+)%.(%d+)$")
        end
        if not name then
            name = step:match("^([%w_%-%.:]+)$")
        end
        if not name then return nil end
        name = name:lower()
        index = tonumber(index) or 1
        local seen, found = 0, nil
        for _, child in ipairs(current.children) do
            if child.kind == "elem" and child.node.name == name then
                seen = seen + 1
                if seen == index then
                    found = child.node
                    break
                end
                offset = offset + child.node.text_total
            elseif child.kind == "text" then
                offset = offset + (child.len or 0)
            else
                offset = offset + child.node.text_total
            end
        end
        if not found then return nil end
        current = found
        if is_last and elem_offset then
            -- 要素へのポイント: 子ノード番号までの文字数を足す
            local upto = tonumber(elem_offset) or 0
            for ci, child in ipairs(current.children) do
                if ci > upto then break end
                if child.kind == "text" then
                    offset = offset + (child.len or 0)
                else
                    offset = offset + child.node.text_total
                end
            end
            return offset
        end
    end
    return offset
end

local function url_decode(s)
    return (s:gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end))
end

local function resolve_href(base_dir, href)
    href = url_decode(href:gsub("#.*$", ""))
    local path = href:sub(1, 1) == "/" and href:sub(2)
        or (base_dir ~= "" and (base_dir .. "/" .. href) or href)
    local parts = {}
    for part in path:gmatch("[^/]+") do
        if part == ".." then
            table.remove(parts)
        elseif part ~= "." then
            table.insert(parts, part)
        end
    end
    return table.concat(parts, "/")
end

-- zipエントリ名の表記ゆれをそろえる (先頭 ./ や /、区切り \)
local function normalize_entry_name(name)
    if type(name) ~= "string" then return nil end
    name = name:gsub("\\", "/")
    name = name:gsub("^%./", ""):gsub("^/", "")
    return name
end

-- EPUBのspine順に章の重みを合計し、対象章までの重みと全体を返す。
-- 重みはzipエントリの圧縮前サイズ (entry.size) を使い、全章の本文を
-- 抽出して文字数を数える重い処理はしない。抽出するのは対象章だけ
-- (章内の位置割合を出すため)。サイズ比はマークアップ分を含むため
-- 文字数比と数%ずれる場合がある。
-- 戻り値: total_chars, before_chars, target_html, target_chars, approx
-- 失敗時: nil, エラー文字列, 理由カテゴリ
--
-- ffi/archiver の Reader は、本体 (ArchiveViewer / Device:unpackArchive)
-- や他プラグインの実例どおり、まず iterate() でエントリ一覧を取って
-- から entry.path をキーに extractToMemory する。一覧を取らずに
-- "META-INF/container.xml" と直接抽出すると読めない版があるため、
-- 必ず一覧経由で実エントリ名 (表記ゆれ含む) を引く。
function FixEpubDates:epubSpineTextStats(path, target_fragment)
    if not Archiver or not Archiver.Reader then
        return nil, "EPUBを開く仕組み（ffi/archiver）が使えません",
            "archiver"
    end
    local arc = Archiver.Reader:new()
    if not arc:open(path) then
        local err = arc.err
        pcall(function() arc:close() end)
        return nil, "EPUB（zip）を開けませんでした"
            .. (err and ("（" .. tostring(err) .. "）") or ""),
            "epub_open"
    end
    local function done(...)
        pcall(function()
            if arc.close then arc:close() end
        end)
        return ...
    end
    -- エントリ一覧を先に取る (正規化名・小文字 -> 実エントリ名)
    local entry_names, by_normalized, entry_sizes = {}, {}, {}
    local ok_iter, iter_err = pcall(function()
        for entry in arc:iterate() do
            if entry.path and entry.mode ~= "directory" then
                table.insert(entry_names, entry.path)
                local key = normalize_entry_name(entry.path)
                if key then
                    key = key:lower()
                    if not by_normalized[key] then
                        by_normalized[key] = entry.path
                        entry_sizes[key] = tonumber(entry.size)
                    end
                end
            end
        end
    end)
    if not ok_iter then
        return done(nil, "EPUBのエントリ一覧が読めません（"
            .. tostring(iter_err) .. "）", "epub_open")
    end
    local function find_entry(name)
        if type(name) ~= "string" then return nil end
        -- そのまま / URLデコード / 実体参照デコード の表記ゆれを試す
        for _, variant in ipairs({
            name, url_decode(name), decode_entities(name),
            url_decode(decode_entities(name)),
        }) do
            local key = normalize_entry_name(variant)
            if key and by_normalized[key:lower()] then
                return by_normalized[key:lower()]
            end
        end
        return nil
    end
    local function extract(name)
        local entry_path = find_entry(name)
        if not entry_path then return nil end
        local ok, content = pcall(function()
            return arc:extractToMemory(entry_path)
        end)
        if ok and type(content) == "string" and content ~= "" then
            return content
        end
        -- 一覧取得後の抽出が効かない版向けに、開き直して
        -- 該当エントリの位置で抽出する
        local arc2 = Archiver.Reader:new()
        if not arc2:open(path) then
            pcall(function() arc2:close() end)
            return nil
        end
        local found
        pcall(function()
            for entry in arc2:iterate() do
                if entry.path == entry_path then
                    local ok2, content2 = pcall(function()
                        return arc2:extractToMemory(entry.path)
                    end)
                    if ok2 and type(content2) == "string"
                            and content2 ~= "" then
                        found = content2
                    end
                    break
                end
            end
        end)
        pcall(function() arc2:close() end)
        return found
    end
    local function entries_diag()
        local shown = {}
        for i = 1, math.min(#entry_names, 8) do
            table.insert(shown, entry_names[i])
        end
        local diag = "エントリ " .. #entry_names .. " 件"
        if #shown > 0 then
            diag = diag .. ": " .. table.concat(shown, ", ")
            if #entry_names > #shown then diag = diag .. ", …" end
        end
        if arc.err then
            diag = diag .. "／" .. tostring(arc.err)
        end
        return diag
    end
    local container = extract("META-INF/container.xml")
    if not container then
        -- container が無い/読めない場合は OPF を直接探す
        for _, entry_path in ipairs(entry_names) do
            if entry_path:lower():match("%.opf$") then
                container = '<rootfile full-path="'
                    .. entry_path:gsub('"', "") .. '"/>'
                break
            end
        end
    end
    if not container then
        return done(nil, "META-INF/container.xml が読めません（"
            .. entries_diag() .. "）", "container")
    end
    local opf_path = container:match('full%-path%s*=%s*"([^"]+)"')
        or container:match("full%-path%s*=%s*'([^']+)'")
    if not opf_path then
        return done(nil, "container.xml にOPFの場所がありません",
            "container")
    end
    opf_path = decode_entities(opf_path)
    local opf = extract(opf_path)
    if not opf then
        return done(nil, "OPF（" .. opf_path .. "）が読めません（"
            .. entries_diag() .. "）", "opf")
    end
    -- href 解決の起点は実エントリ名側のフォルダにそろえる
    local opf_entry = find_entry(opf_path) or opf_path
    local opf_dir = normalize_entry_name(opf_entry)
        :match("^(.*)/[^/]+$") or ""
    local manifest = {}
    for tag in opf:gmatch("<[%w_%.%-]*:?item%s[^>]*>") do
        local id = tag:match('id%s*=%s*"([^"]+)"')
            or tag:match("id%s*=%s*'([^']+)'")
        local href = tag:match('href%s*=%s*"([^"]+)"')
            or tag:match("href%s*=%s*'([^']+)'")
        local media = tag:match('media%-type%s*=%s*"([^"]+)"')
            or tag:match("media%-type%s*=%s*'([^']+)'")
        if id and href then
            manifest[decode_entities(id)] = {
                href = decode_entities(href),
                media = media and media:lower() or nil,
            }
        end
    end
    local spine = {}
    for tag in opf:gmatch("<[%w_%.%-]*:?itemref%s[^>]*>") do
        local idref = tag:match('idref%s*=%s*"([^"]+)"')
            or tag:match("idref%s*=%s*'([^']+)'")
        if idref and manifest[decode_entities(idref)] then
            table.insert(spine, manifest[decode_entities(idref)])
        elseif idref then
            -- 対応が無いspine項目も番号をずらさないよう空で残す
            table.insert(spine, { href = nil })
        end
    end
    if #spine == 0 then
        return done(nil, "OPFにspine（章の並び）がありません",
            "spine")
    end
    local approx = false
    if target_fragment < 1 then
        target_fragment = 1
        approx = true
    elseif target_fragment > #spine then
        -- EPUB更新で章が減った等。末尾章として概算し、失敗にしない
        target_fragment = #spine
        approx = true
    end
    local total, before, target_html, target_chars = 0, 0, nil, 0
    local target_weight = 0
    for i, item in ipairs(spine) do
        local weight = 0
        local is_text = item.href and (
            (item.media and (item.media:find("xhtml", 1, true)
                or item.media:find("html", 1, true)))
            or item.href:lower():match("%.x?html?[#?]")
            or item.href:lower():match("%.x?html?$")
            or item.href:lower():match("%.xml$"))
        if is_text then
            local resolved = resolve_href(opf_dir, item.href)
            local key = normalize_entry_name(resolved)
            weight = key and entry_sizes[key:lower()] or nil
            if i == target_fragment then
                -- 本文を抽出するのは対象章だけ
                local content = extract(resolved)
                if content then
                    target_html = content
                    target_chars = utf8_len(xhtml_body_text(content))
                    if not weight or weight <= 0 then
                        weight = #content
                    end
                else
                    -- 対象章だけ読めなくても章頭位置で概算する
                    approx = true
                end
            elseif not weight or weight <= 0 then
                -- サイズが取れない章だけ従来どおり抽出して数える
                local content = extract(resolved)
                if content then
                    weight = utf8_len(xhtml_body_text(content))
                else
                    weight = 0
                end
            end
            weight = weight or 0
            if i == target_fragment then
                target_weight = weight
            end
        end
        if i < target_fragment then
            before = before + weight
        end
        total = total + weight
    end
    if total <= 0 then
        return done(nil, "EPUB本文の文字数が取得できませんでした（"
            .. entries_diag() .. "）", "empty")
    end
    return done(total, before, target_html, target_chars, approx,
        target_weight)
end

-- 保存済みxpointerから進捗を再計算する。
-- 戻り値: percent (0..1), approx (章単位概算ならtrue)
-- 失敗時: nil, エラー文字列, 理由カテゴリ
function FixEpubDates:estimateProgress(path, xpointer)
    local fragment, steps = parse_xpointer(xpointer)
    if not fragment then
        return nil, "読書位置（xpointer）が読めません", "xpointer"
    end
    self._progress_parses = (self._progress_parses or 0) + 1
    local total, before, target_html, target_chars, approx,
        target_weight = self:epubSpineTextStats(path, fragment)
    if not total then
        return nil, before, target_html -- エラー文字列とカテゴリ
    end
    local within = 0
    approx = approx and true or false
    if target_html and steps and #steps > 0 then
        local ok, offset = pcall(xhtml_offset_for_steps,
            target_html, steps)
        if ok and type(offset) == "number" then
            within = math.max(0, math.min(offset, target_chars))
        else
            approx = true
        end
    elseif steps and #steps > 0 and not target_html then
        approx = true
    end
    -- 章内は文字数比、章間はエントリサイズ比で換算する
    local within_weight = 0
    if target_chars > 0 and target_weight and target_weight > 0 then
        within_weight = target_weight * within / target_chars
    end
    local percent = (before + within_weight) / total
    if percent < 0 then percent = 0 end
    if percent > 1 then percent = 1 end
    return percent, approx
end

-- 調べられなかった・対象外の理由カテゴリ -> 表示名
local PROGRESS_REASON_LABELS = {
    open = "現在開いている本",
    no_position = "読書位置が保存されていない",
    sidecar = "書籍設定が開けない",
    xpointer = "読書位置（xpointer）が読めない",
    archiver = "EPUBを開く仕組みが使えない",
    epub_open = "EPUB（zip）が開けない",
    container = "META-INF/container.xml が読めない",
    opf = "OPFが読めない",
    spine = "spine（章の並び）が無い",
    empty = "本文文字数が取得できない",
}

local function progress_reason(category, error)
    return {
        category = category,
        label = PROGRESS_REASON_LABELS[category] or category,
        error = error,
    }
end

-- 1冊の進捗を調べる。
-- opts: force (全冊再計算),
--       light (起動時: sidecar を読むだけの一次判定で、EPUB本文の
--              再計算は「EPUBがsidecarより新しい本」と「sidecarの
--              値だけでずれている疑いがある本」だけに限る)
-- 戻り値: kind, item/理由テーブル
--   "candidate" 直す候補 (item), "normal" 正常/対象外,
--   "unopened" 未読, "skip" 位置情報なし・開いている本,
--   "failed" エラー (理由テーブル)
function FixEpubDates:checkProgress(path, name, mtime, opts)
    opts = opts or {}
    if not DocSettings then
        return "failed", progress_reason("sidecar",
            "書籍設定（DocSettings）が使えません")
    end
    local current_file = self.ui.document and self.ui.document.file
    if current_file and canonical(path) == canonical(current_file) then
        return "skip", progress_reason("open", "開いている本")
    end
    local ok_sidecar, sidecar_file = pcall(function()
        return DocSettings:findSidecarFile(path)
    end)
    if not ok_sidecar or not sidecar_file then
        return "unopened"
    end
    local ok, doc_settings = pcall(function()
        return DocSettings:open(path)
    end)
    if not ok or not doc_settings then
        return "failed", progress_reason("sidecar",
            "書籍設定を開けません: " .. tostring(doc_settings))
    end
    local data = doc_settings.data or {}
    local percent = tonumber(data.percent_finished)
    local xpointer = data.last_xpointer
    if type(xpointer) ~= "string" or xpointer == "" then
        return "skip", progress_reason("no_position",
            "読書位置が保存されていません")
    end
    local doc_pages = tonumber(data.doc_pages)
    local pagemap_doc_pages = tonumber(data.pagemap_doc_pages)
    local pagemap_use = data.pagemap_use_page_labels and true or false
    -- sidecar の値だけで分かる「ずれている疑い」(EPUB未変更でも拾う)
    local suspicious, suspect_label
    if percent == nil then
        suspicious, suspect_label = true, "進捗が保存されていない"
    elseif percent >= 0.995 then
        suspicious, suspect_label = true, "100%なのに位置を確認"
    elseif doc_pages and doc_pages <= 1 and percent > 0 then
        suspicious, suspect_label = true, "総ページ数1"
    elseif pagemap_use and pagemap_doc_pages
            and pagemap_doc_pages <= 1 and percent > 0 then
        suspicious, suspect_label = true, "stable pages総数1"
    elseif percent <= 0.001 then
        local fragment = tonumber(
            xpointer:match("DocFragment%[(%d+)%]")) or 1
        if fragment > 2 then
            suspicious, suspect_label = true, "0%なのに位置が序盤でない"
        end
    end
    local newer = false
    if type(mtime) == "number" then
        local sidecar_mtime = lfs.attributes(sidecar_file, "modification")
        newer = type(sidecar_mtime) == "number"
            and mtime > sidecar_mtime + DATE_RECORD_TOLERANCE
    end
    if not opts.force and not newer and not suspicious then
        -- EPUBが書籍設定より新しくなく、値にも疑いが無い本は、
        -- ハッシュ計算もEPUBを開くこともせず正常とみなす
        -- (一次判定。日時を保持したまま差し替えられた本は
        --  「進捗だけ取得し直す（全冊再計算）」で拾える)。
        return "normal"
    end
    local changed, unknown = false, false
    if not (suspicious and not newer and not opts.force) then
        local stored_md5 = data.partial_md5_checksum
        local current_md5 = self:partialHash(path)
        changed = stored_md5 and current_md5
            and stored_md5 ~= current_md5 or false
        unknown = not stored_md5 or not current_md5
    end
    if not opts.force and not changed and not unknown
            and not suspicious then
        -- EPUBが変わっておらず疑いも無い本の保存値は触らない
        return "normal"
    end
    local estimate, approx_or_err, category =
        self:estimateProgress(path, xpointer)
    if not estimate then
        return "failed", progress_reason(category or "epub_open",
            tostring(approx_or_err))
    end
    local summary = type(data.summary) == "table" and data.summary or {}
    local status_complete = summary.status == "complete"
    local old_percent = percent or 0
    local display_differs =
        math.floor(estimate * 100) ~= math.floor(old_percent * 100)
    local candidate
    if changed or opts.force then
        candidate = display_differs
            or (status_complete and estimate < 0.995)
    else
        -- 疑い・md5不明の本は、文字数比とページ比の通常のずれで
        -- 誤って直さないよう、大きくずれている場合だけ直す
        candidate = math.abs(estimate - old_percent) >= 0.03
            or (status_complete and estimate <= 0.97)
    end
    if not candidate then
        return "normal"
    end
    return "candidate", {
        path = path,
        name = name,
        old_percent = old_percent,
        percent_missing = percent == nil,
        new_percent = estimate,
        xpointer = xpointer,
        old_doc_pages = doc_pages,
        pagemap_doc_pages = pagemap_doc_pages,
        pagemap_use_page_labels = pagemap_use,
        status_complete = status_complete,
        changed = changed and true or false,
        reason_label = changed and "EPUB更新"
            or suspect_label or "進捗のずれ",
        approx = approx_or_err and true or false,
    }
end

-- 候補1冊の percent_finished を書き換える。位置は触らない。
-- 戻り値: ok, エラー文字列
function FixEpubDates:applyProgressFix(item)
    if not DocSettings then
        return false, "書籍設定（DocSettings）が使えません"
    end
    local current_file = self.ui.document and self.ui.document.file
    if current_file
            and canonical(item.path) == canonical(current_file) then
        return false, "開いている本のため見送りました"
    end
    local ok, doc_settings = pcall(function()
        return DocSettings:open(item.path)
    end)
    if not ok or not doc_settings then
        return false, "書籍設定を開けません: " .. tostring(doc_settings)
    end
    local data = doc_settings.data or {}
    -- 走査後に読書位置や進捗が変わっていたら上書きしない
    local current_percent = tonumber(data.percent_finished)
    if data.last_xpointer ~= item.xpointer
            or (item.percent_missing and current_percent ~= nil)
            or (not item.percent_missing
                and math.abs((current_percent or -1)
                    - item.old_percent) > 0.0001) then
        return false, "走査後に読書位置が変わっていたため見送りました"
    end
    doc_settings:saveSetting("percent_finished", item.new_percent)
    -- 総ページ数: EPUBが変わって章が増えた本だけ割合で追随させる。
    -- EPUB未変更のずれでは画面ページ数は正しいはずなので触らない。
    -- 1以下という明らかに壊れた値は、文字数推定で捏造せず消して
    -- 次に開いた時に本体へ再計算させる (stable pages も同様)。
    local new_pages, pages_deleted
    if item.old_doc_pages and item.old_doc_pages <= 1 then
        if doc_settings.delSetting then
            pcall(function()
                doc_settings:delSetting("doc_pages")
            end)
            pages_deleted = true
        end
    elseif item.changed and item.old_doc_pages
            and item.old_doc_pages > 1
            and item.old_percent > 0.02 and item.new_percent > 0.02 then
        new_pages = math.floor(item.old_doc_pages * item.old_percent
            / item.new_percent + 0.5)
        if new_pages >= 2
                and new_pages <= item.old_doc_pages * 10 then
            doc_settings:saveSetting("doc_pages", new_pages)
        else
            new_pages = nil
        end
    end
    if item.pagemap_use_page_labels and item.pagemap_doc_pages
            and item.pagemap_doc_pages <= 1
            and doc_settings.delSetting then
        pcall(function()
            doc_settings:delSetting("pagemap_doc_pages")
        end)
        pages_deleted = true
    end
    local summary = type(data.summary) == "table" and data.summary or nil
    if summary and summary.status == "complete"
            and item.new_percent < 0.995 then
        -- 未読了に戻った本は「読了」表示も外す
        summary.status = "reading"
        summary.modified = os.date("%Y-%m-%d", os.time())
        doc_settings:saveSetting("summary", summary)
    end
    local ok_flush, flush_err = pcall(function()
        doc_settings:flush()
    end)
    if not ok_flush then
        return false, "書籍設定を保存できません: " .. tostring(flush_err)
    end
    -- ファイルブラウザのメモリ内キャッシュもそろえる
    if BookList then
        pcall(function()
            if pages_deleted and BookList.resetBookInfoCache then
                -- 総ページ数を消した場合はキャッシュごと捨てて
                -- sidecar から読み直させる (1ページ表示を残さない)
                BookList.resetBookInfoCache(item.path)
            elseif BookList.setBookInfoCacheProperty then
                BookList.setBookInfoCacheProperty(item.path,
                    "percent_finished", item.new_percent)
                if new_pages then
                    BookList.setBookInfoCacheProperty(item.path,
                        "pages", new_pages)
                end
                if summary and summary.status then
                    BookList.setBookInfoCacheProperty(item.path,
                        "status", summary.status)
                end
            elseif BookList.resetBookInfoCache then
                BookList.resetBookInfoCache(item.path)
            end
        end)
    end
    return true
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

function FixEpubDates:confirmDateFix(fix_mode, opts)
    opts = opts or {}
    local do_dates = opts.do_dates ~= false
    local do_progress = opts.do_progress and true or false
    if self._running then
        showInfo("日時・進捗の検出・修正を実行中です。終わるまでお待ちください。", 3)
        return
    end
    local roots = self:dateFixRoots()
    if #roots == 0 then
        showInfo("走査するフォルダが決まっていません。\n"
            .. "ファイルブラウザでホームフォルダを設定するか、\n"
            .. "「対象フォルダを追加」で指定してください。", 6)
        return
    end
    local lines = {}
    if do_dates and do_progress then
        table.insert(lines, "対象フォルダを1回走査して、EPUBの異常な更新日時と")
        table.insert(lines, "ファイルブラウザ表示の読書進捗のずれを同時に調べます。")
    elseif do_dates then
        table.insert(lines, "EPUBの更新日時が異常な値（未来の日付、2000年より前、")
        table.insert(lines, "1997年のような初期値など）になっていないか調べます。")
    else
        table.insert(lines, "ファイルブラウザ表示の読書進捗を、保存済みの")
        table.insert(lines, "読書位置から全冊再計算して取得し直します。")
    end
    if do_dates then
        table.insert(lines, "正常な日時は記録しておき、異常になった場合は")
        table.insert(lines, "記録していた日時へ戻します。")
    end
    if do_progress then
        table.insert(lines, "進捗は、EPUBが更新されて章が増えた本と、")
        table.insert(lines, "100%や総ページ数1のまま残っている本について、")
        table.insert(lines, "読書位置から本文の割合で再計算します。")
        table.insert(lines, "読書位置そのものは動かしません。本は開きません。")
        if opts.progress_force then
            table.insert(lines, "全冊再計算のため、冊数が多いと時間がかかります。")
        end
    end
    table.insert(lines, "")
    table.insert(lines, "対象フォルダ:")
    for _, dir in ipairs(roots) do
        table.insert(lines, "・" .. dir)
    end
    table.insert(lines, "")
    if fix_mode then
        table.insert(lines, "見つかったら、内容を確認してからまとめて修正します。")
        table.insert(lines, "この画面ではまだ直しません。")
        if do_dates then
            table.insert(lines, "※ 日時を変えると、同期アプリが「更新された」と")
            table.insert(lines, "　 判断して再同期する場合があります。")
        end
    else
        table.insert(lines, "検出のみで、修正はしません。")
        if do_dates then
            table.insert(lines, "正常な日時の記録だけ更新します。")
        end
    end
    if do_dates then
        table.insert(lines, "正常な日時のファイル自体には触りません。")
    end
    table.insert(lines, "実行中は進捗が表示され、画面タップで中止できます。")
    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = fix_mode and "検出する" or "検出のみ",
        ok_callback = function() self:runDateFix(fix_mode, roots, opts) end,
    })
end

function FixEpubDates:runDateFix(fix_mode, roots, opts)
    opts = opts or {}
    local do_dates = opts.do_dates ~= false
    local do_progress = opts.do_progress ~= false
    self._hash_cache = {}
    self._running = true
    -- ファイルブラウザ側と読書画面側で別インスタンスが動くため、
    -- 走査のたびに記録を読み直して古いキャッシュで上書きしない。
    self:loadDateRecords(true)
    self:buildDateRecordIndexes()
    local cancelled = false
    local function request_cancel() cancelled = true end
    if not opts.quiet_scan then
        self:showInputShield(request_cancel)
    end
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
        if self._input_shield then
            self._input_shield.on_cancel = nil
        end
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
                finish("日時・進捗の検出・修正中にエラーが発生しました。\n"
                    .. "もう一度実行してください。\n"
                    .. tostring(err))
            end
        end
    end

    local now = os.time()
    local scanned, abnormal, truncated = 0, {}, false
    local recorded_candidates, now_candidates = 0, 0
    local progress_candidates, progress_failed = {}, {}
    local progress_normal, progress_unopened, progress_skipped = 0, 0, 0
    -- 調べられなかった・対象外の理由別集計 (表示用)
    local progress_reasons = {} -- category -> {label, count, example}
    local function note_progress_reason(result, name, is_failed)
        if type(result) ~= "table" or not result.category then return end
        local entry = progress_reasons[result.category]
        if not entry then
            entry = { label = result.label or result.category,
                count = 0, failed = is_failed }
            progress_reasons[result.category] = entry
        end
        entry.count = entry.count + 1
        if is_failed and not entry.example then
            entry.example = name
            entry.error = result.error
        end
    end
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
        if do_progress then
            table.insert(lines, string.format(
                "進捗がずれている本: %d 冊", #progress_candidates))
            local pshown = math.min(#progress_candidates, 5)
            for i = 1, pshown do
                local item = progress_candidates[i]
                table.insert(lines, string.format(
                    "・%s（進捗 %d%% → %d%%・%s%s）",
                    item.name,
                    math.floor(item.old_percent * 100),
                    math.floor(item.new_percent * 100),
                    item.reason_label or "進捗のずれ",
                    item.approx and "・概算" or ""))
            end
            if #progress_candidates > 0 then
                table.insert(lines,
                    "※ 進捗は章サイズ比の概算です（数%ずれる場合あり）")
            end
            if #progress_candidates > pshown then
                table.insert(lines, string.format(
                    "…ほか %d 冊", #progress_candidates - pshown))
            end
            table.insert(lines, string.format(
                "進捗が正常な本: %d 冊／未読: %d 冊／対象外: %d 冊",
                progress_normal, progress_unopened, progress_skipped))
            if #progress_failed > 0 then
                table.insert(lines, string.format(
                    "進捗を調べられなかった本: %d 冊",
                    #progress_failed))
            end
            -- 理由別内訳 (多い順)。失敗は例と実際のエラーも出す
            local reason_list = {}
            for _, entry in pairs(progress_reasons) do
                table.insert(reason_list, entry)
            end
            table.sort(reason_list, function(a, b)
                return a.count > b.count
            end)
            for i = 1, math.min(#reason_list, 6) do
                local entry = reason_list[i]
                table.insert(lines, string.format(
                    "・%s: %d 冊", entry.label, entry.count))
                if entry.failed and entry.example then
                    table.insert(lines, string.format(
                        "　例: %s（%s）", entry.example,
                        tostring(entry.error)))
                end
            end
        end
        if truncated then
            table.insert(lines, "※ 件数が多いため途中で打ち切りました。")
        end
        return lines
    end

    local function fixPhase()
        local total_fix = #abnormal + #progress_candidates
        local progress = ProgressReporter:new(
            "日時と進捗を修正中…", total_fix, "冊")
        progress.cancelable = true
        progress.on_render = function() self:raiseInputShield() end
        self:showInputShield(request_cancel)
        self:raiseInputShield()
        local index = 1
        local fixed_recorded, fixed_now, failed = 0, 0, 0
        local progress_fixed, progress_fix_failed = 0, {}
        local function step()
            local slice_start = now_seconds()
            local did = 0
            while index <= #abnormal and not cancelled
                    and (did == 0
                        or now_seconds() - slice_start < SLICE_SECONDS) do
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
                did = did + 1
            end
            progress:update(index - 1,
                abnormal[index] and abnormal[index].name)
            if index <= #abnormal and not cancelled then
                schedule_next(guard(step))
                return
            end
            -- 続けて進捗の書き換え (同じポップアップのまま)
            local pindex = progress_fixed + #progress_fix_failed + 1
            local pdid = 0
            while pindex <= #progress_candidates and not cancelled
                    and (pdid == 0
                        or now_seconds() - slice_start
                            < SLICE_SECONDS) do
                local item = progress_candidates[pindex]
                progress:update(#abnormal + pindex - 1, item.name)
                local ok, err = self:applyProgressFix(item)
                if ok then
                    progress_fixed = progress_fixed + 1
                else
                    table.insert(progress_fix_failed,
                        { name = item.name, error = tostring(err) })
                end
                pindex = pindex + 1
                pdid = pdid + 1
            end
            progress:update(#abnormal + pindex - 1,
                progress_candidates[pindex]
                    and progress_candidates[pindex].name)
            if pindex <= #progress_candidates and not cancelled then
                schedule_next(guard(step))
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
                "日時を直した件数: %d 冊（記録 %d／現在時刻 %d）",
                fixed_recorded + fixed_now, fixed_recorded, fixed_now))
            if do_progress then
                table.insert(lines, string.format(
                    "進捗を直した件数: %d 冊", progress_fixed))
            end
            local total_failed = failed + #progress_fix_failed
                + #progress_failed
            if total_failed > 0 then
                table.insert(lines, string.format(
                    "失敗件数: %d 件", total_failed))
            end
            if #progress_fix_failed > 0 then
                local f = progress_fix_failed[1]
                table.insert(lines, string.format(
                    "進捗を直せなかった例: %s（%s）", f.name, f.error))
            end
            if cancelled then
                local remaining = total_fix
                    - (fixed_recorded + fixed_now + failed
                        + progress_fixed + #progress_fix_failed)
                table.insert(lines, "")
                table.insert(lines, string.format(
                    "中止しました。未処理: %d 冊",
                    math.max(remaining, 0)))
            end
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
        local fixable = #abnormal + #progress_candidates
        if opts.startup and fixable == 0 then
            finish(nil) -- 起動時チェックで異常なしなら何も出さない
            return
        end
        if opts.auto_fix and fixable > 0 then
            self:showInputShield(request_cancel)
            schedule_next(guard(fixPhase))
            return
        end
        if not fix_mode then
            table.insert(lines, "")
            table.insert(lines,
                "検出のみのため、修正はしていません。")
            if do_dates then
                table.insert(lines, "正常な日時の記録は更新しました。")
            end
            if fixable > 0 then
                table.insert(lines,
                    "直す場合は「異常な日時と進捗を検出して修正する」を")
                table.insert(lines, "実行してください。")
            end
            finish(table.concat(lines, "\n"))
            return
        end
        if fixable == 0 then
            table.insert(lines, "")
            table.insert(lines, "直す必要のある本はありませんでした。")
            if do_dates then
                table.insert(lines, "正常な日時は記録しました。")
            end
            finish(table.concat(lines, "\n"))
            return
        end
        -- 修正はファイル日時を変えるため、結果を見せて改めて確認する
        self:hideInputShield()
        UIManager:show(ConfirmBox:new{
            dismissable = false,
            text = (opts.startup
                    and "起動時チェックで直すものが見つかりました。\n\n" or "")
                .. table.concat(lines, "\n") .. "\n\n"
                .. "まとめて修正しますか？\n"
                .. "日時は記録した日時へ（記録が無い本は現在時刻へ）、\n"
                .. "進捗は読書位置から再計算した値へ直します。\n"
                .. "本文や読書位置には影響しません。\n"
                .. "※ 日時を変えると同期アプリが「更新された」と\n"
                .. "　 判断して再同期する場合があります。\n"
                .. "修正中は画面タップで中止できます。",
            ok_text = "修正する",
            cancel_text = "中止",
            other_buttons = { {
                {
                    text = "検出のみで終了",
                    callback = function()
                        finish(table.concat(lines, "\n")
                            .. "\n\n検出のみのため、修正はしていません。"
                            .. (do_dates
                                and "\n正常な日時の記録は更新しました。"
                                or ""))
                    end,
                },
            } },
            ok_callback = guard(function()
                self:showInputShield(request_cancel)
                schedule_next(guard(fixPhase))
            end),
            cancel_callback = function()
                finish("中止しました。修正はしていません。")
            end,
        })
    end

    local progress
    if not opts.quiet_scan then
        progress = ProgressReporter:new(
            do_dates and do_progress
                and "EPUBの日時と進捗を調べています…"
                or do_progress and "EPUBの進捗を調べています…"
                or "EPUBの日時を調べています…", nil, "冊")
        progress.cancelable = true
        progress.on_render = function() self:raiseInputShield() end
        self:raiseInputShield()
    end
    local last_name = nil
    local function scanStep()
        -- 時間スライスで区切り、UIへ定期的に制御を戻す。
        -- 重い1冊 (ハッシュ計算・EPUB再計算) は1スライスに
        -- 原則1件までとし、終わったらすぐ次へ回す。
        local slice = opts.quiet_scan and SLICE_SECONDS_QUIET
            or SLICE_SECONDS
        local slice_start = now_seconds()
        local entries_done = 0
        local hash_start = self._hash_computations or 0
        local parse_start = self._progress_parses or 0
        while #stack > 0 and not cancelled
                and entries_done < 200
                and (entries_done == 0
                    or now_seconds() - slice_start < slice)
                and (self._hash_computations or 0) - hash_start < 5
                and (self._progress_parses or 0) - parse_start < 1 do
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
                entries_done = entries_done + 1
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
                            last_name = entry
                            if do_dates then
                                local item = self:classifyAndRecordFile(
                                    full, entry, attr.modification,
                                    attr.size, now)
                                if item then
                                    table.insert(abnormal, item)
                                end
                            end
                            if do_progress then
                                -- 日時修正より前に進捗を判定する
                                -- (日時を戻すと更新検出が鈍るため)
                                local kind, result =
                                    self:checkProgress(full, entry,
                                        attr.modification, {
                                            force = opts.progress_force,
                                            light = opts.progress_light,
                                        })
                                if kind == "candidate" then
                                    table.insert(progress_candidates,
                                        result)
                                elseif kind == "unopened" then
                                    progress_unopened =
                                        progress_unopened + 1
                                elseif kind == "skip" then
                                    progress_skipped =
                                        progress_skipped + 1
                                    note_progress_reason(
                                        result, entry, false)
                                elseif kind == "failed" then
                                    table.insert(progress_failed, {
                                        name = entry,
                                        error = type(result) == "table"
                                            and tostring(result.error)
                                            or tostring(result),
                                    })
                                    note_progress_reason(
                                        result, entry, true)
                                else
                                    progress_normal =
                                        progress_normal + 1
                                end
                            end
                        end
                    end
                end
            end
        end
        if progress then progress:update(scanned, last_name) end
        if #stack > 0 and not cancelled then
            schedule_next(guard(scanStep))
            return
        end
        if progress then progress:close() end
        if cancelled then
            local lines = summary_lines()
            table.insert(lines, "")
            table.insert(lines,
                "中止しました。修正はしていません。")
            if do_dates then
                table.insert(lines,
                    "調べた分の正常な日時の記録は更新しました。")
            end
            finish(table.concat(lines, "\n"))
            return
        end
        -- 集計・記録保存で画面が固まらないよう1回UIへ戻す
        schedule_next(guard(afterScan))
    end
    local ok_dispatch, dispatch_err = pcall(guard(scanStep))
    if not ok_dispatch then
        logger.warn("FixEpubDates: date fix dispatch error", dispatch_err)
        if progress then progress:close() end
        finish("検出を開始できませんでした。\nもう一度実行してください。\n"
            .. tostring(dispatch_err))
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
    UIManager:scheduleIn(15, function()
        if self._running then return end
        local mode = self:dateCheckMode()
        if mode == "off" then return end
        local roots = self:dateFixRoots()
        if #roots == 0 then return end
        self:runDateFix(true, roots, {
            startup = true,
            quiet_scan = true,
            auto_fix = mode == "auto",
            do_dates = true,
            do_progress = true,
            -- 起動時は重くならないよう、書籍設定を読む一次判定で
            -- 絞り、EPUB本文の再計算は「EPUBが書籍設定より新しい
            -- 本」と「100%・総ページ数1など疑いのある本」だけに
            -- 限る。自動修正モードでは日時とあわせて進捗も直す。
            progress_light = true,
        })
    end)
end


return FixEpubDates
