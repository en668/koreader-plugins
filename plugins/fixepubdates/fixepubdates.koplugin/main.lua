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

あわせて、ファイルブラウザの進捗表示を「123話/456話」のような
話数表示に差し替える (既定。設定で%表示や本体通りに戻せる)。
総話数と現在の話は走査時に目次 (nav/ncx) の項目と階層から
数えてキャッシュし、表示時はキャッシュと保存済み読書位置だけを読むため
表示のたびにEPUBは開かない。キャッシュが無い本・未読本は
従来表示または%表示にフォールバックする。表示の差し替えに
失敗しても本体表示のままになる。数え方を変えて古いキャッシュを
捨てた場合は、起動後に自動で数え直しの走査を走らせる
（読書中は延期し、低負荷のバックグラウンド処理として
操作を妨げずに進める。完了通知や起動時チェックの結果・
修正確認は、読書中なら本を閉じた後まで保留して読書を
中断しない）。

あわせて、本のフォルダに残る余計なキャッシュ・残骸・同期
コンフリクトを、確認してから消す掃除もできる。書籍設定本体
(metadata.*.lua) や用途不明のJSON、本体が無い/新しいものは消さない。

あわせて、本を開いた時に最後に読んだ日時を記録しておき、本の更新や
日時の付け直しでアクセス日時が変わっても、走査時に記録へ戻せる。
さらに、ファイルブラウザの並び順に「読書履歴順」を追加する。
シャットダウン等でアクセス日時が都度リセットされる端末でも、
記録ファイル (と読書履歴) を元に最後に読んだ日の新しい順に
並べられるため、都度日時修正を走らせる必要がない。
この記録ファイルは他プラグインと共有する「最後に読んだ日」の
正本でもある (形式は下の「最後に読んだ日の記録と復元」の節を
参照。書き手は本プラグインのみで、読み手は記録が無い・壊れて
いる・本プラグイン未導入でも従来動作にフォールバックする)。
他のプラグインへの依存はない。対象フォルダはホームフォルダ、
追加で指定したフォルダ、開いている本のフォルダ。

@module koplugin.FixEpubDates
--]]--

local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
-- 無ければその機能だけ使えないモジュール。読めない環境でも
-- 日時修正など残りは従来どおり使えるよう、必須にはしない。
local function optional_require(name)
    local ok, mod = pcall(require, name)
    if ok and mod ~= nil then return mod end
    return nil
end
local InputContainer = optional_require(
    "ui/widget/container/inputcontainer")
local ProgressbarDialog = optional_require(
    "ui/widget/progressbardialog")
local DataStorage = optional_require("datastorage")
local LuaSettings = optional_require("luasettings")
local util = optional_require("util")
local DocSettings = optional_require("docsettings")
local Archiver = optional_require("ffi/archiver")
local BookList = optional_require("ui/widget/booklist")
local socket = optional_require("socket")

local FixEpubDates = WidgetContainer:extend{
    name = "fixepubdates",
    is_doc_only = false, -- ファイルブラウザでも読書中でも使える
}

-- 起動時チェックと進捗表示形式の選択肢 (メニュー・表示名の正本)。
-- short はメニュー見出しや診断での短い表示名。
local DATE_CHECK_MODES = {
    { value = "off", label = "オフ" },
    { value = "notify", label = "通知のみ（確認してから修正）",
        short = "通知のみ" },
    { value = "auto", label = "自動で修正" },
}
local PROGRESS_DISPLAY_MODES = {
    { value = "episode", label = "話数のみ（123話/456話）",
        short = "話数のみ" },
    { value = "percent", label = "%のみ" },
    { value = "both", label = "%と話数" },
    { value = "original", label = "本体通り" },
}
local function mode_label(modes, value, short)
    for _, mode in ipairs(modes) do
        if mode.value == value then
            return (short and mode.short) or mode.label
        end
    end
    return nil
end
-- 選択肢メニューの共通形
local function radio_items(modes, get_value, set_value)
    local items = {}
    for _, mode in ipairs(modes) do
        local value = mode.value
        items[#items + 1] = {
            text = mode.label,
            checked_func = function()
                return get_value() == value
            end,
            callback = function() set_value(value) end,
        }
    end
    return items
end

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

-- パッチ再試行タイマーはインスタンスごと (ファイルブラウザ側と
-- 読書画面側) に重ねて張らない
local display_patch_retry_scheduled = false

-- 並び順「読書履歴順」の適用状況と、一覧生成用の短いキャッシュ。
-- 記録が変わった時はキャッシュを捨てて次の一覧で読み直す。
local lastread_collate_diag = "未適用"
local lastread_sort_cache = nil
local lastread_sort_cache_at = 0

----------------------------------------------------------------------
-- 読書中判定と通知の保留
--
-- プラグインはファイルブラウザ側と読書画面側で別インスタンスに
-- なるため、読書中かどうかはモジュール共有フラグで持つ
-- (init で ui.document があれば読書中、onReaderReady で true、
-- onCloseDocument で false)。ファイルブラウザ側インスタンスの
-- self.ui.document では読書中を判定できない。自動処理の結果・
-- 修正確認・完了通知は読書中に出さず保留し、本を閉じた数秒後に、
-- 読書中でないことを再確認してから表示する (次の本を開いて
-- いたらさらに保留)。scheduleIn が使えない場合は保留したまま、
-- 次回の onCloseDocument / init (ファイルブラウザ側) で表示を
-- 試みる。手動走査・掃除の進捗・確認・結果は従来どおり。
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
            logger.warn("FixEpubDates: deferred notice failed", err)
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

function FixEpubDates:init()
    if self.ui and self.ui.document then
        reading_state.reading = true
    else
        -- ファイルブラウザ側の init。保留中の通知があれば
        -- 表示を試みる (読書中フラグが立っていれば出さない)
        schedule_pending_flush()
    end
    self.ui.menu:registerToMainMenu(self)
    -- ファイルブラウザの並び順に「読書履歴順」を追加する。
    self:installLastReadCollate()
    -- ファイルブラウザの進捗表示 (話数表示) の差し替え。
    -- CoverBrowser 等が後から読み込まれる場合に備えて少し遅らせても試す。
    self:installProgressDisplayPatch()
    if not display_patch_retry_scheduled then
        display_patch_retry_scheduled = true
        UIManager:scheduleIn(0.5, function()
            self:installLastReadCollate()
            self:installProgressDisplayPatch()
        end)
        UIManager:scheduleIn(3, function()
            self:installLastReadCollate()
            self:installProgressDisplayPatch()
        end)
    end
    -- 古い話数キャッシュがあれば自動で数え直す。起動直後は
    -- 他プラグインの更新確認・同期・自動バックアップ等と重なる
    -- ため、起動時日時チェック (90秒) より後へ大きくずらす。
    -- 走査中・読書中ならさらに延期する (tryAutoEpisodeRecount)。
    -- 起動時チェックが先に数え直しまで済ませた場合は何もしない。
    self:maybeAutoEpisodeRecount(180, true)
    self:maybeStartupDateCheck()
end

function FixEpubDates:onFileManagerReady()
    self:installProgressDisplayPatch()
end

function FixEpubDates:onReaderReady()
    reading_state.reading = true
    self:installProgressDisplayPatch()
    -- 最後に読んだ日を随時記録する (読みを邪魔しないよう
    -- 保存は少し遅らせてまとめる)。
    pcall(function() self:recordLastReadNow(false) end)
end

function FixEpubDates:onCloseDocument()
    -- 閉じた時点を最後に読んだ日時として確定し、すぐ保存する。
    pcall(function() self:recordLastReadNow(true) end)
    reading_state.reading = false
    schedule_pending_flush()
end

-- 本体に FileManagerReady イベントは無いため、実際に飛んでくる
-- PathChanged 等でもパッチ適用を試みる (冪等なので何度でもよい)。
-- フォルダ移動のたびに数え直し要否を調べ直さないための間引き。
-- now_seconds は後方で定義するため前方宣言して差し替える。
local now_seconds
local recount_check_throttled_at = 0
function FixEpubDates:onPathChanged()
    self:installLastReadCollate()
    self:installProgressDisplayPatch()
    -- 読書を終えてファイルブラウザへ戻った時等に、延期していた
    -- 話数の数え直しを走らせる (古いキャッシュがある時だけ)。
    -- フォルダ移動が続く間は始めず、確認自体も1分に1回まで。
    local now = now_seconds()
    if now - recount_check_throttled_at >= 60 then
        recount_check_throttled_at = now
        self:maybeAutoEpisodeRecount(15)
    end
end

function FixEpubDates:onBookMetadataChanged()
    self:installProgressDisplayPatch()
end

-- ファイルブラウザの一覧を作り直させる。走査で話数キャッシュが
-- 増えた直後や表示形式を変えた直後は、既に構築済みの一覧項目が
-- 古い文字列のまま残るため、これを呼ばないと画面に反映されない。
-- 一覧の作り直しは重い (表紙・メタデータの再構築) ため、
-- 短時間に重なった要求は1回にまとめて少し遅らせて実行する。
local refresh_scheduled = false
function FixEpubDates:refreshFileBrowser()
    if refresh_scheduled then return true end
    local chooser = self.ui and self.ui.file_chooser
    if not (chooser and type(chooser.refreshPath) == "function"
            and chooser.path) then
        return false
    end
    refresh_scheduled = true
    UIManager:scheduleIn(0.5, function()
        refresh_scheduled = false
        local current = self.ui and self.ui.file_chooser
        if current and type(current.refreshPath) == "function"
                and current.path then
            local ok, err = pcall(function()
                current:refreshPath()
            end)
            if not ok then
                logger.warn(
                    "FixEpubDates: refreshPath failed", err)
            end
        end
    end)
    return true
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
                    return "起動時チェック: "
                        .. (mode_label(DATE_CHECK_MODES,
                            self:dateCheckMode(), true) or "オフ")
                end,
                sub_item_table = radio_items(DATE_CHECK_MODES,
                    function() return self:dateCheckMode() end,
                    function(mode) self:setDateCheckMode(mode) end),
            },
            {
                text_func = function()
                    return "ファイルブラウザの進捗表示: "
                        .. (mode_label(PROGRESS_DISPLAY_MODES,
                            self:progressDisplayMode())
                            or "話数のみ")
                end,
                sub_item_table = radio_items(PROGRESS_DISPLAY_MODES,
                    function() return self:progressDisplayMode() end,
                    function(mode)
                        self:setProgressDisplayMode(mode)
                    end),
            },
            {
                text = "話数表示の診断",
                callback = function()
                    self:showEpisodeDisplayDiagnostics()
                end,
            },
            {
                text = "余計なキャッシュ・コンフリクトを掃除",
                callback = function()
                    self:confirmCleanup()
                end,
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
now_seconds = function()
    if socket and socket.gettime then
        local ok, t = pcall(socket.gettime)
        if ok and type(t) == "number" then return t end
    end
    return os.clock()
end

-- 再スケジュールに全部失敗した時の通知先 (実行中ロックの解除用)。
-- 走査・掃除の開始時に設定し、終了時に消す。
local schedule_fail_handler = nil

local function schedule_next(fn, delay)
    -- nextTick 直後再開だと入力イベントが挟まりにくいため、
    -- 間を空けてUIへ制御を戻す。手動処理は短く、起動時等の
    -- バックグラウンド処理は長く空けて占有率を下げる
    -- (スライス8ms＋間隔150msで約5%。v1.8.0までは
    -- 12ms＋90msで約12%、その前は20ms＋20msで約5割)。
    if UIManager.scheduleIn then
        local ok = pcall(UIManager.scheduleIn, UIManager,
            delay or 0.03, fn)
        if ok then return true end
    end
    if UIManager.nextTick then
        local ok = pcall(UIManager.nextTick, UIManager, fn)
        if ok then return true end
    end
    -- ここで fn() を即時実行すると、スライス分割が崩れて
    -- 再帰的に全件を一気に処理しかねないため実行しない。
    -- 代わりに実行中ロックを解除できるよう通知する。
    logger.warn("FixEpubDates: schedule_next failed")
    if schedule_fail_handler then
        local handler = schedule_fail_handler
        schedule_fail_handler = nil
        pcall(handler)
    end
    return false
end

-- 1スライスの上限 (秒)。Androidの「応答していない」を避けるため
-- 1回の処理は数十msで切り上げ、進捗表示を更新して次へ回す。
local SLICE_SECONDS = 0.03
-- 起動時等のバックグラウンド用。手動用 (30ms＋30ms) は変えず、
-- 自動用だけ占有率を下げる (8ms＋150msで約5%)。間隔を広げても
-- ウォッチドッグの停滞判定 (25秒) には十分届かない長さに留める。
local SLICE_SECONDS_QUIET = 0.008
local GAP_SECONDS = 0.03
local GAP_SECONDS_QUIET = 0.15

----------------------------------------------------------------------
-- 処理チェックポイントと停滞ウォッチドッグ
--
-- 走査・話数数え直し・掃除が途中で止まっても、次に開いた時に
-- 「どの段階で・何冊まで進んで・何のエラーで止まったか」が
-- 分かるよう、小さな記録を settings/fixepubdates_checkpoint.txt
-- へ原子的に残す (題名・パスは記録しない)。あわせて、再開
-- タイマーが何らかの理由で発火しなかった場合に備え、予約した
-- 次の区切りが25秒以上始まらなければウォッチドッグが予約し
-- 直す (古いタイマーが後から発火しても世代番号で無効化する
-- ため二重には走らない)。予約も実行も無いまま25秒止まった
-- 場合は、無言で止まり続けず段階と件数を表示して終了する。
----------------------------------------------------------------------

local checkpoint_state = nil
local checkpoint_written_at = 0

-- DataStorage のディレクトリ取得を1か所にまとめる (読めなければ nil)
local function data_storage_dir(method)
    if not DataStorage
            or type(DataStorage[method]) ~= "function" then
        return nil
    end
    local ok, dir = pcall(DataStorage[method], DataStorage)
    if not ok or type(dir) ~= "string" or dir == "" then
        return nil
    end
    return dir:gsub("/+$", "")
end
local function settings_path(name)
    local dir = data_storage_dir("getSettingsDir")
    return dir and (dir .. "/" .. name) or nil
end

-- LuaSettings 形式の記録ファイル (日時記録・最後に読んだ日・話数
-- キャッシュ) の読み書きを共通化する。
-- open: settings, raw, status ("ok"/"missing"/"failed")。
--   missing は記録がまだ無いだけで、保存はできる。
--   failed は読めなかった形で、呼び出し側は上書き保存しない。
local function open_records_file(path, label)
    if not LuaSettings or type(LuaSettings.open) ~= "function"
            or not path then
        return nil, nil, "failed"
    end
    local ok, settings = pcall(LuaSettings.open, LuaSettings, path)
    if not ok or not settings then
        logger.warn("FixEpubDates: " .. label .. " open failed",
            settings)
        return nil, nil, "failed"
    end
    local ok_read, raw = pcall(function()
        return settings:readSetting("records")
    end)
    if not ok_read or (raw ~= nil and type(raw) ~= "table") then
        logger.warn("FixEpubDates: " .. label .. " read failed", raw)
        return settings, nil, "failed"
    end
    if raw == nil then return settings, nil, "missing" end
    return settings, raw, "ok"
end
-- 戻り値: ok, 保存後ファイルの更新日時
local function save_records_file(settings, records, version, path,
        label)
    local ok, err = pcall(function()
        settings:saveSetting("version", version)
        settings:saveSetting("records", records or {})
        settings:saveSetting("updated_at", os.time())
        settings:flush()
    end)
    if not ok then
        logger.warn("FixEpubDates: save " .. label .. " failed", err)
        return false
    end
    return true, path
        and lfs.attributes(path, "modification") or nil
end

local function checkpoint_path()
    return settings_path("fixepubdates_checkpoint.txt")
end

local function checkpoint_sanitize(value)
    local text = tostring(value or "")
    text = text:gsub("[\r\n]+", " ")
    if #text > 300 then text = text:sub(1, 300) .. "…" end
    return text
end

local function write_checkpoint(force)
    if not checkpoint_state then return false end
    local now = now_seconds()
    if not force and now - checkpoint_written_at < 5 then
        return false
    end
    local path = checkpoint_path()
    if not path or not io or not io.open then return false end
    checkpoint_state.updated = os.time()
    local lines = {}
    for _, key in ipairs({ "state", "stage", "scanned", "total",
            "index", "entries", "recovered", "started",
            "updated", "error" }) do
        local value = checkpoint_state[key]
        if value ~= nil then
            lines[#lines + 1] = key .. "="
                .. checkpoint_sanitize(value)
        end
    end
    local tmp = path .. ".tmp"
    local ok = pcall(function()
        local file = assert(io.open(tmp, "w"))
        file:write(table.concat(lines, "\n"), "\n")
        file:close()
        assert(os.rename(tmp, path))
    end)
    if ok then
        checkpoint_written_at = now
    else
        pcall(os.remove, tmp)
    end
    return ok
end

local function set_checkpoint(fields, force)
    if not checkpoint_state then
        checkpoint_state = { started = os.time() }
    end
    for key, value in pairs(fields or {}) do
        checkpoint_state[key] = value
    end
    return write_checkpoint(force)
end

local function read_checkpoint()
    local path = checkpoint_path()
    if not path or not io or not io.open then return nil end
    local ok, result = pcall(function()
        local file = io.open(path, "r")
        if not file then return nil end
        local out = {}
        for line in file:lines() do
            local key, value = line:match("^([%w_]+)=(.*)$")
            if key then out[key] = value end
        end
        file:close()
        return out
    end)
    if ok and type(result) == "table" and result.stage then
        return result
    end
    return nil
end

-- 区切り実行の予約と停滞復旧をまとめたスケジューラ。
-- get_state() は finished, stage を返す。on_stall(stage) は
-- 予約も実行も無い停滞を検出した時に呼ばれる (終了処理用)。
local function make_step_scheduler(get_state, on_stall)
    local scheduler = {
        generation = 0,
        pending = nil, -- { fn, generation, since, stage }
        last_step_at = now_seconds(),
        waiting = false, -- 確認画面待ち等、意図的に止まる間
        recovered = 0,
        watchdog_started = false,
    }
    function scheduler:schedule(fn, delay, stage)
        self.generation = self.generation + 1
        local generation = self.generation
        self.pending = {
            fn = fn, generation = generation,
            since = now_seconds(), stage = stage,
        }
        return schedule_next(function()
            if generation ~= self.generation then return end
            self.pending = nil
            self.last_step_at = now_seconds()
            fn()
        end, delay)
    end
    function scheduler:touch(stage, fields)
        self.last_step_at = now_seconds()
        local update = { state = "running", stage = stage,
            recovered = self.recovered }
        for key, value in pairs(fields or {}) do
            update[key] = value
        end
        set_checkpoint(update)
    end
    function scheduler:start_watchdog()
        if self.watchdog_started then return end
        self.watchdog_started = true
        local function watchdog()
            local finished, stage = get_state()
            if finished then return end
            local now = now_seconds()
            if not self.waiting then
                if self.pending
                        and now - self.pending.since > 25 then
                    -- 再開タイマーが発火しなかった形として
                    -- 予約し直す。世代を進めるので、古い
                    -- タイマーが後から来ても二重に走らない。
                    self.recovered = self.recovered + 1
                    logger.warn("FixEpubDates: step timer stalled,"
                        .. " rescheduling",
                        self.pending.stage or stage)
                    set_checkpoint({
                        state = "running",
                        stage = (self.pending.stage or stage
                            or "処理中") .. "（再開を復旧）",
                        recovered = self.recovered,
                    }, true)
                    self:schedule(self.pending.fn, 0.05,
                        self.pending.stage)
                elseif not self.pending
                        and now - self.last_step_at > 25 then
                    logger.warn("FixEpubDates: no step scheduled,"
                        .. " giving up", stage)
                    set_checkpoint({
                        state = "stalled", stage = stage,
                        recovered = self.recovered,
                        error = "次の処理が予約されないまま"
                            .. "25秒以上止まりました",
                    }, true)
                    if on_stall then on_stall(stage) end
                    return
                end
            end
            UIManager:scheduleIn(10, watchdog)
        end
        UIManager:scheduleIn(10, watchdog)
    end
    return scheduler
end

local function is_file(path)
    return path and lfs.attributes(path, "mode") == "file"
end

local function is_dir(path)
    return path and lfs.attributes(path, "mode") == "directory"
end

-- realpath は表示・走査のたびに同じパスへ繰り返し呼ばれるため
-- 覚える。上限を超えたら丸ごと捨てる (単純で十分)。
local canonical_cache = {}
local canonical_cache_count = 0
local function canonical(path)
    if type(path) ~= "string" then return path end
    local cached = canonical_cache[path]
    if cached then return cached end
    local real = ffiutil.realpath and ffiutil.realpath(path)
    local result = real or path
    if canonical_cache_count >= 4000 then
        canonical_cache = {}
        canonical_cache_count = 0
    end
    canonical_cache[path] = result
    canonical_cache_count = canonical_cache_count + 1
    return result
end

----------------------------------------------------------------------
-- 起動時自動処理の順番待ち (共通ロック)
--
-- 自動バックアップ・Koofr自動更新・自作プラグイン更新の自動確認・
-- 本プラグインの自動処理 (起動時チェック/話数数え直し) が同時に
-- 動いて重くならないよう、settings/kai_startup_serial.lock を
-- 共通ロックとして1つずつ実行する。ファイルには所有者名と
-- 開始時刻をテキストで書く。更新時刻が10分以内のロックは
-- 保持中とみなし、自動処理は20秒ごとに再確認して待つ
-- (上限30分。超えたらその起動では見送る)。10分以上古い
-- ロックは残骸として奪う。処理中は区切りごとに更新時刻を
-- 新しくし (heartbeat)、終了・中止・例外時は自分が所有者の
-- 場合だけ消す。手動実行はロックに縛られないが、空いていれば
-- 取得して自動処理が割り込まないようにする。
-- ローカルバックアップは変更しないため、バックアップ作成中
-- (localbackup-*.zip.tmp が新しく存在する) の間も待つ。
-- 実行順序の目安は バックアップ → Koofr/プラグイン更新確認 →
-- 本プラグイン、で、本プラグインの自動処理は最後に回るよう
-- 起動90秒後 (日時チェック) / 180秒後 (話数数え直し) に置く。
----------------------------------------------------------------------

local SERIAL_LOCK_OWNER = "fixepubdates"
local SERIAL_LOCK_STALE = 600 -- 10分
local SERIAL_WAIT_LIMIT = 1800 -- 30分
local serial_lock_owned = false
local serial_lock_started = nil
local serial_lock_heartbeat_at = 0

local function serial_lock_path()
    return settings_path("kai_startup_serial.lock")
end

local function serial_lock_owner(path)
    if not io or not io.open then return nil end
    local ok, owner = pcall(function()
        local file = io.open(path, "r")
        if not file then return nil end
        local line = file:read("*l")
        file:close()
        return line
    end)
    if ok and type(owner) == "string" then
        return owner:gsub("%s+$", "")
    end
    return nil
end

local function write_serial_lock(path)
    if not io or not io.open then return false end
    local ok = pcall(function()
        local file = assert(io.open(path, "w"))
        file:write(SERIAL_LOCK_OWNER, "\n",
            tostring(serial_lock_started or os.time()), "\n")
        file:close()
    end)
    return ok
end

-- 取得を1回試みる。戻り値: true=取得した (またはロックを
-- 使えない環境でそのまま進んでよい), false=他者が保持中
local function try_acquire_serial_lock()
    if serial_lock_owned then return true end
    local path = serial_lock_path()
    if not path then return true end
    local mtime = lfs.attributes(path, "modification")
    -- 未来日時のロックは、保持中なら heartbeat で現在時刻へ
    -- 戻るはずなので、5分以上未来のものは残骸として奪う
    -- (日時異常の端末で待ち続ける形を防ぐ)。
    if type(mtime) == "number"
            and mtime - os.time() <= 300
            and os.time() - mtime < SERIAL_LOCK_STALE then
        local owner = serial_lock_owner(path)
        if owner ~= SERIAL_LOCK_OWNER then
            return false
        end
        -- 自分の名前のまま残っている場合は、前回起動の残骸
        -- (同一プロセス内の同時実行は date_fix_running で
        -- 防いでいる) として奪う
    end
    serial_lock_started = os.time()
    if not write_serial_lock(path) then
        -- 書けない環境では待ち続けず、そのまま進む
        logger.warn("FixEpubDates: serial lock write failed")
        serial_lock_started = nil
        return true
    end
    serial_lock_owned = true
    serial_lock_heartbeat_at = now_seconds()
    return true
end

local function release_serial_lock()
    if not serial_lock_owned then return end
    serial_lock_owned = false
    serial_lock_started = nil
    local path = serial_lock_path()
    if path and serial_lock_owner(path) == SERIAL_LOCK_OWNER then
        pcall(os.remove, path)
    end
end

-- 処理の区切りで呼ぶ。30秒に1回だけ更新時刻を新しくする。
local function serial_lock_heartbeat()
    if not serial_lock_owned then return end
    local now = now_seconds()
    if now - serial_lock_heartbeat_at < 30 then return end
    serial_lock_heartbeat_at = now
    local path = serial_lock_path()
    if not path then return end
    if serial_lock_owner(path) ~= SERIAL_LOCK_OWNER then
        -- 奪われていたら自分のものとして扱わない
        serial_lock_owned = false
        serial_lock_started = nil
        return
    end
    local ok = false
    if type(lfs.touch) == "function" then
        ok = pcall(lfs.touch, path)
    end
    if not ok then write_serial_lock(path) end
end

-- ローカルバックアップ作成中か (localbackup-*.zip.tmp の
-- 存在と新しさで判定。30分以上前の残骸は作成中とみなさない)
local function backup_tmp_active()
    local folder
    local ok_set, saved = pcall(function()
        return G_reader_settings:readSetting("localbackup_folder")
    end)
    if ok_set and type(saved) == "string" and saved ~= "" then
        folder = saved:gsub("/+$", "")
    else
        local dir = data_storage_dir("getDataDir")
        if dir then folder = dir .. "/backups" end
    end
    if not folder or not lfs.dir then return false end
    local active = false
    local ok_dir = pcall(function()
        for name in lfs.dir(folder) do
            if type(name) == "string"
                    and (name:match("^localbackup%-.*%.zip%.tmp$")
                        or name:match(
                            "^snapshot%-.*%.zip%.tmp$")) then
                local mtime = lfs.attributes(
                    folder .. "/" .. name, "modification")
                if type(mtime) ~= "number"
                        or (mtime - os.time() <= 300
                            and os.time() - mtime < 1800) then
                    active = true
                    break
                end
            end
        end
    end)
    return ok_dir and active or false
end

-- 自動処理用: バックアップ作成中・他者保持中なら20秒ごとに
-- 再確認して待ち、取得できたら on_ready を呼ぶ。on_ready が
-- true を返したらロックは処理側が終了時に解放する約束とし、
-- false ならここで解放する。待ち上限を超えたら on_giveup。
local function acquire_serial_slot(deadline, on_ready, on_giveup)
    local function attempt()
        if os.time() > deadline then
            set_checkpoint({ state = "gave_up",
                stage = "順番待ち（上限を超えたため見送り）" }, true)
            if on_giveup then on_giveup() end
            return
        end
        -- バックアップ作成中の判定はフォルダ走査を伴うため、
        -- 1回の確認で1度だけ行う (表示用に再判定しない)。
        local backup_active = backup_tmp_active()
        if backup_active
                or not try_acquire_serial_lock() then
            local path = serial_lock_path()
            local owner = path and serial_lock_owner(path) or nil
            set_checkpoint({ state = "waiting",
                stage = "順番待ち（"
                    .. (backup_active
                        and "バックアップ作成中"
                        or ("保持中: " .. tostring(owner or "不明")))
                    .. "）" })
            UIManager:scheduleIn(20, attempt)
            return
        end
        local ok, keep = pcall(on_ready)
        if not ok then
            logger.warn("FixEpubDates: serial slot start failed",
                keep)
            release_serial_lock()
            if on_giveup then on_giveup() end
            return
        end
        if not keep then release_serial_lock() end
    end
    attempt()
end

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
-- InfoMessage を差し替えて「何冊中何冊・何%」を表示する。
-- 処理は1冊 (または1チャンク) ごとに UIManager:nextTick で
-- 区切るので、表示が更新され画面が固まらない。
-- どちらもモーダルで、タップしても消えず下の画面も操作できない。
----------------------------------------------------------------------

local ProgressReporter = {}
ProgressReporter.__index = ProgressReporter

-- total が nil の場合は件数だけを表示する (履歴Pullなど総数不明時)
-- silent のときはダイアログを一切出さない (自動修正の修正
-- フェーズ等、読書を中断しないバックグラウンド処理用。
-- 件数の記録だけ進み、結果は完了通知で知らせる)。
function ProgressReporter:new(title, total, unit, silent)
    local self = setmetatable({
        title = title, total = total, unit = unit or "冊",
        done = 0, dialog = nil, last_shown = 0,
        cancelable = false, on_render = nil,
        silent = silent and true or false,
    }, ProgressReporter)
    self.detail = nil
    self.started_at = now_seconds()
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
    if self.detail then
        lines[#lines + 1] = self.detail
    end
    lines[#lines + 1] = string.format("経過 %d 秒",
        math.max(0, math.floor(now_seconds() - self.started_at)))
    if self.cancelable then
        lines[#lines + 1] = "画面をタップすると中止できます"
    end
    return table.concat(lines, "\n")
end

function ProgressReporter:render(force)
    if self.silent then return end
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

-- done 件まで終わったことだけを伝える (題名は表示しない)
function ProgressReporter:update(done, detail)
    local elapsed = math.floor(now_seconds() - self.started_at)
    if done == self.done and detail == self.detail
            and elapsed == self._elapsed_shown then
        return
    end
    self.done = done
    self.detail = detail
    self._elapsed_shown = elapsed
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
-- 記録日時への復元は lfs.touch(path, atime, target) で明示指定する。
-- アクセス日時 (atime) は本体の「最後に読んだ日付」なので、
-- 復元は更新日時 (mtime) だけを対象にし、atime は元の値
-- (異常値なら読書履歴の日時) のまま変えない。以前は
-- lfs.touch(path, target, target) で atime まで記録日時に
-- 書き換えており、本を更新した後に最後に読んだ日が
-- 変わってしまう原因になっていた。
-- 任意の日時を指定する utime は Android の外部ストレージで
-- 権限エラー (EPERM) になりやすいが、記録がある場合に現在時刻へ
-- 勝手に落とすことはしない。記録が無い場合の現在時刻修正では、
-- まず atime を保った明示指定を試し、駄目なら lfs.touch(path)
-- (引数なし = 現在時刻) の後に atime だけ戻し直す。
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


----------------------------------------------------------------------
-- 正常な日時の記録
--
-- 記録は settings/fixepubdates_dates.lua に保存する。
-- records[正規化パス] = {
--   path, mtime, size, name, hash, recorded_at, last_seen
-- }
-- 正常な日時だけを記録し、異常値では決して上書きしない。
-- 内容が同じ (partial_md5 とサイズが同じ) のに日時だけが記録より
-- 大きく古い場合は、過去へのずれとして復元対象にする。
-- 記録より新しい正常な日時は本の更新とみなして記録を更新する。
-- 内容が変わった正常な更新は新しい日時で記録を更新する。
----------------------------------------------------------------------

local function basename(path)
    return type(path) == "string" and path:match("([^/]+)$") or path
end

local function valid_record_mtime(self, mtime, now)
    return type(mtime) == "number" and not self:abnormalMtime(mtime, now)
end

function FixEpubDates:dateRecordPath()
    return settings_path(DATE_RECORD_FILE)
end

function FixEpubDates:loadDateRecords(force)
    if self._date_records and not force then
        return self._date_records
    end
    if self._date_records and force
            and not self._date_records_load_failed then
        -- 別インスタンス (ファイルブラウザ側/読書画面側) が
        -- 更新していた場合だけ読み直す。ファイルが変わって
        -- いなければ全件の再解析はしない (走査開始のたびに
        -- 同期的に固まる原因だった)。未保存の変更がある場合も
        -- 捨てない。
        if self._date_records_dirty then
            return self._date_records
        end
        local path = self:dateRecordPath()
        local mtime = path
            and lfs.attributes(path, "modification") or nil
        if mtime == self._date_records_file_mtime then
            return self._date_records
        end
    end
    local records = {}
    self._date_records = records
    self._date_records_settings = nil
    self._date_records_dirty = false
    self._date_records_load_failed = false
    self._date_records_file_mtime = nil
    self._date_record_by_hash = nil
    self._date_record_by_name = nil
    local path = self:dateRecordPath()
    local settings, raw, status = open_records_file(
        path, "date records")
    self._date_records_settings = settings
    if settings then
        self._date_records_file_mtime =
            lfs.attributes(path, "modification")
    end
    if status == "failed" then
        self._date_records_load_failed = true
        return records
    end
    if status == "missing" then return records end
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
    local ok, mtime = save_records_file(
        self._date_records_settings, self._date_records, 1,
        self:dateRecordPath(), "date records")
    if not ok then return false end
    self._date_records_dirty = false
    self._date_records_file_mtime = mtime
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
        -- 同じ記録の確認だけなら、記録ファイル全体の保存を
        -- 頻繁に走らせないよう last_seen は週1回程度だけ更新する
        -- (整理の保持期間は180日なので十分)。
        if not existing.last_seen
                or now - existing.last_seen >= 7 * 86400 then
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
            and mtime < existing.mtime - DATE_RECORD_TOLERANCE
            and existing.size == size and existing.hash and hash
            and existing.hash == hash then
        -- 内容は同じなのに日時だけ過去へずれている。
        -- 記録より新しい正常な日時は、Koofr更新等で本が
        -- 更新された形と区別できないため、復元対象にせず
        -- 下の recordNormalDate で記録を新しい日時へ更新する。
        -- (以前は新しい日時も復元対象にして、更新直後の
        --  mtime と最後に読んだ日付を巻き戻していた)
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
            if old_record
                    and mtime < old_record.mtime
                        - DATE_RECORD_TOLERANCE then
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
    if #abnormal == 0 then return 0, 0 end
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
            .. "記録するまで、異常な日時は現在時刻へ修正されます。\n"
            .. "最後に読んだ日の記録も消えます。",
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
            -- 最後に読んだ日の記録もあわせて消す
            self:loadLastReadRecords(true)
            self._lastread_records = {}
            self._lastread_dirty = true
            lastread_sort_cache = nil
            if not self:saveLastReadRecords() then
                saved = false
            end
            if saved then
                showInfo("記録した日時をリセットしました。", 3)
            else
                showInfo("記録した日時をリセットできませんでした。", 5)
            end
        end,
    })
end

-- 守るべきアクセス日時 (atime = 最後に読んだ日付) を返す。
-- 現在の atime が正常ならそれをそのまま守る。atime 自体が
-- 異常値 (1997年・未来等) の場合は読書履歴の日時を使う。
-- どちらも無ければ nil (呼び出し側で修正先の日時を使う)。
-- 読書履歴リスト (読めなければ nil)
local function read_history_hist()
    local ok, ReadHistory = pcall(require, "readhistory")
    if ok and type(ReadHistory) == "table"
            and type(ReadHistory.hist) == "table" then
        return ReadHistory.hist
    end
    return nil
end

function FixEpubDates:preservedAtime(path, now)
    now = now or os.time()
    local atime = lfs.attributes(path, "access")
    if type(atime) == "number"
            and not self:abnormalMtime(atime, now) then
        return atime
    end
    local hist = read_history_hist()
    if hist then
        local real = canonical(path)
        for _, v in ipairs(hist) do
            if type(v) == "table" and type(v.file) == "string"
                    and (v.file == path or v.file == real
                        or canonical(v.file) == real)
                    and type(v.time) == "number"
                    and not self:abnormalMtime(v.time, now) then
                return v.time
            end
        end
    end
    return nil
end

-- 1ファイルの異常な日時を直す。記録日時があればそれを優先し、
-- 無い場合だけ現在時刻へ直す。直すのは更新日時 (mtime) だけで、
-- アクセス日時 (atime = 最後に読んだ日付) は変えない。
-- 戻り値: ok, changed, source ("record"/"now"/"none"), actual_mtime
function FixEpubDates:fixAbnormalMtime(path, now, recorded_mtime)
    now = now or os.time()
    local mtime = lfs.attributes(path, "modification")
    local current_bad = self:abnormalMtime(mtime, now)
    -- 記録より新しい正常な日時は本の更新とみなし、巻き戻さない。
    local discrepancy = recorded_mtime
        and valid_record_mtime(self, recorded_mtime, now)
        and type(mtime) == "number"
        and mtime < recorded_mtime - DATE_RECORD_TOLERANCE
    if not current_bad and not discrepancy then
        return true, false, "none", mtime
    end
    if type(lfs.touch) ~= "function" then
        return false, false, recorded_mtime and "record" or "now", mtime
    end
    local atime = self:preservedAtime(path, now)
    if recorded_mtime
            and valid_record_mtime(self, recorded_mtime, now) then
        -- 記録がある場合は mtime だけ記録日時へ戻し、
        -- atime は元の最後に読んだ日付のままにする。
        -- 失敗しても現在時刻へは落とさない。
        pcall(function()
            return lfs.touch(path, atime or recorded_mtime,
                recorded_mtime)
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
    -- 記録が無い場合のみ現在時刻へ。まず atime を保った明示指定を
    -- 試し、駄目なら引数なし (Android外部ストレージでも通りやすい
    -- 形) で直してから atime だけ戻し直す。
    pcall(function()
        return lfs.touch(path, atime or now, now)
    end)
    mtime = lfs.attributes(path, "modification")
    if self:abnormalMtime(mtime, os.time()) then
        pcall(function() return lfs.touch(path) end)
        mtime = lfs.attributes(path, "modification")
        if atime and type(mtime) == "number"
                and not self:abnormalMtime(mtime, os.time()) then
            pcall(function()
                return lfs.touch(path, atime, mtime)
            end)
            mtime = lfs.attributes(path, "modification")
        end
    end
    if self:abnormalMtime(mtime, os.time()) then
        logger.warn("FixEpubDates: mtime fix failed", path, mtime)
        return false, false, "now", mtime
    end
    return true, true, "now", mtime
end


----------------------------------------------------------------------
-- 最後に読んだ日の記録と復元
--
-- ファイルブラウザの「最後に読んだ日」は EPUB ファイルの
-- アクセス日時 (atime) そのもので、本を更新で置き換えたり
-- 日時を付け直したりすると変わってしまう。そこで本を開いた時
-- (ReaderReady) と閉じた時 (CloseDocument) に、パスと日時を
-- settings/fixepubdates_lastread.lua へ随時記録する。走査時に
-- atime が記録とずれていたら記録の方へ戻す (mtime は変えない)。
-- 本当に新しく読んだ場合は開いた時点で記録が更新されているため、
-- 古い記録で上書きすることはない。逆に、記録より新しい atime は
-- 更新・同期等による外部の付け直しとみなして戻す (プラグインを
-- 無効にしている間に読んだ分は戻ってしまう点に注意)。
-- 記録が無い本は、読書履歴の日時があればそれを、無ければ現在の
-- atime (正常な場合) を最初の記録として取り込む。
--
-- 【共有記録の形式 (他プラグインとの共通仕様)】
-- このファイル settings/fixepubdates_lastread.lua が、最後に
-- 読んだ日の共有記録の正本である。移行で壊さないため、形式は
-- 変えないこと。
--   形式: LuaSettings 風ファイル (本体の LuaSettings で読める形)。
--     version    = 1
--     updated_at = 保存時刻 (epoch秒)
--     records    = {
--         [正規化パス] = {
--             last_read = 最後に読んだ日時 (epoch秒),
--             name = ファイル名,      -- 移動・改名の引き継ぎ用
--             size = バイト数,        -- 同上 (name+size が一意な
--         },                          -- 場合だけ引き継ぐ)
--         ...
--     }
--   キーの正規化パスは ffiutil.realpath 済みのパス (取れなければ
--   元のパス)。last_read が異常値 (2000年より前・1日以上未来等)
--   の記録は読み手側で無効として扱う。
--   書き手は本プラグインのみ。他プラグインは読み取り専用で使い、
--   ファイルが無い・壊れている・本プラグイン未導入の場合は
--   読書履歴や従来の並び順へフォールバックし、決してエラーで
--   止まらないこと。読み手はファイルの更新日時 (mtime) が
--   変わった時だけ再読込するキャッシュにすること (一覧表示の
--   たびに全記録を読み直さない)。
----------------------------------------------------------------------

local LASTREAD_FILE = "fixepubdates_lastread.lua"
local LASTREAD_TOLERANCE = 120 -- 開いた時刻と atime のずれ許容 (秒)
local lastread_save_scheduled = false

function FixEpubDates:lastReadPath()
    return settings_path(LASTREAD_FILE)
end

function FixEpubDates:loadLastReadRecords(force)
    if self._lastread_records and not force then
        return self._lastread_records
    end
    if self._lastread_records and force
            and not self._lastread_load_failed
            and not self._lastread_dirty then
        local path = self:lastReadPath()
        local mtime = path
            and lfs.attributes(path, "modification") or nil
        if mtime == self._lastread_file_mtime then
            return self._lastread_records
        end
    end
    local records = {}
    self._lastread_records = records
    self._lastread_settings = nil
    self._lastread_dirty = false
    self._lastread_load_failed = false
    self._lastread_file_mtime = nil
    local path = self:lastReadPath()
    local settings, raw, status = open_records_file(
        path, "lastread records")
    self._lastread_settings = settings
    if settings then
        self._lastread_file_mtime =
            lfs.attributes(path, "modification")
    end
    if status == "failed" then
        self._lastread_load_failed = true
        return records
    end
    if status == "missing" then return records end
    local now = os.time()
    for key, rec in pairs(raw) do
        if type(key) == "string" and key ~= ""
                and type(rec) == "table"
                and type(rec.last_read) == "number"
                and not self:abnormalMtime(rec.last_read, now) then
            records[key] = {
                last_read = rec.last_read,
                name = type(rec.name) == "string" and rec.name or nil,
                size = type(rec.size) == "number" and rec.size or nil,
            }
        end
    end
    return records
end

function FixEpubDates:saveLastReadRecords()
    if not self._lastread_dirty then return true end
    if self._lastread_load_failed or not self._lastread_settings then
        return false
    end
    local ok, mtime = save_records_file(
        self._lastread_settings, self._lastread_records, 1,
        self:lastReadPath(), "lastread records")
    if not ok then return false end
    self._lastread_dirty = false
    self._lastread_file_mtime = mtime
    return true
end

-- 保存を少し遅らせてまとめる (開くたびに全記録を書き直さない)。
function FixEpubDates:scheduleSaveLastRead()
    if lastread_save_scheduled then return end
    lastread_save_scheduled = true
    UIManager:scheduleIn(3, function()
        lastread_save_scheduled = false
        pcall(function() self:saveLastReadRecords() end)
    end)
end

-- 開いている本の最後に読んだ日時を今として記録する。
-- flush=true (閉じた時) はすぐ保存し、それ以外は遅延保存。
function FixEpubDates:recordLastReadNow(flush)
    local file = self.ui and self.ui.document
        and self.ui.document.file
    if type(file) ~= "string" or file == "" then return false end
    if file:sub(-5):lower() ~= ".epub" then return false end
    local now = os.time()
    local records = self:loadLastReadRecords(true)
    local key = canonical(file) or file
    local existing = records[key]
    if existing
            and math.abs(existing.last_read - now)
                <= LASTREAD_TOLERANCE
            and not flush then
        return true -- ほぼ同じ記録があるので書き直さない
    end
    local attr = lfs.attributes(file)
    records[key] = {
        last_read = now,
        name = basename(file),
        size = attr and attr.size or (existing and existing.size),
    }
    self._lastread_dirty = true
    lastread_sort_cache = nil
    if flush then
        return self:saveLastReadRecords()
    end
    self:scheduleSaveLastRead()
    return true
end

-- 読書履歴から最後に開いた日時を引く (記録の初期取り込み用)。
function FixEpubDates:historyLastRead(path, now)
    now = now or os.time()
    if not self._history_map then
        self._history_map = {}
        local hist = read_history_hist()
        if hist then
            for _, v in ipairs(hist) do
                if type(v) == "table" and type(v.file) == "string"
                        and type(v.time) == "number" then
                    local key = canonical(v.file) or v.file
                    if not self._history_map[key]
                            or v.time > self._history_map[key] then
                        self._history_map[key] = v.time
                    end
                end
            end
        end
    end
    local key = canonical(path) or path
    local t = self._history_map[key] or self._history_map[path]
    if type(t) == "number" and not self:abnormalMtime(t, now) then
        return t
    end
    return nil
end

-- 走査中の1冊について、最後に読んだ日のずれを判定する。
-- 戻り値: 復元候補なら item、無ければ nil。
-- 記録が無い本は履歴日時 or 現在の atime を記録として取り込む。
function FixEpubDates:checkLastRead(path, name, atime, size, now)
    now = now or os.time()
    -- 開いている本は読書中なので対象にしない (記録は開いた時に済む)
    local current = self.ui and self.ui.document
        and self.ui.document.file
    if current and (canonical(current) or current)
            == (canonical(path) or path) then
        return nil
    end
    local records = self:loadLastReadRecords()
    local key = canonical(path) or path
    local record = records[key]
    if not record then
        -- 移動・改名した本はファイル名+サイズが一意な場合だけ引き継ぐ
        local found_key, found = nil, nil
        for k, rec in pairs(records) do
            if rec.name == name and rec.size == size
                    and not is_file(k) then
                if found then found = false break end
                found_key, found = k, rec
            end
        end
        if found then
            record = found
            records[key] = record
            records[found_key] = nil
            self._lastread_dirty = true
        end
    end
    if not record then
        local seed = self:historyLastRead(path, now)
        if not seed and type(atime) == "number"
                and not self:abnormalMtime(atime, now) then
            seed = atime
        end
        if seed then
            records[key] = {
                last_read = seed, name = name, size = size,
            }
            self._lastread_dirty = true
            record = records[key]
        else
            return nil
        end
    end
    if type(atime) == "number"
            and not self:abnormalMtime(atime, now)
            and math.abs(atime - record.last_read)
                <= LASTREAD_TOLERANCE then
        if record.size ~= size or record.name ~= name then
            record.size, record.name = size, name
            self._lastread_dirty = true
        end
        return nil
    end
    return {
        path = path, name = name, size = size,
        atime = atime, last_read = record.last_read,
        reason = "最後に読んだ日が記録と異なる",
    }
end

-- atime だけを記録へ戻す (mtime は現在のまま変えない)。
function FixEpubDates:restoreLastRead(item, now)
    now = now or os.time()
    if type(lfs.touch) ~= "function" then return false end
    local mtime = lfs.attributes(item.path, "modification")
    if type(mtime) ~= "number"
            or self:abnormalMtime(mtime, now) then
        -- mtime 自体が異常な本は日時修正側に任せる
        return false
    end
    pcall(function()
        return lfs.touch(item.path, item.last_read, mtime)
    end)
    local atime = lfs.attributes(item.path, "access")
    local new_mtime = lfs.attributes(item.path, "modification")
    if type(atime) == "number"
            and not self:abnormalMtime(atime, os.time())
            and math.abs(atime - item.last_read) <= 86400
            and type(new_mtime) == "number"
            and math.abs(new_mtime - mtime) <= 86400 then
        return true
    end
    logger.warn("FixEpubDates: lastread restore failed",
        item.path, item.last_read, atime)
    return false
end

----------------------------------------------------------------------
-- 並び順「読書履歴順」
--
-- 本体の「最後に読んだ日付」順はファイルのアクセス日時 (atime)
-- そのものなので、シャットダウン等で atime が都度リセットされる
-- 端末 (Bigme B6 の SD カード等) では順番が崩れてしまう。
-- そこで、本を開いた時・閉じた時に記録している最後に読んだ日時
-- (settings/fixepubdates_lastread.lua) を元に並べる並び順を、
-- 本体の並び順の一覧 (BookList.collates) へ「読書履歴順」として
-- 追加する。atime には頼らない。記録が無い本は読書履歴の日時を
-- 代わりに使い (記録と履歴の新しい方)、どちらも無い本は後ろへ
-- 名前順で並ぶ。移動・改名した本は、ファイル名+サイズが一意で
-- 旧パスがもう無い場合だけ記録を引き継いで判定する (走査時の
-- 引き継ぎと同じ条件)。右端 (一番後ろ) には最後に読んだ日時を
-- "2026-12-18 19:00" 形式で表示する (本体のロケール形式に
-- 依存せず、曜日などは出さない)。
-- フォルダは本体の他の並び順と同様、名前順で先に並ぶ。
-- 「逆順に並び替え」を付けると古い順になる (本体の仕様)。
----------------------------------------------------------------------

local LASTREAD_COLLATE_ID = "fixepubdates_lastread"

-- 一覧生成1回分の判定材料 (記録・履歴) をまとめて用意する。
-- item_func は本ごとに呼ばれるため、短時間はキャッシュを使い
-- 記録ファイルや履歴を本ごとに読み直さない。
function FixEpubDates:lastReadSortData()
    local now = now_seconds()
    if lastread_sort_cache
            and now - lastread_sort_cache_at < 5 then
        return lastread_sort_cache
    end
    -- 未保存の記録がある場合は読み直して捨てない
    local records = self._lastread_dirty
        and self:loadLastReadRecords()
        or self:loadLastReadRecords(true)
    local by_name_size = {}
    for key, rec in pairs(records) do
        if rec.name and rec.size then
            local name_key = rec.name .. "\0" .. rec.size
            local list = by_name_size[name_key]
            if not list then
                list = {}
                by_name_size[name_key] = list
            end
            list[#list + 1] = { key = key, time = rec.last_read }
        end
    end
    local history = {}
    local hist = read_history_hist()
    if hist then
        local now_time = os.time()
        for _, v in ipairs(hist) do
            if type(v) == "table" and type(v.file) == "string"
                    and type(v.time) == "number"
                    and not self:abnormalMtime(v.time, now_time) then
                if not history[v.file]
                        or v.time > history[v.file] then
                    history[v.file] = v.time
                end
                local key = canonical(v.file)
                if key and key ~= v.file
                        and (not history[key]
                            or v.time > history[key]) then
                    history[key] = v.time
                end
            end
        end
    end
    lastread_sort_cache = {
        records = records,
        by_name_size = by_name_size,
        history = history,
    }
    lastread_sort_cache_at = now
    return lastread_sort_cache
end

-- 1冊分の「最後に読んだ日時」を記録と履歴から引く (無ければ nil)。
function FixEpubDates:lastReadSortTime(path, size)
    if type(path) ~= "string" or path == "" then return nil end
    local data = self:lastReadSortData()
    local key = canonical(path) or path
    local best = nil
    local record = data.records[key] or data.records[path]
    if record then best = record.last_read end
    local hist_time = data.history[key] or data.history[path]
    if hist_time and (not best or hist_time > best) then
        best = hist_time
    end
    if not best and size then
        -- 移動・改名した本: ファイル名+サイズが一意で、旧パスの
        -- ファイルがもう無い場合だけ記録を引き継ぐ
        local list = data.by_name_size[
            (basename(path) or "") .. "\0" .. size]
        if list then
            local found, ambiguous = nil, false
            for _, candidate in ipairs(list) do
                if candidate.key ~= key and candidate.key ~= path
                        and not is_file(candidate.key) then
                    if found then
                        ambiguous = true
                        break
                    end
                    found = candidate.time
                end
            end
            if found and not ambiguous then best = found end
        end
    end
    return best
end

-- 本体の並び順の一覧へ「読書履歴順」を登録する (冪等)。
-- 並び順メニューは一覧を開く時に collates から組み立てられるため、
-- ここへ足すだけで「並び順」の欄に出る。古い本体では collates が
-- FileChooser 側にあるため、そちらも見る。
function FixEpubDates:installLastReadCollate()
    local collates = BookList and type(BookList.collates) == "table"
        and BookList.collates or nil
    if not collates then
        local FileChooser = optional_require("ui/widget/filechooser")
        if FileChooser and type(FileChooser.collates) == "table" then
            collates = FileChooser.collates
        end
    end
    if not collates then
        lastread_collate_diag =
            "未適用: 並び順の一覧 (collates) が無い"
        return false
    end
    local existing = collates[LASTREAD_COLLATE_ID]
    if existing and existing._fixepubdates_owner == self then
        lastread_collate_diag = "適用済み"
        return true
    end
    local plugin = self
    local ok, err = pcall(function()
        collates[LASTREAD_COLLATE_ID] = {
            text = "読書履歴順",
            -- 本体の「最後に読んだ日付」(30) の次に置く
            menu_order = 35,
            compares_names = false,
            _fixepubdates_owner = plugin,
            init_sort_func = function()
                return function(a, b)
                    local a_time = a.last_read_time or 0
                    local b_time = b.last_read_time or 0
                    if a_time ~= b_time then
                        return a_time > b_time
                    end
                    if BookList
                            and BookList.compareSortTitles then
                        return BookList.compareSortTitles(
                            a.sort_text, b.sort_text,
                            a.text or "", b.text or "")
                    end
                    return (a.text or "") < (b.text or "")
                end
            end,
            item_func = function(item)
                local path = item.path or item.file
                local size = item.attr and item.attr.size or nil
                local ok_time, time = pcall(function()
                    return plugin:lastReadSortTime(path, size)
                end)
                if ok_time then
                    item.last_read_time = time
                else
                    item.last_read_time = nil
                    logger.warn(
                        "FixEpubDates: lastread sort lookup"
                        .. " failed", path, time)
                end
                if BookList and BookList.getSortText then
                    local ok_text, sort_text = pcall(
                        BookList.getSortText, item.text)
                    if ok_text then item.sort_text = sort_text end
                end
            end,
            mandatory_func = function(item)
                -- 右端 (一番後ろ) に、最後に読んだ日時を
                -- "2026-12-18 19:00" 形式で出す。記録が無い本は
                -- "–"。本体のロケール形式 (曜日入り等) には
                -- 依存しない。
                if not item.last_read_time then return "–" end
                local ok_date, text = pcall(os.date,
                    "%Y-%m-%d %H:%M", item.last_read_time)
                if ok_date and type(text) == "string"
                        and text ~= "" then
                    return text
                end
                return "–"
            end,
        }
    end)
    if ok then
        lastread_collate_diag = "適用済み"
    else
        lastread_collate_diag = "未適用: " .. tostring(err)
        logger.warn("FixEpubDates: install lastread collate"
            .. " failed", err)
    end
    return ok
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

----------------------------------------------------------------------
-- 話数表示のキャッシュ
--
-- ファイルブラウザの進捗表示を「123話/456話」にするための総話数と
-- 前付け (表紙・目次等) のずれを、走査時にEPUBの目次 (nav/ncx)
-- から数えて settings/fixepubdates_episodes.lua にキャッシュする。
-- 表示時はキャッシュと保存済み読書位置 (last_xpointer の
-- DocFragment番号) だけを読み、EPUBは開かない。キャッシュは
-- パス＋mtime＋サイズで有効性を判定し、EPUBが更新されたら
-- 次の走査で作り直す。それまでは%表示にフォールバックする。
----------------------------------------------------------------------

local EPISODE_CACHE_FILE = "fixepubdates_episodes.lua"
-- 話数の数え方を変えたらこの版を上げる。古い版の記録は捨て、
-- 起動後に自動で数え直しの走査を走らせる (手動走査は不要)。
local EPISODE_CACHE_VERSION = 4
local EPISODE_CACHE_MAX = 60000
local episode_cache = nil -- canonical path -> record
local episode_cache_settings = nil
local episode_cache_dirty = false
local episode_cache_load_failed = false
local episode_cache_file_mtime = nil
local episode_cache_by_basename = nil -- basename -> {record,...}
-- 古い版のキャッシュを検出したら {version=旧版, count=冊数} が入る
local episode_cache_stale = nil
-- 表示のたびにキャッシュファイルの更新確認 (パス組み立て＋stat)
-- をしないよう、確認は数秒に1回までにする
local episode_cache_checked_at = 0
local episode_recount_scheduled = false
local episode_recount_waiting = false -- 共通ロックの順番待ち中
-- ユーザーが数え直しを中止したら、その起動中は自動で再開しない
-- (次回起動時にまた自動で数え直す)
local episode_recount_cancelled = false
-- 表示文字列の短期キャッシュ (path -> {text, reason, mode, at})。
-- 一覧の再構築が短時間に重なっても sidecar を開き直さない。
-- 話数キャッシュが更新されたら捨てる (update_episode_cache)。
local display_string_cache = {}
local display_string_cache_count = 0
-- ファイルブラウザ側と読書画面側の別インスタンスで走査が
-- 重ならないようにする全体ロック
local date_fix_running = false
-- 走査ごとの集計 (結果表示用)
local episode_stats = nil

-- 数え直しが必要な状態を端末に残す。中止や途中終了で一部しか
-- 数え直せなくても、次回起動時に続きを自動で走らせるため。
local function episode_recount_pending()
    local ok, value = pcall(function()
        return G_reader_settings:readSetting(
            "fixepubdates_episode_recount_pending")
    end)
    return ok and value == EPISODE_CACHE_VERSION
end

local function set_episode_recount_pending(on)
    pcall(function()
        G_reader_settings:saveSetting(
            "fixepubdates_episode_recount_pending",
            on and EPISODE_CACHE_VERSION or 0)
    end)
end

local function episode_cache_path()
    return settings_path(EPISODE_CACHE_FILE)
end

local function load_episode_cache(force)
    if episode_cache and not force then
        local now = now_seconds()
        if now - episode_cache_checked_at < 2 then
            return episode_cache
        end
        episode_cache_checked_at = now
        -- 別インスタンス (読書画面側等) が更新していたら読み直す
        local path = episode_cache_path()
        local mtime = path and lfs.attributes(path, "modification")
        if mtime == episode_cache_file_mtime then
            return episode_cache
        end
    end
    local path = episode_cache_path()
    episode_cache_checked_at = now_seconds()
    local records = {}
    episode_cache = records
    episode_cache_by_basename = nil
    episode_cache_settings = nil
    episode_cache_dirty = false
    episode_cache_load_failed = false
    episode_cache_file_mtime = path
        and lfs.attributes(path, "modification") or nil
    local settings, raw, status = open_records_file(
        path, "episode cache")
    episode_cache_settings = settings
    if status == "failed" then
        episode_cache_load_failed = true
        return records
    end
    if status == "missing" then return records end
    local ok_ver, cache_version = pcall(function()
        return settings:readSetting("version")
    end)
    -- 現在の版と違う記録は話数の数え方が古く実話数とずれるため
    -- 捨てる (章が無い本で少なく数えた記録も含む)。
    -- 捨てた分は起動後に自動で数え直す走査を走らせて作り直す。
    if not ok_ver or cache_version ~= EPISODE_CACHE_VERSION then
        local count = 0
        for _ in pairs(raw) do count = count + 1 end
        if count > 0 then
            episode_cache_stale = {
                version = ok_ver and cache_version or nil,
                count = count,
            }
            set_episode_recount_pending(true)
        end
        return records
    end
    episode_cache_stale = nil
    -- 読み込んだ記録はそのまま使う。全話分のテーブルを複製して
    -- 正規化し直すと、冊数×話数に比例して起動直後の表示が
    -- 同期的に固まる。最低限の形だけ確認し、壊れた記録は
    -- 表示側の pcall で本体表示にフォールバックする。
    for key, rec in pairs(raw) do
        if type(key) == "string" and key ~= ""
                and type(rec) == "table"
                and type(rec.total) == "number" and rec.total > 0
                and type(rec.episodes) == "table"
                and #rec.episodes > 0
                and type(rec.episodes[1]) == "table"
                and type(rec.episodes[1].i) == "number"
                and rec.episodes[1].i >= 1 then
            rec.total = math.floor(rec.total)
            if type(rec.method) ~= "string" then
                rec.method = "spine"
            end
            rec.offset = rec.episodes[1].i - 1
            records[key] = rec
        end
    end
    return records
end

local function save_episode_cache()
    if not episode_cache_dirty then return true end
    if episode_cache_load_failed or not episode_cache_settings then
        return false
    end
    -- 上限を超えたら古いものから落とす
    local count = 0
    for _ in pairs(episode_cache or {}) do count = count + 1 end
    if count > EPISODE_CACHE_MAX then
        local keys = {}
        for key, rec in pairs(episode_cache) do
            table.insert(keys, { key = key,
                updated_at = rec.updated_at or 0 })
        end
        table.sort(keys, function(a, b)
            return a.updated_at < b.updated_at
        end)
        for i = 1, count - EPISODE_CACHE_MAX do
            episode_cache[keys[i].key] = nil
        end
    end
    local ok, mtime = save_records_file(
        episode_cache_settings, episode_cache, EPISODE_CACHE_VERSION,
        episode_cache_path(), "episode cache")
    if not ok then return false end
    episode_cache_dirty = false
    episode_cache_file_mtime = mtime
    return true
end

local function episode_cache_count()
    local n = 0
    for _ in pairs(load_episode_cache()) do n = n + 1 end
    return n
end

local function episode_record_matches(rec, mtime, size)
    if not rec then return false end
    if rec.size ~= size then return false end
    -- FAT32/exFAT は日時の粒度が粗く、走査時と表示時で
    -- 数秒ずれることがあるため少しだけ許容する
    if type(rec.mtime) ~= "number" or type(mtime) ~= "number" then
        return rec.mtime == mtime
    end
    return math.abs(rec.mtime - mtime) <= 2
end

local function episode_cache_record(path, mtime, size)
    if type(path) ~= "string" then return nil end
    if mtime == nil or size == nil then
        local attr = lfs.attributes(path)
        if not attr then return nil end
        mtime, size = attr.modification, attr.size
    end
    local records = load_episode_cache()
    -- まずパスそのままで引き、realpath は外れた時だけ
    local rec = records[path] or records[canonical(path)]
    if episode_record_matches(rec, mtime, size) then return rec end
    -- パス表記が走査時と表示時で違う場合 (SDカードのマウント表記、
    -- シンボリックリンク等) は、ファイル名＋サイズ＋日時が一致する
    -- 記録が1件だけならそれを使う
    if not episode_cache_by_basename then
        episode_cache_by_basename = {}
        for key, r in pairs(records) do
            local name = basename(key)
            if name then
                local list = episode_cache_by_basename[name]
                if not list then
                    list = {}
                    episode_cache_by_basename[name] = list
                end
                table.insert(list, r)
            end
        end
    end
    local candidates = episode_cache_by_basename[basename(path) or ""]
    if candidates then
        local found, found_count = nil, 0
        for _, r in ipairs(candidates) do
            if episode_record_matches(r, mtime, size) then
                found, found_count = r, found_count + 1
            end
        end
        if found_count == 1 then return found end
    end
    return nil
end

-- 日時修正でファイルのmtimeが変わっても話数キャッシュが
-- 無効にならないよう、記録側のmtimeを追随させる
local function touch_episode_cache_mtime(path, mtime)
    if type(path) ~= "string" or type(mtime) ~= "number" then
        return
    end
    local records = load_episode_cache()
    local rec = records[path] or records[canonical(path)]
    if rec and rec.mtime ~= mtime then
        rec.mtime = mtime
        episode_cache_dirty = true
    end
end

-- キャッシュへ1冊分を入れる。変わった場合だけ集計にも数える。
local function update_episode_cache(path, name, mtime, size, info)
    if type(path) ~= "string" or type(info) ~= "table"
            or type(info.episodes) ~= "table"
            or #info.episodes == 0
            or type(info.total) ~= "number" or info.total <= 0 then
        return false
    end
    if mtime == nil or size == nil then
        local attr = lfs.attributes(path)
        if not attr then return false end
        mtime, size = attr.modification, attr.size
    end
    local key = canonical(path)
    local records = load_episode_cache()
    local old = records[key]
    if old and old.mtime == mtime and old.size == size
            and old.total == info.total
            and old.method == info.method
            and old.diag ~= nil
            and #old.episodes == #info.episodes then
        return false
    end
    local new_record = {
        mtime = mtime,
        size = size,
        total = info.total,
        episodes = info.episodes,
        offset = info.episodes[1].i - 1,
        spine_total = info.spine_total,
        method = info.method or "spine",
        diag = info.diag,
        updated_at = os.time(),
    }
    records[key] = new_record
    episode_cache_dirty = true
    display_string_cache = {}
    display_string_cache_count = 0
    -- 索引を丸ごと捨てると次の照合で全件分を作り直すため、
    -- この1冊分だけ差し替える
    if episode_cache_by_basename then
        local name = basename(key)
        local list = name and episode_cache_by_basename[name]
        if list then
            for i, r in ipairs(list) do
                if r == old then
                    list[i] = new_record
                    old = nil
                    break
                end
            end
            if old ~= nil or not name then
                table.insert(list, new_record)
            end
        elseif name then
            episode_cache_by_basename[name] = { new_record }
        end
    end
    if episode_stats then
        episode_stats.cached = episode_stats.cached + 1
        if info.method == "spine" then
            episode_stats.spine = episode_stats.spine + 1
        else
            episode_stats.toc = episode_stats.toc + 1
        end
        if not episode_stats.example then
            episode_stats.example = {
                name = name or basename(path),
                total = info.total,
                offset = info.episodes[1].i - 1,
                method = info.method or "spine",
            }
        end
    end
    return true
end

-- 目次ラベルが前付け・後付けらしいか。
-- 話タイトルの中に「あらすじ」「タイトル」等の語が含まれる本が
-- あるため、部分一致では判定しない。ラベル全体がその語そのもの
-- (前後の装飾や短い接尾辞だけ) の場合に限る。
-- 実機で397話の本が338話表示になったのは、この部分一致と
-- 下の構造見出し判定で話まで除いていたため。
local function is_front_matter_label(label)
    if type(label) ~= "string" then return false end
    local text = label:gsub("%s+", "")
    text = text:gsub("^[%[%]%(%)「」『』【】・:：%-―—_]+", "")
    text = text:gsub("[%[%]%(%)「」『』【】・:：%-―—_]+$", "")
    local lower = text:lower()
    for _, word in ipairs({
        "表紙", "目次", "タイトル", "表題", "奥付", "著者紹介",
        "あらすじ", "作品紹介", "登場人物紹介", "登場人物",
        "用語集", "あとがき", "後書き", "まえがき", "前書き",
        "cover", "contents", "titlepage", "title page",
        "colophon", "copyright",
    }) do
        if lower == word then return true end
        -- 「目次ページ」「あとがき（後編）」程度の短い接尾辞は許すが、
        -- 話タイトルとして続く長い文は前付けとみなさない
        if lower:sub(1, #word) == word then
            local rest = lower:sub(#word + 1)
            if rest:match("^[%[%]%(%)「」『』【】・:：%-―—_]*$")
                    or rest == "ページ" or rest == "一覧" then
                return true
            end
        end
    end
    return false
end

-- 章・部・巻などの構造見出しらしいか (話そのものではない)。
-- ラベルの先頭にある場合だけ判定する。話タイトルの途中に
-- 「第○幕」等が含まれる本を除かないため。
local function is_structural_label(label)
    if type(label) ~= "string" then return false end
    local text = label:gsub("^%s+", "")
    if text:match("^第%s*%d+%s*[章部巻編幕]")
            or text:match("^第[０-９]+[章部巻編幕]")
            or text:match("^第[一二三四五六七八九十百千零]+[章部巻編幕]")
            or text:lower():match("^chapter%s*%d+")
            or text:lower():match("^part%s*%d+") then
        return true
    end
    return false
end

-- 話一覧に開始位置の割合 (f) を付け、キャッシュ用infoに仕上げる。
-- 1つのspineファイルに複数話が入っている本では、現在位置の
-- DocFragmentだけでは話を特定できないため、アンカー位置から
-- 開始割合を出しておき、表示時に進捗%と照らして話を選ぶ。
local function finish_episode_info(episodes, total, method, spine,
        spine_hrefs, entry_sizes, extract)
    if #episodes == 0 or not total or total <= 0 then return nil end
    -- spine順に並べ直す (目次順がspine順と違う本への保険。
    -- 同じspine内では目次順を保つ)
    local order = {}
    for idx, ep in ipairs(episodes) do
        ep._order = idx
        table.insert(order, ep)
    end
    table.sort(order, function(a, b)
        if a.i ~= b.i then return a.i < b.i end
        return a._order < b._order
    end)
    episodes = order
    if entry_sizes then
        local weights, total_weight = {}, 0
        for i = 1, #spine do
            local key = spine_hrefs[i]
            local w = key and entry_sizes[key] or 0
            weights[i] = w or 0
            total_weight = total_weight + weights[i]
        end
        if total_weight > 0 then
            local cum = {}
            local acc = 0
            for i = 1, #spine do
                cum[i] = acc
                acc = acc + weights[i]
            end
            -- 同じspineに複数話あるファイルだけ中身を読んで
            -- アンカーの位置割合を取る (走査時のみ、表示時は読まない)
            local per_spine = {}
            for _, ep in ipairs(episodes) do
                per_spine[ep.i] = (per_spine[ep.i] or 0) + 1
            end
            local anchor_frac = {}
            -- アンカー位置のために本文ファイルを開くのは上限まで。
            -- 1ファイルに複数話ある本で全ファイルを順に開くと、
            -- 抽出のたびにzipを読み直す環境では1冊で長く止まる。
            -- 上限を超えた分は章頭位置で概算する (話数は変わらない)。
            local anchor_extracts, anchor_bytes = 0, 0
            for _, ep in ipairs(episodes) do
                local frac = 0
                if per_spine[ep.i] > 1 and ep.anchor and extract
                        and spine_hrefs[ep.i] then
                    local key = spine_hrefs[ep.i]
                    if anchor_frac[key] == nil then
                        local size = entry_sizes[key]
                        if anchor_extracts >= 40
                                or anchor_bytes > 8 * 1024 * 1024
                                or (size and size > 2 * 1024 * 1024) then
                            anchor_frac[key] = false
                        else
                            anchor_extracts = anchor_extracts + 1
                            local content = extract(key)
                            if content then
                                anchor_bytes = anchor_bytes + #content
                            end
                            anchor_frac[key] = content or false
                        end
                    end
                    local content = anchor_frac[key]
                    if content then
                        local anchor = ep.anchor:gsub(
                            "([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1")
                        local pos = content:find(
                            'id%s*=%s*"' .. anchor .. '"')
                            or content:find(
                            "id%s*=%s*'" .. anchor .. "'")
                            or content:find(
                            'name%s*=%s*"' .. anchor .. '"')
                        if pos and #content > 0 then
                            frac = pos / #content
                        end
                    end
                end
                ep.f = (cum[ep.i] + frac * weights[ep.i])
                    / total_weight
            end
        end
    end
    local cleaned = {}
    for _, ep in ipairs(episodes) do
        table.insert(cleaned, { i = ep.i, n = ep.n, f = ep.f })
    end
    return {
        episodes = cleaned,
        total = total,
        offset = cleaned[1].i - 1,
        spine_total = #spine,
        method = method,
    }
end

-- spine と目次から「話の一覧」を作る。
-- extract: エントリ名 -> 内容、manifest/spine: OPF解析結果、
-- spine_toc_id: spine要素の toc 属性 (ncx の id)、
-- entry_sizes: 正規化エントリ名(小文字) -> 圧縮前サイズ (任意)
-- 戻り値: {episodes={{i=spine番号,n=話数ラベル,f=開始位置の割合}},
--          total, offset, spine_total, method} または nil
-- method: "toc" (目次項目数) / "spine" (目次が使えず概算)
local function compute_episode_info(extract, manifest, spine, opf_dir,
        spine_toc_id, entry_sizes)
    local spine_hrefs, href_to_index = {}, {}
    for i, item in ipairs(spine) do
        if item.href then
            local resolved = resolve_href(opf_dir, item.href)
            local key = normalize_entry_name(resolved)
            key = key and key:lower() or nil
            spine_hrefs[i] = key
            if key and not href_to_index[key] then
                href_to_index[key] = i
            end
        end
    end
    -- 目次エントリ (nav 優先、無ければ ncx) を階層とアンカー付きで集める。
    -- narou系EPUBは章見出しの下に各話がぶら下がる階層目次で、
    -- 章の扉ページも目次項目になるため、階層を見ないと章の分だけ
    -- 総話数も現在話数もずれる。
    local toc_entries = {}
    local toc_dropped = 0 -- リンク先がspineに無く拾えなかった項目
    local toc_overflow = false -- 目次項目が異常に多い/解析が長すぎる
    local toc_deadline = now_seconds() + 5
    local nav_item, ncx_item
    for _, item in pairs(manifest) do
        if item.properties
                and item.properties:find("nav", 1, true) then
            nav_item = item
        end
        if item.media and item.media:find("ncx", 1, true) then
            ncx_item = item
        end
    end
    if spine_toc_id and manifest[spine_toc_id] then
        ncx_item = manifest[spine_toc_id]
    end
    local function add_toc_entry(base_dir, href, label, depth)
        if #toc_entries >= 30000 then
            toc_overflow = true
            return
        end
        label = type(label) == "string"
            and decode_entities(label:gsub("<[^>]*>", "")) or ""
        label = label:gsub("^%s+", ""):gsub("%s+$", "")
        local index, anchor
        if type(href) == "string" and href ~= "" then
            anchor = href:match("#(.+)$")
            local resolved = resolve_href(base_dir, href)
            local key = normalize_entry_name(resolved)
            index = key and href_to_index[key:lower()] or nil
            if not index then
                toc_dropped = toc_dropped + 1
                return
            end
        end
        table.insert(toc_entries, {
            index = index, label = label,
            depth = depth or 1, anchor = anchor,
        })
    end
    if nav_item and nav_item.href then
        local nav_path = resolve_href(opf_dir, nav_item.href)
        local nav = extract(nav_path, 16 * 1024 * 1024)
        if nav then
            local nav_dir = (normalize_entry_name(nav_path) or "")
                :match("^(.*)/[^/]+$") or ""
            -- epub:type="toc" の nav があればその中だけを見る。
            -- 以前は項目ごとに複数のパターン検索を先読みしており、
            -- 目次が大きい本では検索範囲が重なって二乗に重くなり、
            -- 1冊の取得で止まって見えた。タグを1回だけ辿る。
            local toc_start, toc_end = 1, #nav
            local search = 1
            while search <= #nav do
                local lt = nav:find("<nav", search, true)
                if not lt then break end
                local gt = nav:find(">", lt, true)
                if not gt then break end
                local tag = nav:sub(lt, gt)
                if tag:find('epub:type%s*=%s*"toc"')
                        or tag:find("epub:type%s*=%s*'toc'") then
                    toc_start = gt + 1
                    local close = nav:find("</nav>", toc_start, true)
                    toc_end = close and (close - 1) or #nav
                    break
                end
                search = gt + 1
            end
            local depth, pos, tags = 0, toc_start, 0
            while pos <= toc_end and not toc_overflow do
                tags = tags + 1
                if tags % 1000 == 0
                        and now_seconds() > toc_deadline then
                    toc_overflow = true
                    break
                end
                local lt = nav:find("<", pos, true)
                if not lt or lt > toc_end then break end
                if nav:sub(lt, lt + 3) == "<!--" then
                    local close = nav:find("-->", lt + 4, true)
                    pos = close and (close + 3) or (toc_end + 1)
                else
                    local gt = nav:find(">", lt, true)
                    if not gt or gt > toc_end then break end
                    local tag = nav:sub(lt + 1, gt - 1)
                    pos = gt + 1
                    local closing, name = tag:match(
                        "^%s*(/?)%s*([%w_%-%.:]+)")
                    name = name and name:lower() or nil
                    if name == "ol" then
                        if closing == "/" then
                            depth = math.max(0, depth - 1)
                        else
                            depth = depth + 1
                        end
                    elseif name == "a" and closing ~= "/" then
                        local href = tag:match(
                                'href%s*=%s*"([^"]+)"')
                            or tag:match("href%s*=%s*'([^']+)'")
                        local cs, ce = nav:find("</a>", pos, true)
                        if not cs or cs > toc_end then
                            cs, ce = nav:find("</A>", pos, true)
                        end
                        local label = ""
                        if cs and cs <= toc_end then
                            label = nav:sub(pos, cs - 1)
                            pos = ce + 1
                        end
                        add_toc_entry(nav_dir,
                            href and decode_entities(href), label,
                            math.max(1, depth))
                    elseif name == "span" and closing ~= "/" then
                        -- リンクの無い見出し (章名だけ等) も
                        -- 階層判定用に残す
                        local cs, ce = nav:find("</span>", pos, true)
                        if not cs or cs > toc_end then
                            cs, ce = nav:find("</SPAN>", pos, true)
                        end
                        local label = ""
                        if cs and cs <= toc_end then
                            label = nav:sub(pos, cs - 1)
                            pos = ce + 1
                        end
                        add_toc_entry(nav_dir, nil, label,
                            math.max(1, depth))
                    end
                end
            end
        end
    end
    if #toc_entries == 0 and not toc_overflow
            and ncx_item and ncx_item.href then
        local ncx_path = resolve_href(opf_dir, ncx_item.href)
        local ncx = extract(ncx_path, 16 * 1024 * 1024)
        if ncx then
            local ncx_dir = (normalize_entry_name(ncx_path) or "")
                :match("^(.*)/[^/]+$") or ""
            -- navPoint の入れ子を数えながら label/src を対応づける。
            -- nav と同じくタグを1回だけ辿る (項目ごとの先読み検索は
            -- 大きな目次で二乗に重くなる)。
            local stack, pos, seq, tags = {}, 1, 0, 0
            while pos <= #ncx and not toc_overflow do
                tags = tags + 1
                if tags % 1000 == 0
                        and now_seconds() > toc_deadline then
                    toc_overflow = true
                    break
                end
                local lt = ncx:find("<", pos, true)
                if not lt then break end
                if ncx:sub(lt, lt + 3) == "<!--" then
                    local close = ncx:find("-->", lt + 4, true)
                    pos = close and (close + 3) or (#ncx + 1)
                else
                    local gt = ncx:find(">", lt, true)
                    if not gt then break end
                    local tag = ncx:sub(lt + 1, gt - 1)
                    pos = gt + 1
                    local closing, name = tag:match(
                        "^%s*(/?)%s*([%w_%-%.:]+)")
                    if name == "navPoint" and closing ~= "/" then
                        seq = seq + 1
                        table.insert(stack,
                            { depth = #stack + 1, seq = seq })
                    elseif name == "navPoint" and closing == "/" then
                        local entry = table.remove(stack)
                        if entry and entry.src then
                            local before = #toc_entries
                            add_toc_entry(ncx_dir,
                                decode_entities(entry.src),
                                entry.label or "", entry.depth)
                            if #toc_entries > before then
                                toc_entries[#toc_entries].seq =
                                    entry.seq
                            end
                        end
                    elseif name == "text" and closing ~= "/" then
                        local cs, ce = ncx:find("</text>", pos, true)
                        if cs and stack[#stack]
                                and not stack[#stack].label then
                            stack[#stack].label =
                                ncx:sub(pos, cs - 1)
                        end
                        if cs then pos = ce + 1 end
                    elseif name == "content" and closing ~= "/" then
                        local src = tag:match(
                                'src%s*=%s*"([^"]+)"')
                            or tag:match("src%s*=%s*'([^']+)'")
                        if src and stack[#stack]
                                and not stack[#stack].src then
                            stack[#stack].src = src
                        end
                    end
                end
            end
            -- 閉じた順に入るため、開いた順 (目次順) へ並べ直す
            table.sort(toc_entries, function(a, b)
                return (a.seq or 0) < (b.seq or 0)
            end)
            -- 入れ子で拾えなかった場合は content だけ拾う
            if #toc_entries == 0 and not toc_overflow then
                local count = 0
                for src in ncx:gmatch(
                        '<content[^>]*src%s*=%s*"([^"]+)"') do
                    count = count + 1
                    if count > 30000 then
                        toc_overflow = true
                        break
                    end
                    add_toc_entry(ncx_dir, decode_entities(src), "", 1)
                end
            end
        end
    end
    if toc_overflow then
        -- 目次が異常に大きい/解析が長すぎる本は、途中の件数で
        -- 数えず spine 概算へ落として次の本へ進む
        toc_entries = {}
    end
    -- 親項目 (直後に深い階層が続く項目) を判定する
    for i, entry in ipairs(toc_entries) do
        local nxt = toc_entries[i + 1]
        entry.is_parent = nxt ~= nil and nxt.depth > entry.depth
    end
    -- 診断用の内訳 (題名は出さず件数と理由だけを残す)。
    -- 実機で話数がずれた時に、どの判定で何件除いたか返せるようにする。
    local diag = {
        toc_total = #toc_entries + toc_dropped,
        dropped = toc_dropped,
        parents = 0, parent_counted = 0, front = 0, structural = 0,
        no_link = 0, counted = 0, max_depth = 0,
    }
    local selected, method
    if #toc_entries >= 2 then
        local max_depth, min_depth = 1, math.huge
        for _, entry in ipairs(toc_entries) do
            if entry.depth > max_depth then max_depth = entry.depth end
            if entry.depth < min_depth then min_depth = entry.depth end
        end
        diag.max_depth = max_depth
        local leaves, body = {}, {}
        for _, entry in ipairs(toc_entries) do
            -- タイトルページ等はラベルが書名そのものの場合があり
            -- ラベル判定では除けないため、リンク先のファイル名でも見る
            local target_base = entry.index
                and spine_hrefs[entry.index]
                and spine_hrefs[entry.index]:match("([^/]+)$")
                or ""
            local front_file = target_base:match("^cover%.")
                or target_base:match("^title%.")
                or target_base:match("^nav%.")
                or target_base:match("^toc%.")
                or target_base:match("^contents%.")
                or target_base:match("^colophon%.")
            if not entry.index then
                diag.no_link = diag.no_link + 1
            elseif front_file
                    or is_front_matter_label(entry.label) then
                diag.front = diag.front + 1
            else
                table.insert(body, entry)
                if not entry.is_parent then
                    -- 階層目次では末端項目が各話。話タイトルが
                    -- 「第○幕」等で始まる本もあるため、末端を
                    -- 構造見出し判定で除かない。
                    table.insert(leaves, entry)
                end
            end
        end
        -- 章の扉ページは本文ファイルが小さい (実例: 章扉約1KB、
        -- 各話7KB以上)。章が設定されていない本では、各話自体が
        -- 「第○章」等の見出し名や親項目になっていることがあり、
        -- 名前や階層だけで除くと話数が少なく出る。そのため
        -- 除外はリンク先ファイルが扉ページ並みに小さい場合に限る。
        local function entry_size(entry)
            if not entry_sizes or not entry.index then return nil end
            local key = spine_hrefs[entry.index]
            return key and entry_sizes[key] or nil
        end
        local sizes = {}
        for _, entry in ipairs(body) do
            local size = entry_size(entry)
            if size then table.insert(sizes, size) end
        end
        table.sort(sizes)
        local median_size = #sizes > 0
            and sizes[math.floor((#sizes + 1) / 2)] or nil
        local function is_heading_page(entry)
            local size = entry_size(entry)
            if not size then return nil end -- 大きさ不明
            if size >= 3000 then return false end
            if median_size and size >= median_size * 0.35 then
                return false
            end
            return true
        end
        if max_depth > min_depth and #leaves >= 2 then
            -- 階層目次: 章見出し (親) を除いた末端が各話。
            -- ただし親でも本文ファイルが話並みに大きいものは、
            -- 章が無く各話が親になっている本とみなして数える
            -- (直後の子と同じファイルなら二重に数えない)。
            -- 所属判定は集合で引く (目次が数千件の本で
            -- 二重ループになると1冊で画面が長く固まるため)。
            local body_set, leaf_set = {}, {}
            for _, b in ipairs(body) do body_set[b] = true end
            for _, leaf in ipairs(leaves) do leaf_set[leaf] = true end
            selected = {}
            for pos, entry in ipairs(toc_entries) do
                if entry.index and entry.is_parent then
                    if body_set[entry] then
                        local nxt = toc_entries[pos + 1]
                        if is_heading_page(entry) == false
                                and not (nxt
                                    and nxt.index == entry.index) then
                            table.insert(selected, entry)
                            diag.parent_counted =
                                diag.parent_counted + 1
                        else
                            diag.parents = diag.parents + 1
                        end
                    end
                elseif entry.index and not entry.is_parent then
                    if leaf_set[entry] then
                        table.insert(selected, entry)
                    end
                end
            end
            if #selected < 2 then selected = leaves end
        elseif #body >= 1 then
            -- 平坦な目次: 扉ページ並みに小さい構造見出しだけ除く。
            -- 章が無い本では各話が「第○章」等の名前のことがあり、
            -- 名前だけで除くと少なく出る。大きさが分からない
            -- 場合は、構造見出しが少数派の時だけ除く。
            local structural_total = 0
            for _, entry in ipairs(body) do
                if is_structural_label(entry.label) then
                    structural_total = structural_total + 1
                end
            end
            local non_structural = {}
            for _, entry in ipairs(body) do
                local heading = is_heading_page(entry)
                if is_structural_label(entry.label)
                        and (heading == true
                            or (heading == nil
                                and structural_total * 2 < #body)) then
                    diag.structural = diag.structural + 1
                else
                    table.insert(non_structural, entry)
                end
            end
            if #non_structural >= 1 then
                selected = non_structural
            else
                diag.structural = 0
                selected = body
            end
        end
    end
    local episodes = {}
    if selected and #selected > 0 then
        -- 総話数は目次項目の数、現在話はその並び順。
        -- 「第何話」のラベルが無い書籍でも同じ数え方になる。
        for _, entry in ipairs(selected) do
            table.insert(episodes, {
                i = entry.index, anchor = entry.anchor,
            })
        end
        diag.counted = #episodes
        local info = finish_episode_info(episodes, #episodes, "toc",
            spine, spine_hrefs, entry_sizes, extract)
        if info then info.diag = diag end
        return info
    end
    -- 目次が使えない場合は spine の本文項目から概算する。
    -- 表紙・目次等らしいファイル名は前付けとして除く。
    for i, item in ipairs(spine) do
        local href = item.href and item.href:lower() or ""
        local base = href:match("([^/]+)$") or href
        local is_text = item.href and (
            (item.media and (item.media:find("xhtml", 1, true)
                or item.media:find("html", 1, true)))
            or href:match("%.x?html?$") or href:match("%.xml$"))
        local front = base:find("cover", 1, true)
            or base:find("title", 1, true)
            or base:find("toc", 1, true)
            or base:find("nav", 1, true)
            or base:find("contents", 1, true)
            or base:find("colophon", 1, true)
        if is_text and not front then
            table.insert(episodes, { i = i })
        end
    end
    if #episodes == 0 then return nil end
    diag.counted = #episodes
    local info = finish_episode_info(episodes, #episodes, "spine",
        spine, spine_hrefs, entry_sizes, extract)
    if info then info.diag = diag end
    return info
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
    local ok_open, opened = pcall(function()
        return arc:open(path)
    end)
    if not ok_open or not opened then
        local err = ok_open and arc.err or opened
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
    local entries_truncated = false
    local ok_iter, iter_err = pcall(function()
        for entry in arc:iterate() do
            if #entry_names >= 200000 then
                entries_truncated = true
                break
            end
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
    -- 抽出結果は1冊の中で覚える。同じエントリを何度も開き直すと
    -- 大きな本で取得が止まって見えるため。開き直し方式の
    -- フォールバックも回数に上限を付け、超えたらその本は
    -- 読めなかったものとして次へ進む。
    local extract_cache = {}
    local fallback_reopens = 0
    local primary_broken = false
    local function extract(name, max_bytes)
        local entry_path = find_entry(name)
        if not entry_path then return nil end
        local cached = extract_cache[entry_path]
        if cached ~= nil then
            return cached or nil
        end
        -- 異常に大きいエントリを丸ごとメモリへ読まない
        -- (目次・OPFは16MB、本文等は32MBを超えたら対象外へ)
        local size_key = normalize_entry_name(entry_path)
        local entry_size = size_key
            and entry_sizes[size_key:lower()] or nil
        if entry_size and entry_size > (max_bytes
                or 32 * 1024 * 1024) then
            extract_cache[entry_path] = false
            return nil
        end
        local found
        if not primary_broken then
            local ok, content = pcall(function()
                return arc:extractToMemory(entry_path)
            end)
            if ok and type(content) == "string" and content ~= "" then
                found = content
            end
        end
        if not found then
            -- 一覧取得後の抽出が効かない版向けに、開き直して
            -- 該当エントリの位置で抽出する。ただし全エントリを
            -- 毎回辿るため、1冊あたりの開き直しに上限を付ける。
            if fallback_reopens >= 30 then
                extract_cache[entry_path] = false
                return nil
            end
            fallback_reopens = fallback_reopens + 1
            local arc2 = Archiver.Reader:new()
            local ok_open2, opened2 = pcall(function()
                return arc2:open(path)
            end)
            if ok_open2 and opened2 then
                pcall(function()
                    for entry in arc2:iterate() do
                        if entry.path == entry_path then
                            local ok2, content2 = pcall(function()
                                return arc2:extractToMemory(
                                    entry.path)
                            end)
                            if ok2 and type(content2) == "string"
                                    and content2 ~= "" then
                                found = content2
                            end
                            break
                        end
                    end
                end)
                if found then
                    -- 直接抽出が効かない環境では次から開き直しだけ
                    primary_broken = true
                end
            end
            pcall(function() arc2:close() end)
        end
        extract_cache[entry_path] = found or false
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
        if entries_truncated then
            diag = diag .. "／エントリが多すぎるため打ち切り"
        end
        if arc.err then
            diag = diag .. "／" .. tostring(arc.err)
        end
        return diag
    end
    local container = extract("META-INF/container.xml",
        1024 * 1024)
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
    local opf = extract(opf_path, 16 * 1024 * 1024)
    if not opf then
        return done(nil, "OPF（" .. opf_path .. "）が読めません（"
            .. entries_diag() .. "）", "opf")
    end
    -- href 解決の起点は実エントリ名側のフォルダにそろえる
    local opf_entry = find_entry(opf_path) or opf_path
    local opf_dir = (normalize_entry_name(opf_entry) or "")
        :match("^(.*)/[^/]+$") or ""
    local manifest = {}
    local manifest_count = 0
    for tag in opf:gmatch("<[%w_%.%-]*:?item%s[^>]*>") do
        manifest_count = manifest_count + 1
        if manifest_count > 100000 then break end
        local id = tag:match('id%s*=%s*"([^"]+)"')
            or tag:match("id%s*=%s*'([^']+)'")
        local href = tag:match('href%s*=%s*"([^"]+)"')
            or tag:match("href%s*=%s*'([^']+)'")
        local media = tag:match('media%-type%s*=%s*"([^"]+)"')
            or tag:match("media%-type%s*=%s*'([^']+)'")
        local properties = tag:match('properties%s*=%s*"([^"]+)"')
            or tag:match("properties%s*=%s*'([^']+)'")
        if id and href then
            manifest[decode_entities(id)] = {
                href = decode_entities(href),
                media = media and media:lower() or nil,
                properties = properties and properties:lower() or nil,
            }
        end
    end
    local spine = {}
    for tag in opf:gmatch("<[%w_%.%-]*:?itemref%s[^>]*>") do
        if #spine >= 100000 then break end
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
    local spine_tag = opf:match("<[%w_%.%-]*:?spine%s[^>]*>")
        or opf:match("<[%w_%.%-]*:?spine>")
    local spine_toc_id = spine_tag and (
        spine_tag:match('toc%s*=%s*"([^"]+)"')
        or spine_tag:match("toc%s*=%s*'([^']+)'"))
    spine_toc_id = spine_toc_id and decode_entities(spine_toc_id)
        or nil
    -- 話数情報だけ欲しい場合 (キャッシュ作成) は本文の重み計算をしない
    if target_fragment == nil then
        local ok_info, info = pcall(compute_episode_info, extract,
            manifest, spine, opf_dir, spine_toc_id, entry_sizes)
        if not ok_info then
            return done(nil, "話数の取得でエラーになりました（"
                .. tostring(info) .. "）", "spine")
        end
        if not info then
            return done(nil, "話数が数えられませんでした（"
                .. entries_diag() .. "）", "spine")
        end
        return done(info)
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
    -- ついでに話数情報も数えてキャッシュ作成に回す (目次だけ読む)
    local ok_info, episode_info = pcall(compute_episode_info,
        extract, manifest, spine, opf_dir, spine_toc_id,
        entry_sizes)
    if not ok_info then episode_info = nil end
    return done(total, before, target_html, target_chars, approx,
        target_weight, episode_info)
end

-- 話数情報だけをEPUBから数える (キャッシュ作成用)。
-- 戻り値: info または nil, エラー文字列, 理由カテゴリ
function FixEpubDates:epubEpisodeInfo(path)
    return self:epubSpineTextStats(path, nil)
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
        target_weight, episode_info =
        self:epubSpineTextStats(path, fragment)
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
    return percent, approx, episode_info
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
    local estimate, approx_or_err, episode_info =
        self:estimateProgress(path, xpointer)
    if not estimate then
        return "failed", progress_reason(episode_info or "epub_open",
            tostring(approx_or_err))
    end
    if episode_info then
        update_episode_cache(path, name, mtime, opts.size,
            episode_info)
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

----------------------------------------------------------------------
-- ファイルブラウザの進捗表示の差し替え (話数表示)
--
-- CoverBrowser詳細リストの「1ページの71%」のような表示を、
-- 既定では「123話/456話」に差し替える。表示時は話数キャッシュと
-- 保存済み読書位置だけを読み、EPUBは開かない。キャッシュが無い
-- 本・未読本・EPUB以外は%表示または本体表示にフォールバックする。
-- 差し替えは本体の内部関数へのモンキーパッチで、失敗したら
-- 本体表示のままになる (冪等・pcall)。
----------------------------------------------------------------------

-- 表示項目ごとに設定を読まないよう覚える (変更はメニュー経由のみ)
local progress_display_mode_cache = nil
local function progress_display_mode()
    if progress_display_mode_cache then
        return progress_display_mode_cache
    end
    local mode = G_reader_settings:readSetting(
        "fixepubdates_progress_display")
    if mode ~= "percent" and mode ~= "both" and mode ~= "original" then
        mode = "episode" -- 既定は話数のみ
    end
    progress_display_mode_cache = mode
    return mode
end

function FixEpubDates:progressDisplayMode()
    return progress_display_mode()
end

-- 表示パッチの診断 (実機で切り分けるため、失敗理由と直近の
-- 差し替え試行を覚えてメニューから見えるようにする)
local display_diag = {
    list = "未試行", classic = "未試行",
    attempts = 0, replaced = 0, unmatched = {},
    last_name = nil, last_result = nil, last_reason = nil,
    reasons = {},
}
local function note_display_attempt(path, result, reason)
    display_diag.attempts = display_diag.attempts + 1
    display_diag.last_path = path
    display_diag.last_name = basename(path) or path
    display_diag.last_result = result
    display_diag.last_reason = reason
    if reason then
        -- エラー文字列入りの理由で際限なく増えないようにする
        if display_diag.reasons[reason] then
            display_diag.reasons[reason] =
                display_diag.reasons[reason] + 1
        else
            local kinds = 0
            for _ in pairs(display_diag.reasons) do
                kinds = kinds + 1
            end
            if kinds < 50 then
                display_diag.reasons[reason] = 1
            end
        end
    end
end

function FixEpubDates:setProgressDisplayMode(mode)
    G_reader_settings:saveSetting("fixepubdates_progress_display", mode)
    progress_display_mode_cache = mode
    display_string_cache = {}
    display_string_cache_count = 0
    self:installProgressDisplayPatch()
    self:refreshFileBrowser()
    showInfo("ファイルブラウザの進捗表示を「"
        .. (mode_label(PROGRESS_DISPLAY_MODES, mode) or mode)
        .. "」にしました。\n"
        .. "話数がまだ出ない本は、一度「異常な日時と進捗を\n"
        .. "検出して修正する」を実行して情報を集めてください。", 6)
end

-- 表示用に sidecar の読書位置と進捗を覚える (sidecar の更新で無効化)。
-- 一覧描画のたびに findSidecarFile や sidecar オープンを繰り返さない:
-- sidecar の場所も覚え、無い本は少しの間だけ「無い」ことを覚える。
local sidecar_display_cache = {}
local sidecar_display_cache_count = 0
local function sidecar_display_info(path)
    if not DocSettings or type(path) ~= "string" then return nil end
    local cached = sidecar_display_cache[path]
    if cached then
        -- 一覧再構築が短時間に重なる間は stat もしない
        -- (本を読み終えて戻る頃には期限が切れて読み直す)
        if not cached.missing and cached.checked_at
                and now_seconds() - cached.checked_at < 8 then
            return cached
        end
        if cached.missing then
            if os.time() - cached.checked_at < 30 then
                return nil
            end
        elseif cached.sidecar_file then
            local mtime = lfs.attributes(
                cached.sidecar_file, "modification")
            if mtime and mtime == cached.sidecar_mtime then
                return cached
            end
            if not mtime then
                -- 消えた/移動した場合は場所から探し直す
                sidecar_display_cache[path] = nil
                sidecar_display_cache_count = math.max(0,
                    sidecar_display_cache_count - 1)
                cached = nil
            end
            -- mtime が変わった場合は下で読み直す
        end
    end
    local sidecar_file = cached and cached.sidecar_file or nil
    if not sidecar_file then
        local ok_file, found = pcall(function()
            return DocSettings:findSidecarFile(path)
        end)
        if not ok_file or not found then
            if sidecar_display_cache_count >= 2000 then
                sidecar_display_cache = {}
                sidecar_display_cache_count = 0
            end
            if not sidecar_display_cache[path] then
                sidecar_display_cache_count =
                    sidecar_display_cache_count + 1
            end
            sidecar_display_cache[path] = {
                missing = true, checked_at = os.time(),
            }
            return nil
        end
        sidecar_file = found
    end
    local sidecar_mtime = lfs.attributes(sidecar_file, "modification")
    if cached and cached.sidecar_mtime == sidecar_mtime
            and not cached.missing then
        cached.checked_at = now_seconds()
        return cached
    end
    local ok, doc_settings = pcall(function()
        return DocSettings:open(path)
    end)
    if not ok or not doc_settings then return nil end
    local data = doc_settings.data or {}
    local info = {
        sidecar_file = sidecar_file,
        sidecar_mtime = sidecar_mtime,
        checked_at = now_seconds(),
        xpointer = type(data.last_xpointer) == "string"
            and data.last_xpointer or nil,
        percent = tonumber(data.percent_finished),
        status = type(data.summary) == "table"
            and data.summary.status or nil,
    }
    if sidecar_display_cache_count >= 2000
            and not sidecar_display_cache[path] then
        sidecar_display_cache = {}
        sidecar_display_cache_count = 0
    end
    if not sidecar_display_cache[path] then
        sidecar_display_cache_count = sidecar_display_cache_count + 1
    end
    sidecar_display_cache[path] = info
    return info
end

-- 差し替え文字列。nil なら本体表示のまま。
-- 戻り値: 文字列 or nil, 理由コード (診断用)
local function compute_episode_display_string(path, mode, force_finished)
    if type(path) ~= "string"
            or path:sub(-5):lower() ~= ".epub" then
        return nil, "EPUB以外"
    end
    local info = sidecar_display_info(path)
    -- 読了した本は位置・進捗が残っていない場合でも「読了」と
    -- して扱う (本体表示が「○○ページ」等に変わって話数表示が
    -- 消えるのを防ぐ)。
    -- 本体表示が「完了 – 1623ページ」等なら、それ自体を読了の
    -- 根拠にする (sidecar 側で読了と判定できず差し替え文字列が
    -- 作れない場合でも、本体表示が残らないようにする)。
    local finished = force_finished == true
        or (info ~= nil
            and (info.status == "complete"
                or (info.percent ~= nil
                    and info.percent >= 0.999999)))
    if not finished and (not info
            or (not info.xpointer and not info.percent)) then
        return nil, "未読・位置情報なし"
    end
    local percent_str = (info and info.percent)
        and string.format("%d%%", math.floor(info.percent * 100))
        or (finished and "100%" or nil)
    if mode == "percent" then
        return percent_str, percent_str and "差し替え(%のみ)"
            or "進捗が保存されていない"
    end
    local episode_str, episode_reason
    local rec = episode_cache_record(path)
    if not rec then
        episode_reason = "話数キャッシュなし"
        if finished then
            episode_str = "読了"
            episode_reason = "差し替え(読了・話数キャッシュなし)"
        end
    elseif finished then
        -- 読了した本は現在位置によらず「読了　10話/10話」
        local approx = rec.method == "spine" and "約" or ""
        episode_str = string.format("読了　%s%d話/%d話",
            approx, rec.total, rec.total)
        episode_reason = "差し替え(話数・読了)"
    else
        local fragment = info.xpointer
            and tonumber(info.xpointer:match("DocFragment%[(%d+)%]"))
            or nil
        local chosen, chosen_ordinal
        if fragment then
            for ordinal, ep in ipairs(rec.episodes) do
                if ep.i < fragment then
                    chosen, chosen_ordinal = ep, ordinal
                elseif ep.i == fragment then
                    -- 同じファイルに複数話ある場合は開始割合と
                    -- 進捗%を照らして話を選ぶ
                    if not chosen or chosen.i < fragment then
                        chosen, chosen_ordinal = ep, ordinal
                    elseif info.percent and ep.f
                            and ep.f <= info.percent + 0.001 then
                        chosen, chosen_ordinal = ep, ordinal
                    end
                else
                    break
                end
            end
        elseif info.percent then
            -- 位置の形式が想定と違う場合は開始割合と進捗%で選ぶ
            for ordinal, ep in ipairs(rec.episodes) do
                if ep.f and ep.f <= info.percent + 0.001 then
                    chosen, chosen_ordinal = ep, ordinal
                end
            end
            if not chosen then
                local ordinal = math.floor(
                    info.percent * #rec.episodes + 0.5)
                if ordinal < 1 then ordinal = 1 end
                if ordinal > #rec.episodes then
                    ordinal = #rec.episodes
                end
                chosen = rec.episodes[ordinal]
                chosen_ordinal = ordinal
            end
        end
        if chosen then
            local current = chosen.n or chosen_ordinal
            if current > rec.total then current = rec.total end
            if current < 0 then current = 0 end
            -- spine基準は概算であることが分かるよう「約」を付ける
            local approx = rec.method == "spine" and "約" or ""
            episode_str = string.format("%s%d話/%d話",
                approx, current, rec.total)
            episode_reason = rec.method == "toc"
                and "差し替え(話数・目次項目)"
                or "差し替え(話数・spine概算)"
        elseif fragment or info.percent then
            -- まだ最初の話より前 (表紙・目次等) を読んでいる
            local approx = rec.method == "spine" and "約" or ""
            episode_str = string.format("%s0話/%d話",
                approx, rec.total)
            episode_reason = "差し替え(話数・前付け)"
        else
            episode_reason = "現在位置が分からない"
        end
    end
    if mode == "both" then
        if percent_str and episode_str then
            return percent_str .. "・" .. episode_str, episode_reason
        end
        return episode_str or percent_str,
            episode_str and episode_reason
                or (episode_reason or "進捗が保存されていない")
    end
    -- 話数のみ: キャッシュが無ければ%表示にフォールバック
    if episode_str then return episode_str, episode_reason end
    return percent_str, episode_reason
end

-- 表示フックは一覧の項目ごとに呼ばれるため、結果を短時間
-- 覚えて sidecar オープン・キャッシュ照合を繰り返さない。
-- 本体通り設定では何もしない。話数キャッシュ更新時と
-- 表示形式変更時は捨てるので、古い文字列は残らない。
local function episode_display_string(path, force_finished)
    local mode = progress_display_mode()
    if mode == "original" then return nil, "本体通り設定" end
    if type(path) ~= "string" then return nil, "EPUB以外" end
    local cached = display_string_cache[path]
    if cached and cached.mode == mode
            and cached.force_finished == (force_finished == true)
            and now_seconds() - cached.at < 8 then
        return cached.text, cached.reason
    end
    local text, reason = compute_episode_display_string(
        path, mode, force_finished)
    if display_string_cache_count >= 2000
            and not display_string_cache[path] then
        display_string_cache = {}
        display_string_cache_count = 0
    end
    if not display_string_cache[path] then
        display_string_cache_count = display_string_cache_count + 1
    end
    display_string_cache[path] = {
        text = text, reason = reason, mode = mode,
        force_finished = force_finished == true,
        at = now_seconds(),
    }
    return text, reason
end

local function get_upvalue(func, wanted)
    if type(func) ~= "function" or not debug
            or not debug.getupvalue then
        return nil
    end
    local index = 1
    while true do
        local name, value = debug.getupvalue(func, index)
        if not name then return nil end
        if name == wanted then return value, index end
        index = index + 1
    end
end

-- 読了状態の表示らしいか。実機の詳細リストでは読了した本が
-- 「完了 - 1623ページ」の形で出る (状態名「完了」＋総ページ数)。
-- 「読了」「Finished」だけを想定すると当たらず差し替わらない。
-- 題名の先頭が「完了」なだけの本を誤って差し替えないよう、
-- 状態名の直後は区切り・数字・末尾のいずれかに限る。
local function is_finished_text(text)
    if type(text) ~= "string" then return false end
    local t = text:gsub("％", "%%"):gsub("　", " ")
        :gsub("\u{00a0}", " "):gsub("\u{202f}", " ")
        :gsub("\u{2066}", ""):gsub("\u{2067}", "")
        :gsub("\u{2068}", ""):gsub("\u{2069}", "")
        :gsub("\u{200e}", ""):gsub("\u{200f}", "")
    t = t:gsub("^%s+", ""):gsub("%s+$", "")
    for _, status in ipairs({ "完了", "読了", "Finished" }) do
        if t == status then return true end
        local rest = t:match("^" .. status .. "%s*(.*)$")
        if rest and (rest:match("^%-")
                or rest:match("^–") or rest:match("^—")
                or rest:match("^－") or rest:match("^―")
                or rest:match("^−") or rest:match("^‐")
                or rest:match("^・") or rest:match("^[:：]")
                or rest:match("^%(") or rest:match("^（")
                or rest:match("^%d")) then
            return true
        end
    end
    return false
end

-- 詳細リストの進捗文字列らしいか (題名等を誤って差し替えない)
-- 本体の組み立ては "%1 % of 1 page" 等で、日本語訳では
-- 「1ページの 71 %」「71 %」のように空白が入る形になるため、
-- 空白の有無・全角%・完了/読了/保留中・残りページ数付きも許容する。
local function is_progress_text(text)
    if type(text) ~= "string" then return false end
    local t = text:gsub("％", "%%"):gsub("　", " ")
        :gsub("\u{00a0}", " "):gsub("\u{202f}", " ")
    t = t:gsub("^%s+", ""):gsub("%s+$", "")
    if t:match("^%d+%s*%%%s*$") then return true end
    if t:match("^%d+%s*ページの%s*%d+%s*%%") then return true end
    if t:match("^%d+%s*ページ中%s*%d+%s*ページ") then return true end
    if t:match("^%d+%s*/%s*%d+%s*ページ") then return true end
    if t:match("^%d+%s*ページ%s*$") then return true end
    if t:match("^%d+%s*%%%s*of%s+%d+%s+pages?") then return true end
    if t:match("^Page%s+%d+%s+of%s+%d+") then return true end
    if is_finished_text(t) then return true end
    if t:match("^保留中") or t:match("^On hold") then return true end
    return false
end

local display_patch_done = {}

function FixEpubDates:installProgressDisplayPatch()
    -- 適用済みなら即戻る (PathChanged 等で何度も呼ばれるため)
    if display_patch_done.list and display_patch_done.classic then
        return
    end
    -- CoverBrowser 詳細リスト (履歴の詳細リストも同じ部品)
    if not display_patch_done.list then
        local ok, err = pcall(function()
            local ok_req, ListMenu = pcall(require, "listmenu")
            if not ok_req then
                display_diag.list = "未適用: listmenuを読めない ("
                    .. tostring(ListMenu) .. ")"
                return
            end
            if type(ListMenu) ~= "table"
                    or type(ListMenu._updateItemsBuildUI) ~= "function" then
                display_diag.list =
                    "未適用: ListMenu._updateItemsBuildUIが無い"
                return
            end
            local ListMenuItem = get_upvalue(
                ListMenu._updateItemsBuildUI, "ListMenuItem")
            if type(ListMenuItem) ~= "table"
                    or type(ListMenuItem.update) ~= "function" then
                display_diag.list =
                    "未適用: ListMenuItemを取得できない"
                return
            end
            if ListMenuItem._fixepubdates_episode_patched then
                display_patch_done.list = true
                display_diag.list = "適用済み"
                return
            end
            local orig_update = ListMenuItem.update
            local text_widget, tw_index =
                get_upvalue(orig_update, "TextWidget")
            if not text_widget or not tw_index
                    or not debug.setupvalue then
                display_diag.list =
                    "未適用: TextWidgetのupvalueが無い"
                return
            end
            ListMenuItem.update = function(item, ...)
                local replacement, reason
                local ok_rep, rep, rep_reason = pcall(
                    episode_display_string, item.filepath)
                if ok_rep then
                    replacement, reason = rep, rep_reason
                else
                    reason = "エラー: " .. tostring(rep)
                end
                if item.filepath then
                    note_display_attempt(item.filepath,
                        replacement, reason)
                end
                -- 差し替え文字列がまだ無くても、本体表示が読了表示
                -- (「完了 – 1623ページ」等) の場合はその場で読了と
                -- して作り直すため、包む処理自体は常に行う。
                -- 進捗文字列の TextWidget だけを差し替えるため、
                -- update の間だけ TextWidget の参照を包む
                local replaced = false
                local seen_texts = {}
                local wrapper = {
                    new = function(_, args)
                        if type(args) == "table"
                                and type(args.text) == "string" then
                            if is_finished_text(args.text) then
                                -- 本体表示自体が読了表示なら、通常の
                                -- 差し替え文字列が作れていなくても
                                -- 読了として作り直して必ず差し替える
                                -- (先の文字列で差し替え済みでも同様)。
                                local ok_f, forced, forced_reason =
                                    pcall(episode_display_string,
                                        item.filepath, true)
                                if ok_f and forced then
                                    replacement = forced
                                    reason = forced_reason
                                    display_diag.last_reason = reason
                                    display_diag.last_result = forced
                                end
                                if replacement then
                                    args.text = replacement
                                    replaced = true
                                elseif #seen_texts < 4 then
                                    table.insert(seen_texts, args.text)
                                end
                            elseif not replaced and replacement
                                    and is_progress_text(args.text) then
                                args.text = replacement
                                replaced = true
                            elseif #seen_texts < 4 then
                                table.insert(seen_texts, args.text)
                            end
                        end
                        return text_widget:new(args)
                    end,
                }
                setmetatable(wrapper, { __index = text_widget })
                debug.setupvalue(orig_update, tw_index, wrapper)
                local ok_call, call_err = pcall(orig_update, item, ...)
                debug.setupvalue(orig_update, tw_index, text_widget)
                if replaced then
                    display_diag.replaced =
                        display_diag.replaced + 1
                elseif replacement then
                    -- 差し替え文字列はあるのに進捗文字列に
                    -- 当たらなかった: 実際の文字列を診断に残す
                    display_diag.unmatched = seen_texts
                    display_diag.last_reason =
                        "進捗文字列に一致しなかった"
                end
                if not ok_call then error(call_err) end
            end
            ListMenuItem._fixepubdates_episode_patched = true
            display_patch_done.list = true
            display_diag.list = "適用済み"
            -- 既に構築済みの一覧にも反映させる
            self:refreshFileBrowser()
        end)
        if not ok then
            display_diag.list = "未適用: " .. tostring(err)
            logger.warn("FixEpubDates: list display patch failed", err)
        end
    end
    -- クラシック表示 (進捗%が右端に出る並び順のときだけ差し替える。
    -- サイズ・日付表示のときは本体のまま)
    if not display_patch_done.classic then
        local ok, err = pcall(function()
            local ok_req, FileChooser =
                pcall(require, "ui/widget/filechooser")
            if not ok_req then
                display_diag.classic =
                    "未適用: filechooserを読めない ("
                    .. tostring(FileChooser) .. ")"
                return
            end
            if type(FileChooser) ~= "table"
                    or type(FileChooser.getMenuItemMandatory)
                        ~= "function" then
                display_diag.classic =
                    "未適用: getMenuItemMandatoryが無い"
                return
            end
            if FileChooser._fixepubdates_episode_patched then
                display_patch_done.classic = true
                display_diag.classic = "適用済み"
                return
            end
            local orig_mandatory = FileChooser.getMenuItemMandatory
            FileChooser.getMenuItemMandatory = function(chooser,
                    item, collate)
                local text = orig_mandatory(chooser, item, collate)
                if type(text) ~= "string" or type(item) ~= "table"
                        or type(item.path) ~= "string" then
                    return text
                end
                local _, suffix = text:match(
                    "^(%s*%d+%s*%%)(.*)$")
                if not suffix then
                    -- 読了した本は進捗%ではなく「完了 - 1623ページ」
                    -- 「読了」等になるため、それも差し替え対象にする
                    -- (ページ数等の並び順の表示は触らない)。
                    if is_finished_text(text) then
                        suffix = ""
                    else
                        return text
                    end
                end
                local ok_rep, replacement, reason = pcall(
                    episode_display_string, item.path,
                    is_finished_text(text))
                note_display_attempt(item.path,
                    ok_rep and replacement or nil,
                    ok_rep and reason
                        or ("エラー: " .. tostring(replacement)))
                if ok_rep and replacement then
                    display_diag.replaced =
                        display_diag.replaced + 1
                    return replacement .. suffix
                end
                return text
            end
            FileChooser._fixepubdates_episode_patched = true
            display_patch_done.classic = true
            display_diag.classic = "適用済み"
        end)
        if not ok then
            display_diag.classic = "未適用: " .. tostring(err)
            logger.warn("FixEpubDates: classic display patch failed",
                err)
        end
    end
end

function FixEpubDates:showEpisodeDisplayDiagnostics()
    self:installLastReadCollate()
    self:installProgressDisplayPatch()
    local lines = {
        "話数表示の診断",
        "",
        "表示形式: " .. (mode_label(PROGRESS_DISPLAY_MODES,
            self:progressDisplayMode(), true)
            or self:progressDisplayMode()),
        "詳細リストのパッチ: " .. tostring(display_diag.list),
        "クラシック表示のパッチ: "
            .. tostring(display_diag.classic),
        "読書履歴順の並び順: " .. tostring(lastread_collate_diag),
        string.format("話数キャッシュ: %d 冊",
            episode_cache_count()),
        string.format("差し替え試行: %d 回／成功: %d 回",
            display_diag.attempts, display_diag.replaced),
    }
    local checkpoint = read_checkpoint()
    if checkpoint then
        table.insert(lines, string.format(
            "最後の処理: %s（状態: %s）",
            checkpoint.stage or "-", checkpoint.state or "-"))
        table.insert(lines, string.format(
            "　調べた冊数: %s／対象: %s／位置: %s／復旧: %s 回",
            checkpoint.scanned or "-", checkpoint.total or "-",
            checkpoint.index or "-", checkpoint.recovered or "0"))
        if checkpoint.updated then
            table.insert(lines, "　記録時刻: "
                .. os.date("%Y-%m-%d %H:%M:%S",
                    tonumber(checkpoint.updated) or 0))
        end
        if checkpoint.error and checkpoint.error ~= "" then
            table.insert(lines, "　エラー: " .. checkpoint.error)
        end
        if checkpoint.state == "running"
                or checkpoint.state == "waiting" then
            table.insert(lines,
                "　※ 実行中のはずなのに進まない場合は、"
                .. "この段階と冊数を教えてください。")
        end
    end
    load_episode_cache()
    if episode_cache_stale then
        table.insert(lines, string.format(
            "古い話数キャッシュ: %d 冊分（自動で数え直します）",
            episode_cache_stale.count or 0))
    elseif episode_recount_pending() then
        table.insert(lines,
            "話数の数え直し: 未完了（自動で数え直します）")
    end
    if display_diag.last_name then
        table.insert(lines, "最後に調べた本: "
            .. tostring(display_diag.last_name))
        table.insert(lines, "　結果: "
            .. tostring(display_diag.last_result or "本体表示のまま")
            .. "（" .. tostring(display_diag.last_reason or "-")
            .. "）")
        -- その本の話数の内訳 (件数と理由のみ、題名は出さない)
        local rec = display_diag.last_path
            and episode_cache_record(display_diag.last_path)
        if rec and type(rec.diag) == "table" then
            local d = rec.diag
            table.insert(lines, string.format(
                "　目次項目: %d 件（階層 %d）",
                d.toc_total or 0, d.max_depth or 0))
            table.insert(lines, string.format(
                "　章見出し(親): %d 件（話に数えた親: %d 件）／前付け等: %d 件",
                d.parents or 0, d.parent_counted or 0, d.front or 0))
            table.insert(lines, string.format(
                "　構造見出しで除外: %d 件／リンク先不明: %d 件",
                d.structural or 0, (d.dropped or 0)
                    + (d.no_link or 0)))
            table.insert(lines, string.format(
                "　話として数えた数: %d 話（%s）",
                d.counted or rec.total or 0,
                rec.method == "toc" and "目次基準" or "概算"))
        elseif rec then
            table.insert(lines, string.format(
                "　総話数: %d 話（内訳は次回走査で記録）",
                rec.total or 0))
        end
    end
    local reason_list = {}
    for reason, count in pairs(display_diag.reasons) do
        table.insert(reason_list,
            { reason = reason, count = count })
    end
    table.sort(reason_list, function(a, b)
        return a.count > b.count
    end)
    for i = 1, math.min(#reason_list, 6) do
        table.insert(lines, string.format("・%s: %d 回",
            reason_list[i].reason, reason_list[i].count))
    end
    if #display_diag.unmatched > 0 then
        table.insert(lines, "")
        table.insert(lines,
            "進捗文字列に一致しなかった表示の例:")
        for _, text in ipairs(display_diag.unmatched) do
            table.insert(lines, "・「" .. text .. "」")
        end
    end
    table.insert(lines, "")
    table.insert(lines,
        "話数キャッシュが0冊の場合は「異常な日時と進捗を")
    table.insert(lines,
        "検出して修正する」を実行してください。")
    showInfo(table.concat(lines, "\n"))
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

-- 実行中チェックと対象フォルダ確認 (確認画面の共通入口)。
-- 実行できない場合は理由を表示して nil を返す。
local function confirm_roots(self)
    if self._running or date_fix_running then
        showInfo("日時・進捗の検出・修正を実行中です。終わるまでお待ちください。", 3)
        return nil
    end
    local roots = self:dateFixRoots()
    if #roots == 0 then
        showInfo("走査するフォルダが決まっていません。\n"
            .. "ファイルブラウザでホームフォルダを設定するか、\n"
            .. "「対象フォルダを追加」で指定してください。", 6)
        return nil
    end
    return roots
end

-- 日時・進捗の走査と掃除で共通のジョブ足場。段階実行スケジューラ、
-- チェックポイント、停滞・予約失敗・例外時の終了処理、共通ロック
-- 解放、入力シールドの片付けをまとめる。
-- opts: stage, stall_text, stall_suffix, error_text, log_label,
--       before_release() -> 結果文へ足す注意書き|nil
--         (ロック解放前に記録保存等を行う)
--       after_release(), on_finish_ui(), refresh_after_hide
-- 戻り値: job { stage, finished, scheduler, finish, guard, start }
local function make_scan_job(self, opts)
    local job = { stage = opts.stage, finished = false }
    local scheduler
    local function finish(text, state)
        if job.finished then return end
        job.finished = true
        set_checkpoint({ state = state or "finished",
            stage = job.stage,
            recovered = scheduler.recovered }, true)
        schedule_fail_handler = nil
        -- 保存や表示で例外が出てもロック解除は必ず行う
        local note
        if opts.before_release then
            local ok, result = pcall(opts.before_release)
            note = ok and result or opts.before_release_fail_note
        end
        -- 保存まで終わってから共通ロックを解放する
        release_serial_lock()
        self._running = false
        date_fix_running = false
        if opts.after_release then opts.after_release() end
        pcall(function()
            if opts.on_finish_ui then opts.on_finish_ui() end
            if self._input_shield then
                self._input_shield.on_cancel = nil
            end
            self:hideInputShield()
            if opts.refresh_after_hide then
                self:refreshFileBrowser()
            end
        end)
        if text and note then text = text .. note end
        if text then
            if opts.defer_result_if_reading then
                -- 起動時チェック・話数数え直し等の自動処理の
                -- 結果は、読書中なら本を閉じた後まで保留する
                defer_until_not_reading(function()
                    pcall(showInfo, text)
                end)
            else
                pcall(showInfo, text)
            end
        end
    end
    job.finish = finish
    scheduler = make_step_scheduler(function()
        return job.finished, job.stage
    end, function(stage)
        finish(opts.stall_text .. "\n"
            .. "段階: " .. tostring(stage) .. "\n"
            .. "もう一度実行してください。"
            .. (opts.stall_suffix or ""))
    end)
    job.scheduler = scheduler
    schedule_fail_handler = function()
        set_checkpoint({ state = "error", stage = job.stage,
            error = "処理の再開予約に失敗しました" }, true)
        finish("処理の再開予約に失敗したため中止しました。\n"
            .. "段階: " .. job.stage .. "\n"
            .. "もう一度実行してください。", "error")
    end
    function job.guard(fn)
        return function(...)
            local ok, err = pcall(fn, ...)
            if not ok then
                logger.warn(opts.log_label, err)
                set_checkpoint({ state = "error",
                    stage = job.stage,
                    error = tostring(err) }, true)
                finish(opts.error_text .. "\n"
                    .. "段階: " .. job.stage .. "\n"
                    .. "もう一度実行してください。\n"
                    .. tostring(err), "error")
            end
        end
    end
    function job.start(fields)
        checkpoint_state = { started = os.time() }
        fields = fields or {}
        fields.state = "running"
        fields.stage = job.stage
        fields.recovered = 0
        set_checkpoint(fields, true)
        scheduler:start_watchdog()
    end
    return job
end

function FixEpubDates:confirmDateFix(fix_mode, opts)
    opts = opts or {}
    local do_dates = opts.do_dates ~= false
    local do_progress = opts.do_progress and true or false
    local roots = confirm_roots(self)
    if not roots then return end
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
    table.insert(lines, "あわせて、ファイルブラウザの話数表示（123話/456話）に")
    table.insert(lines, "使う総話数の情報も集めます（初回は少し時間がかかります）。")
    table.insert(lines, "実行中は進捗が表示され、画面タップで中止できます。")
    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = fix_mode and "検出する" or "検出のみ",
        ok_callback = function() self:runDateFix(fix_mode, roots, opts) end,
    })
end

function FixEpubDates:runDateFix(fix_mode, roots, opts)
    opts = opts or {}
    if date_fix_running then
        if not opts.quiet_scan and not opts.episode_recount then
            showInfo("日時・進捗の検出・修正を実行中です。"
                .. "終わるまでお待ちください。", 3)
        end
        return false
    end
    date_fix_running = true
    -- 手動実行はロックに縛られないが、空いていれば取得して
    -- 自動処理が割り込まないようにする。自動処理は順番待ちで
    -- 取得済みのロックを持ってここへ来る。
    if not opts.serial_lock then
        try_acquire_serial_lock()
    end
    local do_dates = opts.do_dates ~= false
    local do_progress = opts.do_progress ~= false
    -- バックグラウンド走査は占有率を下げる (短いスライス＋
    -- 長い間隔)。手動走査は従来に近い速さで進める。
    local gap = opts.quiet_scan and GAP_SECONDS_QUIET
        or GAP_SECONDS
    self._hash_cache = {}
    self._running = true
    -- 記録はファイルが実際に変わっていた場合だけ読み直す
    -- (loadDateRecords / load_episode_cache が更新日時で判定)。
    -- 移動・改名照合の索引は必要になった時に作る。
    -- ここで例外が出てもロックを残さない。
    local ok_setup, setup_err = pcall(function()
        self:loadDateRecords(true)
        self:loadLastReadRecords(true)
        self._history_map = nil
        self._date_record_by_hash = nil
        self._date_record_by_name = nil
        load_episode_cache()
    end)
    if not ok_setup then
        logger.warn("FixEpubDates: date fix setup error", setup_err)
        release_serial_lock()
        self._running = false
        date_fix_running = false
        self._hash_cache = nil
        if not opts.quiet_scan and not opts.episode_recount then
            showInfo("検出を開始できませんでした。\n"
                .. "もう一度実行してください。\n"
                .. tostring(setup_err))
        end
        return false
    end
    -- 古い話数キャッシュの数え直し中は、変更の無い本も含めて
    -- キャッシュの無い本をすべて数える。それ以外のバック
    -- グラウンド走査では、変更・新規の本だけ数える。
    local recount_needed = episode_cache_stale ~= nil
        or episode_recount_pending()
    local scan_date_records = self:loadDateRecords()
    episode_stats = { cached = 0, toc = 0, spine = 0, failed = 0,
        example = nil, first_error = nil }
    local cancelled = false
    local function request_cancel() cancelled = true end
    if not opts.quiet_scan then
        self:showInputShield(request_cancel)
    end
    local job = make_scan_job(self, {
        stage = "走査開始",
        stall_text = "処理が途中で止まったため終了しました。",
        stall_suffix = "\n詳しくは「話数表示の診断」を見てください。",
        error_text = "日時・進捗の検出・修正中にエラーが発生しました。",
        log_label = "FixEpubDates: date fix error",
        before_release_fail_note =
            "\n\n※ 日時の記録または話数表示の情報を"
            .. "保存できませんでした。",
        before_release = function()
            -- 中止・エラー経路でも、走査中に記録した正常な
            -- 日時と話数情報は保存する
            local save_failed = false
            if self._date_records_dirty
                    and not self:saveDateRecords() then
                save_failed = true
            end
            if self._lastread_dirty
                    and not self:saveLastReadRecords() then
                save_failed = true
            end
            if not save_episode_cache() then
                save_failed = true
            end
            if save_failed then
                return "\n\n※ 日時の記録または話数表示の情報を"
                    .. "保存できませんでした。"
            end
        end,
        after_release = function() self._hash_cache = nil end,
        -- 自動処理 (quiet_scan) の結果表示は読書中なら保留する。
        -- 手動走査の結果は従来どおりすぐ出す。
        defer_result_if_reading = opts.quiet_scan
            or opts.episode_recount or opts.startup or false,
        on_finish_ui = function()
            if not opts.quiet_scan or opts.episode_recount then
                -- 走査で増えた話数キャッシュを既存の一覧へ反映する
                self:installProgressDisplayPatch()
                self:refreshFileBrowser()
            end
        end,
    })
    local scheduler, finish, guard =
        job.scheduler, job.finish, job.guard
    job.start({ scanned = 0 })

    local now = os.time()
    local scanned, abnormal, truncated = 0, {}, false
    local recorded_candidates, now_candidates = 0, 0
    local progress_candidates, progress_failed = {}, {}
    local lastread_candidates = {}
    local progress_normal, progress_unopened, progress_skipped = 0, 0, 0
    -- 調べられなかった・対象外の理由別集計 (表示用。題名は出さない)
    local progress_reasons = {} -- category -> {label, count, error}
    local function note_progress_reason(result, is_failed)
        if type(result) ~= "table" or not result.category then return end
        local entry = progress_reasons[result.category]
        if not entry then
            entry = { label = result.label or result.category,
                count = 0, failed = is_failed }
            progress_reasons[result.category] = entry
        end
        entry.count = entry.count + 1
        if is_failed and not entry.error then
            entry.error = result.error
        end
    end
    local seen_files, seen_dirs = {}, {}
    local episode_pending = {} -- 話数キャッシュが無い/古い本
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
        if do_dates then
            table.insert(lines, string.format(
                "最後に読んだ日が記録と異なる本: %d 冊",
                #lastread_candidates))
        end
        -- 題名は列挙せず、異常の理由ごとの件数だけ出す
        local abnormal_reasons = {}
        for _, item in ipairs(abnormal) do
            local reason = item.reason or "異常な日時"
            abnormal_reasons[reason] =
                (abnormal_reasons[reason] or 0) + 1
        end
        local abnormal_reason_list = {}
        for reason, count in pairs(abnormal_reasons) do
            table.insert(abnormal_reason_list,
                { reason = reason, count = count })
        end
        table.sort(abnormal_reason_list, function(a, b)
            return a.count > b.count
        end)
        for _, entry in ipairs(abnormal_reason_list) do
            table.insert(lines, string.format(
                "・%s: %d 冊", entry.reason, entry.count))
        end
        if do_progress then
            table.insert(lines, string.format(
                "進捗がずれている本: %d 冊", #progress_candidates))
            -- 題名は列挙せず、理由ごとの件数だけ出す
            local candidate_reasons, approx_count = {}, 0
            for _, item in ipairs(progress_candidates) do
                local reason = item.reason_label or "進捗のずれ"
                candidate_reasons[reason] =
                    (candidate_reasons[reason] or 0) + 1
                if item.approx then
                    approx_count = approx_count + 1
                end
            end
            local candidate_reason_list = {}
            for reason, count in pairs(candidate_reasons) do
                table.insert(candidate_reason_list,
                    { reason = reason, count = count })
            end
            table.sort(candidate_reason_list, function(a, b)
                return a.count > b.count
            end)
            for _, entry in ipairs(candidate_reason_list) do
                table.insert(lines, string.format(
                    "・%s: %d 冊", entry.reason, entry.count))
            end
            if approx_count > 0 then
                table.insert(lines, string.format(
                    "　うち概算: %d 冊", approx_count))
            end
            if #progress_candidates > 0 then
                table.insert(lines,
                    "※ 進捗は章サイズ比の概算です（数%ずれる場合あり）")
            end
            table.insert(lines, string.format(
                "進捗が正常な本: %d 冊／未読: %d 冊／対象外: %d 冊",
                progress_normal, progress_unopened, progress_skipped))
            if #progress_failed > 0 then
                table.insert(lines, string.format(
                    "進捗を調べられなかった本: %d 冊",
                    #progress_failed))
            end
            -- 理由別内訳 (多い順)。失敗は実際のエラー例も出す (題名は出さない)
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
                if entry.failed and entry.error then
                    table.insert(lines, string.format(
                        "　エラー例: %s", tostring(entry.error)))
                end
            end
        end
        if episode_stats and (episode_stats.cached > 0
                or episode_stats.failed > 0) then
            table.insert(lines, string.format(
                "話数表示の情報: %d 冊更新（目次基準 %d／spine基準 %d）",
                episode_stats.cached, episode_stats.toc,
                episode_stats.spine))
            local ex = episode_stats.example
            if ex then
                table.insert(lines, string.format(
                    "　例: 全%d話・前付け%d件・%s",
                    ex.total, ex.offset,
                    ex.method == "spine" and "spine基準"
                        or "目次基準"))
            end
            if episode_stats.failed > 0 then
                table.insert(lines, string.format(
                    "　話数を数えられなかった本: %d 冊"
                    .. "（%%表示のままになります）",
                    episode_stats.failed))
                if episode_stats.first_error then
                    table.insert(lines, "　エラー例: "
                        .. tostring(episode_stats.first_error))
                end
            end
        end
        local patch_status = tostring(display_diag.list)
            :match("^[^\n]*") or ""
        if #patch_status > 60 then
            patch_status = patch_status:sub(1, 60) .. "…"
        end
        table.insert(lines, string.format(
            "話数表示: 詳細リストのパッチ%s／キャッシュ %d 冊",
            patch_status, episode_cache_count()))
        if truncated then
            table.insert(lines, "※ 件数が多いため途中で打ち切りました。")
        end
        return lines
    end

    local function fixPhase()
        -- 起動時の自動修正 (auto_fix) は走査と同じく低占有率で
        -- 進める。手動実行と、起動時チェックの確認画面でユーザーが
        -- 「修正する」を選んだ場合は従来の速さのままにする。
        local fix_slice = opts.auto_fix and SLICE_SECONDS_QUIET
            or SLICE_SECONDS
        local fix_gap = opts.auto_fix and GAP_SECONDS_QUIET
            or GAP_SECONDS
        local total_fix = #abnormal + #lastread_candidates
            + #progress_candidates
        -- 自動修正 (auto_fix) の修正フェーズは、quiet_scan 時は
        -- 進捗ダイアログも入力シールドも出さない (読書中の
        -- タップで中止されたりページ送りが塞がれたりしない)。
        -- 起動時チェックの確認画面でユーザーが「修正する」を
        -- 選んだ場合 (auto_fix でない) は従来どおり表示する。
        local silent_fix = opts.auto_fix and opts.quiet_scan
            and true or false
        local progress = ProgressReporter:new(
            "日時と進捗を修正中…", total_fix, "冊", silent_fix)
        progress.cancelable = not silent_fix
        if not silent_fix then
            progress.on_render = function()
                self:raiseInputShield()
            end
            self:showInputShield(request_cancel)
            self:raiseInputShield()
        end
        local index = 1
        local fixed_recorded, fixed_now, failed = 0, 0, 0
        local progress_fixed, progress_fix_failed = 0, {}
        local lastread_fixed, lastread_failed = 0, 0
        local lr_index = 1
        local function step()
            job.stage = "修正中"
            scheduler:touch(job.stage, { scanned = scanned,
                total = total_fix, index = index })
            serial_lock_heartbeat()
            local slice_start = now_seconds()
            local did = 0
            while index <= #abnormal and not cancelled
                    and (did == 0
                        or now_seconds() - slice_start < fix_slice) do
                local item = abnormal[index]
                progress:update(index - 1)
                local ok, changed, source, actual_mtime =
                    self:fixAbnormalMtime(
                        item.path, os.time(), item.recorded_mtime)
                if ok and changed then
                    touch_episode_cache_mtime(item.path, actual_mtime)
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
                        touch_episode_cache_mtime(item.path,
                            attr.modification)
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
            progress:update(index - 1)
            if index <= #abnormal and not cancelled then
                scheduler:schedule(guard(step), fix_gap, job.stage)
                return
            end
            -- 続けて最後に読んだ日の復元 (atime だけ戻す)
            local lrdid = 0
            while lr_index <= #lastread_candidates and not cancelled
                    and (lrdid == 0
                        or now_seconds() - slice_start
                            < fix_slice) do
                local item = lastread_candidates[lr_index]
                progress:update(#abnormal + lr_index - 1)
                local ok_lr = self:restoreLastRead(item, os.time())
                if ok_lr then
                    lastread_fixed = lastread_fixed + 1
                else
                    lastread_failed = lastread_failed + 1
                end
                lr_index = lr_index + 1
                lrdid = lrdid + 1
            end
            progress:update(#abnormal + lr_index - 1)
            if lr_index <= #lastread_candidates and not cancelled then
                scheduler:schedule(guard(step), fix_gap, job.stage)
                return
            end
            -- 続けて進捗の書き換え (同じポップアップのまま)
            local pindex = progress_fixed + #progress_fix_failed + 1
            local pdid = 0
            while pindex <= #progress_candidates and not cancelled
                    and (pdid == 0
                        or now_seconds() - slice_start
                            < fix_slice) do
                local item = progress_candidates[pindex]
                progress:update(#abnormal + #lastread_candidates
                    + pindex - 1)
                local ok, err = self:applyProgressFix(item)
                if ok then
                    progress_fixed = progress_fixed + 1
                else
                    table.insert(progress_fix_failed,
                        { error = tostring(err) })
                end
                pindex = pindex + 1
                pdid = pdid + 1
            end
            progress:update(#abnormal + #lastread_candidates
                + pindex - 1)
            if pindex <= #progress_candidates and not cancelled then
                scheduler:schedule(guard(step), fix_gap, job.stage)
                return
            end
            progress:close()
            if self._date_records_dirty
                    and not self:saveDateRecords() then
                record_save_failed = true
            end
            if self._lastread_dirty
                    and not self:saveLastReadRecords() then
                record_save_failed = true
            end
            local lines = summary_lines()
            table.insert(lines, "")
            table.insert(lines, string.format(
                "日時を直した件数: %d 冊（記録 %d／現在時刻 %d）",
                fixed_recorded + fixed_now, fixed_recorded, fixed_now))
            if do_dates then
                table.insert(lines, string.format(
                    "最後に読んだ日を戻した件数: %d 冊",
                    lastread_fixed))
            end
            if do_progress then
                table.insert(lines, string.format(
                    "進捗を直した件数: %d 冊", progress_fixed))
            end
            local total_failed = failed + lastread_failed
                + #progress_fix_failed + #progress_failed
            if total_failed > 0 then
                table.insert(lines, string.format(
                    "失敗件数: %d 件", total_failed))
            end
            if #progress_fix_failed > 0 then
                local f = progress_fix_failed[1]
                table.insert(lines, string.format(
                    "進捗を直せなかったエラー例: %s", f.error))
            end
            if cancelled then
                local remaining = total_fix
                    - (fixed_recorded + fixed_now + failed
                        + lastread_fixed + lastread_failed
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
        job.stage = "集計中"
        scheduler:touch(job.stage, { scanned = scanned })
        recorded_candidates, now_candidates =
            self:resolveRecordedDates(abnormal, now)
        local protected_keys = {}
        for _, item in ipairs(abnormal) do
            if item.record_key then protected_keys[item.record_key] = true end
        end
        -- 記録の整理は全記録の確認を伴うため、バックグラウンド
        -- 走査では週1回までにする (保持期間は180日)。
        local last_prune = G_reader_settings:readSetting(
            "fixepubdates_last_prune")
        if not opts.quiet_scan or type(last_prune) ~= "number"
                or now - last_prune >= 7 * 86400 then
            self:pruneDateRecords(
                roots, seen_files, protected_keys, truncated, now)
            G_reader_settings:saveSetting(
                "fixepubdates_last_prune", now)
        end
        -- 全冊の進捗一次判定まで済んだ走査は、次回の起動時
        -- チェックを変更分だけに絞るための起点にする。
        if not truncated and do_progress
                and not opts.progress_changed_only then
            G_reader_settings:saveSetting(
                "fixepubdates_last_full_progress_check", now)
        end
        if self._date_records_dirty and not self:saveDateRecords() then
            record_save_failed = true
        end
        if self._lastread_dirty
                and not self:saveLastReadRecords() then
            record_save_failed = true
        end
        local lines = summary_lines()
        local fixable = #abnormal + #lastread_candidates
            + #progress_candidates
        -- 話数の数え直しまで走査が終わったので、古いキャッシュの
        -- 数え直しは済んだものとして記録を消す (打ち切り時は残し、
        -- 次回起動時にまた自動で走らせる)。
        if not truncated then
            episode_cache_stale = nil
            set_episode_recount_pending(false)
        end
        if opts.episode_recount then
            local updated = episode_stats
                and episode_stats.cached or 0
            local failed = episode_stats
                and episode_stats.failed or 0
            local done_lines = {
                "話数の数え直しが終わりました。",
                string.format(
                    "EPUB %d 冊を調べ、話数表示の情報を %d 冊更新しました"
                    .. "（目次基準 %d／spine基準 %d）。",
                    scanned, updated,
                    episode_stats and episode_stats.toc or 0,
                    episode_stats and episode_stats.spine or 0),
            }
            if failed > 0 then
                table.insert(done_lines, string.format(
                    "話数を数えられなかった本: %d 冊"
                    .. "（%%表示のままになります）", failed))
                if episode_stats and episode_stats.first_error then
                    table.insert(done_lines, "エラー例: "
                        .. tostring(episode_stats.first_error))
                end
            end
            if truncated then
                table.insert(done_lines,
                    "※ 件数が多いため途中で打ち切りました。"
                    .. "残りは次回起動時にまた自動で数え直します。")
            end
            -- 完了通知は消さず、読書中なら本を閉じた後まで
            -- 保留する (finish 側がモジュール共有の読書中
            -- フラグで判定する。ファイルブラウザ側インスタンス
            -- の self.ui.document では判定できない)。
            finish(table.concat(done_lines, "\n"))
            return
        end
        if opts.startup and fixable == 0 then
            finish(nil) -- 起動時チェックで異常なしなら何も出さない
            return
        end
        if opts.auto_fix and fixable > 0 then
            if not opts.quiet_scan then
                self:showInputShield(request_cancel)
            end
            scheduler:schedule(guard(fixPhase), GAP_SECONDS_QUIET,
                "修正")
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
        -- 修正はファイル日時を変えるため、結果を見せて改めて確認する。
        -- 確認待ちの間は共通ロックを解放し、他を待たせない。
        -- 起動時チェック (quiet_scan) の確認は、読書中なら
        -- 本を閉じた後まで保留する (dismissable = false の
        -- 確認画面で読書を中断しない)。手動走査の確認は
        -- 従来どおりすぐ出す。保留中も scheduler.waiting の
        -- ままなのでウォッチドッグの停滞判定にはならない。
        release_serial_lock()
        self:hideInputShield()
        job.stage = "修正の確認待ち"
        scheduler.waiting = true
        scheduler:touch(job.stage, { scanned = scanned })
        local function show_fix_confirm()
            UIManager:show(ConfirmBox:new{
                dismissable = false,
                text = (opts.startup
                        and "起動時チェックで直すものが見つかりました。\n\n" or "")
                    .. table.concat(lines, "\n") .. "\n\n"
                    .. "まとめて修正しますか？\n"
                    .. "日時は記録した日時へ（記録が無い本は現在時刻へ）、\n"
                    .. "最後に読んだ日は記録した日時へ、\n"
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
                            scheduler.waiting = false
                            finish(table.concat(lines, "\n")
                                .. "\n\n検出のみのため、修正はしていません。"
                                .. (do_dates
                                    and "\n正常な日時の記録は更新しました。"
                                    or ""))
                        end,
                    },
                } },
                ok_callback = guard(function()
                    scheduler.waiting = false
                    try_acquire_serial_lock()
                    self:showInputShield(request_cancel)
                    scheduler:schedule(guard(fixPhase), GAP_SECONDS, "修正")
                end),
                cancel_callback = function()
                    scheduler.waiting = false
                    finish("中止しました。修正はしていません。", "cancelled")
                end,
            })
        end
        if opts.quiet_scan or opts.startup then
            defer_until_not_reading(show_fix_confirm)
        else
            show_fix_confirm()
        end
    end

    local progress
    if not opts.quiet_scan then
        progress = ProgressReporter:new(
            opts.episode_recount
                and "話数の数え方を更新したため、自動で数え直しています…"
                or do_dates and do_progress
                and "EPUBの日時と進捗を調べています…"
                or do_progress and "EPUBの進捗を調べています…"
                or "EPUBの日時を調べています…", nil, "冊")
        progress.cancelable = true
        progress.on_render = function() self:raiseInputShield() end
        self:raiseInputShield()
    end
    local function scanStep()
        job.stage = "走査中"
        scheduler:touch(job.stage, { scanned = scanned,
            entries = #stack })
        serial_lock_heartbeat()
        -- 時間スライスで区切り、UIへ定期的に制御を戻す。
        -- 重い1冊 (ハッシュ計算・EPUB再計算) は1スライスに
        -- 原則1件までとし、終わったらすぐ次へ回す。
        local slice = opts.quiet_scan and SLICE_SECONDS_QUIET
            or SLICE_SECONDS
        local slice_start = now_seconds()
        local entries_done = 0
        local hash_start = self._hash_computations or 0
        local parse_start = self._progress_parses or 0
        local max_entries = opts.quiet_scan and 50 or 200
        local max_hashes = opts.quiet_scan and 1 or 5
        while #stack > 0 and not cancelled
                and entries_done < max_entries
                and (entries_done == 0
                    or now_seconds() - slice_start < slice)
                and (self._hash_computations or 0) - hash_start
                    < max_hashes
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
                            and entry:sub(-5):lower() == ".epub" then
                        local key = canonical(full)
                        if not seen_files[key] then
                            seen_files[key] = true
                            if scanned >= DATE_FIX_MAX_SCAN then
                                truncated = true
                                stack = {}
                                break
                            end
                            scanned = scanned + 1
                            -- 前回記録と日時・サイズが同じ本は
                            -- 「変更なし」。起動時のバックグラウンド
                            -- 走査では、進捗の sidecar 読みと話数
                            -- 計算をこの本では省く (日時異常の
                            -- 判定自体は全冊行う)。
                            local existing = scan_date_records[key]
                                or scan_date_records[full]
                            local unchanged = existing ~= nil
                                and existing.size == attr.size
                                and type(existing.mtime) == "number"
                                and type(attr.modification)
                                    == "number"
                                and math.abs(existing.mtime
                                    - attr.modification)
                                    <= DATE_RECORD_TOLERANCE
                            local abnormal_item
                            if do_dates then
                                -- 1冊で例外が出ても走査全体を
                                -- 止めず、その本だけ飛ばす
                                local ok_classify, classified = pcall(
                                    self.classifyAndRecordFile, self,
                                    full, entry, attr.modification,
                                    attr.size, now)
                                if ok_classify then
                                    abnormal_item = classified
                                else
                                    logger.warn(
                                        "FixEpubDates: classify"
                                        .. " failed, skipped",
                                        classified)
                                    if episode_stats
                                            and not episode_stats
                                                .first_error then
                                        episode_stats.first_error =
                                            tostring(classified)
                                    end
                                end
                                if abnormal_item then
                                    table.insert(abnormal,
                                        abnormal_item)
                                end
                                -- 最後に読んだ日のずれも同じ走査で見る
                                -- (atime は走査で本を読む前の値を使う)
                                local ok_lr, lr_item = pcall(
                                    self.checkLastRead, self,
                                    full, entry, attr.access,
                                    attr.size, now)
                                if ok_lr and lr_item then
                                    table.insert(
                                        lastread_candidates, lr_item)
                                elseif not ok_lr then
                                    logger.warn(
                                        "FixEpubDates: lastread"
                                        .. " check failed, skipped",
                                        lr_item)
                                end
                            end
                            if do_progress
                                    and opts.progress_changed_only
                                    and unchanged
                                    and not abnormal_item then
                                progress_normal =
                                    progress_normal + 1
                            elseif do_progress then
                                -- 日時修正より前に進捗を判定する
                                -- (日時を戻すと更新検出が鈍るため)
                                local ok_check, kind, result = pcall(
                                    self.checkProgress, self, full,
                                    entry, attr.modification, {
                                        force = opts.progress_force,
                                        light = opts.progress_light,
                                        size = attr.size,
                                    })
                                if not ok_check then
                                    kind, result = "failed", {
                                        category = "epub_open",
                                        label = "EPUB（zip）が"
                                            .. "開けない",
                                        error = tostring(kind),
                                    }
                                end
                                if kind == "candidate" then
                                    table.insert(progress_candidates,
                                        result)
                                elseif kind == "unopened" then
                                    progress_unopened =
                                        progress_unopened + 1
                                elseif kind == "skip" then
                                    progress_skipped =
                                        progress_skipped + 1
                                    note_progress_reason(result, false)
                                elseif kind == "failed" then
                                    table.insert(progress_failed, {
                                        name = entry,
                                        error = type(result) == "table"
                                            and tostring(result.error)
                                            or tostring(result),
                                    })
                                    note_progress_reason(result, true)
                                else
                                    progress_normal =
                                        progress_normal + 1
                                end
                            end
                            if (not opts.quiet_scan
                                    or not unchanged
                                    or recount_needed)
                                    and not episode_cache_record(full,
                                        attr.modification,
                                        attr.size) then
                                table.insert(episode_pending, {
                                    path = full, name = entry,
                                    mtime = attr.modification,
                                    size = attr.size,
                                })
                            end
                        end
                    end
                end
            end
        end
        if progress then
            progress:update(scanned, string.format(
                "確認中のフォルダ: %d 件", #stack))
        end
        if #stack > 0 and not cancelled then
            scheduler:schedule(guard(scanStep), gap, "走査中")
            return
        end
        if progress then progress:close() end
        if cancelled then
            if opts.episode_recount then
                -- 中止した起動中は自動で再開しない。数え直しが
                -- 必要な状態は残し、次回起動時にまた走らせる。
                episode_recount_cancelled = true
                finish("話数の数え直しを中止しました。\n"
                    .. "次回起動時にまた自動で数え直します。")
                return
            end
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
        -- 話数キャッシュが無い/古い本の総話数を数える。
        -- 1冊ずつ時間スライスで区切り、画面を固めない。
        local ep_index = 1
        local ep_progress
        if not opts.quiet_scan and #episode_pending > 0 then
            ep_progress = ProgressReporter:new(
                opts.episode_recount
                    and "話数の数え方を更新したため、自動で数え直しています…"
                    or "話数表示の情報を集めています…",
                #episode_pending, "冊")
            ep_progress.cancelable = true
            ep_progress.on_render = function()
                self:raiseInputShield()
            end
            self:showInputShield(request_cancel)
            self:raiseInputShield()
        end
        local function episodeStep()
            job.stage = "話数を数えています"
            scheduler:touch(job.stage, { scanned = scanned,
                total = #episode_pending, index = ep_index })
            serial_lock_heartbeat()
            local slice = opts.quiet_scan and SLICE_SECONDS_QUIET
                or SLICE_SECONDS
            local slice_start = now_seconds()
            local did, parsed = 0, 0
            -- 1冊ごとにUIへ戻す。重い1冊があっても進捗表示と
            -- 中止が効く間隔を空け、全体が止まって見えないようにする
            local max_parsed = 1
            while ep_index <= #episode_pending and not cancelled
                    and parsed < max_parsed
                    and (did == 0
                        or now_seconds() - slice_start < slice) do
                local item = episode_pending[ep_index]
                if ep_progress then
                    local detail
                    if episode_stats
                            and episode_stats.failed > 0 then
                        detail = string.format(
                            "数えられなかった本: %d 冊"
                            .. "（飛ばして続行中）",
                            episode_stats.failed)
                    end
                    ep_progress:update(ep_index - 1, detail)
                end
                local ok_cached, cached = pcall(
                    episode_cache_record, item.path, item.mtime,
                    item.size)
                if not ok_cached or not cached then
                    parsed = parsed + 1
                    -- 1冊の解析で例外・破損があっても全体を止めず、
                    -- 失敗として記録して次の本へ進む
                    local ok_info, info, ep_err = pcall(
                        self.epubEpisodeInfo, self, item.path)
                    if not ok_info then
                        ep_err = info
                        info = nil
                    end
                    if info then
                        local ok_update, update_err = pcall(
                            update_episode_cache, item.path,
                            item.name, item.mtime, item.size, info)
                        if not ok_update then
                            info = nil
                            ep_err = update_err
                        end
                    end
                    if not info and episode_stats then
                        episode_stats.failed =
                            episode_stats.failed + 1
                        if not episode_stats.first_error then
                            episode_stats.first_error =
                                tostring(ep_err
                                    or "話数が数えられませんでした")
                            set_checkpoint({
                                state = "running",
                                stage = job.stage,
                                scanned = scanned,
                                total = #episode_pending,
                                index = ep_index,
                                error = episode_stats.first_error,
                            }, true)
                        end
                        logger.warn(
                            "FixEpubDates: episode count failed,"
                            .. " skipped", ep_err)
                    end
                end
                -- キャッシュ済みで飛ばす分もスライスに数える
                -- (数えないと大量の照合を1回で回し切ってしまう)
                did = did + 1
                ep_index = ep_index + 1
            end
            if ep_progress then
                ep_progress:update(ep_index - 1)
            end
            if ep_index <= #episode_pending and not cancelled then
                scheduler:schedule(guard(episodeStep), gap, "話数を数えています")
                return
            end
            if ep_progress then ep_progress:close() end
            if not save_episode_cache() then
                record_save_failed = true
            end
            if cancelled then
                if opts.episode_recount then
                    episode_recount_cancelled = true
                    local done = episode_stats
                        and episode_stats.cached or 0
                    finish("話数の数え直しを中止しました。\n"
                        .. string.format(
                            "ここまで %d 冊分は更新しました。\n", done)
                        .. "残りは次回起動時にまた自動で数え直します。")
                    return
                end
                local lines = summary_lines()
                table.insert(lines, "")
                table.insert(lines,
                    "中止しました。修正はしていません。")
                finish(table.concat(lines, "\n"))
                return
            end
            -- 集計・記録保存で画面が固まらないよう1回UIへ戻す
            scheduler:schedule(guard(afterScan), gap, "集計中")
        end
        scheduler:schedule(guard(episodeStep), gap, "話数を数えています")
    end
    job.stage = "走査中"
    scheduler:touch(job.stage, { scanned = 0 })
    local ok_dispatch, dispatch_err = pcall(guard(scanStep))
    if not ok_dispatch then
        logger.warn("FixEpubDates: date fix dispatch error", dispatch_err)
        if progress then progress:close() end
        finish("検出を開始できませんでした。\nもう一度実行してください。\n"
            .. tostring(dispatch_err))
    end
end



----------------------------------------------------------------------
-- 余計なキャッシュ・コンフリクトの掃除
--
-- 本のフォルダに残る残骸だけを、確認してから消す。
-- 残すもの (消さない):
--  - metadata.<拡張子>.lua 本体 (読書位置・表示設定・栞等。
--    消すと位置や設定が失われるため絶対に消さない)
--  - custom_metadata.lua、表紙画像等 .sdr 内の他のファイル
--  - 用途不明のJSON (他アプリ/プラグインの同期データの可能性)
--  - 本体が見つからない書籍設定・.old・コンフリクト
--    (本を移動/改名しただけの可能性があり、最新版かもしれない)
--  - 本体より新しい .old / コンフリクト (最新版の可能性)
--  - 内容が本体と違う複製らしいファイル ((1) 等)
--  - 24時間以内の、一時ファイル (.part 等。同期・取得中の可能性)
-- 消すもの (確認画面で件数と種類別内訳を見せてから):
--  - 本体 metadata.*.lua が空でなく本体の方が新しい/同じ .old
--  - 24時間以上前の一時ファイル (.part/.tmp/.temp/.download 等)
--  - 明示的なコンフリクト名で、本体が存在し本体より新しくないもの
--  - 本体とサイズ・partialMD5 が一致する複製 ((1)、コピー等)
--  - 空 (0バイト) のJSON、.DS_Store / Thumbs.db 等のOS残骸
--  - 空の .sdr フォルダ (掃除で空になったものを含む)
----------------------------------------------------------------------

local CLEANUP_LABELS = {
    old_backup = "書籍設定の旧バックアップ（.old）",
    temp = "古い一時ファイル（.part/.tmp等）",
    conflict = "同期コンフリクト（本体より新しくない）",
    duplicate = "本体と同一内容の複製（(1)等）",
    empty_json = "空のJSON",
    os_junk = "OSの残骸（.DS_Store等）",
    empty_sdr = "空の.sdrフォルダ",
}
local CLEANUP_AMBIGUOUS_LABELS = {
    old_newer = "本体より新しい.old（残します）",
    old_orphan = "本体が無い.old（残します）",
    conflict_newer = "本体より新しいコンフリクト（残します）",
    conflict_orphan = "本体が見つからないコンフリクト（残します）",
    duplicate_diff = "内容が違う複製らしいファイル（残します）",
    json_unknown = "用途不明のJSON（残します）",
    temp_recent = "最近の一時ファイル（残します）",
    orphan_sidecar = "本が見つからない書籍設定（残します）",
    current_book = "開いている本に関係するもの（残します）",
}
local CLEANUP_TEMP_AGE = 24 * 60 * 60
local CLEANUP_MAX_ENTRIES = 60000

-- コンフリクト名から本体のファイル名を推定する。
-- 明示的な印がある名前だけを対象にし、単なる (1) 等の複製は
-- ここでは扱わない (同一内容のときだけ別判定で消す)。
local function cleanup_conflict_base(name)
    local lower = name:lower()
    -- Syncthing: 名前.sync-conflict-YYYYMMDD-HHMMSS-端末.拡張子
    local stem, ext = name:match(
        "^(.-)%.sync%-conflict%-%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d%-[^.]+(%.[^.]+)$")
    if stem then return stem .. ext end
    stem = name:match(
        "^(.-)%.sync%-conflict%-%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d%-[^.]+$")
    if stem then return stem end
    -- Google Drive for Desktop: 名前_conf(1).拡張子
    stem, ext = name:match("^(.-)_conf%(%d+%)(%.[^.]+)$")
    if stem then return stem .. ext end
    stem = name:match("^(.-)_conf%(%d+%)$")
    if stem then return stem end
    -- 括弧内に conflict / conflicted / 競合 を含む形
    -- 例: 本 (端末名's conflicted copy 2026-12-17).epub
    --     本 (conflict).epub / 本（競合コピー）.epub
    local pre, inside, post = name:match("^(.-)%s*%(([^)]*)%)(.*)$")
    if pre and inside then
        local inside_lower = inside:lower()
        if inside_lower:find("conflict", 1, true)
                or inside:find("競合", 1, true) then
            return pre .. post
        end
    end
    pre, inside, post = name:match("^(.-)%s*（(.*)）(.*)$")
    if pre and inside and inside:find("競合", 1, true) then
        return pre .. post
    end
    -- [Conflict] / [競合] を含む形
    if lower:find("[conflict]", 1, true)
            or name:find("[競合]", 1, true) then
        local base = name:gsub("%s*%[[Cc]onflict%]", "")
            :gsub("%s*%[競合%]", "")
        if base ~= name then return base end
    end
    -- 末尾の - conflict / _conflict / 競合 (拡張子の前)
    stem, ext = name:match("^(.-)%s*[-_]%s*[Cc]onflict(%.[^.]+)$")
    if stem then return stem .. ext end
    stem, ext = name:match("^(.-)%s*[-_]?%s*競合コピー?(%.[^.]+)$")
    if stem then return stem .. ext end
    return nil
end

-- 複製らしい名前 ((1)、コピー等) から本体のファイル名を推定する。
local function cleanup_duplicate_base(name)
    local stem, ext = name:match("^(.-)%s*%(%d+%)(%.[^.]+)$")
    if stem then return stem .. ext end
    stem, ext = name:match("^(.-)%s*（%d+）(%.[^.]+)$")
    if stem then return stem .. ext end
    stem, ext = name:match("^(.-)%s*[-_]%s*コピー(%.[^.]+)$")
    if stem then return stem .. ext end
    stem, ext = name:match("^(.-)のコピー(%.[^.]+)$")
    if stem then return stem .. ext end
    stem, ext = name:match("^(.-)%s*[-_]%s*[Cc]opy(%.[^.]+)$")
    if stem then return stem .. ext end
    return nil
end

local function cleanup_is_temp(name)
    local lower = name:lower()
    return lower:match("%.part$") or lower:match("%.tmp$")
        or lower:match("%.temp$") or lower:match("%.download$")
        or lower:match("%.crdownload$") or lower:match("%.swp$")
        or lower:match("~$")
end

-- files: path -> {name, dir, size, mtime}
-- dirs:  {path, name, parent, entries}
-- hash_fn(path) -> partialMD5 文字列 or nil
-- 戻り値: candidates (消す), ambiguous_counts (残す理由別件数)
local function cleanup_classify(files, dirs, now, hash_fn, current_file)
    local candidates, ambiguous = {}, {}
    local function note_ambiguous(kind)
        ambiguous[kind] = (ambiguous[kind] or 0) + 1
    end
    local function add_candidate(path, kind, base_path)
        local info = files[path]
        table.insert(candidates, {
            path = path, kind = kind, base_path = base_path,
            size = info and info.size, mtime = info and info.mtime,
        })
    end
    local current_sdr
    if current_file then
        current_sdr = current_file .. ".sdr/"
    end
    for path, info in pairs(files) do
        local name, lower = info.name, info.name:lower()
        local in_current = current_file and (path == current_file
            or (current_sdr and path:sub(1, #current_sdr) == current_sdr))
        if lower == ".ds_store" or lower == "thumbs.db"
                or lower == "desktop.ini" then
            if in_current then
                note_ambiguous("current_book")
            else
                add_candidate(path, "os_junk")
            end
        elseif lower:match("%.old$") then
            local primary_path = path:sub(1, -5)
            local primary = files[primary_path]
            if in_current then
                note_ambiguous("current_book")
            elseif not primary or (primary.size or 0) == 0 then
                note_ambiguous("old_orphan")
            elseif (info.mtime or 0) > (primary.mtime or 0) then
                note_ambiguous("old_newer")
            else
                add_candidate(path, "old_backup", primary_path)
            end
        elseif cleanup_is_temp(name) then
            if in_current then
                note_ambiguous("current_book")
            elseif now - (info.mtime or now) >= CLEANUP_TEMP_AGE then
                add_candidate(path, "temp")
            else
                note_ambiguous("temp_recent")
            end
        elseif lower:match("%.json$") then
            if (info.size or 0) == 0 and not in_current then
                add_candidate(path, "empty_json")
            else
                note_ambiguous(in_current and "current_book"
                    or "json_unknown")
            end
        else
            local base_name = cleanup_conflict_base(name)
            local kind = "conflict"
            if not base_name then
                base_name = cleanup_duplicate_base(name)
                kind = "duplicate"
            end
            if base_name and base_name ~= name then
                local base_path = info.dir .. "/" .. base_name
                local base = files[base_path]
                if in_current or base_path == current_file then
                    note_ambiguous("current_book")
                elseif not base then
                    note_ambiguous(kind == "conflict"
                        and "conflict_orphan" or "duplicate_diff")
                elseif kind == "conflict" then
                    if (info.mtime or 0) > (base.mtime or 0) then
                        note_ambiguous("conflict_newer")
                    else
                        add_candidate(path, "conflict", base_path)
                    end
                else
                    -- 複製は本体と同一内容のときだけ消す
                    local same = false
                    if info.size == base.size and hash_fn then
                        local h1, h2 = hash_fn(path), hash_fn(base_path)
                        same = h1 ~= nil and h1 == h2
                    end
                    if same then
                        add_candidate(path, "duplicate", base_path)
                    else
                        note_ambiguous("duplicate_diff")
                    end
                end
            end
        end
    end
    -- 本が見つからない .sdr (書籍設定) は消さず件数だけ出す。
    -- 空の .sdr は消す対象にする。
    for _, dir in ipairs(dirs) do
        if dir.name:lower():match("%.sdr$") then
            local book_path = dir.parent .. "/"
                .. dir.name:sub(1, -5)
            if dir.entries == 0 then
                if current_file and book_path == current_file then
                    note_ambiguous("current_book")
                else
                    table.insert(candidates, {
                        path = dir.path, kind = "empty_sdr",
                        is_dir = true,
                    })
                end
            elseif not files[book_path] then
                note_ambiguous("orphan_sidecar")
            end
        end
    end
    table.sort(candidates, function(a, b) return a.path < b.path end)
    return candidates, ambiguous
end

-- スタブ検証用に判定だけ公開する (通常の動作には影響しない)
FixEpubDates._make_step_scheduler = make_step_scheduler
FixEpubDates._read_checkpoint = read_checkpoint
FixEpubDates._set_checkpoint = set_checkpoint
FixEpubDates._cleanup_classify = cleanup_classify
FixEpubDates._cleanup_conflict_base = cleanup_conflict_base
FixEpubDates._cleanup_duplicate_base = cleanup_duplicate_base
FixEpubDates._reading = {
    is_reading = is_reading,
    defer_until_not_reading = defer_until_not_reading,
    flush_pending_notices = flush_pending_notices,
    schedule_pending_flush = schedule_pending_flush,
    pending_count = function() return #reading_state.pending end,
    set_reading = function(on)
        reading_state.reading = on and true or false
    end,
}

function FixEpubDates:confirmCleanup()
    local roots = confirm_roots(self)
    if not roots then return end
    local lines = {
        "対象フォルダ配下の、余計なキャッシュ・残骸・",
        "同期コンフリクトを調べて、確認してから消します。",
        "",
        "消すもの: 本体より新しくない.old、古い一時ファイル、",
        "本体があって本体より新しくないコンフリクト、",
        "本体と同一内容の複製、空のJSON、OSの残骸、空の.sdr。",
        "",
        "消さないもの: metadata.*.lua 本体（読書位置・設定）、",
        "用途不明のJSON、本体が無い/本体より新しいもの、",
        "内容が違う複製、最近の一時ファイル。",
        "判断がつかないものは件数だけ表示して残します。",
        "",
        "対象フォルダ:",
    }
    for _, dir in ipairs(roots) do
        table.insert(lines, "・" .. dir)
    end
    table.insert(lines, "")
    table.insert(lines, "この画面ではまだ消しません。")
    table.insert(lines, "実行中は進捗が表示され、画面タップで中止できます。")
    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = "調べる",
        ok_callback = function() self:runCleanup(roots) end,
    })
end

function FixEpubDates:runCleanup(roots)
    -- 日時・進捗の走査とは全体ロックを共有し、別インスタンス
    -- 同士でも重ならないようにする
    if date_fix_running then
        showInfo("日時・進捗の検出・修正を実行中です。"
            .. "終わるまでお待ちください。", 3)
        return false
    end
    date_fix_running = true
    -- 手動実行なので縛られないが、空いていれば取得する
    try_acquire_serial_lock()
    self._running = true
    local cancelled = false
    local function request_cancel() cancelled = true end
    self:showInputShield(request_cancel)
    local job = make_scan_job(self, {
        stage = "掃除の走査中",
        stall_text = "掃除が途中で止まったため終了しました。",
        error_text = "掃除中にエラーが発生しました。",
        log_label = "FixEpubDates: cleanup error",
        refresh_after_hide = true,
    })
    local scheduler, finish, guard =
        job.scheduler, job.finish, job.guard

    local files, dirs, seen_dirs = {}, {}, {}
    local entries_seen, truncated = 0, false
    local stack = {}
    for i = #roots, 1, -1 do
        table.insert(stack, { dir = roots[i], depth = 0 })
    end
    local progress = ProgressReporter:new(
        "余計なファイルを調べています…", nil, "件")
    progress.cancelable = true
    progress.on_render = function() self:raiseInputShield() end
    self:raiseInputShield()

    local function counts_lines(candidates, ambiguous)
        local by_kind = {}
        for _, item in ipairs(candidates) do
            by_kind[item.kind] = (by_kind[item.kind] or 0) + 1
        end
        local lines = {}
        local function add_kind_lines(counts, labels)
            local kinds = {}
            for kind in pairs(counts) do
                table.insert(kinds, kind)
            end
            table.sort(kinds)
            for _, kind in ipairs(kinds) do
                table.insert(lines, string.format("・%s: %d 件",
                    labels[kind] or kind, counts[kind]))
            end
            return #kinds
        end
        add_kind_lines(by_kind, CLEANUP_LABELS)
        if next(ambiguous) ~= nil then
            table.insert(lines, "")
            table.insert(lines, "判断がつかないため残すもの:")
            add_kind_lines(ambiguous, CLEANUP_AMBIGUOUS_LABELS)
        end
        if truncated then
            table.insert(lines,
                "※ 件数が多いため途中で打ち切りました。")
        end
        return lines
    end

    local function deletePhase(candidates, ambiguous)
        local del_progress = ProgressReporter:new(
            "余計なファイルを消しています…", #candidates, "件")
        del_progress.cancelable = true
        del_progress.on_render = function()
            self:raiseInputShield()
        end
        self:showInputShield(request_cancel)
        self:raiseInputShield()
        local index, deleted, failed, skipped = 1, 0, 0, 0
        local first_error
        local function step()
            job.stage = "掃除の削除中"
            scheduler:touch(job.stage,
                { total = #candidates, index = index })
            serial_lock_heartbeat()
            local slice_start = now_seconds()
            local did = 0
            while index <= #candidates and not cancelled
                    and (did == 0
                        or now_seconds() - slice_start
                            < SLICE_SECONDS) do
                local item = candidates[index]
                del_progress:update(index - 1)
                -- 走査後に変わっていたら消さない
                local attr = lfs.attributes(item.path)
                local unchanged = attr
                    and (item.is_dir
                        or (attr.size == item.size
                            and attr.modification == item.mtime))
                if item.base_path and not is_file(item.base_path) then
                    unchanged = false
                end
                if not unchanged then
                    skipped = skipped + 1
                else
                    local ok, err
                    if item.is_dir then
                        ok, err = lfs.rmdir(item.path)
                    else
                        ok, err = os.remove(item.path)
                    end
                    if ok then
                        deleted = deleted + 1
                    else
                        failed = failed + 1
                        if not first_error then
                            first_error = tostring(err)
                        end
                    end
                end
                index = index + 1
                did = did + 1
            end
            del_progress:update(index - 1)
            if index <= #candidates and not cancelled then
                scheduler:schedule(guard(step), GAP_SECONDS, job.stage)
                return
            end
            del_progress:close()
            local lines = {
                string.format("消した件数: %d 件", deleted),
            }
            if failed > 0 then
                table.insert(lines, string.format(
                    "消せなかった件数: %d 件", failed))
                if first_error then
                    table.insert(lines, "エラー例: " .. first_error)
                end
            end
            if skipped > 0 then
                table.insert(lines, string.format(
                    "走査後に変わっていたため見送り: %d 件", skipped))
            end
            if cancelled then
                table.insert(lines, string.format(
                    "中止しました。未処理: %d 件",
                    math.max(#candidates - index + 1, 0)))
            end
            table.insert(lines, "")
            for _, line in ipairs(counts_lines(candidates,
                    ambiguous)) do
                table.insert(lines, line)
            end
            finish(table.concat(lines, "\n"))
        end
        step()
    end

    local function afterScan()
        job.stage = "掃除の集計中"
        scheduler:touch(job.stage, { entries = entries_seen })
        local current_file = self.ui.document
            and self.ui.document.file
        local function hash_fn(path)
            return self:partialHash(path)
        end
        local candidates, ambiguous = cleanup_classify(
            files, dirs, os.time(), hash_fn, current_file)
        if #candidates == 0 then
            local lines = { "消すものはありませんでした。" }
            table.insert(lines, "")
            for _, line in ipairs(counts_lines(candidates,
                    ambiguous)) do
                table.insert(lines, line)
            end
            finish(table.concat(lines, "\n"))
            return
        end
        -- 確認待ちの間は共通ロックを解放する
        release_serial_lock()
        self:hideInputShield()
        job.stage = "掃除の確認待ち"
        scheduler.waiting = true
        scheduler:touch(job.stage, { entries = entries_seen })
        local lines = {
            string.format("消すもの: %d 件", #candidates),
            "",
        }
        for _, line in ipairs(counts_lines(candidates, ambiguous)) do
            table.insert(lines, line)
        end
        table.insert(lines, "")
        table.insert(lines,
            "metadata.*.lua 本体や読書位置・履歴は消しません。")
        table.insert(lines, "まとめて消しますか？")
        table.insert(lines, "削除中は画面タップで中止できます。")
        UIManager:show(ConfirmBox:new{
            dismissable = false,
            text = table.concat(lines, "\n"),
            ok_text = "消す",
            cancel_text = "中止",
            ok_callback = guard(function()
                try_acquire_serial_lock()
                scheduler.waiting = false
                scheduler:schedule(guard(function()
                    deletePhase(candidates, ambiguous)
                end), GAP_SECONDS, "掃除の削除中")
            end),
            cancel_callback = function()
                scheduler.waiting = false
                finish("中止しました。消していません。", "cancelled")
            end,
        })
    end

    local function scanStep()
        job.stage = "掃除の走査中"
        scheduler:touch(job.stage, { entries = entries_seen })
        serial_lock_heartbeat()
        local slice_start = now_seconds()
        local done = 0
        while #stack > 0 and not cancelled and done < 200
                and (done == 0
                    or now_seconds() - slice_start < SLICE_SECONDS) do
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
                        top.entries = 0
                    else
                        table.remove(stack)
                    end
                end
            else
                local entry = top.iter(top.dir_obj)
                done = done + 1
                if entry == nil then
                    local parent, name = top.dir:match(
                        "^(.*)/([^/]+)$")
                    if parent and name then
                        table.insert(dirs, {
                            path = top.dir, name = name,
                            parent = parent,
                            entries = top.entries or 0,
                        })
                    end
                    table.remove(stack)
                elseif entry ~= "." and entry ~= ".." then
                    top.entries = (top.entries or 0) + 1
                    entries_seen = entries_seen + 1
                    if entries_seen > CLEANUP_MAX_ENTRIES then
                        truncated = true
                        stack = {}
                        break
                    end
                    local full = top.dir .. "/" .. entry
                    local attr = lfs.attributes(full)
                    local mode = attr and attr.mode
                    if mode == "directory" then
                        -- 隠しフォルダは対象外。.sdr は名前が
                        -- 本のファイル名+.sdr なので通常は隠しでない
                        if top.depth < DATE_FIX_MAX_DEPTH
                                and entry:sub(1, 1) ~= "." then
                            table.insert(stack, {
                                dir = full, depth = top.depth + 1,
                            })
                        end
                    elseif mode == "file" then
                        files[full] = {
                            name = entry, dir = top.dir,
                            size = attr.size,
                            mtime = attr.modification,
                        }
                    end
                end
            end
        end
        progress:update(entries_seen)
        if #stack > 0 and not cancelled then
            scheduler:schedule(guard(scanStep), GAP_SECONDS, "掃除の走査中")
            return
        end
        progress:close()
        if cancelled then
            finish("中止しました。消していません。")
            return
        end
        scheduler:schedule(guard(afterScan), GAP_SECONDS, "掃除の集計中")
    end
    job.start({ entries = 0 })
    local ok_dispatch, dispatch_err = pcall(guard(scanStep))
    if not ok_dispatch then
        logger.warn("FixEpubDates: cleanup dispatch error",
            dispatch_err)
        progress:close()
        finish("掃除を開始できませんでした。\n"
            .. "もう一度実行してください。\n"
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

-- 古い話数キャッシュを検出したら、知らせて選ばせるのではなく
-- 自動で数え直しの走査を走らせる。起動直後は他プラグインの
-- 起動時処理と重なるため大きく待ち、読書中や他の走査中は
-- 延期する。走査は進捗ダイアログや入力ロックを出さない
-- 低負荷のバックグラウンド処理として進め、完了時だけ知らせる
-- (読書中なら完了通知は本を閉じた後まで保留する)。途中で終了した分は
-- 次回起動時にまた自動で数え直す。
function FixEpubDates:maybeAutoEpisodeRecount(delay, force_schedule)
    if episode_recount_scheduled or episode_recount_waiting
            or episode_recount_cancelled then
        return
    end
    if not force_schedule then
        load_episode_cache()
        if not episode_cache_stale
                and not episode_recount_pending() then
            return
        end
    end
    episode_recount_scheduled = true
    UIManager:scheduleIn(delay or 6, function()
        episode_recount_scheduled = false
        self:tryAutoEpisodeRecount()
    end)
end

function FixEpubDates:tryAutoEpisodeRecount()
    if episode_recount_cancelled then return end
    load_episode_cache()
    if not episode_cache_stale
            and not episode_recount_pending() then
        return
    end
    if self._running or date_fix_running then
        self:maybeAutoEpisodeRecount(60, true)
        return
    end
    -- 読書中は邪魔しない。ファイルブラウザへ戻った時
    -- (onPathChanged) か、1分ごとの再確認で走らせる。
    -- 判定はモジュール共有フラグを使う (このインスタンスが
    -- ファイルブラウザ側でも読書中を検出できるように)。
    if is_reading()
            or (self.ui and self.ui.document
                and self.ui.document.file) then
        self:maybeAutoEpisodeRecount(60, true)
        return
    end
    local roots = self:dateFixRoots()
    if #roots == 0 then
        -- 走査先が決まっていない場合は走らせられない。
        -- 数え直しが必要な状態は残し、手動走査でも直せる。
        logger.warn("FixEpubDates: episode recount skipped,"
            .. " no scan roots")
        return
    end
    -- 共通ロックの順番待ち: バックアップ作成中や他の自動処理が
    -- 実行中なら20秒ごとに再確認し、上限30分を超えたら
    -- その起動では見送る (数え直しが必要な状態は残る)。
    episode_recount_waiting = true
    acquire_serial_slot(os.time() + SERIAL_WAIT_LIMIT, function()
        episode_recount_waiting = false
        if episode_recount_cancelled then return false end
        if self._running or date_fix_running
                or is_reading()
                or (self.ui and self.ui.document
                    and self.ui.document.file) then
            self:maybeAutoEpisodeRecount(60, true)
            return false
        end
        local current_roots = self:dateFixRoots()
        if #current_roots == 0 then return false end
        local started = self:runDateFix(false, current_roots, {
            episode_recount = true,
            quiet_scan = true, -- 操作を妨げない低負荷処理
            serial_lock = true,
            do_dates = false,
            do_progress = false,
        })
        return started ~= false
    end, function()
        episode_recount_waiting = false
        -- その起動では見送る。次回起動時にまた自動で数え直す。
        episode_recount_cancelled = true
        logger.warn("FixEpubDates: episode recount gave up"
            .. " waiting for serial lock")
    end)
end

local startup_date_check_done = false
function FixEpubDates:maybeStartupDateCheck()
    if startup_date_check_done then return end
    startup_date_check_done = true
    if self:dateCheckMode() == "off" then return end
    -- 起動直後は自動バックアップ・Koofr自動更新・プラグイン
    -- 更新確認と重なるため、最後に回るよう90秒後までずらし、
    -- さらに共通ロックで順番待ちする。読書画面とファイル
    -- ブラウザの両方で init されても1回だけ実行する。
    local function check(deadline)
        deadline = deadline or os.time() + SERIAL_WAIT_LIMIT
        if os.time() > deadline then
            logger.warn("FixEpubDates: startup check gave up"
                .. " waiting for serial lock")
            return
        end
        if self._running or date_fix_running then
            -- 他の走査が走っている間は後回しにする
            UIManager:scheduleIn(60, function()
                check(deadline)
            end)
            return
        end
        if self:dateCheckMode() == "off" then return end
        if #self:dateFixRoots() == 0 then return end
        -- 進捗の sidecar 読みは、通常は前回記録から日時・
        -- サイズが変わった本と新規・異常な本だけに絞る。
        -- EPUB未変更でも疑いのある本 (100%・総ページ数1等) を
        -- 拾う全冊の一次判定は週1回だけ行う (手動走査でも
        -- 行われ、その時点で起点が更新される)。記録が無い
        -- 初回は、従来版が起動のたびに全冊調べていたため、
        -- ここを起点として変更分だけから始める。
        -- 共通ロックの順番待ち: バックアップ作成中や他の自動
        -- 処理が実行中なら20秒ごとに再確認し、上限30分を
        -- 超えたらその起動では見送る。
        acquire_serial_slot(deadline, function()
            if self._running or date_fix_running then
                UIManager:scheduleIn(60, function()
                    check(deadline)
                end)
                return false
            end
            local mode = self:dateCheckMode()
            if mode == "off" then return false end
            local roots = self:dateFixRoots()
            if #roots == 0 then return false end
            local last_full = G_reader_settings:readSetting(
                "fixepubdates_last_full_progress_check")
            local changed_only = true
            if type(last_full) ~= "number" then
                G_reader_settings:saveSetting(
                    "fixepubdates_last_full_progress_check",
                    os.time())
            elseif os.time() - last_full >= 7 * 86400 then
                changed_only = false
            end
            local started = self:runDateFix(true, roots, {
                startup = true,
                quiet_scan = true,
                serial_lock = true,
                auto_fix = mode == "auto",
                do_dates = true,
                do_progress = true,
                progress_light = true,
                progress_changed_only = changed_only,
            })
            return started ~= false
        end, function()
            logger.warn("FixEpubDates: startup check gave up"
                .. " waiting for serial lock")
        end)
    end
    UIManager:scheduleIn(90, check)
end


return FixEpubDates
