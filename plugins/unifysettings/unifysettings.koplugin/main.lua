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

-- metadata.*.lua から doc_path を読む（読めなければ nil）
local function doc_path_from_sidecar(sidecar_file)
    local ok, settings = pcall(DocSettings.openSettingsFile, sidecar_file)
    if ok and settings and settings.data and type(settings.data.doc_path) == "string" then
        return settings.data.doc_path
    end
    return nil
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
                            -- サイドカーフォルダの中の metadata.*.lua を読む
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
    if home_dir and is_dir(home_dir) then
        scan_dir(home_dir, true, add, state)
    end

    -- 4. 現在開いている書籍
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

-- 1冊に標準リセットを適用する。成功したら true。
local function reset_one(file)
    local ok_util, filemanagerutil = pcall(require, "apps/filemanager/filemanagerutil")
    if ok_util and type(filemanagerutil.resetDocumentSettings) == "function" then
        -- KOReader標準の「書籍設定を既定にリセット」と同じ処理
        filemanagerutil.resetDocumentSettings(file)
        return true
    end
    -- 古いKOReader向けの代替処理:
    -- 読書位置・注釈・メタデータだけを残して書き戻す。
    local keep_keys = {
        "doc_path", "annotations", "bookmarks",
        "last_xpointer", "last_page", "percent_finished",
        "summary", "doc_props", "partial_md5_checksum",
        "handmade_toc", "stats",
    }
    local doc_settings = DocSettings:open(file)
    local kept = {}
    for _, key in ipairs(keep_keys) do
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
    if current_in_targets then
        table.insert(lines, "")
        table.insert(lines, "今開いている本も対象です。実行後に開き直します。")
    end
    if missing > 0 then
        table.insert(lines, string.format("（ファイルが見つからない %d 冊は除きます）", missing))
    end
    if no_sidecar > 0 then
        table.insert(lines, string.format("（設定ファイルの無い %d 冊は除きます）", no_sidecar))
    end
    if truncated then
        table.insert(lines, "（フォルダ走査が上限に達したため、一部が対象外の可能性があります）")
    end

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
