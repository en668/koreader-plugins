--[[--
著者・題名で本を探す単体プラグイン

KOReader標準のファイル検索はファイル名検索が中心で、メタデータ検索を
有効にしても「著者ごとの一覧」は無い (Calibre連携を使えば著者一覧は
あるが、Calibreのメタデータが前提)。本プラグインはホームフォルダ
(と追加したフォルダ) 配下の書籍を走査して索引を作り、
  - 著者一覧 (冊数付き) → その著者の本一覧
  - 題名検索 / 著者名検索 (部分一致)
から本を開けるようにする。

メタデータ (題名・著者) の取得順:
  1. CoverBrowser のキャッシュ (ui.coverbrowser:getBookInfo)
  2. 書籍設定の doc_props (ui.bookinfo:getDocProps、開かない)
  3. それでも無ければ本をメタデータだけ開いて取得
     (ui.bookinfo:getDocProps の通常経路)
  4. 取れなければファイル名 (拡張子なし) を題名として使う
索引は settings/booksearch_index.lua に保存し、パス・サイズ・更新日時が
変わっていない本は再取得しない。手動で再スキャンもできる。

検索の正規化: 大文字小文字、全角英数→半角、カタカナ→ひらがな、
空白除去。これで「カタカナで打ってもひらがな題名に当たる」等ができる。

著書一覧の並び順には「読書履歴順」もある。最後に読んだ日は
EPUBの異常な日時を修正プラグインが記録する共有記録
(settings/fixepubdates_lastread.lua、読み取り専用) と読書履歴の
新しい方を使い、どちらも無い本は後ろへ名前順で並ぶ。共有記録が
無い・壊れている・相手プラグイン未導入でもエラーにはならず、
読書履歴だけで (それも無ければ名前順で) 並ぶ。

他のプラグインへの依存はない (CoverBrowserがあればキャッシュを
借りるだけ)。

@module koplugin.BookSearch
--]]--

-- 読み込み時のrequireが1つでも失敗すると、PluginLoaderはこの
-- プラグインを有効一覧にも無効一覧にも入れず、プラグイン管理からも
-- 消えてしまう。そのため読み込み時はすべてpcallで守り、失敗した
-- モジュールはダミーに差し替えて、少なくともプラグインとして
-- 表示・登録される状態を保証する (機能はその分だけ使えなくなる)。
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
-- essential=true のモジュールは、このプラグインの動作に必須。
-- 読めなかった場合はダミーのまま処理を進めず、メニューから
-- 使おうとした時点で「どのモジュールが読めないか」を明示して止める
-- (ダミーで進むと後段で分かりにくいエラーになるため)。
-- 読み込み自体は落とさないので、プラグイン管理には表示される。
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
local LuaSettings = safe_require("luasettings", true)
local Menu = safe_require("ui/widget/menu", true)
-- device は frontend/device.lua なので require("device")。
-- "ui/device" というモジュールは存在しない (v1.2.0までの誤りで、
-- 著者一覧が表示できない原因になっていた)。
local Device = safe_require("device", true)
local Screen = (type(Device) == "table" and type(Device.screen) == "table")
    and Device.screen or stub_module()
local ok_buttondialog, ButtonDialog = pcall(require, "ui/widget/buttondialog")
if not ok_buttondialog then ButtonDialog = nil end
local ok_progressbar, ProgressbarDialog = pcall(require, "ui/widget/progressbardialog")
if not ok_progressbar then ProgressbarDialog = nil end
local UIManager = safe_require("ui/uimanager", true)
local WidgetContainer = safe_require("ui/widget/container/widgetcontainer", true)
local ffiutil = safe_require("ffi/util", true)
local lfs = safe_require("libs/libkoreader-lfs", true)
-- 進捗表示用。読めなくても検索自体は使えるので必須にはしない
-- (その場合、進捗は「-」表示になる)。
local DocSettings = safe_require("docsettings")
-- 時間スライスの計測用。無くても os.clock で代替できるので必須にしない。
local ok_socket, socket = pcall(require, "socket")
local socket_gettime = ok_socket and type(socket) == "table"
    and type(socket.gettime) == "function" and socket.gettime or nil
if #load_errors > 0 then
    logger.warn("BookSearch: modules failed to load:",
        table.concat(load_errors, ", "))
end

local BookSearch = WidgetContainer:extend{
    name = "booksearch",
    is_doc_only = false,
}

-- ファイルブラウザ長押しの「同作者の著書一覧」は、本体側の
-- Android描画スレッドのクラッシュ（プラグイン全部OFFでも再発）が
-- 修正されるまで無効化する (v1.22.0)。処理本体は残してあるので、
-- 本体の修正アップデートが来たら true に戻すだけで復活できる。
-- ツール経由の著者一覧→著書一覧は従来どおり使える。
local ENABLE_SAME_AUTHOR_LONG_PRESS = false

-- 画面表示は、必要に応じて次の描画タイミングへ遅らせる。
-- 一覧内部の遷移 (著者一覧→著書一覧、戻る) は、物理Menuを
-- 1枚だけ使い、論理的な一覧スタックの中身を switchItemTable で
-- 差し替える。公式Menu:onMenuSelect は項目コールバックの直後に
-- close_callback も呼ぶため、close_callback を設定すると遅延表示の
-- 前に一覧が閉じてしまう (v1.18.0で著書一覧が出なかった原因)。
-- そのため close_callback は設定せず、×・戻るキー・スワイプで
-- 呼ばれる onCloseAllMenus とフッターの onReturn だけを差し替える。
-- 書籍から著書一覧を開く場合は、その作者だけを表示した
-- 著者一覧をまず表示し、作者をタップして著書一覧へ進む。
-- 本体の「起動時の画面」(start_with) に追加する選択肢の値。
-- 本体は未知の値だとファイルブラウザで起動するため、プラグインが
-- 無効化されても起動できなくなることはない。
local START_WITH_AUTHORS = "booksearch_authors"
-- 起動画面としての著者一覧は1回の起動で1度だけ表示する
-- (本を閉じてファイルブラウザへ戻るたびに出さない)。
local startup_authors_done = false
-- 読書中かどうか (モジュール共有)。ファイルブラウザ側と読書画面側で
-- 別インスタンスになるため、インスタンス変数ではなくここに置く。
-- 自動表示 (起動時の著者一覧の遅延表示) が読書中に割り込まないよう、
-- 表示直前にこれを見て保留する。更新は init (ファイルブラウザなら
-- 読書中でない、それ以外は読書中)、onReaderReady (読書中)、
-- onCloseDocument (読書中でない)。
local is_reading = false

-- 壁時計 (秒)。socket が無い環境では os.clock で代替する。
local function now_seconds()
    if socket_gettime then return socket_gettime() end
    return os.clock()
end

-- 次の描画タイミングへ遅らせる。予約に失敗しても、その場で
-- 同期実行はしない (重い処理や画面遷移がタップ処理の中で
-- 走って固まる・壊れる経路を作らないため)。失敗はログに残し、
-- 戻り値 false で呼び出し側にも知らせる。
local function defer(fn)
    if UIManager.nextTick then
        local ok, err = pcall(UIManager.nextTick, UIManager, fn)
        if ok then return true end
        logger.warn("BookSearch: nextTick failed", err)
    else
        logger.warn("BookSearch: nextTick unavailable")
    end
    return false
end

-- Androidの描画スレッド (hwuiTask) が、ダイアログを閉じた直後の
-- 全画面Menu生成・表示と重なって落ちることがあるため、画面の
-- 破棄と生成が重なる遷移では少し間を空ける。scheduleIn が
-- 無い環境では次の描画タイミングへ回す。
local function defer_after(seconds, fn)
    if UIManager.scheduleIn then
        local ok, err = pcall(UIManager.scheduleIn, UIManager, seconds, fn)
        if ok then return true end
        logger.warn("BookSearch: scheduleIn failed", err)
    end
    -- scheduleIn が使えない場合は次の描画タイミングへ回す。
    -- それも失敗したら同期実行せず、ログだけ残す。
    return defer(fn)
end

-- 自動表示用: 読書中なら表示を保留し、数秒ごとに読書中でないか
-- 再確認してから表示する (本を閉じた後に表示される)。読書を
-- 中断しないための保留で、手動操作への応答には使わない。
-- (読書中判定は init / onReaderReady / onCloseDocument で更新する)
-- scheduleIn が無い環境では次の描画タイミングで回し続けて
-- 空転するため、その場合は表示を諦めてログだけ残す。
local function show_when_not_reading(fn)
    if not is_reading then
        fn()
        return
    end
    if not UIManager.scheduleIn then
        logger.warn("BookSearch: deferred display dropped"
            .. " (scheduleIn unavailable while reading)")
        return
    end
    if not defer_after(3, function()
            show_when_not_reading(fn)
        end) then
        logger.warn("BookSearch: deferred display could not"
            .. " be rescheduled")
    end
end

-- 入口は上部メニューの🔎 (検索) タブの一番上に置く。
-- KOReader公式のメニュー順序テーブルでは、ファイルブラウザ
-- (ui/elements/filemanager_menu_order) と読書画面
-- (ui/elements/reader_menu_order) のどちらにも "search" という
-- キーのタブがある。
-- あわせて、≡ (ハンバーガー) タブにも著者一覧への直接入口を置く。
-- ≡タブのキーはどちらも "main" で、その先頭付近には
-- ファイルブラウザでは "history" → "open_last_document"
-- (最後に開いた書籍を開き直す)、読書画面では "history" →
-- "open_previous_document" (前の書籍を開く) がある。
-- 著者一覧はその直下に入れる。
--
-- 注意: プラグイン読み込み時に一度だけ既定の順序テーブルへ
-- 差し込むだけでは表示されないことがある。MenuSorter:mergeAndSort は
-- ユーザー設定 (settings/reader_menu_order.lua /
-- settings/filemanager_menu_order.lua) があれば、そのリストで
-- 既定のリストを丸ごと置き換えるため、既定側への差し込みが
-- 消えてしまう。また順序テーブルが作り直されても同じことが起きる。
-- そのため、メニューが構築されるたび (MenuSorter:sort の直前) に、
-- 実際に使われる order テーブルの search リスト先頭と、
-- main リストの該当項目直下へ自項目キーを入れ直す。
-- sorting_hint も併せて指定する。
-- 万一🔎タブに出ない環境でも使えるよう、ツール → その他のツール
-- にも同じ入口を置く (book_search_tools)。
local MENU_KEY = "book_search"
local AUTHORS_MENU_KEY = "book_search_authors"
local TOOLS_MENU_KEY = "book_search_tools"
-- ≡タブで著者一覧の直上に来る項目。ファイルブラウザと読書画面で
-- キーが違うため両方を候補にし、見つかった方の直下へ入れる。
local MAIN_ANCHOR_KEYS = { "open_last_document", "open_previous_document" }

local function remove_from_list(list, key)
    for i = #list, 1, -1 do
        if list[i] == key then
            table.remove(list, i)
        end
    end
end

-- 指定タブ以外のリストに残っていたら取り除く (二重表示・迷子防止)。
-- "KOMenu:menu_buttons" はタブ自体の並びなので触らない。
local function remove_from_other_tabs(order, keep_tab, key)
    for tab_key, list in pairs(order) do
        if tab_key ~= keep_tab and tab_key ~= "KOMenu:menu_buttons"
                and type(list) == "table" then
            remove_from_list(list, key)
        end
    end
end

local function ensure_search_first(order)
    if type(order) ~= "table" or type(order.search) ~= "table" then
        return false
    end
    remove_from_other_tabs(order, "search", MENU_KEY)
    remove_from_list(order.search, MENU_KEY)
    table.insert(order.search, 1, MENU_KEY)
    return true
end

-- ≡ (main) タブの「最後に開いた書籍を開き直す」
-- (読書画面では「前の書籍を開く」) の直下へ著者一覧を入れる。
-- ユーザー設定でその項目が消えている場合は、履歴の直下、
-- それも無ければ先頭へ入れて、入口自体は残す。
local function ensure_authors_in_main(order)
    if type(order) ~= "table" or type(order.main) ~= "table" then
        return false
    end
    remove_from_other_tabs(order, "main", AUTHORS_MENU_KEY)
    remove_from_list(order.main, AUTHORS_MENU_KEY)
    local insert_at
    for _, anchor in ipairs(MAIN_ANCHOR_KEYS) do
        for i, key in ipairs(order.main) do
            if key == anchor then
                insert_at = i + 1
                break
            end
        end
        if insert_at then break end
    end
    if not insert_at then
        for i, key in ipairs(order.main) do
            if key == "history" then
                insert_at = i + 1
                break
            end
        end
    end
    table.insert(order.main, insert_at or 1, AUTHORS_MENU_KEY)
    return true
end

local function ensure_menu_order(order)
    if type(order) ~= "table" then return false end
    local ok_search = ensure_search_first(order)
    local ok_main = ensure_authors_in_main(order)
    return ok_search or ok_main
end

local function ensure_default_orders()
    local ok_r, reader_order = pcall(require, "ui/elements/reader_menu_order")
    if ok_r then ensure_menu_order(reader_order) end
    local ok_f, fm_order = pcall(require, "ui/elements/filemanager_menu_order")
    if ok_f then ensure_menu_order(fm_order) end
end

-- MenuSorter:sort を一度だけ包み、構築直前に必ず入れ直す。
-- ユーザー設定で search / main リストが置き換えられていても、ここで
-- 実際に使われる order を直せる。mergeAndSort は内部で sort を
-- 呼ぶため、この1か所で両経路をまかなえる。
local function hook_menu_sorter()
    local ok, MenuSorter = pcall(require, "ui/menusorter")
    if not ok or type(MenuSorter) ~= "table"
            or type(MenuSorter.sort) ~= "function" then
        return false
    end
    if MenuSorter._booksearch_hooked then return true end
    local original_sort = MenuSorter.sort
    MenuSorter.sort = function(sorter, item_table, order, ...)
        if type(item_table) == "table"
                and (item_table[MENU_KEY] or item_table[AUTHORS_MENU_KEY]) then
            local ok_ensure, err = pcall(ensure_menu_order, order)
            if not ok_ensure then
                logger.warn("BookSearch: menu order fix failed", err)
            end
        end
        return original_sort(sorter, item_table, order, ...)
    end
    MenuSorter._booksearch_hooked = true
    return true
end

-- 本体の「起動時の画面」選択 (引き出しアイコンの設定メニュー内、
-- ファイルブラウザ／履歴／お気に入り／フォルダーショートカット／
-- 最後に開いた書籍) に「著者一覧（2冊以上）」を追加する。
-- 公式 FileManagerMenu:getStartWithMenuTable が返すテーブルへ
-- 項目を足し、text_func の表示も差し替える。選択時は本体と
-- 同じく G_reader_settings の start_with へ値を保存するだけ。
local function hook_start_with_menu()
    local ok, FileManagerMenu = pcall(require,
        "apps/filemanager/filemanagermenu")
    if not ok or type(FileManagerMenu) ~= "table"
            or type(FileManagerMenu.getStartWithMenuTable) ~= "function" then
        return false
    end
    if FileManagerMenu._booksearch_start_with_hooked then return true end
    local original = FileManagerMenu.getStartWithMenuTable
    FileManagerMenu.getStartWithMenuTable = function(menu_self, ...)
        local item = original(menu_self, ...)
        if type(item) ~= "table"
                or type(item.sub_item_table) ~= "table" then
            return item
        end
        for _, sub in ipairs(item.sub_item_table) do
            if sub._booksearch_start_with_authors then return item end
        end
        table.insert(item.sub_item_table, {
            text = "著者一覧（2冊以上）",
            _booksearch_start_with_authors = true,
            checked_func = function()
                return G_reader_settings:readSetting("start_with")
                    == START_WITH_AUTHORS
            end,
            callback = function()
                G_reader_settings:saveSetting("start_with",
                    START_WITH_AUTHORS)
            end,
            radio = true,
        })
        local original_text_func = item.text_func
        item.text_func = function(...)
            if G_reader_settings:readSetting("start_with")
                    == START_WITH_AUTHORS then
                return "起動時の画面: 著者一覧（2冊以上）"
            end
            if type(original_text_func) == "function" then
                return original_text_func(...)
            end
            return "起動時の画面"
        end
        return item
    end
    FileManagerMenu._booksearch_start_with_hooked = true
    return true
end

pcall(ensure_default_orders)
pcall(hook_menu_sorter)
pcall(hook_start_with_menu)

-- safe_call の実体は後方で定義する。init 内の長押しコールバックが
-- 参照するため、ここで前方宣言しておく (無いと未定義グローバルになる)。
local safe_call

function BookSearch:init()
    -- 読書中フラグの更新。プラグインの init が呼ばれる画面は
    -- ファイルブラウザ (addFileDialogButtons がある) と読書画面
    -- だけなので、後者では ui.document がまだ無くても読書中とする
    -- (本を開く途中の遅延表示の割り込みも防ぐ)。
    if self.ui
            and type(self.ui.addFileDialogButtons) == "function" then
        is_reading = false
    elseif self.ui then
        is_reading = true
    end
    pcall(function() self:installEndOfBookDialogPatch() end)
    pcall(ensure_default_orders)
    pcall(hook_menu_sorter)
    pcall(hook_start_with_menu)
    -- ファイルブラウザで本を長押ししたときのメニューに
    -- 「同作者の著書一覧」を追加する (v1.14.0)。
    -- 公式API FileManager:addFileDialogButtons(row_id, row_func) を使う。
    -- row_func(file, is_file, book_props) がボタン行を返すと、
    -- ファイルブラウザ・履歴・コレクション・ファイル検索の
    -- 長押しダイアログ末尾へ追加される (公式filemanager.lua)。
    -- 読書画面 (ReaderUI) にはこのAPIが無いので何もしない。
    if ENABLE_SAME_AUTHOR_LONG_PRESS and self.ui
            and type(self.ui.addFileDialogButtons) == "function" then
        local ok, err = pcall(function()
            -- 同じrow_idは再登録できないため、先に外して
            -- 最新のインスタンスを捕捉したrow_funcへ差し替える。
            if type(self.ui.removeFileDialogButtons) == "function" then
                pcall(self.ui.removeFileDialogButtons, self.ui,
                    "booksearch_same_author")
            end
            self.ui:addFileDialogButtons("booksearch_same_author",
                function(file, is_file, book_props)
                    if not is_file or type(file) ~= "string" then
                        return nil
                    end
                    local ok_book, is_book = pcall(function()
                        return self:isBookFile(file)
                    end)
                    if not ok_book or not is_book then return nil end
                    return {
                        {
                            text = "同作者の著書一覧",
                            callback = function()
                                self:closeFileDialog()
                                -- 長押しダイアログの破棄・再描画が
                                -- 終わってから全画面一覧を表示する。
                                defer_after(0.35, function()
                                    safe_call(function()
                                        self:showSameAuthorBooks(file,
                                            book_props)
                                    end, "同作者の著書一覧の表示")
                                end)
                            end,
                        },
                    }
                end)
        end)
        if not ok then
            logger.warn("BookSearch: addFileDialogButtons failed", err)
        end
    elseif self.ui
            and type(self.ui.removeFileDialogButtons) == "function" then
        -- 無効化中は、旧版が登録した長押し項目が残らないよう外す。
        pcall(self.ui.removeFileDialogButtons, self.ui,
            "booksearch_same_author")
    end
    if self.ui and self.ui.menu
            and type(self.ui.menu.registerToMainMenu) == "function" then
        local ok, err = pcall(self.ui.menu.registerToMainMenu,
            self.ui.menu, self)
        if not ok then
            logger.warn("BookSearch: registerToMainMenu failed", err)
        end
    end
    -- 本体の「起動時の画面」で著者一覧（2冊以上）が選ばれている
    -- 場合だけ、起動画面として表示する。ファイルブラウザ側の
    -- init でのみ判定する (読書画面では出さない)。本体は未知の
    -- start_with 値ではファイルブラウザで起動するので、その上に
    -- 一覧を出し、閉じればファイルブラウザに戻る。
    local ok_startup, err_startup = pcall(function()
        self:showStartupAuthorsIfSelected()
    end)
    if not ok_startup then
        logger.warn("BookSearch: showStartupAuthorsIfSelected failed",
            err_startup)
    end
end

function BookSearch:addToMainMenu(menu_items)
    if type(menu_items) ~= "table" then return end
    pcall(ensure_default_orders)
    pcall(hook_menu_sorter)
    -- 索引を使う項目は、表示を次の描画タイミングへ遅らせてから開く。
    local function item(text, callback)
        return {
            text = text,
            callback = function() defer(callback) end,
        }
    end
    local function index_item(text, callback)
        return item(text, function() self:withIndex(callback) end)
    end
    local open_next_items = {}
    for _, mode in ipairs({ "off", "confirm", "auto" }) do
        local labels = { off = "オフ", confirm = "確認して開く",
            auto = "自動で開く" }
        open_next_items[#open_next_items + 1] = {
            text = labels[mode],
            checked_func = function()
                return self:openNextMode() == mode
            end,
            callback = function() self:setOpenNextMode(mode) end,
        }
    end
    local sub_item_table = {
        index_item("著者一覧", function() self:showAuthors() end),
        index_item("題名で検索",
            function() self:promptSearch("title") end),
        index_item("著者名で検索",
            function() self:promptSearch("authors") end),
        index_item("題名・著者・ファイル名で検索",
            function() self:promptSearch("all") end),
        {
            text_func = function()
                local labels = { off = "オフ", confirm = "確認して開く",
                    auto = "自動で開く" }
                return "読了後に次の作品（自由順のみ）: "
                    .. (labels[self:openNextMode()] or "オフ")
            end,
            sub_item_table = open_next_items,
        },
        item("索引を再スキャン", function() self:confirmScan() end),
        item("索引を削除して作り直す",
            function() self:confirmRebuildIndex() end),
        item("対象フォルダを表示", function() self:showRoots() end),
        item("対象フォルダを追加",
            function() self:addCustomRoot() end),
        item("追加した対象フォルダを解除",
            function() self:clearCustomRoots() end),
    }
    menu_items[MENU_KEY] = {
        text = "著者・題名で本を探す",
        sorting_hint = "search",
        sub_item_table = sub_item_table,
    }
    -- ≡タブの入口: 検索メニューを経由せず著者一覧を直接開く。
    -- 位置は ensure_authors_in_main が「最後に開いた書籍を開き直す」
    -- (読書画面では「前の書籍を開く」) の直下へ合わせる。
    menu_items[AUTHORS_MENU_KEY] = {
        text = "著者一覧",
        sorting_hint = "main",
        callback = function()
            defer(function()
                self:withIndex(function() self:showAuthors() end)
            end)
        end,
    }
    -- 予備の入口: 🔎タブに出ない環境でもツール側から使えるように。
    menu_items[TOOLS_MENU_KEY] = {
        text = "著者・題名で本を探す",
        sorting_hint = "more_tools",
        sub_item_table = sub_item_table,
    }
end

local function showInfo(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

-- 必須モジュールが読めていない場合は、ダミーのまま進めず明示して止める
local function essential_ok()
    if #essential_errors == 0 then return true end
    pcall(showInfo, "必須モジュールを読み込めなかったため、\n"
        .. "このプラグインは使えません。\n"
        .. "読み込みに失敗したモジュール: "
        .. table.concat(essential_errors, ", ") .. "\n"
        .. "KOReaderのバージョンが古いか、\n"
        .. "プラグインのファイルが壊れている可能性があります。", 10)
    return false
end

local function is_file(path)
    return path and lfs.attributes(path, "mode") == "file"
end

local function is_dir(path)
    return path and lfs.attributes(path, "mode") == "directory"
end

-- realpath は一覧表示・並び順判定のたびに同じパスへ繰り返し
-- 呼ばれるため覚える。上限を超えたら丸ごと捨てる (単純で十分)。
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

-- フォルダパスの末尾スラッシュを落とす (ルートは "/" のまま)。
local function normalize_dir(dir)
    dir = dir:gsub("/+$", "")
    if dir == "" then dir = "/" end
    return dir
end

local function filename_of(path)
    return (path or ""):match("([^/]+)$") or path or ""
end

local function stem_of(path)
    local name = filename_of(path)
    return name:match("^(.*)%.[^%.]+$") or name
end

----------------------------------------------------------------------
-- 文字列の無害化
--
-- 索引やメタデータには、改行・制御文字・不正なUTF-8・極端に長い
-- 題名/著者名が混入しうる。そのままMenuのTextBoxWidgetへ渡すと
-- 描画側 (xtext/FreeType) の負担や不具合の引き金になりうるため、
-- 表示・保存の前に必ずここを通す。
----------------------------------------------------------------------

-- UTF-8を1文字読む。戻り値: コードポイント, バイト数, 正常かどうか
local function decode_utf8(text, i)
    local n = #text
    local b = text:byte(i)
    if b < 0x80 then
        return b, 1, true
    elseif b >= 0xC2 and b <= 0xDF and i + 1 <= n then
        local b2 = text:byte(i + 1)
        if b2 >= 0x80 and b2 <= 0xBF then
            return (b - 0xC0) * 0x40 + (b2 - 0x80), 2, true
        end
    elseif b >= 0xE0 and b <= 0xEF and i + 2 <= n then
        local b2, b3 = text:byte(i + 1), text:byte(i + 2)
        if b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF then
            local cp = (b - 0xE0) * 0x1000 + (b2 - 0x80) * 0x40 + (b3 - 0x80)
            -- 過長表現とサロゲートは不正
            if cp >= 0x800 and not (cp >= 0xD800 and cp <= 0xDFFF) then
                return cp, 3, true
            end
        end
    elseif b >= 0xF0 and b <= 0xF4 and i + 3 <= n then
        local b2, b3, b4 = text:byte(i + 1), text:byte(i + 2), text:byte(i + 3)
        if b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF
                and b4 >= 0x80 and b4 <= 0xBF then
            local cp = (b - 0xF0) * 0x40000 + (b2 - 0x80) * 0x1000
                + (b3 - 0x80) * 0x40 + (b4 - 0x80)
            if cp >= 0x10000 and cp <= 0x10FFFF then
                return cp, 4, true
            end
        end
    end
    return nil, 1, false
end

local function utf8_encode(cp)
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40),
            0x80 + cp % 0x40)
    elseif cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000),
            0x80 + math.floor(cp / 0x40) % 0x40,
            0x80 + cp % 0x40)
    else
        return string.char(0xF0 + math.floor(cp / 0x40000),
            0x80 + math.floor(cp / 0x1000) % 0x40,
            0x80 + math.floor(cp / 0x40) % 0x40,
            0x80 + cp % 0x40)
    end
end

-- 制御文字・双方向制御・不正UTF-8を取り除き、空白を整え、
-- max_chars文字 (コードポイント数) で切り詰める。
-- preserve_newlines=true のときだけ改行を残す (著者名の区切り用)。
local function sanitize_text(text, max_chars, preserve_newlines)
    if type(text) ~= "string" then return "" end
    local out, count = {}, 0
    local i, n = 1, #text
    local pending_space = false
    while i <= n do
        local cp, len, valid = decode_utf8(text, i)
        i = i + len
        if valid then
            if cp == 0x0A and preserve_newlines then
                pending_space = false
                if count > 0 and out[#out] ~= "\n" then
                    out[#out + 1] = "\n"
                    count = count + 1
                end
            elseif cp < 0x20 or cp == 0x7F
                    or (cp >= 0x80 and cp <= 0x9F)
                    or cp == 0xFEFF
                    or (cp >= 0x202A and cp <= 0x202E)
                    or (cp >= 0x2066 and cp <= 0x2069) then
                -- 制御文字は空白扱い (改行・タブ含む)
                pending_space = count > 0
            elseif cp == 0x20 or cp == 0x3000 then
                pending_space = count > 0
            else
                if pending_space then
                    out[#out + 1] = " "
                    count = count + 1
                    pending_space = false
                end
                out[#out + 1] = utf8_encode(cp)
                count = count + 1
            end
            if max_chars and count >= max_chars then break end
        end
        -- 不正なバイトは読み飛ばす
    end
    -- 末尾の改行を取り除く
    while out[#out] == "\n" do out[#out] = nil end
    return table.concat(out)
end

-- 長い文字列を中略して max_chars 文字以内にする (巻数など末尾を残す)
local function truncate_middle(text, max_chars)
    text = sanitize_text(text)
    local chars = {}
    local i, n = 1, #text
    while i <= n do
        local _, len = decode_utf8(text, i)
        chars[#chars + 1] = text:sub(i, i + len - 1)
        i = i + len
    end
    if #chars <= max_chars then return text end
    local head = math.ceil((max_chars - 1) * 2 / 3)
    local tail = max_chars - 1 - head
    local parts = {}
    for j = 1, head do parts[#parts + 1] = chars[j] end
    parts[#parts + 1] = "…"
    for j = #chars - tail + 1, #chars do parts[#parts + 1] = chars[j] end
    return table.concat(parts)
end

-- エラーを握り潰さず、どの段階で何が起きたかを表示する。
-- (以前は「表示中にエラー」だけ出て原因が分からなかった)
safe_call = function(fn, stage)
    local ok, err = pcall(fn)
    if not ok then
        logger.warn("BookSearch: error at", stage, err)
        local lines = {
            "表示中にエラーが発生しました。",
            "段階: " .. (stage or "不明"),
            truncate_middle(tostring(err), 300),
        }
        if #load_errors > 0 then
            lines[#lines + 1] = "読み込みに失敗したモジュール: "
                .. table.concat(load_errors, ", ")
        end
        lines[#lines + 1] = "この画面の内容を教えてもらえると直せます。"
        lines[#lines + 1] = "索引を再スキャンしても直らない場合は、"
            .. "「索引を削除して作り直す」も試してください。"
        pcall(showInfo, table.concat(lines, "\n"), 10)
    end
    return ok
end

----------------------------------------------------------------------
-- 検索用の正規化
--
-- UTF-8 をコードポイント単位で処理し、
--   全角英数記号 (U+FF01-FF5E) → 半角
--   カタカナ (U+30A1-30F6) → ひらがな
--   ASCII 大文字 → 小文字
--   空白 (半角・全角・タブ) → 除去
-- する。長音符や中黒はそのまま残す。
----------------------------------------------------------------------

function BookSearch.normalize(text)
    if type(text) ~= "string" then return "" end
    local out = {}
    local i, n = 1, #text
    while i <= n do
        local cp, len, valid = decode_utf8(text, i)
        i = i + len
        if valid then
            if cp >= 0xFF01 and cp <= 0xFF5E then
                cp = cp - 0xFEE0 -- 全角→半角
            elseif cp >= 0x30A1 and cp <= 0x30F6 then
                cp = cp - 0x60 -- カタカナ→ひらがな
            end
            if cp >= 0x41 and cp <= 0x5A then
                cp = cp + 0x20 -- 大文字→小文字
            end
            if cp > 0x20 and cp ~= 0x7F and cp ~= 0x3000 then
                out[#out + 1] = utf8_encode(cp)
            end
        end
        -- 不正なUTF-8バイトは読み飛ばす
    end
    return table.concat(out)
end

-- 著者文字列を個人名の配列に分ける。
-- CoverBrowser は複数著者を改行区切りで保存する。
local MAX_AUTHORS_PER_BOOK = 20
function BookSearch.splitAuthors(authors)
    local list = {}
    if type(authors) ~= "string" then return list end
    for raw_name in authors:gmatch("[^\n]+") do
        local name = sanitize_text(raw_name, 100)
        if name ~= "" then
            list[#list + 1] = name
            if #list >= MAX_AUTHORS_PER_BOOK then break end
        end
    end
    return list
end

-- 正規化キーを book へ1回だけ付けて保持する。一覧・検索・集計の
-- たびに全書籍を再正規化しないため。索引ファイルへは保存しない
-- (saveIndex が通常項目だけを書き出す)。
local function attach_book_keys(book)
    if type(book) ~= "table" then return book end
    if book._title_key == nil then
        book._title_key = BookSearch.normalize(book.title)
    end
    if book._authors_key == nil then
        book._authors_key = BookSearch.normalize(book.authors)
    end
    if book._filename_key == nil and type(book.path) == "string" then
        book._filename_key = BookSearch.normalize(filename_of(book.path))
    end
    if book._author_names == nil then
        local names = BookSearch.splitAuthors(book.authors)
        local keys = {}
        for i, name in ipairs(names) do
            keys[i] = BookSearch.normalize(name)
        end
        book._author_names = names
        book._author_keys = keys
    end
    return book
end

local function title_key_of(book)
    return book._title_key or BookSearch.normalize(book.title)
end

local function authors_key_of(book)
    return book._authors_key or BookSearch.normalize(book.authors)
end

-- 索引 (books配列) から著者ごとの集計を作る。
-- 戻り値: { {name=, books={...}}, ... } 著者名の正規化順、
-- 著者不明は最後に「(著者不明)」としてまとめる。
-- 異常な項目 (tableでない、pathが無い等) は読み飛ばす。
function BookSearch.groupByAuthor(books)
    local by_key, order = {}, {}
    local unknown = { name = "(著者不明)", books = {},
        _key = BookSearch.normalize("(著者不明)") }
    if type(books) ~= "table" then return order end
    for _, book in ipairs(books) do
        if type(book) == "table" and type(book.path) == "string" then
            attach_book_keys(book)
            local names = book._author_names
            if #names == 0 then
                unknown.books[#unknown.books + 1] = book
            else
                local seen = {}
                for i, name in ipairs(names) do
                    local key = book._author_keys[i]
                    if key ~= "" and not seen[key] then
                        seen[key] = true
                        if not by_key[key] then
                            by_key[key] = { name = name, books = {}, _key = key }
                            order[#order + 1] = by_key[key]
                        end
                        local group = by_key[key]
                        group.books[#group.books + 1] = book
                    end
                end
            end
        end
    end
    table.sort(order, function(a, b) return a._key < b._key end)
    -- group._key は並び替え・著者照合で再利用するので残す
    -- (索引へ保存されるものではない)。
    if #unknown.books > 0 then
        order[#order + 1] = unknown
    end
    return order
end

-- 起動時の著者一覧用に、著書がmin_books冊以上ある著者だけ残す。
-- 「(著者不明)」は著者ではないため、冊数が多くても表示しない。
function BookSearch.filterAuthorGroups(groups, min_books)
    local filtered = {}
    if type(groups) ~= "table" then return filtered end
    local minimum = tonumber(min_books) or 1
    for _, group in ipairs(groups) do
        if type(group) == "table" and group.name ~= "(著者不明)"
                and type(group.books) == "table"
                and #group.books >= minimum then
            filtered[#filtered + 1] = group
        end
    end
    return filtered
end

-- 部分一致検索。field: "title" | "authors" | "all"
function BookSearch.searchBooks(books, query, field)
    local needle = BookSearch.normalize(query)
    local results = {}
    if needle == "" or type(books) ~= "table" then return results end
    for _, book in ipairs(books) do
        if type(book) == "table" and type(book.path) == "string" then
            attach_book_keys(book)
            local hit = false
            if field == "title" or field == "all" then
                hit = book._title_key:find(needle, 1, true) ~= nil
            end
            if not hit and (field == "authors" or field == "all") then
                hit = book._authors_key:find(needle, 1, true) ~= nil
            end
            if not hit and field == "all" then
                hit = book._filename_key:find(needle, 1, true) ~= nil
            end
            if hit then
                results[#results + 1] = {
                    book = book,
                    _title_key = book._title_key,
                    _authors_key = book._authors_key,
                }
            end
        end
    end
    table.sort(results, function(a, b)
        if a._title_key ~= b._title_key then
            return a._title_key < b._title_key
        end
        if a._authors_key ~= b._authors_key then
            return a._authors_key < b._authors_key
        end
        return a.book.path < b.book.path
    end)
    local sorted = {}
    for _, entry in ipairs(results) do sorted[#sorted + 1] = entry.book end
    return sorted
end

----------------------------------------------------------------------
-- 実行中の入力ロックと進捗表示
-- (fixepubdates / readestbulksync と同じ方式)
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

function BookSearch:showInputShield()
    if self._input_shield or not InputShield then return end
    local ok, shield = pcall(function() return InputShield:new{} end)
    if ok and shield then
        self._input_shield = shield
        UIManager:show(shield)
    else
        logger.warn("BookSearch: input shield unavailable", shield)
    end
end

function BookSearch:hideInputShield()
    if self._input_shield then
        local shield = self._input_shield
        self._input_shield = nil
        pcall(function() UIManager:close(shield) end)
    end
end

local ProgressReporter = {}
ProgressReporter.__index = ProgressReporter

function ProgressReporter:new(title, total, unit)
    local self = setmetatable({
        title = title, total = total, unit = unit or "冊",
        done = 0, label = nil, dialog = nil,
        last_shown = 0, last_percent = nil,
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
        -- 総数がまだ分からない走査中は、見つかった冊数を出す
        lines[#lines + 1] = string.format("%d %s見つかりました",
            self.done, self.unit)
    end
    if self.label and self.label ~= "" then
        lines[#lines + 1] = self.label
    end
    lines[#lines + 1] = "終わるまで画面は操作できません。"
    return table.concat(lines, "\n")
end

-- 描画は間引く: %が変わったときか、前回から0.75秒以上
-- 経ったときだけ描き直す (1冊ごとの再描画を避ける)。
function ProgressReporter:render(force)
    local now = now_seconds()
    local percent = self:percent()
    if not force then
        local percent_changed = percent ~= nil
            and percent ~= self.last_percent
        local finished = self.total ~= nil and self.total > 0
            and self.done >= self.total
        if not percent_changed and not finished
                and now - self.last_shown < 0.75 then
            return
        end
    end
    self.last_shown = now
    self.last_percent = percent
    if ProgressbarDialog and self.total and self.total > 0 then
        if not self.dialog then
            local ok, dialog = pcall(function()
                return ProgressbarDialog:new{
                    title = self.title,
                    subtitle = string.format("全 %d %s", self.total, self.unit),
                    progress_max = self.total,
                    refresh_time_seconds = 1,
                    modal = true,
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
        dismissable = false,
        modal = true,
    }
    UIManager:show(self.dialog)
end

function ProgressReporter:update(done, label, force)
    if not force and done == self.done and label == self.label then
        return
    end
    self.done = done
    self.label = label
    self:render(force)
end

function ProgressReporter:_closeDialog()
    if self.dialog then
        if self.is_progressbar and self.dialog.close then
            pcall(function() self.dialog:close() end)
        else
            pcall(function() UIManager:close(self.dialog) end)
        end
        self.dialog = nil
        self.is_progressbar = false
    end
end

-- 走査で総数が分かった時点で、総数入りの表示へ切り替える。
-- ProgressbarDialog は生成時に progress_max が決まるため、
-- ダイアログを作り直す。
function ProgressReporter:setTotal(total, title)
    self.total = total
    if title then self.title = title end
    self.done = 0
    self.label = nil
    self.last_percent = nil
    self:_closeDialog()
    self:render(true)
end

function ProgressReporter:close()
    self:_closeDialog()
end

----------------------------------------------------------------------
-- 対象フォルダ
----------------------------------------------------------------------

function BookSearch:customRoots()
    local roots = G_reader_settings:readSetting("booksearch_roots")
    if type(roots) ~= "table" then return {} end
    local out = {}
    for _, dir in ipairs(roots) do
        if type(dir) == "string" and dir ~= "" then
            table.insert(out, dir)
        end
    end
    return out
end

function BookSearch:roots()
    local roots, seen = {}, {}
    local function add(dir)
        if type(dir) ~= "string" or dir == "" then return end
        dir = normalize_dir(dir)
        local key = canonical(dir)
        if not seen[key] and is_dir(dir) then
            seen[key] = true
            table.insert(roots, dir)
        end
    end
    add(G_reader_settings:readSetting("home_dir"))
    for _, dir in ipairs(self:customRoots()) do add(dir) end
    local current_file = self.ui and self.ui.document
        and self.ui.document.file
    if current_file then add(current_file:match("^(.*)/[^/]+$")) end
    return roots
end

function BookSearch:addCustomRoot()
    if not essential_ok() then return end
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
            dir = normalize_dir(dir)
            local roots = self:customRoots()
            for _, existing in ipairs(roots) do
                if canonical(existing) == canonical(dir) then
                    showInfo("そのフォルダは既に対象に入っています。\n" .. dir, 4)
                    return
                end
            end
            table.insert(roots, dir)
            G_reader_settings:saveSetting("booksearch_roots", roots)
            showInfo("対象フォルダを追加しました。\n" .. dir
                .. "\n索引を再スキャンすると反映されます。", 5)
        end,
    }
    UIManager:show(chooser)
end

function BookSearch:clearCustomRoots()
    if not essential_ok() then return end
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
            G_reader_settings:saveSetting("booksearch_roots", {})
            showInfo("追加した対象フォルダを解除しました。\n"
                .. "索引を再スキャンすると反映されます。", 4)
        end,
    })
end

function BookSearch:showRoots()
    if not essential_ok() then return end
    local roots = self:roots()
    if #roots == 0 then
        showInfo("対象フォルダが決まっていません。\n"
            .. "ホームフォルダを設定するか、\n"
            .. "「対象フォルダを追加」で指定してください。", 6)
        return
    end
    local lines = { "対象フォルダ:" }
    for _, dir in ipairs(roots) do
        table.insert(lines, "・" .. dir)
    end
    local index = self:loadIndex()
    if index then
        table.insert(lines, "")
        table.insert(lines, string.format("索引: %d 冊", #index.books))
        if index.scanned_at then
            table.insert(lines, "最終スキャン: "
                .. os.date("%Y-%m-%d %H:%M", index.scanned_at))
        end
    else
        table.insert(lines, "")
        table.insert(lines, "索引はまだ作られていません。")
    end
    showInfo(table.concat(lines, "\n"))
end

----------------------------------------------------------------------
-- 索引の保存・読み込み
----------------------------------------------------------------------

local function settings_path(filename)
    local ok, dir = pcall(function() return DataStorage:getSettingsDir() end)
    if not ok or type(dir) ~= "string" or dir == "" then
        error("設定フォルダが取得できません: " .. tostring(dir))
    end
    return dir .. "/" .. filename
end

function BookSearch:indexPath()
    return settings_path("booksearch_index.lua")
end

function BookSearch:loadIndex()
    if self._index then return self._index end
    local path = self:indexPath()
    local ok, settings = pcall(LuaSettings.open, LuaSettings, path)
    if not ok or not settings then
        -- 索引ファイルが壊れている (Luaとして読めない等) 場合は
        -- エラーにせず「壊れている」印を付けて作り直しへ回す。
        logger.warn("BookSearch: index open failed", settings)
        self._index_corrupt = true
        return nil
    end
    local ok_read, raw_books = pcall(function()
        return settings:readSetting("books")
    end)
    if not ok_read or type(raw_books) ~= "table" then
        logger.warn("BookSearch: index books unreadable", raw_books)
        if lfs.attributes(path, "mode") == "file" then
            self._index_corrupt = true
        end
        return nil
    end
    -- 索引が壊れていても落ちないよう、項目を検証・無害化する。
    -- pathが無い項目や重複は捨て、題名・著者は表示可能な文字列にする。
    local books, seen_paths = {}, {}
    for _, raw in ipairs(raw_books) do
        if type(raw) == "table" and type(raw.path) == "string"
                and raw.path ~= "" and not raw.path:find("%z")
                and not seen_paths[raw.path] then
            seen_paths[raw.path] = true
            local title = sanitize_text(raw.title, 200)
            if title == "" then title = sanitize_text(stem_of(raw.path), 200) end
            -- 正規化キーは読み込み時に1回だけ付けて保持する
            books[#books + 1] = attach_book_keys({
                path = raw.path,
                title = title,
                authors = sanitize_text(raw.authors, 1000, true),
                size = type(raw.size) == "number" and raw.size or nil,
                mtime = type(raw.mtime) == "number" and raw.mtime or nil,
            })
        end
    end
    if #books == 0 then
        -- 中身があるはずなのに1冊も読めない索引は壊れている扱いにし、
        -- 作り直しへ回す (古い形式の索引でもここで拾える)。
        local raw_count = 0
        for _ in pairs(raw_books) do raw_count = raw_count + 1 end
        if raw_count > 0 then
            logger.warn("BookSearch: index has no valid books",
                raw_count)
            self._index_corrupt = true
            return nil
        end
    end
    local scanned_at = settings:readSetting("scanned_at")
    local roots = settings:readSetting("roots")
    self._index_corrupt = false
    self._index = {
        books = books,
        scanned_at = type(scanned_at) == "number" and scanned_at or nil,
        roots = type(roots) == "table" and roots or nil,
    }
    self._author_groups_cache = nil
    return self._index
end

function BookSearch:saveIndex(books, roots)
    local settings = LuaSettings:open(self:indexPath())
    if not settings then error("索引ファイルを開けませんでした") end
    -- 正規化キー等の内部項目は索引ファイルへ保存しない
    local clean_books = {}
    for _, book in ipairs(books) do
        clean_books[#clean_books + 1] = {
            path = book.path,
            title = book.title,
            authors = book.authors,
            size = book.size,
            mtime = book.mtime,
        }
    end
    settings:saveSetting("books", clean_books)
    settings:saveSetting("scanned_at", os.time())
    settings:saveSetting("roots", roots)
    settings:flush()
    self._index_corrupt = false
    self._index = { books = books, scanned_at = os.time(), roots = roots }
    self._author_groups_cache = nil
end

-- 著者グループは索引単位でキャッシュする。一覧を開くたびに
-- 全書籍を再集計しない。索引が差し替われば (スキャン完了・
-- 再読み込み) キャッシュは自動で無効になる。
function BookSearch:authorGroups(index)
    if type(index) ~= "table" or type(index.books) ~= "table" then
        return {}
    end
    local cache = self._author_groups_cache
    if cache and cache.index == index then
        return cache.groups
    end
    local groups = BookSearch.groupByAuthor(index.books)
    self._author_groups_cache = { index = index, groups = groups }
    return groups
end

-- 索引ファイルを削除して、まっさらな状態から作り直す。
-- 再スキャンでも直らないときの最終手段。
function BookSearch:confirmRebuildIndex()
    if not essential_ok() then return end
    if self._running then
        showInfo("スキャンを実行中です。終わるまでお待ちください。", 3)
        return
    end
    UIManager:show(ConfirmBox:new{
        text = "索引ファイルを削除して、\n"
            .. "まっさらな状態から作り直しますか？\n"
            .. "本のファイル自体は消えません。\n"
            .. "メタデータの再取得に時間がかかる場合があります。",
        ok_text = "削除して作り直す",
        ok_callback = function()
            safe_call(function()
                local path = self:indexPath()
                self._index = nil
                self._author_groups_cache = nil
                self._index_corrupt = false
                if os.remove then
                    local ok_remove, err = os.remove(path)
                    if not ok_remove
                            and lfs.attributes(path, "mode") == "file" then
                        error("索引ファイルを削除できませんでした: "
                            .. tostring(err))
                    end
                end
            end, "索引ファイルの削除")
            self:runScan()
        end,
    })
end

-- 索引が無ければスキャンを提案し、あればそのまま続行する
function BookSearch:withIndex(callback)
    if not essential_ok() then return end
    local ok, index = pcall(function() return self:loadIndex() end)
    if not ok then
        logger.warn("BookSearch: loadIndex failed", index)
        self._index = nil
        self._author_groups_cache = nil
        self._index_corrupt = true
        index = nil
    end
    if index and #index.books > 0 then
        safe_call(callback, "索引を使った表示")
        return
    end
    local text = (self._index_corrupt
        and "索引ファイルが壊れているため、\n"
            .. "作り直す必要があります。\n"
            .. "対象フォルダを走査して索引を作り直しますか？\n"
        or "本の索引がまだ作られていません。\n"
            .. "対象フォルダを走査して索引を作りますか？\n")
        .. "冊数が多いと時間がかかります。\n"
        .. "実行中は画面を操作できません。"
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = "索引を作る",
        ok_callback = function()
            self:runScan(function(scan_ok)
                if scan_ok then
                    safe_call(callback, "索引作成後の表示")
                end
            end)
        end,
    })
end

function BookSearch:confirmScan()
    if not essential_ok() then return end
    if self._running then
        showInfo("スキャンを実行中です。終わるまでお待ちください。", 3)
        return
    end
    local roots = self:roots()
    if #roots == 0 then
        showInfo("対象フォルダが決まっていません。\n"
            .. "ファイルブラウザでホームフォルダを設定するか、\n"
            .. "「対象フォルダを追加」で指定してください。", 6)
        return
    end
    local lines = {
        "対象フォルダ配下の書籍を走査して、",
        "著者・題名の索引を作り直します。",
        "",
        "対象フォルダ:",
    }
    for _, dir in ipairs(roots) do
        table.insert(lines, "・" .. dir)
    end
    table.insert(lines, "")
    table.insert(lines, "変わっていない本は前回の索引を使います。")
    table.insert(lines, "実行中は画面を操作できません。")
    UIManager:show(ConfirmBox:new{
        text = table.concat(lines, "\n"),
        ok_text = "再スキャン",
        ok_callback = function() self:runScan() end,
    })
end

----------------------------------------------------------------------
-- メタデータ取得
----------------------------------------------------------------------

local BOOK_EXTENSIONS = {
    epub = true, pdf = true, mobi = true, azw = true, azw3 = true,
    fb2 = true, cbz = true, cbr = true, txt = true, html = true,
    htm = true, docx = true, rtf = true, chm = true, djvu = true,
    xps = true, md = true,
}

-- DocumentRegistry の取得は1回だけにし、対応可否は拡張子ごとに
-- キャッシュする (走査のたび・ファイルごとに require しない)。
local document_registry_checked = false
local document_registry = nil
local extension_supported_cache = {}

function BookSearch:isBookFile(path)
    local ext = filename_of(path):match("%.([^%.]+)$")
    if not ext then return false end
    ext = ext:lower()
    if not BOOK_EXTENSIONS[ext] then
        return false
    end
    local cached = extension_supported_cache[ext]
    if cached ~= nil then return cached end
    local supported = true
    if not document_registry_checked then
        document_registry_checked = true
        local ok, registry = pcall(require, "document/documentregistry")
        if ok and type(registry) == "table"
                and type(registry.hasProvider) == "function" then
            document_registry = registry
        end
    end
    if document_registry then
        local ok, has = pcall(document_registry.hasProvider,
            document_registry, path)
        if ok and not has then supported = false end
    end
    extension_supported_cache[ext] = supported
    return supported
end

-- 1冊分の題名・著者を取得する。取れなければファイル名で代替。
-- 戻り値: title, authors, source ("cache"|"sidecar"|"document"|"filename"),
--         opened_document (本を開く取得を試みたか。スキャンの
--         時間スライスをそこで区切るための判定用)
function BookSearch:fetchMetadata(path)
    local title, authors, source
    local opened_document = false
    local ui = self.ui or {}
    -- 1. CoverBrowser キャッシュ
    if ui.coverbrowser and ui.coverbrowser.getBookInfo then
        local ok, info = pcall(ui.coverbrowser.getBookInfo,
            ui.coverbrowser, path)
        if ok and type(info) == "table" and (info.title or info.authors) then
            title, authors, source = info.title, info.authors, "cache"
        end
    end
    -- 2. 書籍設定の doc_props (本を開かない)
    -- 3. 本をメタデータだけ開いて取得
    local function try_doc_props(source_name, ...)
        if title or authors
                or not (ui.bookinfo and ui.bookinfo.getDocProps) then
            return
        end
        if source_name == "document" then opened_document = true end
        local ok, props = pcall(ui.bookinfo.getDocProps,
            ui.bookinfo, path, ...)
        if ok and type(props) == "table"
                and (props.title or props.authors) then
            title, authors, source = props.title, props.authors,
                source_name
        end
    end
    try_doc_props("sidecar", nil, true)
    try_doc_props("document")
    title = sanitize_text(title, 200)
    if title == "" then
        title = sanitize_text(stem_of(path), 200)
        source = source or "filename"
    end
    -- 著者は改行区切りを保ったまま無害化する
    authors = sanitize_text(authors, 1000, true)
    return title, authors, source, opened_document
end

----------------------------------------------------------------------
-- スキャン (索引作成)
----------------------------------------------------------------------

local MAX_SCAN = 30000
local MAX_DEPTH = 12
-- 1スライスの時間予算 (秒)。走査もメタデータ取得もこの予算で
-- 区切り、合間にUIへ制御を戻す (「応答していません」対策)。
local SCAN_SLICE_SECONDS = 0.05

-- スキャン全体を pcall で守り、どの段階で例外が出ても
-- _running と入力シールド・進捗表示を必ず後始末する。
-- エラー時は実際のエラー文を表示する。
function BookSearch:runScan(on_done)
    if self._running then
        showInfo("スキャンを実行中です。終わるまでお待ちください。", 3)
        if on_done then
            local ok_done, err_done = pcall(on_done, false)
            if not ok_done then
                logger.warn("BookSearch: scan on_done failed", err_done)
            end
        end
        return
    end
    self._running = true
    local finished = false
    local progress = nil
    local old_index = nil
    local scan_cleanup = nil
    local function finish(text, ok, timeout)
        if finished then return end
        finished = true
        self._running = false
        if scan_cleanup then
            pcall(scan_cleanup)
            scan_cleanup = nil
        end
        if progress then
            pcall(function() progress:close() end)
            progress = nil
        end
        pcall(function() self:hideInputShield() end)
        if text then pcall(showInfo, text, timeout) end
        if on_done then
            local ok_done, err_done = pcall(on_done, ok)
            if not ok_done then
                logger.warn("BookSearch: scan on_done failed", err_done)
            end
        end
    end
    local function fail(err)
        logger.warn("BookSearch: scan error", err)
        -- 失敗しても前回の索引はそのまま使えるように戻す
        -- (索引ファイル自体は保存成功まで書き換えていない)。
        if old_index and not self._index then
            self._index = old_index
        end
        finish("スキャン中にエラーが発生しました。\n"
            .. truncate_middle(tostring(err), 300) .. "\n"
            .. "もう一度実行してください。", false, 10)
    end
    local function guard(fn)
        return function(...)
            if finished then return end
            local ok, err = pcall(fn, ...)
            if not ok then fail(err) end
        end
    end

    local ok_setup, setup_err = pcall(function()
        local roots = self:roots()
        if #roots == 0 then
            finish("対象フォルダが決まっていません。\n"
                .. "ホームフォルダを設定するか、\n"
                .. "「対象フォルダを追加」で指定してください。", false, 6)
            return
        end
        self._author_groups_cache = nil
        self:showInputShield()
        -- 総数は走査が終わるまで分からないので、まず総数なしで出す
        progress = ProgressReporter:new("本の索引を作成中…", nil, "冊")
        progress:update(0, "対象フォルダを走査中…", true)

        local phase = "prepare"
        -- 前回の索引 (パス → 項目)。サイズと更新日時が同じなら再利用。
        -- 壊れた索引は再利用せず、まっさらな状態から作り直す。
        local previous = {}
        local files, truncated = {}, false
        local seen_files, seen_dirs = {}, {}
        local pending_dirs = {}
        for i = #roots, 1, -1 do
            pending_dirs[#pending_dirs + 1] = { dir = roots[i], depth = 0 }
        end
        local current = nil -- 走査中の {dir, depth, iter, dir_obj}
        local books, reused, fetched, filename_only = {}, 0, 0, 0
        local index = 1
        local step -- 前方宣言 (schedule から参照する)

        local function close_current_dir()
            if current and current.dir_obj
                    and type(current.dir_obj.close) == "function" then
                pcall(function() current.dir_obj:close() end)
            end
            current = nil
        end
        scan_cleanup = close_current_dir

        local function schedule()
            if finished then return end
            if not defer(guard(step)) then
                fail("次の処理を予約できませんでした。")
            end
        end

        -- フォルダ走査を時間予算まで進める。終わったら true。
        -- canonical (realpath) はディレクトリの重複判定だけに使い、
        -- ファイルはパス文字列で重複判定する (重なった対象フォルダは
        -- ディレクトリ側で弾ける)。サイズ・更新日時は走査時の
        -- attributes 1回で一緒に取る。
        local function walk_slice(deadline)
            local checked = 0
            while not truncated do
                checked = checked + 1
                if checked >= 32 then
                    checked = 0
                    if now_seconds() >= deadline then return false end
                end
                if not current then
                    local entry = table.remove(pending_dirs)
                    if not entry then return true end
                    local dir_key = canonical(entry.dir)
                    if not seen_dirs[dir_key] then
                        seen_dirs[dir_key] = true
                        local ok, iter, dir_obj = pcall(lfs.dir, entry.dir)
                        if ok and type(iter) == "function" then
                            current = {
                                dir = entry.dir, depth = entry.depth,
                                iter = iter, dir_obj = dir_obj,
                            }
                        end
                    end
                else
                    local ok_name, entry_name = pcall(current.iter,
                        current.dir_obj)
                    if not ok_name then
                        -- 読めないフォルダはそのフォルダだけ飛ばす
                        logger.warn("BookSearch: cannot list folder",
                            current.dir, entry_name)
                        close_current_dir()
                    elseif entry_name == nil then
                        current = nil
                    elseif entry_name ~= "." and entry_name ~= ".."
                            and entry_name:sub(1, 1) ~= "." then
                        local path = current.dir .. "/" .. entry_name
                        local attr = lfs.attributes(path)
                        local mode = attr and attr.mode
                        if mode == "directory" then
                            if current.depth < MAX_DEPTH
                                    and entry_name:sub(-4) ~= ".sdr" then
                                pending_dirs[#pending_dirs + 1] = {
                                    dir = path,
                                    depth = current.depth + 1,
                                }
                            end
                        elseif mode == "file" and self:isBookFile(path) then
                            if not seen_files[path] then
                                seen_files[path] = true
                                files[#files + 1] = {
                                    path = path,
                                    size = attr.size,
                                    mtime = attr.modification,
                                }
                                if #files >= MAX_SCAN then
                                    truncated = true
                                end
                            end
                        end
                    end
                end
            end
            return true
        end

        -- メタデータ取得を時間予算まで進める。終わったら true。
        -- 本を開く取得 (文書オープン) をした冊の後は、予算が
        -- 残っていてもそこで区切る (1ティック1冊まで)。
        local function metadata_slice(deadline)
            local processed = 0
            while index <= #files do
                if processed > 0 and now_seconds() >= deadline then
                    return false
                end
                local file = files[index]
                local old = previous[file.path]
                local opened_document = false
                if old and old.size == file.size
                        and old.mtime == file.mtime and old.title then
                    books[#books + 1] = attach_book_keys(old)
                    reused = reused + 1
                else
                    local title, authors, source, opened =
                        self:fetchMetadata(file.path)
                    opened_document = opened
                    if source == "filename" then
                        filename_only = filename_only + 1
                    else
                        fetched = fetched + 1
                    end
                    books[#books + 1] = attach_book_keys({
                        path = file.path,
                        title = title,
                        authors = authors,
                        size = file.size,
                        mtime = file.mtime,
                    })
                end
                index = index + 1
                processed = processed + 1
                if opened_document then
                    return index > #files
                end
            end
            return true
        end

        step = function()
            if phase == "prepare" then
                -- 前回索引の読み込みも、進捗を出してから1ティック
                -- 置いて行う (runScan の中で同期実行しない)。
                local ok_old, loaded = pcall(function()
                    return self:loadIndex()
                end)
                if not ok_old then
                    logger.warn("BookSearch: old index unreadable", loaded)
                    loaded = nil
                end
                old_index = loaded
                self._index = nil
                self._author_groups_cache = nil
                if old_index then
                    for _, book in ipairs(old_index.books) do
                        previous[book.path] = book
                    end
                end
                phase = "walk"
                schedule()
            elseif phase == "walk" then
                local done = walk_slice(
                    now_seconds() + SCAN_SLICE_SECONDS)
                progress:update(#files, current
                    and ("走査中: " .. truncate_middle(current.dir, 40))
                    or "対象フォルダを走査中…")
                if not done then
                    schedule()
                    return
                end
                close_current_dir()
                phase = "sort"
                schedule()
            elseif phase == "sort" then
                table.sort(files, function(a, b) return a.path < b.path end)
                progress:setTotal(#files, "本の索引を作成中…")
                if #files > 0 then
                    progress:update(0, filename_of(files[1].path), true)
                end
                phase = "metadata"
                schedule()
            elseif phase == "metadata" then
                if index <= #files then
                    progress:update(index - 1,
                        filename_of(files[index].path))
                end
                local done = metadata_slice(
                    now_seconds() + SCAN_SLICE_SECONDS)
                progress:update(index - 1, files[index]
                    and filename_of(files[index].path) or nil)
                if not done then
                    schedule()
                    return
                end
                phase = "save"
                progress:update(#files, "索引を保存中…", true)
                schedule()
            elseif phase == "save" then
                local ok_save, save_err = pcall(function()
                    self:saveIndex(books, roots)
                end)
                if not ok_save then
                    logger.warn("BookSearch: saveIndex failed", save_err)
                    if old_index and not self._index then
                        self._index = old_index
                    end
                    finish("索引の保存に失敗しました。\n"
                        .. truncate_middle(tostring(save_err), 300),
                        false, 10)
                    return
                end
                local lines = {
                    string.format("索引を作りました: %d 冊", #books),
                    string.format("前回の索引を再利用: %d 冊", reused),
                    string.format("メタデータを取得: %d 冊", fetched),
                }
                if filename_only > 0 then
                    table.insert(lines, string.format(
                        "メタデータが取れずファイル名で表示: %d 冊",
                        filename_only))
                end
                if truncated then
                    table.insert(lines,
                        "※ 件数が多いため途中で打ち切りました。")
                end
                finish(table.concat(lines, "\n"), true)
            end
        end
        schedule()
    end)
    if not ok_setup then
        fail(setup_err)
    end
end

----------------------------------------------------------------------
-- 一覧表示と検索
--
-- 画面遷移の作法:
--   - 物理Menuは1枚だけ作り、著者一覧→著書一覧、戻る、ページ切替は
--     同じMenuの中身差し替えで行う。全画面Menuの生成・破棄を
--     階層遷移のたびに繰り返さない (クラッシュ対策)。
--   - 公式Menu:onMenuSelect は項目コールバック後に close_callback を
--     必ず呼ぶ。遅延遷移と組み合わせると、表示前に一覧が閉じ、
--     閉じたMenuへ switchItemTable して何も出なくなる。そのため
--     close_callback は渡さず、実際の閉じる操作で呼ばれる
--     onCloseAllMenus / onReturn だけを論理スタック用に差し替える。
--   - 書籍の長押しから開く場合は、その作者だけを表示した
--     著者一覧を描画し、作者のタップで著書一覧へ進む。
--   - Menuは本体標準に近い最小指定とし、長い文字列は中略する。
--   - TouchMenuや長押しダイアログが閉じる処理と重なる表示は
--     少し遅らせる。本を開くときは一覧を閉じてから開く。
----------------------------------------------------------------------

local LIST_CHUNK = 50 -- 一度にMenuへ渡す上限 (描画・進捗取得の負荷を抑える)

-- 本の一覧表示はファイルブラウザに寄せ、題名だけを出し、
-- 右側 (mandatory) に進捗と更新日を出す。著者名と拡張子
-- (epub等) は表示しない。
--   例: 題名                    42%  2026-12-13 19:00
--       未読の本                 -  2026-12-13 19:00
-- 進捗はファイルブラウザと同じく書籍設定 (sidecar) の
-- percent_finished から表示時に取得する (索引には保存しない。
-- 進捗は読むたびに変わるため)。未読 (sidecarが無い) は
-- ファイルブラウザの進捗表示と同じく「-」。読了状態
-- (summary.status == "complete") は100%として出す。
-- 日時はファイルブラウザの詳細表示と同じ "%Y-%m-%d %H:%M"
-- 書式 (例: 2026-12-18 19:00) で、進捗の後ろ (一番後ろ) に
-- 出す。通常はファイルの更新日時 (mtime)、読書履歴順の表示
-- では最後に読んだ日時を出す (bookItem の opts 参照)。
function BookSearch.formatProgress(percent)
    if type(percent) ~= "number" or percent ~= percent then
        return "-"
    end
    if percent < 0 then percent = 0 end
    if percent > 1 then percent = 1 end
    return string.format("%d%%", math.floor(percent * 100))
end

function BookSearch.formatMandatory(percent, mtime)
    local date_text = "-"
    if type(mtime) == "number" and mtime > 0 then
        local ok, formatted = pcall(os.date, "%Y-%m-%d %H:%M", mtime)
        if ok and type(formatted) == "string" and formatted ~= "" then
            date_text = formatted
        end
    end
    return BookSearch.formatProgress(percent) .. "  " .. date_text
end

-- 表示用題名。メタデータ題名に拡張子が付いていても落とす。
function BookSearch.displayTitle(book)
    local title = sanitize_text(book and book.title, 200)
    if title == "" then
        title = sanitize_text(stem_of(book and book.path or ""), 200)
    end
    local stem, ext = title:match("^(.*)%.([^%.]+)$")
    if stem and stem ~= "" and ext and BOOK_EXTENSIONS[ext:lower()] then
        title = stem
    end
    return truncate_middle(title, 56)
end

-- 進捗 (0〜1) を取得する。未読・取得不能なら nil。
-- 一覧表示のたびに表示分の sidecar を開き直さないよう、
-- パス＋sidecar の更新日時・サイズをキーにキャッシュする。
-- sidecar の有無と更新日時は毎回確認するので、読んだ後に
-- 表示し直せば新しい進捗になる。
local PROGRESS_CACHE_MAX = 2000
function BookSearch:progressOf(book)
    if type(book) ~= "table" or type(book.path) ~= "string" then
        return nil
    end
    -- 開いている本は現在の書籍設定を優先する (キャッシュしない)
    if self.ui and self.ui.document and self.ui.document.file == book.path
            and self.ui.doc_settings
            and type(self.ui.doc_settings.readSetting) == "function" then
        local ok, percent = pcall(self.ui.doc_settings.readSetting,
            self.ui.doc_settings, "percent_finished")
        if ok and type(percent) == "number" then return percent end
    end
    if type(DocSettings) ~= "table"
            or type(DocSettings.open) ~= "function" then
        return nil
    end
    -- sidecar ファイルの場所と更新日時・サイズを取る。
    -- findSidecarFile が無い環境ではキャッシュせず従来どおり開く。
    local sidecar_file, sidecar_mtime, sidecar_size
    local can_cache = type(DocSettings.findSidecarFile) == "function"
    if can_cache then
        local ok_file, found = pcall(DocSettings.findSidecarFile,
            DocSettings, book.path)
        if ok_file and type(found) == "string" and found ~= "" then
            sidecar_file = found
            sidecar_mtime = lfs.attributes(found, "modification")
            sidecar_size = lfs.attributes(found, "size")
        end
        if type(self._progress_cache) ~= "table" then
            self._progress_cache = {}
            self._progress_cache_count = 0
        end
        local cached = self._progress_cache[book.path]
        if cached and cached.sidecar_file == sidecar_file
                and cached.mtime == sidecar_mtime
                and cached.size == sidecar_size then
            if cached.percent == false then return nil end
            return cached.percent
        end
    end
    local percent = nil
    -- sidecarが無い本は未読。DocSettings:open は無い場合でも
    -- 空の設定を返すため、先に有無を確認する (ファイルブラウザと同じ)。
    local has_sidecar
    if can_cache then
        has_sidecar = sidecar_file ~= nil
    elseif type(DocSettings.hasSidecarFile) == "function" then
        local ok_has, has = pcall(DocSettings.hasSidecarFile,
            DocSettings, book.path)
        has_sidecar = ok_has and has or false
    else
        has_sidecar = true
    end
    if has_sidecar then
        local ok, doc_settings = pcall(DocSettings.open, DocSettings,
            book.path)
        if ok and type(doc_settings) == "table"
                and type(doc_settings.readSetting) == "function" then
            local ok_summary, summary = pcall(doc_settings.readSetting,
                doc_settings, "summary")
            if ok_summary and type(summary) == "table"
                    and summary.status == "complete" then
                percent = 1
            else
                local ok_percent, value = pcall(
                    doc_settings.readSetting, doc_settings,
                    "percent_finished")
                if ok_percent and type(value) == "number" then
                    percent = value
                else
                    -- 開いたことはあるが進捗が記録されていない本は0%扱い
                    percent = 0
                end
            end
        end
    end
    if can_cache then
        if self._progress_cache[book.path] == nil then
            self._progress_cache_count =
                (self._progress_cache_count or 0) + 1
            if self._progress_cache_count > PROGRESS_CACHE_MAX then
                -- 際限なく溜めない。いっぱいになったら丸ごと捨てる
                -- (表示中の50冊分は次回表示で取り直すだけ)。
                self._progress_cache = {}
                self._progress_cache_count = 1
            end
        end
        self._progress_cache[book.path] = {
            sidecar_file = sidecar_file,
            mtime = sidecar_mtime,
            size = sidecar_size,
            percent = percent == nil and false or percent,
        }
    end
    return percent
end


----------------------------------------------------------------------
-- 著書一覧の並び順切り替えと手動並び替え (v1.9.0、v1.10.0で切り替え化)
-- 著者一覧の並び順切り替えと履歴順 (v1.11.0)
--
-- 作品名にナンバリングが無い著者では名前順が作品順にならないため、
-- 著者ごとに手動の順序 (自由順) を保存できるようにする。
-- 表示順は「名前順 / 自由 / 更新順 (新しい順) / 読書履歴順」を
-- 切り替えボタンで選べ、切り替えても手動順は消えない。切り替え
-- 状態も著者ごとに記憶する。読書履歴順は最後に読んだ日の新しい順
-- (共有記録と読書履歴の新しい方、不明な本は後ろへ名前順)。
-- 検索結果一覧は「名前順 / 更新順」の切り替えのみ。
-- 著者一覧は「名前順 / 履歴順 / 冊数順」を切り替えボタンで選べ、
-- 切り替え状態を記憶する。履歴順は、最後に著書一覧を開いた著者が
-- 先頭に来る順序で、開いたことのない著者は後ろに名前順で並ぶ。
-- 保存先: settings/booksearch_order.lua
--   orders = { [著者キー] = { name=著者名,
--       entries={ {path=, title=, authors=}, ... } } }
--   sort_modes = { [著者キー] = "name"|"manual"|"updated"|"lastread",
--       ["\0search"] = "name"|"updated" }
--   author_history = { [著者キー] = { name=著者名,
--       last_opened=著書一覧を最後に開いた日時, seq=通し番号 } }
--   author_history_seq = 履歴の通し番号 (同じ秒に開いた場合の順序用)
--   author_list_sort_mode = "name"|"history"|"count"
-- 本の識別はパスを基本とし、パスが変わった (移動・改名) 場合は
-- 題名＋著者の一致で引き継ぐ。保存順に無い新しい本は末尾へ
-- 名前順で追加し、消えた本は順序から外れる。
----------------------------------------------------------------------

BookSearch.SORT_MODES = { "name", "manual", "updated", "lastread" }
BookSearch.SORT_LABELS = {
    name = "名前順",
    manual = "自由",
    updated = "更新順（新しい順）",
    lastread = "読書履歴順",
}
-- 検索結果一覧の切り替え状態を入れるキー (著者キーと衝突しない形)
BookSearch.SEARCH_SORT_KEY = "\0search"

local function is_mode(modes, mode)
    for _, candidate in ipairs(modes) do
        if mode == candidate then return true end
    end
    return false
end

-- modes の中で mode の次を返す (最後の次は先頭)。
-- skip は飛ばす値、または飛ばす値の集合テーブル。
local function next_mode(modes, mode, skip)
    local function skipped(candidate)
        if type(skip) == "table" then return skip[candidate] end
        return candidate == skip
    end
    for i, candidate in ipairs(modes) do
        if mode == candidate then
            for step = 1, #modes do
                local next_candidate = modes[(i + step - 1) % #modes + 1]
                if not skipped(next_candidate) then
                    return next_candidate
                end
            end
            return modes[1]
        end
    end
    return modes[1]
end

function BookSearch.isSortMode(mode)
    return is_mode(BookSearch.SORT_MODES, mode)
end

-- 次の並び順を返す。allow_manual=false (検索結果) では
-- 自由と読書履歴順を飛ばし、名前順 / 更新順だけを循環する。
function BookSearch.nextSortMode(mode, allow_manual)
    return next_mode(BookSearch.SORT_MODES, mode,
        not allow_manual
            and { manual = true, lastread = true } or nil)
end

-- 著者一覧の並び順 (v1.11.0)。履歴順は最後に著書一覧を開いた
-- 著者が先頭に来る順序、冊数順は冊数の多い順。
BookSearch.AUTHOR_SORT_MODES = { "name", "history", "count" }
BookSearch.AUTHOR_SORT_LABELS = {
    name = "名前順",
    history = "履歴順",
    count = "冊数順",
}
BookSearch.UNKNOWN_AUTHOR_NAME = "(著者不明)"

function BookSearch.isAuthorSortMode(mode)
    return is_mode(BookSearch.AUTHOR_SORT_MODES, mode)
end

-- 著者一覧の次の並び順を返す (名前順 → 履歴順 → 冊数順)。
function BookSearch.nextAuthorSortMode(mode)
    return next_mode(BookSearch.AUTHOR_SORT_MODES, mode)
end

-- 履歴レコードから「最後に開いた日時」と通し番号を取り出す。
-- 数値そのものが入っている形にも耐える。
local function author_history_values(record)
    if type(record) == "number" then
        return record, 0
    end
    if type(record) == "table" then
        local opened = record.last_opened or record.opened_at
        if type(opened) ~= "number" then opened = 0 end
        local seq = record.seq
        if type(seq) ~= "number" then seq = 0 end
        return opened, seq
    end
    return 0, 0
end

-- 著者グループ (groupByAuthor の戻り値) を指定の並び順に並べた
-- 新しい配列を返す (元の配列は変更しない)。
--   name:    著者名の正規化順
--   history: 最後に著書一覧を開いた著者が先頭。開いたことのない
--            著者は後ろに名前順で並ぶ
--   count:   冊数の多い順 (同数は名前順)
-- 「(著者不明)」はどの並び順でも最後に置く。
function BookSearch.sortAuthorGroups(groups, mode, history)
    if not BookSearch.isAuthorSortMode(mode) then mode = "name" end
    if type(history) ~= "table" then history = {} end
    local sorted = {}
    for _, group in ipairs(groups or {}) do
        if type(group) == "table" and type(group.name) == "string" then
            local key = group._key or BookSearch.normalize(group.name)
            local opened, seq = author_history_values(history[key])
            sorted[#sorted + 1] = {
                group = group,
                _key = key,
                _unknown = group.name == BookSearch.UNKNOWN_AUTHOR_NAME,
                _opened = opened,
                _seq = seq,
                _count = type(group.books) == "table" and #group.books or 0,
            }
        end
    end
    table.sort(sorted, function(a, b)
        if a._unknown ~= b._unknown then return b._unknown end
        if mode == "history" then
            local a_has = a._opened > 0 or a._seq > 0
            local b_has = b._opened > 0 or b._seq > 0
            if a_has ~= b_has then return a_has end
            if a_has and b_has then
                if a._opened ~= b._opened then
                    return a._opened > b._opened
                end
                if a._seq ~= b._seq then return a._seq > b._seq end
            end
        elseif mode == "count" then
            if a._count ~= b._count then return a._count > b._count end
        end
        if a._key ~= b._key then return a._key < b._key end
        return a.group.name < b.group.name
    end)
    local out = {}
    for _, entry in ipairs(sorted) do out[#out + 1] = entry.group end
    return out
end

-- 読了後に自由順の次の作品を開く設定 (v1.13.0)。
-- 著書一覧を「自由」(手動順) で表示して本を開いた場合だけ、
-- その並びを覚えておき、読了 (EndOfBook) 時に次の作品を
-- 確認して開く / 自動で開く。確認は独自ポップアップではなく
-- 本体の読了ダイアログの「次のファイルを開く」ボタン
-- (題名入り・大きな表示) で行い、同ダイアログのファイル削除
-- 項目は消す。名前順・更新順・読書履歴順・検索結果から
-- 開いた場合は対象外。既定はオフ。
BookSearch.OPEN_NEXT_MODES = { "off", "confirm", "auto" }

function BookSearch.isOpenNextMode(mode)
    return is_mode(BookSearch.OPEN_NEXT_MODES, mode)
end

-- chain の entries から current_path の次の作品を返す。
-- 戻り値: 次の entry (無ければ nil), 現在の番号, 総数
function BookSearch.nextInChain(chain, current_path)
    if type(chain) ~= "table" or chain.sort_mode ~= "manual"
            or type(chain.entries) ~= "table"
            or type(current_path) ~= "string" then
        return nil, nil, 0
    end
    local total = #chain.entries
    for i, entry in ipairs(chain.entries) do
        if type(entry) == "table" and entry.path == current_path then
            if i < total then
                return chain.entries[i + 1], i, total
            end
            return nil, i, total
        end
    end
    return nil, nil, total
end

function BookSearch.authorOrderKey(author_name)
    return BookSearch.normalize(author_name)
end

-- 本を並べ替えた新しい配列を返す (元の配列は変更しない)。
-- extra(book) が返した項目を比較用に各本へ付ける。
local function sort_books(books, extra, less)
    local sorted = {}
    for _, book in ipairs(books or {}) do
        if type(book) == "table" and type(book.path) == "string" then
            local entry = { book = book, _key = title_key_of(book) }
            if extra then
                for key, value in pairs(extra(book)) do
                    entry[key] = value
                end
            end
            sorted[#sorted + 1] = entry
        end
    end
    table.sort(sorted, less)
    local out = {}
    for _, entry in ipairs(sorted) do out[#out + 1] = entry.book end
    return out
end

local function by_name_then_path(a, b)
    if a._key ~= b._key then return a._key < b._key end
    return a.book.path < b.book.path
end

-- 名前順に並べた本の配列を返す
function BookSearch.sortBooksByName(books)
    return sort_books(books, nil, by_name_then_path)
end

-- 更新日時の新しい順に並べた本の配列を返す。
-- mtime_of(book) があればそれを使い、無ければ索引の book.mtime を使う。
-- 同じ更新日時 (または不明) の本同士は名前順にする。
function BookSearch.sortBooksByUpdated(books, mtime_of)
    return sort_books(books, function(book)
        local mtime
        if type(mtime_of) == "function" then
            local ok, value = pcall(mtime_of, book)
            if ok and type(value) == "number" then mtime = value end
        end
        if not mtime and type(book.mtime) == "number" then
            mtime = book.mtime
        end
        return { _mtime = mtime or 0 }
    end, function(a, b)
        if a._mtime ~= b._mtime then return a._mtime > b._mtime end
        return by_name_then_path(a, b)
    end)
end

-- 最後に読んだ日の新しい順に並べた本の配列を返す (読書履歴順)。
-- time_of(book) が epoch秒を返した本を新しい順に並べ、返さない
-- (不明な) 本は後ろへ名前順で並ぶ。同じ日時の本同士も名前順。
function BookSearch.sortBooksByLastRead(books, time_of)
    return sort_books(books, function(book)
        local time
        if type(time_of) == "function" then
            local ok, value = pcall(time_of, book)
            if ok and type(value) == "number" and value > 0 then
                time = value
            end
        end
        return { _last_read = time }
    end, function(a, b)
        if (a._last_read ~= nil) ~= (b._last_read ~= nil) then
            return a._last_read ~= nil
        end
        if a._last_read and b._last_read
                and a._last_read ~= b._last_read then
            return a._last_read > b._last_read
        end
        return by_name_then_path(a, b)
    end)
end

----------------------------------------------------------------------
-- 最後に読んだ日の共有記録の読み取り (読書履歴順用)
--
-- 正本は EPUBの異常な日時を修正プラグインが書く
-- settings/fixepubdates_lastread.lua (LuaSettings風ファイル、
-- records = { [正規化パス] = { last_read = epoch秒,
-- name = ファイル名, size = バイト数 } })。こちらは読み取り
-- 専用で、決して書き換えない。ファイルが無い・壊れている・
-- 相手プラグイン未導入でもエラーにせず、空の記録として扱って
-- 読書履歴 (それも無ければ名前順) へフォールバックする。
-- 読み取りはファイルの更新日時 (mtime) が変わった時だけ
-- 再読込するキャッシュにし、一覧表示のたびに読み直さない
-- (壊れたファイルも、mtime が変わるまでは読み直さない)。
----------------------------------------------------------------------

local LASTREAD_MIN_TIME = 946684800 -- 2000-01-01T00:00:00Z
local LASTREAD_FUTURE_GRACE = 86400 -- 未来判定の猶予 (書き手と同じ)
local lastread_cache = nil -- { path, mtime, records, by_name_size }

local function valid_last_read_time(value, now)
    return type(value) == "number" and value == value
        and value >= LASTREAD_MIN_TIME
        and value <= (now or os.time()) + LASTREAD_FUTURE_GRACE
end

-- 共有記録を読む。戻り値: records, by_name_size (どちらも空でもよい)
local function load_shared_lastread()
    local ok, records, by_name_size = pcall(function()
        local path = settings_path("fixepubdates_lastread.lua")
        local mtime = lfs.attributes(path, "modification")
        if lastread_cache and lastread_cache.path == path
                and lastread_cache.mtime == mtime then
            return lastread_cache.records,
                lastread_cache.by_name_size
        end
        local loaded, index = {}, {}
        if type(mtime) == "number" then
            local ok_open, settings = pcall(
                LuaSettings.open, LuaSettings, path)
            local raw
            if ok_open and settings then
                local ok_read, value = pcall(function()
                    return settings:readSetting("records")
                end)
                if ok_read and type(value) == "table" then
                    raw = value
                end
            end
            if raw then
                local now = os.time()
                for key, rec in pairs(raw) do
                    if type(key) == "string" and key ~= ""
                            and type(rec) == "table"
                            and valid_last_read_time(
                                rec.last_read, now) then
                        local record = {
                            last_read = rec.last_read,
                            name = type(rec.name) == "string"
                                and rec.name or nil,
                            size = type(rec.size) == "number"
                                and rec.size or nil,
                        }
                        loaded[key] = record
                        if record.name and record.size then
                            local name_key = record.name .. "\0"
                                .. record.size
                            local list = index[name_key]
                            if not list then
                                list = {}
                                index[name_key] = list
                            end
                            list[#list + 1] = {
                                key = key, time = record.last_read,
                            }
                        end
                    end
                end
            else
                -- 壊れている場合は空として扱い、mtime が変わる
                -- までは読み直さない (表示のたびに失敗を繰り返さない)
                logger.warn("BookSearch: shared lastread records"
                    .. " unreadable, falling back to history")
            end
        end
        lastread_cache = {
            path = path, mtime = mtime,
            records = loaded, by_name_size = index,
        }
        return loaded, index
    end)
    if ok and type(records) == "table" then
        return records, by_name_size or {}
    end
    logger.warn("BookSearch: shared lastread load failed", records)
    return {}, {}
end

-- 1冊分の「最後に読んだ日時」を引く関数を作る。共有記録と
-- 読書履歴を1回だけ用意し、本ごとの判定は表引きだけにする。
-- 判定はファイルブラウザの「読書履歴順」と揃える:
-- 共有記録と読書履歴の新しい方、どちらも無ければ移動・改名の
-- 引き継ぎ (ファイル名+サイズが一意で旧パスが無い場合のみ)、
-- それも無ければ nil (後ろへ名前順)。
function BookSearch.makeLastReadLookup()
    local records, by_name_size = load_shared_lastread()
    local history = {}
    local ok_hist, ReadHistory = pcall(require, "readhistory")
    if ok_hist and type(ReadHistory) == "table"
            and type(ReadHistory.hist) == "table" then
        local now = os.time()
        for _, entry in ipairs(ReadHistory.hist) do
            if type(entry) == "table"
                    and type(entry.file) == "string"
                    and valid_last_read_time(entry.time, now) then
                if not history[entry.file]
                        or entry.time > history[entry.file] then
                    history[entry.file] = entry.time
                end
                local key = canonical(entry.file)
                if key and key ~= entry.file
                        and (not history[key]
                            or entry.time > history[key]) then
                    history[key] = entry.time
                end
            end
        end
    end
    return function(book)
        if type(book) ~= "table" or type(book.path) ~= "string" then
            return nil
        end
        local ok, time = pcall(function()
            local key = canonical(book.path) or book.path
            local best
            local record = records[key] or records[book.path]
            if record then best = record.last_read end
            local hist_time = history[key] or history[book.path]
            if hist_time and (not best or hist_time > best) then
                best = hist_time
            end
            if not best and type(book.size) == "number" then
                local list = by_name_size[
                    filename_of(book.path) .. "\0" .. book.size]
                if list then
                    local found, ambiguous = nil, false
                    for _, candidate in ipairs(list) do
                        if candidate.key ~= key
                                and candidate.key ~= book.path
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
        end)
        if ok then return time end
        return nil
    end
end

-- 保存済み順序 (entries) を現在の本一覧へ適用する。
-- パス一致を優先し、次に題名＋著者一致 (一意な場合のみ) で引き継ぐ。
-- 戻り値: 並べ替えた本の配列, 保存順が1冊でも当たったか
function BookSearch.applySavedOrder(books, entries)
    local by_name = BookSearch.sortBooksByName(books)
    if type(entries) ~= "table" or #entries == 0 then
        return by_name, false
    end
    local by_path, by_title_author = {}, {}
    for _, book in ipairs(by_name) do
        by_path[book.path] = book
        local key = title_key_of(book) .. "\n" .. authors_key_of(book)
        if by_title_author[key] == nil then
            by_title_author[key] = book
        else
            by_title_author[key] = false -- 重複する場合は引き継がない
        end
    end
    local ordered, used = {}, {}
    for _, entry in ipairs(entries) do
        if type(entry) == "table" then
            local book = nil
            if type(entry.path) == "string" then
                book = by_path[entry.path]
            end
            if not book or used[book] then
                local key = BookSearch.normalize(entry.title) .. "\n"
                    .. BookSearch.normalize(entry.authors)
                local candidate = by_title_author[key]
                if candidate and not used[candidate] then
                    book = candidate
                else
                    book = nil
                end
            end
            if book and not used[book] then
                used[book] = true
                ordered[#ordered + 1] = book
            end
        end
    end
    local matched = #ordered > 0
    -- 保存順に無い新しい本は末尾へ名前順で追加する
    for _, book in ipairs(by_name) do
        if not used[book] then
            ordered[#ordered + 1] = book
        end
    end
    return ordered, matched
end

-- list の from 番目を to 番目へ移動した新しい配列を返す。
-- 範囲外は端へ丸める。移動できない場合は nil。
function BookSearch.moveInList(list, from, to)
    if type(list) ~= "table" or #list == 0 then return nil end
    from = math.floor(tonumber(from) or 0)
    to = math.floor(tonumber(to) or 0)
    if from < 1 or from > #list then return nil end
    if to < 1 then to = 1 end
    if to > #list then to = #list end
    if from == to then return nil end
    local out = {}
    for i, item in ipairs(list) do
        if i ~= from then out[#out + 1] = item end
    end
    table.insert(out, to, list[from])
    return out, to
end

function BookSearch:orderPath()
    return settings_path("booksearch_order.lua")
end

function BookSearch:loadOrders()
    if type(self._orders) == "table" then return self._orders end
    self._orders = {}
    self._sort_modes = {}
    self._author_history = {}
    self._author_history_seq = 0
    self._author_list_sort_mode = "name"
    self._open_next_mode = "off"
    self._open_next_chain = nil
    local ok, settings = pcall(LuaSettings.open, LuaSettings,
        self:orderPath())
    if not ok or not settings then
        logger.warn("BookSearch: order file open failed", settings)
        return self._orders
    end
    -- 壊れた項目は既定値のままにして、他は読み込む。
    local function read_table(key)
        local ok_read, value = pcall(function()
            return settings:readSetting(key)
        end)
        if ok_read and type(value) == "table" then return value end
        return nil
    end
    self._orders = read_table("orders") or self._orders
    self._sort_modes = read_table("sort_modes") or self._sort_modes
    self._author_history = read_table("author_history")
        or self._author_history
    local ok_seq, seq = pcall(function()
        return settings:readSetting("author_history_seq")
    end)
    if ok_seq and type(seq) == "number" and seq > 0 then
        self._author_history_seq = math.floor(seq)
    end
    local ok_mode, mode = pcall(function()
        return settings:readSetting("author_list_sort_mode")
    end)
    if ok_mode and BookSearch.isAuthorSortMode(mode) then
        self._author_list_sort_mode = mode
    end
    local ok_next_mode, next_mode_value = pcall(function()
        return settings:readSetting("open_next_mode")
    end)
    if ok_next_mode and BookSearch.isOpenNextMode(next_mode_value) then
        self._open_next_mode = next_mode_value
    end
    local chain = read_table("open_next_chain")
    if chain and chain.sort_mode == "manual"
            and type(chain.entries) == "table" then
        self._open_next_chain = chain
    end
    return self._orders
end

function BookSearch:loadSortModes()
    self:loadOrders()
    if type(self._sort_modes) ~= "table" then
        self._sort_modes = {}
    end
    return self._sort_modes
end

function BookSearch:loadAuthorHistory()
    self:loadOrders()
    if type(self._author_history) ~= "table" then
        self._author_history = {}
    end
    if type(self._author_history_seq) ~= "number"
            or self._author_history_seq < 0 then
        self._author_history_seq = 0
    end
    return self._author_history
end

-- orders / sort_modes / 著者履歴 / 著者一覧の並び順をまとめて
-- 保存する。片方だけ書くと他が消える形にはしない
-- (LuaSettingsはキー単位だが、保存経路を1つにしておく)。
function BookSearch:saveOrderFile()
    local settings = LuaSettings:open(self:orderPath())
    if not settings then error("並び順ファイルを開けませんでした") end
    settings:saveSetting("orders", self:loadOrders())
    settings:saveSetting("sort_modes", self:loadSortModes())
    settings:saveSetting("author_history", self:loadAuthorHistory())
    settings:saveSetting("author_history_seq",
        math.floor(self._author_history_seq or 0))
    settings:saveSetting("author_list_sort_mode",
        self:authorListSortMode())
    settings:saveSetting("open_next_mode", self:openNextMode())
    -- nil の保存は環境により扱いが違うため、無い場合は false にする
    settings:saveSetting("open_next_chain", self._open_next_chain or false)
    -- v1.15.0の起動時表示設定は廃止。残っていたら消す。
    if type(settings.delSetting) == "function" then
        pcall(settings.delSetting, settings, "startup_authors")
    end
    settings:flush()
end

-- 著者の並び順を返す。未設定の場合は、手動順があれば自由、
-- 無ければ名前順 (v1.9.0までの表示と合わせる)。
function BookSearch:authorSortMode(author_name, has_manual_order)
    local mode = self:loadSortModes()[BookSearch.authorOrderKey(author_name)]
    if BookSearch.isSortMode(mode) then return mode end
    -- has_manual_order は判定関数でもよい (必要なときだけ判定する)
    if type(has_manual_order) == "function" then
        has_manual_order = has_manual_order()
    end
    return has_manual_order and "manual" or "name"
end

function BookSearch:searchSortMode()
    local mode = self:loadSortModes()[BookSearch.SEARCH_SORT_KEY]
    if mode == "updated" then return "updated" end
    return "name"
end

-- 並び順の切り替え状態だけを保存する。手動順 (entries) には触らない。
function BookSearch:setSortMode(key, mode)
    if not BookSearch.isSortMode(mode) then return end
    self:loadSortModes()[key] = mode
    self:saveOrderFile()
end

-- 著者一覧の並び順を返す。未設定・不正な値は名前順。
function BookSearch:authorListSortMode()
    self:loadOrders()
    if BookSearch.isAuthorSortMode(self._author_list_sort_mode) then
        return self._author_list_sort_mode
    end
    return "name"
end

-- 著者一覧の並び順の切り替え状態を保存する。
function BookSearch:setAuthorListSortMode(mode)
    if not BookSearch.isAuthorSortMode(mode) then return end
    self:loadOrders()
    self._author_list_sort_mode = mode
    self:saveOrderFile()
end

-- 順序ファイルのキャッシュを捨てて読み直す。ファイルブラウザ側と
-- 読書画面側で別インスタンスになるため、読了判定や設定変更の前に
-- 最新の保存内容を取り込む (保存はすべて即時なので失われるものはない)。
function BookSearch:reloadOrders()
    self._orders = nil
    self._sort_modes = nil
    self._author_history = nil
    self._author_history_seq = nil
    self._author_list_sort_mode = nil
    self._open_next_mode = nil
    self._open_next_chain = nil
    return self:loadOrders()
end

function BookSearch:openNextMode()
    self:loadOrders()
    if BookSearch.isOpenNextMode(self._open_next_mode) then
        return self._open_next_mode
    end
    return "off"
end

function BookSearch:setOpenNextMode(mode)
    if not BookSearch.isOpenNextMode(mode) then return end
    self:reloadOrders()
    self._open_next_mode = mode
    local ok, err = pcall(function() self:saveOrderFile() end)
    if not ok then
        logger.warn("BookSearch: open-next mode save failed", err)
        showInfo("設定を保存できませんでした。", 4)
    end
end

-- 本体の「起動時の画面」で著者一覧（2冊以上）が選ばれているか。
function BookSearch:startWithAuthorsSelected()
    local ok, value = pcall(function()
        return G_reader_settings:readSetting("start_with")
    end)
    return ok and value == START_WITH_AUTHORS
end

-- 起動画面としての著者一覧表示。索引が無い・対象の著者が
-- いない場合は何も表示せず、ファイルブラウザのままにする。
function BookSearch:showStartupAuthorsIfSelected()
    if startup_authors_done then return end
    -- 読書画面側 (addFileDialogButtons が無い) では判定しない。
    -- 起動画面が著者一覧なら本体はファイルブラウザで起動する。
    if not self.ui
            or type(self.ui.addFileDialogButtons) ~= "function" then
        return
    end
    startup_authors_done = true
    if not self:startWithAuthorsSelected() then return end
    -- 索引の読み込み・著者集計は起動直後の init の中で同期実行
    -- せず、ファイルブラウザの初回描画と他の起動時処理が一段落
    -- するまで少し遅らせる (表示自体は従来通り)。予約に失敗
    -- したら表示しない (同期実行へは戻さない)。
    defer_after(0.5, function()
        -- 遅延の間に本を開いて読書中になっていたら、著者一覧を
        -- 読書画面へ割り込ませず、本を閉じた後に表示する。
        show_when_not_reading(function()
        safe_call(function()
            if not essential_ok() then return end
            local ok, index = pcall(function()
                return self:loadIndex()
            end)
            if not ok or not index or type(index.books) ~= "table"
                    or #index.books == 0 then
                if not ok then
                    logger.warn(
                        "BookSearch: startup authors loadIndex failed",
                        index)
                end
                return
            end
            local groups = BookSearch.filterAuthorGroups(
                self:authorGroups(index), 2)
            if #groups == 0 then return end
            self:showAuthors(1, false, { min_books = 2 })
        end, "起動時の著者一覧の表示")
        end)
    end)
end

-- 自由順の著書一覧から本を開くときに、その並びを覚える。
-- ordered_books は自由順の全作品。失敗しても本を開く処理は止めない。
function BookSearch:rememberOpenNextChain(book, author_name, ordered_books)
    local ok, err = pcall(function()
        self:reloadOrders()
        local entries = {}
        for _, candidate in ipairs(ordered_books or {}) do
            if type(candidate) == "table"
                    and type(candidate.path) == "string" then
                entries[#entries + 1] = {
                    path = candidate.path,
                    title = sanitize_text(candidate.title, 200),
                }
            end
        end
        if #entries == 0 then
            self._open_next_chain = nil
        else
            self._open_next_chain = {
                author_name = sanitize_text(author_name, 100),
                sort_mode = "manual",
                current_path = book.path,
                entries = entries,
                saved_at = os.time(),
            }
        end
        self:saveOrderFile()
    end)
    if not ok then
        logger.warn("BookSearch: open-next chain save failed", err)
    end
end

-- 自由順以外 (名前順・更新順・読書履歴順・検索結果) から開いた場合は対象外にする
function BookSearch:clearOpenNextChain()
    local ok, err = pcall(function()
        self:reloadOrders()
        if self._open_next_chain ~= nil then
            self._open_next_chain = nil
            self:saveOrderFile()
        end
    end)
    if not ok then
        logger.warn("BookSearch: open-next chain clear failed", err)
    end
end

-- 著書一覧を開いた著者と日時を記録する (履歴順用)。
-- 同じ秒に続けて開いても順序が分かるよう通し番号も付ける。
-- 記録に失敗しても著書一覧の表示は止めない。
-- 戻り値: 記録できたか
function BookSearch:recordAuthorOpened(author_name, opened_at)
    if type(author_name) ~= "string" or author_name == ""
            or author_name == BookSearch.UNKNOWN_AUTHOR_NAME then
        return false
    end
    local ok, err = pcall(function()
        local history = self:loadAuthorHistory()
        self._author_history_seq = (self._author_history_seq or 0) + 1
        history[BookSearch.authorOrderKey(author_name)] = {
            name = sanitize_text(author_name, 100),
            last_opened = type(opened_at) == "number" and opened_at
                or os.time(),
            seq = self._author_history_seq,
        }
        self:saveOrderFile()
    end)
    if not ok then
        logger.warn("BookSearch: author history save failed", err)
        return false
    end
    return true
end

function BookSearch:savedOrderEntries(author_name)
    local record = self:loadOrders()[BookSearch.authorOrderKey(author_name)]
    if type(record) == "table" and type(record.entries) == "table" then
        return record.entries
    end
    return nil
end

function BookSearch:saveAuthorOrder(author_name, ordered_books)
    local entries = {}
    for _, book in ipairs(ordered_books) do
        entries[#entries + 1] = {
            path = book.path,
            title = sanitize_text(book.title, 200),
            authors = sanitize_text(book.authors, 1000, true),
        }
    end
    local orders = self:loadOrders()
    orders[BookSearch.authorOrderKey(author_name)] = {
        name = sanitize_text(author_name, 100),
        entries = entries,
    }
    self:saveOrderFile()
end

-- opts: { position=番号, total=総数, reorder=並び替えモードか,
--         on_move=function() 移動ダイアログを開く end,
--         chain_author=著者名, chain_books=自由順の全作品
--         (自由順表示の著書一覧からのみ渡す),
--         mandatory_time_set=true のときは右端 (一番後ろ) の
--         日時に mandatory_time (epoch秒、不明なら nil) を使う
--         (読書履歴順では最後に読んだ日時) }
function BookSearch:bookItem(book, opts)
    opts = opts or {}
    local date_time
    if opts.mandatory_time_set then
        date_time = opts.mandatory_time
    else
        -- 更新日は表示時にファイルから取る。取れなければ索引の
        -- 値を使う。
        if type(book.path) == "string" then
            local ok, value = pcall(lfs.attributes, book.path,
                "modification")
            if ok and type(value) == "number" then
                date_time = value
            end
        end
        if not date_time and type(book.mtime) == "number" then
            date_time = book.mtime
        end
    end
    local text = BookSearch.displayTitle(book)
    local mandatory = BookSearch.formatMandatory(
        self:progressOf(book), date_time)
    if opts.position then
        -- 手動順・並び替えモードでは番号を付けて作品順を見えるようにする
        text = string.format("%d. %s", opts.position, text)
        if opts.reorder then
            mandatory = string.format("%d / %d", opts.position,
                opts.total or opts.position)
        end
    end
    local item = {
        text = text,
        mandatory = mandatory,
        _book = book,
        callback = function()
            if opts.reorder and opts.on_move then
                -- 並び替えモードではタップで移動ダイアログを開く
                opts.on_move()
                return
            end
            -- 読了後に次の作品を開く対象は、自由順の著書一覧から
            -- 開いた場合だけ。それ以外から開いたら対象外に戻す。
            if opts.chain_author and opts.chain_books then
                self:rememberOpenNextChain(book, opts.chain_author,
                    opts.chain_books)
            else
                self:clearOpenNextChain()
            end
            -- タップ処理の中でMenuを閉じると表示が壊れる経路がある
            -- ため、次のティックで開く (openBook側でもさらに遅らせる)
            defer(function() self:openBook(book) end)
        end,
    }
    return item
end

-- 本の移動ダイアログ (1つ上/下、先頭/末尾、番号指定)。
-- do_move(to) は移動先の番号を受け取り、保存と再表示を行う。
function BookSearch:showMoveDialog(book, position, total, do_move)
    local title = string.format("「%s」を移動（現在 %d / %d）",
        truncate_middle(BookSearch.displayTitle(book), 30), position, total)
    local function move(to)
        defer(function()
            safe_call(function() do_move(to) end, "並び替えの保存")
        end)
    end
    if not ButtonDialog then
        showInfo("このKOReaderでは移動ダイアログが使えません。", 5)
        return
    end
    local dialog
    local function button(text, to, enabled)
        return {
            text = text,
            enabled = enabled ~= false,
            callback = function()
                UIManager:close(dialog)
                move(to)
            end,
        }
    end
    dialog = ButtonDialog:new{
        title = title,
        buttons = {
            { button("1つ上へ", position - 1, position > 1),
              button("1つ下へ", position + 1, position < total) },
            { button("先頭へ", 1, position > 1),
              button("末尾へ", total, position < total) },
            {
                {
                    text = "番号を指定して移動",
                    callback = function()
                        UIManager:close(dialog)
                        defer(function()
                            self:promptMovePosition(book, position, total,
                                do_move)
                        end)
                    end,
                },
            },
            {
                {
                    text = "キャンセル",
                    callback = function() UIManager:close(dialog) end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

function BookSearch:promptMovePosition(book, position, total, do_move)
    local dialog
    dialog = InputDialog:new{
        title = string.format("移動先の番号（1〜%d、現在 %d）", total, position),
        input = tostring(position),
        input_hint = "番号",
        input_type = "number",
        buttons = {
            {
                {
                    text = "キャンセル",
                    id = "close",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = "移動",
                    is_enter_default = true,
                    callback = function()
                        local text = dialog:getInputText()
                        UIManager:close(dialog)
                        local to = tonumber(text)
                        if to then
                            defer(function()
                                safe_call(function() do_move(to) end,
                                    "並び替えの保存")
                            end)
                        else
                            showInfo("番号を入力してください。", 3)
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    if dialog.onShowKeyboard then dialog:onShowKeyboard() end
end

-- 論理的な一覧のスタック。一番上が現在表示中の一覧。
-- 物理Menuは1枚だけ使い回し、各entryは題名・項目・戻り先関係を
-- 保持する。書籍から開く場合はその作者だけの著者一覧entryを
-- 先に表示し、タップ後にその上へ著書一覧entryを積む。
function BookSearch:_menuStack()
    if type(self._menu_stack) ~= "table" then
        self._menu_stack = {}
    end
    return self._menu_stack
end

function BookSearch:_syncMenuRef()
    local stack = self:_menuStack()
    local top = stack[#stack]
    self._menu = top and top.menu or nil
end

-- 物理Menuが実際に表示中か。外部で閉じられた参照を再利用して
-- switchItemTable だけしても画面には出ないため、表示前に確認する。
function BookSearch:_isListMenuShown(menu)
    if not menu or self._list_menu ~= menu or self._list_menu_closed then
        return false
    end
    local window_stack = UIManager._window_stack
    if type(window_stack) ~= "table" then
        return true
    end
    for _, shown in ipairs(window_stack) do
        if shown == menu or shown.widget == menu then
            return true
        end
    end
    return false
end

-- 物理Menuを1回だけ閉じ、参照を必ず消す。論理スタックは呼び出し側で
-- 先に空にするか、closeList でまとめて空にする。
function BookSearch:_closePhysicalListMenu()
    local menu = self._list_menu
    self._list_menu = nil
    self._list_menu_closed = true
    self._menu = nil
    if menu then
        pcall(function() UIManager:close(menu) end)
    end
end

-- 一覧Menuを1枚作る (まだ表示しない)。
-- 重要: close_callback は設定しない。公式Menu:onMenuSelect は
-- 項目コールバックの直後に close_callback を無条件で呼ぶため、
-- 遅延して著書一覧へ進む処理より先に一覧が閉じてしまう。
-- ×・戻るキー・スワイプは onClose → onCloseAllMenus、フッターの
-- 戻るボタンは onReturn を通るので、その2つだけを差し替える。
function BookSearch:_createListMenu(entry)
    local menu
    local function close_top()
        if menu and self._list_menu == menu then
            local stack = self:_menuStack()
            local top = stack[#stack]
            if top then
                safe_call(function() self:_onListClose(top) end,
                    "一覧を閉じる")
            end
        end
        return true
    end
    -- 本体標準に最も近い最小構成にする。covers_fullscreen /
    -- is_borderless / single_line / align_baselines / width / height /
    -- ui 等の追加指定は、Android描画スレッドのネイティブ
    -- クラッシュ切り分けのため外した (v1.18.0)。
    local opts = {
        title = entry.title,
        item_table = entry.items,
        is_popout = false,
        onMenuHold = function(_, item)
            local stack = self:_menuStack()
            local top = stack[#stack]
            if top and top.on_hold and item then
                safe_call(function() top.on_hold(item) end, "長押し操作")
            end
            return true
        end,
    }
    local ok, result = pcall(function() return Menu:new(opts) end)
    if not ok or not result then
        error("一覧画面を作れませんでした: " .. tostring(result))
    end
    menu = result
    menu.onCloseAllMenus = close_top
    menu.onReturn = close_top
    return menu
end

-- entry の一覧を表示する。既に物理Menuが表示中なら中身だけを
-- 差し替え、閉じられている参照なら作り直して表示する。
function BookSearch:_showEntryMenu(entry)
    local menu = self._list_menu
    if menu and self:_isListMenuShown(menu) then
        local ok, err = pcall(function()
            menu:switchItemTable(entry.title, entry.items, 1)
        end)
        if ok then
            entry.menu = menu
            entry.closed = false
            pcall(function() UIManager:setDirty(menu, "ui") end)
            return menu
        end
        logger.warn("BookSearch: switchItemTable failed", err)
        self:_closePhysicalListMenu()
    elseif menu then
        -- 既に閉じられたMenu参照。閉じ直さず捨てて作り直す。
        self._list_menu = nil
        self._list_menu_closed = true
        self._menu = nil
    end
    menu = self:_createListMenu(entry)
    local ok_show, show_err = pcall(function() UIManager:show(menu) end)
    if not ok_show then
        error("一覧画面を表示できませんでした: " .. tostring(show_err))
    end
    self._list_menu = menu
    self._list_menu_closed = false
    entry.menu = menu
    entry.closed = false
    return menu
end

-- 一番上の一覧から1つ戻る。同じ物理Menuの中身を前の一覧へ
-- 差し替えるだけなので、Menuの生成・破棄は行わない。
function BookSearch:_popEntry(entry)
    local stack = self:_menuStack()
    if stack[#stack] ~= entry then return end
    table.remove(stack)
    local prev = stack[#stack]
    if not prev then
        self:closeList()
        return
    end
    self:_showEntryMenu(prev)
    self:_syncMenuRef()
end

-- ×ボタン・戻るキー・フッターの戻るボタン共通の処理。
-- 自分の entry が一番上で下に一覧があれば1つ戻り、
-- 一番下ならその一覧だけ閉じる。既に外れた entry の
-- コールバックは何もしない (連鎖クローズ防止)。
function BookSearch:_onListClose(entry)
    local stack = self:_menuStack()
    if stack[#stack] ~= entry then return end
    if #stack > 1 then
        self:_popEntry(entry)
    else
        self:closeList()
    end
end

-- 論理entryを作る。ここではまだ描画しない。
function BookSearch:_makeListEntry(title, items, has_back, on_hold)
    local entry = {
        title = truncate_middle(title, 64),
        has_back = has_back and true or false,
        on_hold = on_hold,
    }
    entry.items = self:_displayItems(entry, items, entry.has_back)
    return entry
end

-- 一覧Menuを表示する。
--   replace=false: 論理スタックへ新しい一覧を積み、物理Menuの
--     中身をその一覧へ差し替える。
--   replace=true: 一番上の論理entryの中身だけ差し替える
--     (並び順・ページ切替用)。
function BookSearch:showList(title, items, back_state, replace, opts)
    if type(items) ~= "table" then items = {} end
    opts = opts or {}
    local stack = self:_menuStack()
    local has_back = back_state ~= nil
        or (not replace and #stack > 0)
    if replace and stack[#stack] then
        local entry = stack[#stack]
        entry.title = truncate_middle(title, 64)
        entry.has_back = has_back
        entry.on_hold = opts.on_hold
        entry.items = self:_displayItems(entry, items, has_back)
        self:_showEntryMenu(entry)
        self:_syncMenuRef()
        return entry
    end

    local entry = self:_makeListEntry(title, items, has_back,
        opts.on_hold)
    stack[#stack + 1] = entry
    local ok, err = pcall(function() self:_showEntryMenu(entry) end)
    if not ok then
        table.remove(stack)
        error(err)
    end
    self:_syncMenuRef()
    return entry
end

-- 表示用項目を作る。「← 戻る」は自分の entry を捕捉し、
-- その entry が一番上のときだけ1つ戻る。
function BookSearch:_displayItems(entry, items, has_back)
    local display_items = {}
    if has_back then
        display_items[#display_items + 1] = {
            text = "← 戻る",
            callback = function()
                safe_call(function() self:_popEntry(entry) end,
                    "前の一覧へ戻る")
            end,
        }
    end
    for _, item in ipairs(items) do
        if type(item) == "table" and type(item.text) == "string" then
            display_items[#display_items + 1] = item
        end
    end
    return display_items
end

-- 論理スタックと物理Menuを閉じる (本を開くとき・入口から開き直すとき)。
function BookSearch:closeList()
    local stack = self:_menuStack()
    for i = #stack, 1, -1 do stack[i] = nil end
    self:_closePhysicalListMenu()
end

-- 一覧の操作項目 (並び順切替・ページ切替等)。タップ処理の中で
-- 一覧を差し替えると表示が壊れる経路があるため、次の描画
-- タイミングへ遅らせる。stage を渡すとエラー表示付きで実行する。
local function deferred_item(text, mandatory, stage, fn)
    return {
        text = text,
        mandatory = mandatory,
        callback = function()
            defer(function()
                if stage then
                    safe_call(fn, stage)
                else
                    fn()
                end
            end)
        end,
    }
end

-- 本一覧を出す。多い場合は LIST_CHUNK 冊ごとに切り替える。
-- opts.author_name がある場合 (著書一覧) は、並び順を
-- 「名前順 / 自由 (手動順) / 更新順 (新しい順) / 読書履歴順」で
-- 切り替えられる。読書履歴順は最後に読んだ日の新しい順で、
-- 共有記録が無ければ読書履歴、それも無い本は後ろへ名前順。
--   - 先頭の「並び順: ○○ ▸」をタップすると次の並び順に切り替わり、
--     状態は著者ごとに記憶される。切り替えても手動順は消えない
--   - 「⇅ 並び替える」で並び替えモード (自由順の編集) に入り、
--     本をタップ (通常表示では長押し) すると移動ダイアログが出る
--   - 並び替えを始めたら表示は自由順になる
-- 検索結果 (author_name なし) は「名前順 / 更新順」の切り替えのみで、
-- 状態は検索結果用に記憶される。
function BookSearch:showBookList(title, books, back_state, offset, replace, opts)
    offset = offset or 1
    opts = opts or {}
    if type(books) ~= "table" or #books == 0 then
        showInfo("該当する本がありませんでした。", 4)
        return
    end
    local author_name = opts.author_name
    local reorder = opts.reorder and author_name ~= nil or false
    -- 自由順 (手動順) は必要なときだけ構築する。自由順表示・
    -- 並び替え・長押し移動のときだけ applySavedOrder を走らせ、
    -- 名前順・更新順・読書履歴順の表示では作らない。
    local saved_entries = author_name
        and self:savedOrderEntries(author_name) or nil
    local manual_ordered, manual_built = nil, false
    local has_manual_order = nil -- nil は未判定
    local function get_manual_order()
        if not manual_built then
            manual_built = true
            manual_ordered, has_manual_order =
                BookSearch.applySavedOrder(books, saved_entries)
        end
        return manual_ordered
    end
    -- 保存済み自由順が1冊でも当たるかだけを、順序を作らずに判定する
    -- (既定の並び順と「自由順を編集／作る」表示用)。
    local function check_has_manual_order()
        if has_manual_order ~= nil then return has_manual_order end
        if not saved_entries or #saved_entries == 0 then
            has_manual_order = false
            return false
        end
        local by_path, by_title_author = {}, {}
        for _, book in ipairs(books) do
            if type(book) == "table" and type(book.path) == "string" then
                by_path[book.path] = true
                local key = title_key_of(book) .. "\n"
                    .. authors_key_of(book)
                if by_title_author[key] == nil then
                    by_title_author[key] = true
                else
                    by_title_author[key] = false
                end
            end
        end
        has_manual_order = false
        for _, entry in ipairs(saved_entries) do
            if type(entry) == "table" then
                if type(entry.path) == "string"
                        and by_path[entry.path] then
                    has_manual_order = true
                    break
                end
                local key = BookSearch.normalize(entry.title) .. "\n"
                    .. BookSearch.normalize(entry.authors)
                if by_title_author[key] then
                    has_manual_order = true
                    break
                end
            end
        end
        return has_manual_order
    end
    local sort_mode
    if reorder then
        sort_mode = "manual"
    elseif author_name then
        sort_mode = self:authorSortMode(author_name,
            check_has_manual_order)
    else
        sort_mode = self:searchSortMode()
    end
    local ordered
    local lastread_lookup = nil
    if sort_mode == "manual" then
        ordered = get_manual_order()
    elseif sort_mode == "updated" then
        ordered = BookSearch.sortBooksByUpdated(books, function(book)
            local ok, value = pcall(lfs.attributes, book.path, "modification")
            if ok and type(value) == "number" then return value end
            return nil
        end)
    elseif sort_mode == "lastread" then
        -- 並び替えと右端 (一番後ろ) の最後に読んだ日時の表示で
        -- 同じ判定を使うため、lookup は1回だけ作る。
        lastread_lookup = BookSearch.makeLastReadLookup()
        ordered = BookSearch.sortBooksByLastRead(books,
            lastread_lookup)
    else
        ordered = BookSearch.sortBooksByName(books)
    end
    local total = #ordered
    if total == 0 then
        showInfo("該当する本がありませんでした。", 4)
        return
    end
    if offset > total then offset = math.max(1, total - LIST_CHUNK + 1) end
    if offset < 1 then offset = 1 end
    local last = math.min(total, offset + LIST_CHUNK - 1)

    local function show_again(new_offset, new_opts)
        self:showBookList(title, books, back_state, new_offset, true,
            new_opts or opts)
    end

    -- 自由順の中で移動して保存し、自由順表示で再表示する。
    -- 移動先が今のページ範囲外なら、その本が見えるページへ移る。
    local function do_move(from, to)
        local moved, new_position = BookSearch.moveInList(
            get_manual_order(), from, to)
        if not moved then return end
        self:saveAuthorOrder(author_name, moved)
        -- 並び替えを始めたら表示は自由順にする (状態も記憶する)
        self:setSortMode(BookSearch.authorOrderKey(author_name), "manual")
        local new_offset = offset
        if new_position < offset or new_position > last then
            new_offset = math.floor((new_position - 1) / LIST_CHUNK)
                * LIST_CHUNK + 1
        end
        show_again(new_offset,
            { author_name = author_name, reorder = reorder })
    end
    -- book の自由順での位置で移動ダイアログを開く。
    -- 名前順・更新順・読書履歴順で表示中でも、編集対象は自由順。
    local function open_move_dialog(book)
        for i, candidate in ipairs(get_manual_order()) do
            if candidate == book then
                self:showMoveDialog(book, i, total, function(to)
                    do_move(i, to)
                end)
                return
            end
        end
    end

    local items = {}
    if total > 1 then
        if reorder then
            items[#items + 1] = deferred_item(
                "✓ 並び替えを終わる", "自由・タップで移動",
                "著書一覧の表示", function()
                    show_again(offset, { author_name = author_name })
                end)
        else
            -- 並び順切り替えボタン。タップで次の並び順へ循環する。
            -- 手動順そのものは消えず、切り替え状態だけが保存される。
            local next_mode = BookSearch.nextSortMode(sort_mode,
                author_name ~= nil)
            items[#items + 1] = deferred_item(
                string.format("並び順: %s ▸",
                    BookSearch.SORT_LABELS[sort_mode]),
                string.format("次は%s",
                    BookSearch.SORT_LABELS[next_mode]),
                "並び順の切り替え", function()
                    self:setSortMode(author_name
                        and BookSearch.authorOrderKey(author_name)
                        or BookSearch.SEARCH_SORT_KEY, next_mode)
                    show_again(1, opts)
                end)
            if author_name then
                items[#items + 1] = deferred_item(
                    "⇅ 並び替える",
                    check_has_manual_order()
                        and "自由順を編集" or "自由順を作る",
                    "並び替えモードの表示", function()
                        -- 並び替えを始めたら表示は自由順にする
                        self:setSortMode(
                            BookSearch.authorOrderKey(author_name),
                            "manual")
                        show_again(offset,
                            { author_name = author_name,
                              reorder = true })
                    end)
            end
        end
    end
    if offset > 1 then
        items[#items + 1] = deferred_item(
            string.format("← 前の %d 冊", LIST_CHUNK), nil,
            "本一覧の表示", function()
                show_again(math.max(1, offset - LIST_CHUNK))
            end)
    end
    for i = offset, last do
        local book = ordered[i]
        items[#items + 1] = self:bookItem(book, {
            position = (reorder or sort_mode == "manual") and i or nil,
            total = total,
            reorder = reorder,
            on_move = author_name and function()
                open_move_dialog(book)
            end or nil,
            chain_author = (author_name and sort_mode == "manual"
                and not reorder) and author_name or nil,
            chain_books = (author_name and sort_mode == "manual"
                and not reorder) and get_manual_order() or nil,
            mandatory_time_set = sort_mode == "lastread",
            mandatory_time = lastread_lookup
                and lastread_lookup(book) or nil,
        })
    end
    if last < total then
        items[#items + 1] = deferred_item(
            string.format("次の %d 冊 →（残り %d 冊）",
                LIST_CHUNK, total - last), nil,
            "本一覧の表示", function()
                show_again(last + 1)
            end)
    end
    local list_title = string.format("%s（%d 冊）", title, total)
    if reorder then
        list_title = string.format("並び替え: %s（%d 冊）", title, total)
    end
    if total > LIST_CHUNK then
        list_title = string.format("%s（%d〜%d / %d 冊）",
            reorder and ("並び替え: " .. title) or title,
            offset, last, total)
    end
    -- 通常表示でも長押しで移動ダイアログを出せるようにする
    -- (名前順・更新順・読書履歴順で表示中でも自由順を編集できる)
    local on_hold = nil
    if author_name and total > 1 and not reorder then
        on_hold = function(item)
            if type(item) ~= "table" or not item._book then return end
            open_move_dialog(item._book)
        end
    end
    self:showList(list_title, items, back_state, replace,
        { on_hold = on_hold })
end

-- 著者一覧の題名と項目だけを作る。ここでは描画しない。
-- opts.min_books を指定すると、その冊数以上の著者だけにする。
-- opts.only_author_name を指定すると、その作者だけを表示する
-- (書籍から開いたとき用)。索引に居ない場合は
-- opts.only_author_books を使ってその作者の項目だけを作る。
-- 戻り値: title, items / nil, reason ("index" または "empty")
function BookSearch:_buildAuthorsList(offset, opts)
    opts = opts or {}
    local min_books = tonumber(opts.min_books)
    local index = self:loadIndex()
    if not index then
        return nil, "index"
    end
    local groups = self:authorGroups(index)
    if opts.only_author_name then
        local only_key = BookSearch.normalize(opts.only_author_name)
        local only_groups = {}
        for _, group in ipairs(groups) do
            if (group._key or BookSearch.normalize(group.name))
                    == only_key then
                only_groups[#only_groups + 1] = group
                break
            end
        end
        if #only_groups == 0
                and type(opts.only_author_books) == "table"
                and #opts.only_author_books > 0 then
            only_groups[1] = {
                name = opts.only_author_name,
                books = opts.only_author_books,
                _key = only_key,
            }
        end
        groups = only_groups
    elseif min_books and min_books > 1 then
        groups = BookSearch.filterAuthorGroups(groups, min_books)
    end
    if #groups == 0 then
        return nil, "empty"
    end
    -- 並び順 (名前順 / 履歴順 / 冊数順) を切り替えボタンで選べる。
    -- 履歴順は最後に著書一覧を開いた著者が先頭に来る。
    -- 切り替え状態は記憶され、次回表示時も同じ並び順になる。
    local author_sort_mode = self:authorListSortMode()
    groups = BookSearch.sortAuthorGroups(groups, author_sort_mode,
        self:loadAuthorHistory())
    local total = #groups
    offset = offset or 1
    if offset > total then offset = math.max(1, total - LIST_CHUNK + 1) end
    if offset < 1 then offset = 1 end
    local last = math.min(total, offset + LIST_CHUNK - 1)
    local list_title
    if opts.only_author_name then
        list_title = "著者一覧（その作者のみ）"
    elseif min_books and min_books > 1 then
        list_title = string.format("著者一覧（%d冊以上・%d 人）",
            min_books, total)
        if total > LIST_CHUNK then
            list_title = string.format(
                "著者一覧（%d冊以上・%d〜%d / %d 人）",
                min_books, offset, last, total)
        end
    else
        list_title = string.format("著者一覧（%d 人）", total)
        if total > LIST_CHUNK then
            list_title = string.format("著者一覧（%d〜%d / %d 人）",
                offset, last, total)
        end
    end
    local items = {}
    if total > 1 then
        -- 並び順切り替えボタン。タップで次の並び順へ循環する
        -- (著書一覧の切り替えボタンと同じ操作感)。
        local next_mode = BookSearch.nextAuthorSortMode(author_sort_mode)
        items[#items + 1] = deferred_item(
            string.format("並び順: %s ▸",
                BookSearch.AUTHOR_SORT_LABELS[author_sort_mode]),
            string.format("次は%s",
                BookSearch.AUTHOR_SORT_LABELS[next_mode]),
            "著者一覧の並び順の切り替え", function()
                self:setAuthorListSortMode(next_mode)
                self:showAuthors(1, true, opts)
            end)
    end
    if offset > 1 then
        items[#items + 1] = deferred_item(
            string.format("← 前の %d 人", LIST_CHUNK), nil, nil,
            function()
                self:showAuthors(math.max(1, offset - LIST_CHUNK),
                    true, opts)
            end)
    end
    for i = offset, last do
        local group = groups[i]
        items[#items + 1] = {
            text = truncate_middle(group.name, 48),
            mandatory = string.format("%d 冊", #group.books),
            callback = function()
                -- タップ反転の再描画が終わってから、同じ物理Menuの
                -- 中身を著書一覧へ差し替える。close_callback を
                -- 設定していないため、この遅延の間に一覧は閉じない。
                defer_after(0.2, function()
                    safe_call(function()
                        self:recordAuthorOpened(group.name)
                        self:showBookList(group.name, group.books,
                            true, 1, false,
                            { author_name = group.name })
                    end, "著書一覧の表示")
                end)
            end,
        }
    end
    if last < total then
        items[#items + 1] = deferred_item(
            string.format("次の %d 人 →（残り %d 人）",
                LIST_CHUNK, total - last), nil, nil,
            function()
                self:showAuthors(last + 1, true, opts)
            end)
    end
    return list_title, items
end

function BookSearch:showAuthors(offset, replace, opts)
    local min_books = opts and tonumber(opts.min_books) or nil
    local shown_entry
    safe_call(function()
        local list_title, items_or_reason =
            self:_buildAuthorsList(offset, opts)
        if not list_title then
            if items_or_reason == "index" then
                showInfo("索引が読み込めませんでした。\n"
                    .. "「索引を削除して作り直す」を試してください。", 6)
            elseif min_books and min_books > 1 then
                showInfo(string.format(
                    "著書が%d冊以上ある著者はいません。", min_books), 5)
            else
                showInfo("索引に本がありません。\n索引を再スキャンしてください。", 5)
            end
            return
        end
        if not replace then
            -- 入口から開く場合は、残っていた古い一覧を片付ける
            self:closeList()
        end
        shown_entry = self:showList(list_title, items_or_reason, nil,
            replace)
    end, "著者一覧の表示")
    return shown_entry
end

-- 長押しダイアログを閉じる。表示元 (ファイルブラウザ / 履歴 /
-- コレクション) ごとに保持場所が違うため、候補をすべて試す。
function BookSearch:closeFileDialog()
    local owners = {}
    if self.ui then
        for _, key in ipairs({ "file_chooser", "history",
                "collections" }) do
            if self.ui[key] then owners[#owners + 1] = self.ui[key] end
        end
    end
    -- 候補をすべて閉じると、既に閉じた古いダイアログ参照まで
    -- UIManager:close してしまう。実際に表示中 (_window_stack内)
    -- のものだけを1回閉じ、参照も消して再利用しない。
    local window_stack = UIManager._window_stack
    local closed = {}
    for _, owner in ipairs(owners) do
        local dialog = owner.file_dialog
        if dialog and not closed[dialog] then
            local is_shown = type(window_stack) ~= "table"
            if type(window_stack) == "table" then
                for _, shown in ipairs(window_stack) do
                    if shown == dialog or shown.widget == dialog then
                        is_shown = true
                        break
                    end
                end
            end
            if is_shown then
                closed[dialog] = true
                pcall(function() UIManager:close(dialog) end)
            end
            owner.file_dialog = nil
        end
    end
end

-- 索引からパス一致する本を探す (実パス表記の違いも吸収)。
function BookSearch:findInIndex(index, file)
    if type(index) ~= "table" or type(index.books) ~= "table" then
        return nil
    end
    -- まずパス文字列の一致で探し、無ければ実パスで比べる
    -- (canonical を全書籍に掛けない)。
    for _, book in ipairs(index.books) do
        if book.path == file then return book end
    end
    local target = canonical(file)
    for _, book in ipairs(index.books) do
        if canonical(book.path) == target then
            return book
        end
    end
    return nil
end

-- 書籍から開く場合は、その作者だけを表示した著者一覧を出す。
-- ツールから開く場合と同じく作者をタップして著書一覧へ進むため、
-- ここでは自動で著書一覧へ進まない。索引にその著者が居なければ、
-- 長押しした本だけを持つその作者の項目を表示する。
function BookSearch:openAuthorBookList(index, author_name, fallback_book,
        replace_authors)
    local groups = self:authorGroups(index)
    local key = BookSearch.normalize(author_name)
    local target_name, target_books
    for _, group in ipairs(groups) do
        if (group._key or BookSearch.normalize(group.name)) == key then
            target_name, target_books = group.name, group.books
            break
        end
    end
    if not target_books and fallback_book then
        target_name, target_books = author_name, { fallback_book }
    end
    if not target_books then return false end

    local authors_entry = self:showAuthors(nil, replace_authors, {
        only_author_name = target_name,
        only_author_books = target_books,
    })
    if not authors_entry then
        -- 著者一覧を出せない場合だけ、著書一覧を直接表示する。
        self:recordAuthorOpened(target_name)
        self:showBookList(target_name, target_books, true, 1, false,
            { author_name = target_name })
    end
    return true
end

-- ファイルブラウザで長押しした本の、同作者の著書一覧を開く。
-- 著者は 長押しダイアログのbook_props → 索引 → メタデータ取得
-- の順で決める。共著の場合は著者を選ぶ一覧を先に出す。
function BookSearch:showSameAuthorBooks(file, book_props)
    if not essential_ok() then return end
    self:withIndex(function()
        safe_call(function()
            local index = self:loadIndex()
            local indexed_book = self:findInIndex(index, file)
            local authors_text
            if type(book_props) == "table"
                    and type(book_props.authors) == "string"
                    and book_props.authors ~= "" then
                authors_text = book_props.authors
            elseif indexed_book and indexed_book.authors ~= "" then
                authors_text = indexed_book.authors
            else
                local _title, fetched = self:fetchMetadata(file)
                authors_text = fetched
            end
            local names = BookSearch.splitAuthors(authors_text)
            if #names == 0 then
                showInfo("この本の著者が分かりませんでした。\n"
                    .. "メタデータに著者が無い本では使えません。\n"
                    .. "索引を再スキャンすると直る場合があります。", 6)
                return
            end
            local fallback_book = indexed_book or {
                path = file,
                title = sanitize_text(
                    (type(book_props) == "table" and book_props.title)
                    or stem_of(file), 200),
                authors = authors_text,
            }
            local had_list = #self:_menuStack() > 0
            self:closeList()
            local function open_list()
            if #names == 1 then
                self:openAuthorBookList(index, names[1], fallback_book)
                return
            end
            -- 共著: どの著者の一覧か選んでもらう。選択後はこの
            -- 選択画面を戻り先に残さず、選んだ作者だけの著者一覧を
            -- 表示する。そこでもう一度作者をタップして著書一覧へ進む。
            local items = {}
            for _, name in ipairs(names) do
                items[#items + 1] = {
                    text = truncate_middle(name, 48),
                    callback = function()
                        defer_after(0.2, function()
                            safe_call(function()
                                -- 選択画面のentryを、その作者だけの
                                -- 著者一覧へ差し替える。
                                self:openAuthorBookList(index, name,
                                    fallback_book, true)
                            end, "著書一覧の表示")
                        end)
                    end,
                }
            end
            self:showList("著者を選んでください", items)
            end
            if had_list then
                defer_after(0.2, function()
                    safe_call(open_list, "同作者の著書一覧の表示")
                end)
            else
                open_list()
            end
        end, "同作者の著書一覧の表示")
    end)
end

local SEARCH_LABELS = {
    title = "題名で検索",
    authors = "著者名で検索",
    all = "題名・著者・ファイル名で検索",
}

function BookSearch:promptSearch(field)
    local dialog
    dialog = InputDialog:new{
        title = SEARCH_LABELS[field] or "検索",
        input_hint = "検索語（部分一致）",
        buttons = {
            {
                {
                    text = "キャンセル",
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = "検索",
                    is_enter_default = true,
                    callback = function()
                        local query = dialog:getInputText()
                        UIManager:close(dialog)
                        if query and query ~= "" then
                            -- ダイアログを閉じ終わってから結果一覧を出す
                            defer(function() self:doSearch(query, field) end)
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function BookSearch:doSearch(query, field)
    safe_call(function()
        local index = self:loadIndex()
        if not index then
            showInfo("索引が読み込めませんでした。\n"
                .. "「索引を削除して作り直す」を試してください。", 6)
            return
        end
        local results = BookSearch.searchBooks(index.books, query, field)
        if #results == 0 then
            showInfo(string.format("「%s」に該当する本が\nありませんでした。",
                truncate_middle(query, 40)), 4)
            return
        end
        self:closeList()
        self:showBookList(
            string.format("「%s」の検索結果", truncate_middle(query, 40)),
            results)
    end, "検索結果の表示")
end

-- 現在の本を読了状態にする (次の作品を開く場合に使う)。
-- ui は読書画面 (ReaderUI)。失敗しても開く処理は続ける。
function BookSearch:markCurrentFinished(ui)
    pcall(function()
        local doc_settings = (ui and ui.doc_settings)
            or (self.ui and self.ui.doc_settings)
        if not doc_settings
                or type(doc_settings.readSetting) ~= "function"
                or type(doc_settings.saveSetting) ~= "function" then
            return
        end
        local summary = doc_settings:readSetting("summary")
        if type(summary) ~= "table" then summary = {} end
        summary.status = "complete"
        summary.modified = os.date("%Y-%m-%d", os.time())
        doc_settings:saveSetting("summary", summary)
        if type(doc_settings.flush) == "function" then
            doc_settings:flush()
        end
    end)
end

-- 次の作品を開く。chain の現在位置も次へ進めて保存するので、
-- 次の作品を読み終わったらさらにその次へつながる。
function BookSearch:openNextInChain(chain, next_entry, ui)
    self:markCurrentFinished(ui)
    local ok, err = pcall(function()
        self:reloadOrders()
        local saved = self._open_next_chain
        if type(saved) == "table" then
            saved.current_path = next_entry.path
            saved.saved_at = os.time()
            self:saveOrderFile()
        end
    end)
    if not ok then
        logger.warn("BookSearch: open-next chain update failed", err)
    end
    self:openBook({ path = next_entry.path, title = next_entry.title })
end

-- 読了時の文脈 (自由順の次の作品) を用意する。対象外・設定
-- オフ・最後の作品・次のファイルが無い場合は nil (最後の作品と
-- ファイル無しの知らせはここで出す)。
function BookSearch:endOfBookContext(current_path)
    if type(current_path) ~= "string" then return nil end
    self:reloadOrders()
    local mode = self:openNextMode()
    if mode == "off" then return nil end
    local chain = self._open_next_chain
    local next_entry, position, total =
        BookSearch.nextInChain(chain, current_path)
    if not position then return nil end -- 対象外の本
    if not next_entry then
        -- 自由順の最後の作品。本体の読了ダイアログに任せつつ
        -- その旨だけ知らせる (同じ本で繰り返し出さない)。
        if self._open_next_last_notified ~= current_path then
            self._open_next_last_notified = current_path
            defer(function()
                showInfo("自由順の最後の作品です。", 4)
            end)
        end
        return nil
    end
    -- 次の作品のファイルが無ければ、その先の存在する作品を探す
    local skipped = 0
    while next_entry and not is_file(next_entry.path) do
        skipped = skipped + 1
        local following, following_position =
            BookSearch.nextInChain(chain, next_entry.path)
        if not following then
            defer(function()
                showInfo("次の作品のファイルが見つかりませんでした。", 5)
            end)
            return nil
        end
        next_entry = following
        position = following_position
    end
    return {
        mode = mode,
        chain = chain,
        next_entry = next_entry,
        position = position,
        total = total,
        skipped = skipped,
        title = BookSearch.displayTitle(next_entry),
    }
end

-- 本体の読了ダイアログ (「文書の最後に到達しました」) の
-- ボタン行を整える:
--   * 「ファイル削除」項目を取り除く
--   * 次の作品がある場合は「次のファイルを開く」を題名入りの
--     大きなボタン (1行まるごと・2行表示) にして先頭へ置き、
--     自由順の次の作品を開く動作に差し替える
-- next_label が nil の場合は削除項目の除去だけを行う。
function BookSearch.transformEndOfBookButtons(buttons, next_label,
        on_open_next)
    if type(buttons) ~= "table" then return buttons end
    local function button_text(button)
        if type(button) ~= "table" then return nil end
        if type(button.text) == "string" then return button.text end
        if type(button.text_func) == "function" then
            local ok, text = pcall(button.text_func)
            if ok and type(text) == "string" then return text end
        end
        return nil
    end
    local function is_delete_button(text)
        return text ~= nil
            and ((text:find("ファイル", 1, true)
                    and text:find("削除", 1, true))
                or text:find("Delete file", 1, true) ~= nil)
    end
    local function is_next_button(text)
        return text ~= nil
            and (text:find("次のファイル", 1, true) ~= nil
                or text:find("Open next file", 1, true) ~= nil)
    end
    local rows = {}
    local next_button = nil
    for _, row in ipairs(buttons) do
        if type(row) == "table" then
            local kept = {}
            for _, button in ipairs(row) do
                local text = button_text(button)
                if is_delete_button(text) then
                    -- ファイル削除は項目から消す
                elseif next_label and is_next_button(text)
                        and not next_button then
                    next_button = {}
                    for key, value in pairs(button) do
                        next_button[key] = value
                    end
                else
                    kept[#kept + 1] = button
                end
            end
            if #kept > 0 then rows[#rows + 1] = kept end
        end
    end
    if next_label then
        if not next_button then next_button = {} end
        next_button.text = next_label
        next_button.text_func = nil
        next_button.enabled = true
        -- 大きく見せる: 1行まるごと + 題名の2行目 + 大きめ文字
        -- (文字サイズ指定が本体側で上書きされる環境でも、
        -- 行の広さと2行表示で大きくなる)。
        next_button.text_font_size = 24
        next_button.callback = on_open_next
        table.insert(rows, 1, { next_button })
    end
    return rows
end

-- 本体の読了ダイアログへの割り込み。ReaderStatus:onEndOfBook が
-- ButtonDialog を作る間だけ、その参照 (upvalue) を包んで
-- ボタン行を整える。独自の「次の作品を開きますか」ポップアップ
-- は出さず、本体のダイアログに一本化する。
local end_dialog_plugin = nil
local end_dialog_patch_installed = false

-- 書籍を開いた直後の誤表示防止。次の作品へ移動した後に
-- ファイルブラウザ経由で別の書籍を開くと、開いた直後に
-- 「文書の最後に到達しました」が出てしまうことがある
-- (位置復元や遅れて届く EndOfBook イベントが原因とみられる)。
-- 開いてから3秒以内の EndOfBook は出さない。最後のページで
-- ページ送りすれば、その後は通常通り出る。
local reader_ready_path = nil
local reader_ready_at = nil

local function end_of_book_too_soon(current_path)
    return type(current_path) == "string"
        and reader_ready_path == current_path
        and reader_ready_at ~= nil
        and now_seconds() - reader_ready_at < 3
end

function BookSearch:onReaderReady()
    is_reading = true
    local path = self.ui and self.ui.document
        and self.ui.document.file
    if type(path) == "string" then
        reader_ready_path = path
        reader_ready_at = now_seconds()
    end
end

function BookSearch:onCloseDocument()
    is_reading = false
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

function BookSearch:installEndOfBookDialogPatch()
    if not end_dialog_plugin
            or (self.ui and (self.ui.document
                or self.ui.doc_settings)) then
        end_dialog_plugin = self
    end
    if end_dialog_patch_installed then return true end
    local ok, ReaderStatus = pcall(require,
        "apps/reader/modules/readerstatus")
    if not ok or type(ReaderStatus) ~= "table"
            or type(ReaderStatus.onEndOfBook) ~= "function" then
        logger.warn("BookSearch: ReaderStatus unavailable",
            tostring(ReaderStatus))
        return false
    end
    if ReaderStatus._booksearch_end_dialog_patched then
        end_dialog_patch_installed = true
        return true
    end
    local orig_on_end = ReaderStatus.onEndOfBook
    local dialog_class, dialog_index =
        get_upvalue(orig_on_end, "ButtonDialog")
    if not dialog_class then
        dialog_class, dialog_index =
            get_upvalue(orig_on_end, "ButtonDialogTitle")
    end
    if type(dialog_class) ~= "table" or not dialog_index
            or not debug or not debug.setupvalue then
        logger.warn("BookSearch: end-of-book dialog class"
            .. " upvalue not found")
        return false
    end
    ReaderStatus.onEndOfBook = function(status_self, ...)
        local opened_path = status_self.ui
            and status_self.ui.document
            and status_self.ui.document.file
        if end_of_book_too_soon(opened_path) then
            logger.warn("BookSearch: suppressed end-of-book"
                .. " dialog right after opening", opened_path)
            return true
        end
        local plugin = end_dialog_plugin
        local context = nil
        if plugin then
            local ok_context, result = pcall(function()
                local current_path = status_self.ui
                    and status_self.ui.document
                    and status_self.ui.document.file
                return plugin:endOfBookContext(current_path)
            end)
            if ok_context then
                context = result
            else
                logger.warn("BookSearch: end-of-book context"
                    .. " failed", result)
            end
        end
        if context and context.mode == "auto" then
            -- 自動で開く設定ではダイアログ自体を出さない
            defer(function()
                safe_call(function()
                    plugin:openNextInChain(context.chain,
                        context.next_entry, status_self.ui)
                end, "次の作品を開く")
            end)
            return true
        end
        local dialog_ref = {}
        local next_label, on_open_next = nil, nil
        if context then
            next_label = string.format(
                "次のファイルを開く（%d / %d）\n『%s』%s",
                context.position + 1, context.total,
                truncate_middle(context.title, 40),
                context.skipped > 0 and string.format(
                    "\n（ファイルが無い %d 冊を飛ばしました）",
                    context.skipped) or "")
            on_open_next = function()
                if dialog_ref.dialog then
                    UIManager:close(dialog_ref.dialog)
                end
                defer(function()
                    safe_call(function()
                        plugin:openNextInChain(context.chain,
                            context.next_entry, status_self.ui)
                    end, "次の作品を開く")
                end)
            end
        end
        local wrapper = {
            new = function(_, args)
                if type(args) == "table"
                        and type(args.buttons) == "table" then
                    local ok_transform, rows = pcall(
                        BookSearch.transformEndOfBookButtons,
                        args.buttons, next_label, on_open_next)
                    if ok_transform and type(rows) == "table" then
                        args.buttons = rows
                    else
                        logger.warn("BookSearch: end-of-book"
                            .. " buttons transform failed", rows)
                    end
                end
                local dialog = dialog_class:new(args)
                dialog_ref.dialog = dialog
                return dialog
            end,
        }
        setmetatable(wrapper, { __index = dialog_class })
        debug.setupvalue(orig_on_end, dialog_index, wrapper)
        local ok_call, result = pcall(orig_on_end, status_self, ...)
        debug.setupvalue(orig_on_end, dialog_index, dialog_class)
        if not ok_call then error(result) end
        return result
    end
    ReaderStatus._booksearch_end_dialog_patched = true
    end_dialog_patch_installed = true
    return true
end

-- 読了検知。KOReader本体は最終ページの先へ進もうとしたときに
-- EndOfBook イベントを送る (ReaderPaging/ReaderRolling →
-- ReaderStatus が読了ダイアログを出す)。
-- 本体のダイアログへの割り込みが入っていれば、そちらで
-- 次の作品ボタンとファイル削除の除去を行うため、ここでは
-- 何もしない (独自の確認ポップアップは出さない)。
-- 割り込みが入っていない環境では、自動で開く設定だけここで
-- 処理し、確認設定では本体のダイアログに任せる。
function BookSearch:onEndOfBook()
    local opened_path = self.ui and self.ui.document
        and self.ui.document.file
    if end_of_book_too_soon(opened_path) then
        logger.warn("BookSearch: suppressed end-of-book"
            .. " right after opening", opened_path)
        return true
    end
    if end_dialog_patch_installed then return nil end
    local handled = false
    local ok, err = pcall(function()
        local current_path = self.ui and self.ui.document
            and self.ui.document.file
        local context = self:endOfBookContext(current_path)
        if not context or context.mode ~= "auto" then return end
        -- 短時間の二重発火 (ページ送り連打等) では繰り返さない
        local now = os.time()
        if self._open_next_prompted_path == current_path
                and self._open_next_prompted_at
                and now - self._open_next_prompted_at < 3 then
            handled = true
            return
        end
        self._open_next_prompted_path = current_path
        self._open_next_prompted_at = now
        handled = true
        defer(function()
            safe_call(function()
                self:openNextInChain(context.chain,
                    context.next_entry, self.ui)
            end, "次の作品を開く")
        end)
    end)
    if not ok then
        logger.warn("BookSearch: onEndOfBook failed", err)
        return nil
    end
    if handled then return true end
    return nil
end

function BookSearch:openBook(book)
    if type(book) ~= "table" or not is_file(book.path) then
        showInfo("ファイルが見つかりません。\n"
            .. truncate_middle(book and book.path or "", 80)
            .. "\n索引を再スキャンしてください。", 6)
        return
    end
    -- 先に一覧Menuを閉じ、次の描画タイミングで本を開く
    self:closeList()
    defer(function()
        safe_call(function()
            local ok, ReaderUI = pcall(require, "apps/reader/readerui")
            if not ok or not ReaderUI then
                showInfo("本を開けませんでした。", 4)
                return
            end
            -- Calibre検索と同じ手順: 読書画面への切替を準備してから開く
            local ok_event, Event = pcall(require, "ui/event")
            if ok_event and Event then
                UIManager:broadcastEvent(Event:new("SetupShowReader"))
            end
            ReaderUI:showReader(book.path)
        end, "本を開く")
    end)
end

return BookSearch
