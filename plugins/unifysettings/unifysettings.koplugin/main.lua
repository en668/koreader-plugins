--[[--
書籍設定を既定に一括で揃えるプラグイン

開いたことのある全書籍について、KOReader標準の
「書籍設定を既定にリセット」
（apps/filemanager/filemanagerutil の resetDocumentSettings）を
一括で適用する。

この標準リセットは、書籍ごとの設定ファイル（.sdr/metadata.*.lua）から
表示・書籍設定を取り除き、読書位置・ハイライト・栞など
保持対象だけを残して書き戻す。次にその本を開いたとき、
既定値（settings.reader.lua の copt_/kopt_ 系など）が適用される。

対象書籍の探し方:
  1. 履歴（readhistory）
  2. docsettings / hashdocsettings フォルダ内の metadata.*.lua
  3. ホームフォルダ配下の *.sdr フォルダ内の metadata.*.lua
  4. 現在開いている書籍
重複は除き、実在して設定ファイルのある書籍だけを対象にする。

@module koplugin.UnifySettings
--]]--

local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local UnifySettings = WidgetContainer:extend{
    name = "unifysettings",
    is_doc_only = false, -- ファイルブラウザでも読書中でも使える
}

-- メニュー順序テーブルに自分のキーを入れておく（表示位置の安定のため）。
-- 失敗しても sorting_hint で表示されるので、エラーは無視する。
do
    local function insert_into_tools(order)
        if type(order) ~= "table" or type(order.tools) ~= "table" then
            return
        end
        for _, key in ipairs(order.tools) do
            if key == "unify_settings" then return end
        end
        table.insert(order.tools, "unify_settings")
    end
    local ok_reader, reader_order = pcall(require, "ui/elements/reader_menu_order")
    if ok_reader then insert_into_tools(reader_order) end
    local ok_fm, fm_order = pcall(require, "ui/elements/filemanager_menu_order")
    if ok_fm then insert_into_tools(fm_order) end
end

function UnifySettings:init()
    self.ui.menu:registerToMainMenu(self)
end

function UnifySettings:addToMainMenu(menu_items)
    menu_items.unify_settings = {
        text = "書籍設定を既定に一括で揃える",
        sorting_hint = "tools",
        callback = function()
            self:onUnifySettings()
        end,
    }
end

local function has_mode(path, mode)
    return path ~= nil and lfs.attributes(path, "mode") == mode
end

local function canonical(path)
    if not path then return nil end
    return (ffiutil.realpath and ffiutil.realpath(path)) or path
end

-- metadata.*.lua から doc_path を読む（読めなければ nil）
local function doc_path_from_sidecar(sidecar_file)
    local ok, settings = pcall(DocSettings.openSettingsFile, sidecar_file)
    local doc_path = ok and settings and settings.data
        and settings.data.doc_path
    return type(doc_path) == "string" and doc_path or nil
end

local function is_metadata_file(name)
    -- metadata.epub.lua / metadata.pdf.lua など。.old や custom_metadata.lua は除く
    return name:match("^metadata%..+%.lua$") ~= nil
end

-- フォルダを再帰的に走査して、見つけた書籍パスを add() に渡す。
-- only_sdr_dirs が true のときは *.sdr フォルダの中だけを見る
-- （書籍フォルダ方式のサイドカー探索用）。
local MAX_ENTRIES = 30000
local MAX_DEPTH = 10

-- フォルダの中身を1件ずつ fn に渡す。fn が false を返したら打ち切る。
-- 読めないフォルダは静かに飛ばす。
local function each_entry(dir, fn)
    local ok, iter, dir_obj = pcall(lfs.dir, dir)
    if not ok then return end
    for entry in iter, dir_obj do
        if fn(entry) == false then return false end
    end
end

local function scan_dir(root, only_sdr_dirs, add, state)
    if not has_mode(root, "directory") then return end
    local function add_sidecar(sidecar_file)
        local doc_path = doc_path_from_sidecar(sidecar_file)
        if doc_path then add(doc_path) end
    end
    local stack = { { path = root, depth = 0 } }
    while #stack > 0 do
        local item = table.remove(stack)
        if each_entry(item.path, function(entry)
            if entry == "." or entry == ".." then return end
            state.count = state.count + 1
            if state.count > MAX_ENTRIES then
                state.truncated = true
                return false
            end
            local full = item.path .. "/" .. entry
            local mode = lfs.attributes(full, "mode")
            if mode == "directory" then
                if entry:match("%.sdr$") then
                    -- サイドカーフォルダの中の metadata.*.lua を読む
                    each_entry(full, function(name)
                        if is_metadata_file(name) then
                            add_sidecar(full .. "/" .. name)
                        end
                    end)
                elseif item.depth < MAX_DEPTH and entry:sub(1, 1) ~= "." then
                    table.insert(stack,
                        { path = full, depth = item.depth + 1 })
                end
            elseif mode == "file" and not only_sdr_dirs
                    and is_metadata_file(entry) then
                add_sidecar(full)
            end
        end) == false then
            return -- 走査上限に達した
        end
    end
end

-- 対象書籍を集める。
-- 戻り値: targets（実在し設定ファイルのある書籍パス一覧）,
--         missing（ファイルが見つからなかった件数）,
--         no_sidecar（設定ファイルが無かった件数）, truncated（走査打ち切り）
function UnifySettings:collectTargets()
    local seen = {}
    local candidates = {}
    local state = { count = 0, truncated = false }

    local function add(path)
        if type(path) ~= "string" or path == "" then return end
        local key = canonical(path)
        if not seen[key] then
            seen[key] = true
            table.insert(candidates, path)
        end
    end

    -- 1. 履歴
    local ok_hist, ReadHistory = pcall(require, "readhistory")
    if ok_hist and ReadHistory and type(ReadHistory.hist) == "table" then
        for _, item in ipairs(ReadHistory.hist) do
            if type(item) == "table" then add(item.file) end
        end
    end

    -- 2. docsettings / hashdocsettings（中央保存方式）
    scan_dir(DataStorage:getDocSettingsDir(), false, add, state)
    scan_dir(DataStorage:getDocSettingsHashDir(), false, add, state)

    -- 3. ホームフォルダ配下の *.sdr（書籍フォルダ方式）
    local home_dir = G_reader_settings:readSetting("home_dir")
    if home_dir and has_mode(home_dir, "directory") then
        scan_dir(home_dir, true, add, state)
    end

    -- 4. 現在開いている書籍 (add 側で型チェックする)
    add(self.ui.document and self.ui.document.file)

    local targets, missing, no_sidecar = {}, 0, 0
    for _, path in ipairs(candidates) do
        if not has_mode(path, "file") then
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

-- 代替処理で残すキー (読書位置・注釈・メタデータ)
local KEEP_KEYS = {
    "doc_path", "annotations", "bookmarks",
    "last_xpointer", "last_page", "percent_finished",
    "summary", "doc_props", "partial_md5_checksum",
    "handmade_toc", "stats",
}
-- 標準リセット関数の判定結果 (nil = 未判定、false = 代替処理を使う)
local reset_impl

-- 1冊に標準リセットを適用する。成功したら true。
local function reset_one(file)
    if reset_impl == nil then
        local ok, util = pcall(require,
            "apps/filemanager/filemanagerutil")
        reset_impl = ok
            and type(util.resetDocumentSettings) == "function"
            and util.resetDocumentSettings or false
    end
    if reset_impl then
        -- KOReader標準の「書籍設定を既定にリセット」と同じ処理
        reset_impl(file)
        return true
    end
    -- 古いKOReader向けの代替処理:
    -- 読書位置・注釈・メタデータだけを残して書き戻す。
    local doc_settings = DocSettings:open(file)
    local kept = {}
    for _, key in ipairs(KEEP_KEYS) do
        if doc_settings.data[key] ~= nil then
            kept[key] = doc_settings.data[key]
        end
    end
    kept.doc_path = file
    doc_settings:flush(kept)
    return true
end

function UnifySettings:showInfo(text)
    UIManager:show(InfoMessage:new{ text = text })
end

function UnifySettings:onUnifySettings()
    local targets, missing, no_sidecar, truncated = self:collectTargets()
    local current_file = self.ui.document and self.ui.document.file
    local current_key = current_file and canonical(current_file)

    local others = {}
    local current_in_targets = false
    for _, path in ipairs(targets) do
        if current_key and canonical(path) == current_key then
            current_in_targets = true
        else
            table.insert(others, path)
        end
    end

    if #targets == 0 then
        self:showInfo("対象の書籍が見つかりませんでした。\n"
            .. "（開いたことのある書籍の設定ファイルが見つかりません）")
        return
    end

    local lines = {
        string.format("開いたことのある書籍 %d 冊の書籍設定を、既定値に揃えます。", #targets),
        "",
        "余白・文字の大きさ・フォント・行間・二段組・スタイル調整など、",
        "書籍ごとの表示設定はすべて既定値に戻ります。",
        "読書位置・ハイライト・栞・メモは保持されます。",
        "",
        "バックアップは作りません。元には戻せません。",
    }
    local function note(cond, text)
        if cond then table.insert(lines, text) end
    end
    note(current_in_targets, "")
    note(current_in_targets, "今開いている本も対象です。実行後に開き直します。")
    note(missing > 0, string.format(
        "（ファイルが見つからない %d 冊は除きます）", missing))
    note(no_sidecar > 0, string.format(
        "（設定ファイルの無い %d 冊は除きます）", no_sidecar))
    note(truncated,
        "（フォルダ走査が上限に達したため、一部が対象外の可能性があります）")

    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = "揃える",
        cancel_text = "やめる",
        ok_callback = function()
            self:runUnify(others, current_in_targets and current_file or nil)
        end,
    })
end

function UnifySettings:runUnify(others, current_file)
    local success, failed = 0, {}
    for _, path in ipairs(others) do
        local ok, err = pcall(reset_one, path)
        if ok then
            success = success + 1
        else
            logger.warn("UnifySettings: failed for", path, err)
            table.insert(failed, path)
        end
    end

    local lines = {
        string.format("書籍設定を既定に揃えました: %d 冊", success),
    }
    if #failed > 0 then
        table.insert(lines, string.format("失敗: %d 冊", #failed))
        for i = 1, math.min(#failed, 5) do
            table.insert(lines, "・" .. (failed[i]:match("([^/]+)$") or failed[i]))
        end
        if #failed > 5 then
            table.insert(lines, string.format("ほか %d 冊", #failed - 5))
        end
    end

    if not current_file then
        self:showInfo(table.concat(lines, "\n"))
        return
    end

    -- 現在開いている本は、標準リセットと同じ手順で
    -- 閉じる → リセット → 開き直す。
    table.insert(lines, "")
    table.insert(lines, "今開いている本も揃えて開き直しますか？")
    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = "開き直す",
        cancel_text = "そのまま",
        ok_callback = function()
            if self.ui.menu and self.ui.menu.onTapCloseMenu then
                pcall(function() self.ui.menu:onTapCloseMenu() end)
            end
            local file = current_file
            self.ui:onClose()
            local ok, err = pcall(reset_one, file)
            if not ok then
                logger.warn("UnifySettings: failed for current file", file, err)
            end
            require("apps/reader/readerui"):showReader(file)
        end,
    })
end

return UnifySettings
