--[[--
辞書の選択範囲を調整するプラグイン (dictselect)

本で単語や文字を選択して辞書を引いたとき、選択範囲が
ずれている・一部だけになっていることがある。辞書ポップアップに
ボタンを追加し、選択範囲を前後に1文字ずつ広げる/縮める調整と、
「単語全体」まで自動で広げる操作をして、辞書を引き直せるようにする。

ボタン (辞書ポップアップ内):
  左+1字 / 右+1字   選択範囲を左/右へ1文字広げる
  左-1字 / 右-1字   選択範囲の左端/右端を1文字戻す (縮める)
  単語全体          選択位置を含む単語全体まで広げる
                    (日本語は漢字だけ／カタカナだけの連続で判定し、
                     ひらがなでは広げない。英語は英字の連続)

仕組み:
  - ReaderDictionary:onLookupWord を包んで、辞書を引いた時点の
    選択範囲 (ReaderHighlight.selected_text の pos0/pos1/text) を控える。
  - ボタン追加は、新しい公式API ReaderDictionary:addToDictButtons が
    あればそれを使い、無ければ従来の onDictButtonsReady イベントで
    ボタン行を差し込む (vocabbuilder と同じ経路)。
  - 前後1文字の移動は crengine 文書の getPrevVisibleChar /
    getNextVisibleChar / getTextFromXPointers を使う。
    そのため対象は EPUB 等のリフロー文書 (rolling) のみ。
    PDF 等の固定レイアウト文書ではボタンは表示されない。
  - 調整後は選択範囲を更新し、ポップアップを閉じて
    ReaderDictionary:onLookupWord で引き直す。

制限:
  - 辞書ポップアップ内の定義文中の単語をタップして引いた場合は、
    本の選択範囲と対応しないためボタンは出ない。
  - 「単語全体」の日本語判定は、漢字だけの連続／カタカナだけの連続
    という単純な規則 (片側最大12文字まで)。ひらがな (助詞・送り仮名)
    では広げず、漢字とカタカナが混ざる場合は文字種の境目で止まる。
    ひらがなを選択している場合は広げないので、必要なら
    「左+1字」「右+1字」で調整する。

@module koplugin.DictSelect
--]]

-- 読み込み時のrequire失敗でプラグイン管理から消えないよう、
-- すべてpcallで守る (他の自作プラグインと同じ対策)。
local function stub_module()
    local stub = {}
    -- extend と new は同じ形 (テーブルに __index を付けて返す)
    local function extend(self, o)
        o = o or {}
        setmetatable(o, { __index = self })
        return o
    end
    stub.extend, stub.new = extend, extend
    setmetatable(stub, {
        __index = function() return function() return 0 end end,
        __call = function(_, o) return stub:new(o) end,
    })
    return stub
end

local load_errors = {}
local function safe_require(name)
    local ok, mod = pcall(require, name)
    if ok and mod ~= nil then return mod end
    load_errors[#load_errors + 1] = name
    return stub_module()
end

local logger = safe_require("logger")
if type(logger.warn) ~= "function" then
    logger = { warn = function() end, info = function() end,
        dbg = function() end, err = function() end }
end
local InfoMessage = safe_require("ui/widget/infomessage")
local UIManager = safe_require("ui/uimanager")
local WidgetContainer = safe_require("ui/widget/container/widgetcontainer")
if #load_errors > 0 then
    logger.warn("DictSelect: modules failed to load:",
        table.concat(load_errors, ", "))
end

local DictSelect = WidgetContainer:extend{
    name = "dictselect",
    is_doc_only = true, -- 読書中のみ
}

local SETTING_ENABLED = "dictselect_enabled"
local WORD_EXPAND_MAX = 12 -- 単語全体で片側に広げる最大文字数

----------------------------------------------------------------------
-- UTF-8 / 文字種判定 (純粋関数)
----------------------------------------------------------------------

local UTF8_CHAR = "[%z\1-\127\194-\244][\128-\191]*"

-- UTF-8文字列を1文字ずつの配列に分ける
local function utf8_chars(s)
    local chars = {}
    if type(s) ~= "string" then return chars end
    for ch in s:gmatch(UTF8_CHAR) do
        chars[#chars + 1] = ch
    end
    return chars
end

local function utf8_len(s)
    if type(s) ~= "string" then return 0 end
    local n = 0
    for _ in s:gmatch(UTF8_CHAR) do n = n + 1 end
    return n
end

-- 1文字 (UTF-8) のコードポイント
local function codepoint(ch)
    if not ch or ch == "" then return nil end
    local b1 = ch:byte(1)
    if b1 < 0x80 then return b1 end
    local cp, nbytes
    if b1 < 0xE0 then cp, nbytes = b1 - 0xC0, 2
    elseif b1 < 0xF0 then cp, nbytes = b1 - 0xE0, 3
    else cp, nbytes = b1 - 0xF0, 4 end
    for i = 2, nbytes do
        cp = cp * 0x40 + ((ch:byte(i) or 0x80) - 0x80)
    end
    return cp
end

-- 文字種: "kanji" / "katakana" / "hiragana" / "latin" / "digit"
--         / nil (句読点・空白等)
-- 「単語全体」は漢字だけ／カタカナだけの連続で判定するので、
-- 漢字とカタカナは別クラスにし、ひらがなでは広げない。
-- 上から順に当てる。ヵヶ (漢字) がカタカナ範囲に含まれるため、
-- 漢字の範囲をカタカナより先に置くこと。
local CLASS_RANGES = {
    { 0x3400, 0x4DBF, "kanji" },    -- 拡張A
    { 0x4E00, 0x9FFF, "kanji" },    -- CJK統合漢字
    { 0xF900, 0xFAFF, "kanji" },    -- 互換漢字
    { 0x3005, 0x3007, "kanji" },    -- 々 〆 〇
    { 0x30F5, 0x30F6, "kanji" },    -- ヵ ヶ (漢字と使う小書き)
    { 0x30A0, 0x30FF, "katakana" }, -- カタカナ (ー・ヽヾ含む、・は下で除く)
    { 0x31F0, 0x31FF, "katakana" }, -- カタカナ拡張
    { 0xFF66, 0xFF9D, "katakana" }, -- 半角カナ (ｰ含む)
    { 0x3040, 0x309F, "hiragana" },
    { 0x41, 0x5A, "latin" }, { 0x61, 0x7A, "latin" },
    { 0xC0, 0x24F, "latin" },       -- アクセント付きラテン
    { 0xFF21, 0xFF3A, "latin" },    -- 全角英大文字
    { 0xFF41, 0xFF5A, "latin" },    -- 全角英小文字
    { 0x30, 0x39, "digit" }, { 0xFF10, 0xFF19, "digit" },
}

local function char_class(ch)
    local cp = codepoint(ch)
    if not cp or cp == 0x30FB then return nil end -- ・ は単語内部の記号扱い
    for _, range in ipairs(CLASS_RANGES) do
        if cp >= range[1] and cp <= range[2] then return range[3] end
    end
    return nil
end

-- 単語内部に入り得る記号 (don't / well-known、カタカナ・ワード)。
-- その先も同じ文字種の場合だけ、まとめて取り込む。
local JOINERS = {
    latin = { ["'"] = true, ["’"] = true, ["-"] = true },
    katakana = { ["・"] = true, ["･"] = true },
}

-- その文字種で「単語全体」として広げてよいか
-- (ひらがなでは広げない: 助詞・送り仮名まで広がらないように)
local EXPANDABLE = {
    kanji = true, katakana = true, latin = true, digit = true,
}
local function is_expandable_class(class)
    return EXPANDABLE[class] == true
end

-- class の単語内部に入り得る記号か
local function is_joiner_for(class, ch)
    local joiners = JOINERS[class]
    return joiners ~= nil and joiners[ch] == true
end

----------------------------------------------------------------------
-- 設定・メニュー
----------------------------------------------------------------------

function DictSelect:isEnabled()
    local v = G_reader_settings
        and G_reader_settings:readSetting(SETTING_ENABLED)
    return v == nil or v == true -- 未設定は既定オン
end

function DictSelect:setEnabled(enabled)
    if G_reader_settings then
        G_reader_settings:saveSetting(SETTING_ENABLED, not not enabled)
    end
end

-- メニュー順序テーブルへ自分のキーを入れておく (表示位置の安定のため)
do
    local function insert_into_tools(order)
        if type(order) ~= "table" or type(order.tools) ~= "table" then
            return
        end
        for _, key in ipairs(order.tools) do
            if key == "dict_select" then return end
        end
        table.insert(order.tools, "dict_select")
    end
    local ok_r, reader_order = pcall(require, "ui/elements/reader_menu_order")
    if ok_r then insert_into_tools(reader_order) end
    local ok_s, MenuSorter = pcall(require, "ui/menusorter")
    if ok_s and type(MenuSorter) == "table"
            and type(MenuSorter.sort) == "function"
            and not MenuSorter._dictselect_patched then
        MenuSorter._dictselect_patched = true
        local orig_sort = MenuSorter.sort
        MenuSorter.sort = function(sorter, menu_items, order)
            pcall(insert_into_tools, order)
            return orig_sort(sorter, menu_items, order)
        end
    end
end

function DictSelect:addToMainMenu(menu_items)
    menu_items.dict_select = {
        text = "辞書の選択範囲調整",
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = "辞書ポップアップに調整ボタンを出す",
                checked_func = function() return self:isEnabled() end,
                callback = function()
                    self:setEnabled(not self:isEnabled())
                end,
            },
            {
                text = "使い方",
                callback = function()
                    UIManager:show(InfoMessage:new{
                        text = "本で単語を選択して辞書を引くと、"
                            .. "辞書ポップアップに調整ボタンが出ます。\n\n"
                            .. "左+1字 / 右+1字: 選択範囲を1文字広げる\n"
                            .. "左-1字 / 右-1字: 選択範囲を1文字縮める\n"
                            .. "単語全体: 単語全体まで広げる"
                            .. "（漢字だけ／カタカナだけの連続で判定。"
                            .. "ひらがなでは広がりません）\n\n"
                            .. "ボタンを押すと、その範囲で辞書を引き直します。\n"
                            .. "EPUB等のリフロー文書のみ対応です。",
                    })
                end,
            },
        },
    }
end

----------------------------------------------------------------------
-- 選択範囲の控えと調整
----------------------------------------------------------------------

-- 調整可能な状態か (有効・リフロー文書・選択範囲あり)
function DictSelect:canAdjust()
    if not self:isEnabled() or not self.ui or not self.ui.rolling then
        return false
    end
    local doc = self.ui.document
    if not doc
        or type(doc.getPrevVisibleChar) ~= "function"
        or type(doc.getNextVisibleChar) ~= "function"
        or type(doc.getTextFromXPointers) ~= "function" then
        return false
    end
    local sel = self.sel
    return sel ~= nil and sel.pos0 ~= nil and sel.pos1 ~= nil
        and type(sel.text) == "string" and sel.text ~= ""
end

-- 辞書を引いた時点の選択範囲を控える
function DictSelect:captureSelection(word, boxes)
    self.sel = nil
    if not self.ui or not self.ui.highlight then return end
    local st = self.ui.highlight.selected_text
    if type(st) ~= "table" or st.pos0 == nil or st.pos1 == nil
            or type(st.text) ~= "string" or st.text == "" then
        return
    end
    -- 定義文中の単語を引いた場合など、選択範囲と対応しない語は対象外。
    -- 本体側で句読点除去等が入るため、包含関係で緩く判定する。
    if type(word) == "string" and word ~= "" then
        local sel_text = st.text
        if not sel_text:find(word, 1, true)
                and not word:find(sel_text, 1, true) then
            return
        end
    end
    self.sel = {
        pos0 = st.pos0,
        pos1 = st.pos1,
        text = st.text,
        boxes = boxes or st.sboxes or st.pboxes,
    }
end

-- pos0..pos1 のテキストとボックスを取得する (選択表示も更新)
function DictSelect:fetchText(pos0, pos1)
    local doc = self.ui.document
    local ok, text, boxes = pcall(doc.getTextFromXPointers, doc,
        pos0, pos1, true)
    if not ok or type(text) ~= "string" then
        return nil, nil
    end
    return text, boxes
end

-- 1文字移動の候補を作る。side: "left"/"right", dir: +1 広げる / -1 縮める
-- 戻り値: 新しい {pos0, pos1, text, boxes} または nil
function DictSelect:stepSelection(sel, side, dir)
    if (side ~= "left" and side ~= "right")
            or (dir ~= 1 and dir ~= -1) then
        return nil
    end
    local before = utf8_len(sel.text)
    if dir < 0 and before <= 1 then return nil end
    local doc = self.ui.document
    -- 左端を広げる/右端を縮める = 前の文字へ、それ以外は次の文字へ
    local getter = (side == "left") == (dir > 0)
        and doc.getPrevVisibleChar or doc.getNextVisibleChar
    local old_pos = side == "left" and sel.pos0 or sel.pos1
    local ok, new_pos = pcall(getter, doc, old_pos)
    if not ok or new_pos == nil or new_pos == old_pos then return nil end
    local pos0 = side == "left" and new_pos or sel.pos0
    local pos1 = side == "right" and new_pos or sel.pos1
    local text, boxes = self:fetchText(pos0, pos1)
    if not text or text == "" or text == sel.text then
        return nil
    end
    -- 広げる方向で文字数が増えていない/縮める方向で減っていない場合は失敗扱い
    local after = utf8_len(text)
    if dir > 0 and after <= before then return nil end
    if dir < 0 and after >= before then return nil end
    return { pos0 = pos0, pos1 = pos1, text = text,
        boxes = boxes or sel.boxes }
end

-- 隣の1文字 (side方向へ広げたときに増える文字) を返す
local function added_char(old_text, new_text, side)
    local old_chars = utf8_chars(old_text)
    local new_chars = utf8_chars(new_text)
    if #new_chars <= #old_chars then return nil end
    return side == "left" and new_chars[1] or new_chars[#new_chars]
end

-- 単語全体まで広げる
-- 日本語は漢字だけ／カタカナだけの連続で判定し、文字種の境目
-- (漢字⇔カタカナ、ひらがな等) で止まる。ひらがなを選択している
-- 場合は広げない。英語は従来通り英字の連続
-- (don't / well-known のような記号入りも含む)。
function DictSelect:expandToWord(sel)
    local chars = utf8_chars(sel.text)
    if #chars == 0 then return nil end
    -- 端の文字種。端が単語内部の記号なら、その文字種の単語として扱う
    -- (don't の n'、カタカナ・の・等)。ひらがな等の端は広げない。
    local function edge_class(ch)
        local class = char_class(ch)
        if not class then
            for joiner_class, joiners in pairs(JOINERS) do
                if joiners[ch] then class = joiner_class break end
            end
        end
        return is_expandable_class(class) and class or nil
    end
    local left_class = edge_class(chars[1])
    local right_class = edge_class(chars[#chars])
    if not left_class and not right_class then return nil end

    local cur = sel
    local changed = false
    -- side 方向へ class の連続を取り込む
    -- (単語内部の記号は、その先も同じ文字種ならまとめて取り込む)
    local function expand_side(side, class)
        for _ = 1, WORD_EXPAND_MAX do
            local cand = self:stepSelection(cur, side, 1)
            if not cand then break end
            local ch = added_char(cur.text, cand.text, side)
            if char_class(ch) == class then
                cur = cand
                changed = true
            elseif is_joiner_for(class, ch) then
                local cand2 = self:stepSelection(cand, side, 1)
                if not cand2 then break end
                local ch2 = added_char(cand.text, cand2.text, side)
                if char_class(ch2) ~= class then break end
                cur = cand2
                changed = true
            else
                break
            end
        end
    end
    if left_class then expand_side("left", left_class) end
    if right_class then expand_side("right", right_class) end
    if not changed then return nil end
    return cur
end

-- 調整を適用して辞書を引き直す
function DictSelect:applyAndRelookup(dict_popup, new_sel)
    if not new_sel then
        UIManager:show(InfoMessage:new{
            text = "これ以上は調整できません。",
            timeout = 2,
        })
        return
    end
    self.sel = new_sel
    -- 本体の選択範囲も更新しておく (閉じたときの表示・再選択用)
    if self.ui.highlight then
        local st = self.ui.highlight.selected_text
        if type(st) == "table" then
            st.pos0 = new_sel.pos0
            st.pos1 = new_sel.pos1
            st.text = new_sel.text
            if new_sel.boxes then st.sboxes = new_sel.boxes end
        end
    end
    local boxes = new_sel.boxes
        or (dict_popup and dict_popup.boxes)
    -- ポップアップを閉じてから引き直す
    if dict_popup then
        if type(dict_popup.onClose) == "function" then
            pcall(dict_popup.onClose, dict_popup)
        else
            pcall(UIManager.close, UIManager, dict_popup)
        end
    end
    local function relookup()
        local dict = self.ui and self.ui.dictionary
        if dict and type(dict.onLookupWord) == "function" then
            self._relookup = true
            local ok, err = pcall(dict.onLookupWord, dict,
                new_sel.text, true, boxes, self.ui.highlight)
            self._relookup = false
            if not ok then
                logger.warn("DictSelect: relookup failed:", err)
            end
        end
    end
    if not (UIManager.nextTick
            and pcall(UIManager.nextTick, UIManager, relookup)) then
        relookup()
    end
end

local STEP_ACTIONS = {
    left_expand = { "left", 1 }, right_expand = { "right", 1 },
    left_shrink = { "left", -1 }, right_shrink = { "right", -1 },
}

function DictSelect:onAdjust(dict_popup, action)
    if not self:canAdjust() then
        UIManager:show(InfoMessage:new{
            text = "この選択範囲は調整できません。\n"
                .. "（EPUB等のリフロー文書で、本の本文を選択して"
                .. "辞書を引いた場合のみ使えます）",
            timeout = 3,
        })
        return
    end
    local step = STEP_ACTIONS[action]
    local new_sel
    if step then
        new_sel = self:stepSelection(self.sel, step[1], step[2])
    elseif action == "word" then
        new_sel = self:expandToWord(self.sel)
    end
    self:applyAndRelookup(dict_popup, new_sel)
end

----------------------------------------------------------------------
-- ボタン登録
----------------------------------------------------------------------

local BUTTONS = {
    { id = "dictselect_a_left_expand", text = "左+1字",
        action = "left_expand", row_group = "dictselect_expand" },
    { id = "dictselect_a_word", text = "単語全体",
        action = "word", row_group = "dictselect_expand" },
    { id = "dictselect_a_right_expand", text = "右+1字",
        action = "right_expand", row_group = "dictselect_expand" },
    { id = "dictselect_b_left_shrink", text = "左-1字",
        action = "left_shrink", row_group = "dictselect_shrink" },
    { id = "dictselect_b_right_shrink", text = "右-1字",
        action = "right_shrink", row_group = "dictselect_shrink" },
}

function DictSelect:registerDictButtons()
    local dict = self.ui and self.ui.dictionary
    if not dict or type(dict.addToDictButtons) ~= "function" then
        return false
    end
    local plugin = self
    for _, btn in ipairs(BUTTONS) do
        local action = btn.action
        local ok, err = pcall(dict.addToDictButtons, dict, {
            id = btn.id,
            text = btn.text,
            conditional = true,
            row_group = btn.row_group,
            show_func = function(dict_popup)
                if dict_popup and dict_popup.is_wiki_fullpage then
                    return false
                end
                return plugin:canAdjust()
            end,
            callback = function(dict_popup)
                plugin:onAdjust(dict_popup, action)
            end,
        })
        if not ok then
            logger.warn("DictSelect: addToDictButtons failed:", err)
            return false
        end
    end
    return true
end

-- 従来方式: onDictButtonsReady イベントでボタン行を差し込む
function DictSelect:onDictButtonsReady(obj, buttons)
    if self._new_api then return end -- 新APIで登録済みなら二重に出さない
    if type(buttons) ~= "table" then return end
    if obj and obj.is_wiki_fullpage then return end
    if not self:canAdjust() then return end
    local plugin = self
    -- BUTTONS の並び順のまま row_group ごとに行へ分ける
    local rows, row_order = {}, {}
    for _, btn in ipairs(BUTTONS) do
        if not rows[btn.row_group] then
            rows[btn.row_group] = {}
            row_order[#row_order + 1] = btn.row_group
        end
        local action = btn.action
        local row = rows[btn.row_group]
        row[#row + 1] = {
            text = btn.text,
            callback = function() plugin:onAdjust(obj, action) end,
        }
    end
    -- 先頭へ逆順に差し込んで、行の並びを BUTTONS の順に保つ
    for i = #row_order, 1, -1 do
        table.insert(buttons, 1, rows[row_order[i]])
    end
end

----------------------------------------------------------------------
-- 初期化
----------------------------------------------------------------------

function DictSelect:init()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
    -- 辞書を引いた時点の選択範囲を控えるため onLookupWord を包む
    local dict = self.ui and self.ui.dictionary
    if dict and type(dict.onLookupWord) == "function"
            and not dict._dictselect_wrapped then
        dict._dictselect_wrapped = true
        local orig = dict.onLookupWord
        local plugin = self
        dict.onLookupWord = function(d, word, is_sane, boxes, highlight, link, ...)
            if not plugin._relookup then
                local ok, err = pcall(plugin.captureSelection,
                    plugin, word, boxes)
                if not ok then
                    logger.warn("DictSelect: capture failed:", err)
                    plugin.sel = nil
                end
            end
            return orig(d, word, is_sane, boxes, highlight, link, ...)
        end
    end
    self._new_api = self:registerDictButtons()
end

-- テスト用に純粋関数を公開しておく (動作には影響しない)
DictSelect._internals = {
    utf8_chars = utf8_chars,
    utf8_len = utf8_len,
    codepoint = codepoint,
    char_class = char_class,
    is_expandable_class = is_expandable_class,
    is_joiner_for = is_joiner_for,
    added_char = added_char,
    BUTTONS = BUTTONS,
}

return DictSelect
