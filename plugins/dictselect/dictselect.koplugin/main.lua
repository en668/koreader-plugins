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

-- UTF-8文字列を1文字ずつの配列に分ける
local function utf8_chars(s)
    local chars = {}
    if type(s) ~= "string" then return chars end
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        chars[#chars + 1] = ch
    end
    return chars
end

local function utf8_len(s)
    return #utf8_chars(s)
end

-- 1文字 (UTF-8) のコードポイント
local function codepoint(ch)
    if not ch or ch == "" then return nil end
    local b1 = ch:byte(1)
    if b1 < 0x80 then return b1 end
    if b1 < 0xE0 then
        return (b1 - 0xC0) * 0x40 + ((ch:byte(2) or 0x80) - 0x80)
    end
    if b1 < 0xF0 then
        return (b1 - 0xE0) * 0x1000
            + ((ch:byte(2) or 0x80) - 0x80) * 0x40
            + ((ch:byte(3) or 0x80) - 0x80)
    end
    return (b1 - 0xF0) * 0x40000
        + ((ch:byte(2) or 0x80) - 0x80) * 0x1000
        + ((ch:byte(3) or 0x80) - 0x80) * 0x40
        + ((ch:byte(4) or 0x80) - 0x80)
end

-- 文字種: "kanji" / "katakana" / "hiragana" / "latin" / "digit"
--         / nil (句読点・空白等)
-- 「単語全体」は漢字だけ／カタカナだけの連続で判定するので、
-- 漢字とカタカナは別クラスにし、ひらがなでは広げない。
local function char_class(ch)
    local cp = codepoint(ch)
    if not cp then return nil end
    if (cp >= 0x4E00 and cp <= 0x9FFF)      -- CJK統合漢字
        or (cp >= 0x3400 and cp <= 0x4DBF)  -- 拡張A
        or (cp >= 0xF900 and cp <= 0xFAFF)  -- 互換漢字
        or cp == 0x3005                     -- 々 (繰り返し記号)
        or cp == 0x3006                     -- 〆
        or cp == 0x3007                     -- 〇
        or cp == 0x30F5 or cp == 0x30F6     -- ヵ ヶ (漢字と使う小書き)
    then
        return "kanji"
    end
    if ((cp >= 0x30A0 and cp <= 0x30FF) and cp ~= 0x30FB)
                                            -- カタカナ (ー・ヽヾ含む、・除く)
        or (cp >= 0xFF66 and cp <= 0xFF9D)  -- 半角カナ (ｰ含む)
        or (cp >= 0x31F0 and cp <= 0x31FF)  -- カタカナ拡張
    then
        return "katakana"
    end
    if cp >= 0x3040 and cp <= 0x309F then   -- ひらがな
        return "hiragana"
    end
    if (cp >= 0x41 and cp <= 0x5A) or (cp >= 0x61 and cp <= 0x7A)
        or (cp >= 0xC0 and cp <= 0x24F)     -- アクセント付きラテン
        or (cp >= 0xFF21 and cp <= 0xFF3A)  -- 全角英大文字
        or (cp >= 0xFF41 and cp <= 0xFF5A)  -- 全角英小文字
    then
        return "latin"
    end
    if (cp >= 0x30 and cp <= 0x39)
        or (cp >= 0xFF10 and cp <= 0xFF19)
    then
        return "digit"
    end
    return nil
end

-- 英語の単語内部に入り得る記号 (don't / well-known)
local function is_latin_joiner(ch)
    return ch == "'" or ch == "’" or ch == "-"
end

-- カタカナ語の内部に入り得る記号 (カタカナ・ワード)
-- 中黒の先もカタカナの場合だけ、まとめて取り込む。
local function is_katakana_joiner(ch)
    return ch == "・" or ch == "･"
end

-- その文字種で「単語全体」として広げてよいか
-- (ひらがなでは広げない: 助詞・送り仮名まで広がらないように)
local function is_expandable_class(class)
    return class == "kanji" or class == "katakana"
        or class == "latin" or class == "digit"
end

-- class の単語内部に入り得る記号か
local function is_joiner_for(class, ch)
    if class == "latin" then return is_latin_joiner(ch) end
    if class == "katakana" then return is_katakana_joiner(ch) end
    return false
end

----------------------------------------------------------------------
-- 設定・メニュー
----------------------------------------------------------------------

function DictSelect:isEnabled()
    if G_reader_settings then
        local v = G_reader_settings:readSetting(SETTING_ENABLED)
        if v ~= nil then return v == true end
    end
    return true -- 既定オン
end

function DictSelect:setEnabled(enabled)
    if G_reader_settings then
        G_reader_settings:saveSetting(SETTING_ENABLED, enabled and true or false)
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
    if not self:isEnabled() then return false end
    if not self.ui or not self.ui.rolling then return false end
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
    local doc = self.ui.document
    local pos0, pos1 = sel.pos0, sel.pos1
    if side == "left" and dir > 0 then
        local ok, new_pos = pcall(doc.getPrevVisibleChar, doc, pos0)
        if not ok or new_pos == nil or new_pos == pos0 then return nil end
        pos0 = new_pos
    elseif side == "left" and dir < 0 then
        if utf8_len(sel.text) <= 1 then return nil end
        local ok, new_pos = pcall(doc.getNextVisibleChar, doc, pos0)
        if not ok or new_pos == nil or new_pos == pos0 then return nil end
        pos0 = new_pos
    elseif side == "right" and dir > 0 then
        local ok, new_pos = pcall(doc.getNextVisibleChar, doc, pos1)
        if not ok or new_pos == nil or new_pos == pos1 then return nil end
        pos1 = new_pos
    elseif side == "right" and dir < 0 then
        if utf8_len(sel.text) <= 1 then return nil end
        local ok, new_pos = pcall(doc.getPrevVisibleChar, doc, pos1)
        if not ok or new_pos == nil or new_pos == pos1 then return nil end
        pos1 = new_pos
    else
        return nil
    end
    local text, boxes = self:fetchText(pos0, pos1)
    if not text or text == "" or text == sel.text then
        return nil
    end
    -- 広げる方向で文字数が増えていない/縮める方向で減っていない場合は失敗扱い
    local before, after = utf8_len(sel.text), utf8_len(text)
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
    if side == "left" then
        return new_chars[1]
    else
        return new_chars[#new_chars]
    end
end

-- 単語全体まで広げる
-- 日本語は漢字だけ／カタカナだけの連続で判定し、文字種の境目
-- (漢字⇔カタカナ、ひらがな等) で止まる。ひらがなを選択している
-- 場合は広げない。英語は従来通り英字の連続
-- (don't / well-known のような記号入りも含む)。
function DictSelect:expandToWord(sel)
    local chars = utf8_chars(sel.text)
    if #chars == 0 then return nil end
    local left_class = char_class(chars[1])
    local right_class = char_class(chars[#chars])
    -- 端が単語内部の記号なら、その文字種の単語として扱う
    -- (don't の n'、カタカナ・の・等)
    if not left_class then
        if is_latin_joiner(chars[1]) then left_class = "latin"
        elseif is_katakana_joiner(chars[1]) then left_class = "katakana" end
    end
    if not right_class then
        if is_latin_joiner(chars[#chars]) then right_class = "latin"
        elseif is_katakana_joiner(chars[#chars]) then
            right_class = "katakana"
        end
    end
    -- ひらがな等の端は広げない
    if not is_expandable_class(left_class) then left_class = nil end
    if not is_expandable_class(right_class) then right_class = nil end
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
    if UIManager.nextTick then
        local ok = pcall(UIManager.nextTick, UIManager, relookup)
        if not ok then relookup() end
    else
        relookup()
    end
end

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
    local new_sel
    if action == "left_expand" then
        new_sel = self:stepSelection(self.sel, "left", 1)
    elseif action == "right_expand" then
        new_sel = self:stepSelection(self.sel, "right", 1)
    elseif action == "left_shrink" then
        new_sel = self:stepSelection(self.sel, "left", -1)
    elseif action == "right_shrink" then
        new_sel = self:stepSelection(self.sel, "right", -1)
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
    local function make_row(actions)
        local row = {}
        for _, btn in ipairs(BUTTONS) do
            for _, action in ipairs(actions) do
                if btn.action == action then
                    local act = action
                    row[#row + 1] = {
                        text = btn.text,
                        callback = function()
                            plugin:onAdjust(obj, act)
                        end,
                    }
                end
            end
        end
        return row
    end
    table.insert(buttons, 1,
        make_row({ "left_shrink", "right_shrink" }))
    table.insert(buttons, 1,
        make_row({ "left_expand", "word", "right_expand" }))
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
