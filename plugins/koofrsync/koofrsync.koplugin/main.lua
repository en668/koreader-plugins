--[[--
Koofrから書籍を更新するプラグイン (koofrsync) v0.3.0

DriveSyncの代わりとして、KoofrのWebDAV経由で指定フォルダ内の
EPUBのうち、更新があったものだけを端末へダウンロードする。
Koofrに連携したGoogle DriveのフォルダがWebDAVのルート
(https://app.koofr.net/dav/) 配下に見える場合は、そのフォルダを
対象に選ぶことでGoogle Drive上のEPUBを直接取り込める
(連携フォルダがWebDAVに見えるかは実機確認待ち)。

動作:
  1. PROPFIND (Depth: 1) で対象フォルダ直下の一覧を取得する。
     サブフォルダは再帰的にたどる (深さ上限あり)。
  2. 各EPUBについて、端末側ファイルのサイズ・更新日時と、
     前回同期時に記録したETag/サイズ/更新日時を比較し、
     変わったものだけダウンロードする。
  3. ダウンロードは一時ファイル (.part) へ書いてから置き換える。
     失敗しても元のファイルは壊れない。
  4. 端末側のファイルは削除しない (クラウド側で消えても残る)。
  5. 本を読んでいる間 (読書画面から実行、または起動時自動更新) は
    バックグラウンドで動作する。走査はフォルダごと、ダウンロードは
    Rangeリクエストで256KBごとに区切り、合間にUIへ制御を戻すため
    ページ送りや操作を妨げない。進捗ポップアップは出さず、完了時
    だけ結果を通知する。現在開いている本が更新対象の場合は、
    読書位置を壊さないため置き換えを後回しにし、次回同期
    (本を閉じた後) で取り込む。
  6. ファイルブラウザから手動実行した場合は、進捗ポップアップを
    走査開始から完了まで1つ出し続け、タップ・キー・タイムアウト
    では消えない (中止手段なし)。表示は件数のみで題名は列挙しない。
    通信が長時間進まない場合はソケットのタイムアウトと
    ウォッチドッグで中断し、ロックを必ず解除する。
    サーバーがRangeリクエストに対応していない場合は、その1冊だけ
    一括ダウンロードになり、その間は画面が止まることがある。

設定 (ツール →「Koofrから書籍を更新」):
  - メールアドレスとアプリパスワード (Koofrの
    Preferences → Password → App passwords で生成したもの。
    アカウントのパスワードは使えない)
  - 対象フォルダ (WebDAV上をたどって選ぶ)
  - 保存先フォルダ (端末側。SDカード等)
  - WebDAV URL (既定 https://app.koofr.net/dav/ 。通常は変更不要)
  - 起動時に自動で更新するか (既定オフ)

注意:
  - アプリパスワードはKOReaderの設定ファイルに平文で保存される。
    端末やバックアップの取り扱いに注意。不要になったらKoofr側で
    そのアプリパスワードを削除すれば無効化できる。
  - パスワードはログやエラー表示には出さない。
  - EPUB以外のファイルは対象にしない。

@module koplugin.KoofrSync
--]]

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
local ConfirmBox = safe_require("ui/widget/confirmbox")
local InfoMessage = safe_require("ui/widget/infomessage")
local InputDialog = safe_require("ui/widget/inputdialog")
local InputContainer = safe_require("ui/widget/container/inputcontainer")
local Menu = safe_require("ui/widget/menu")
local UIManager = safe_require("ui/uimanager")
local WidgetContainer = safe_require("ui/widget/container/widgetcontainer")
local lfs = safe_require("libs/libkoreader-lfs")
if #load_errors > 0 then
    logger.warn("KoofrSync: modules failed to load:",
        table.concat(load_errors, ", "))
end

local DEFAULT_BASE_URL = "https://app.koofr.net/dav/"
local MAX_DEPTH = 6
local MAX_FILES = 5000
local CHUNK_SIZE = 256 * 1024 -- バックグラウンド分割ダウンロードの単位

local KoofrSync = WidgetContainer:extend{
    name = "koofrsync",
    is_doc_only = false,
}

----------------------------------------------------------------------
-- 小物
----------------------------------------------------------------------

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- URLのパス部分だけをパーセントエンコードする (既に %XX のものは残す)
local function encode_path(path)
    return (path:gsub("([^%w%-%._~/%:@!$&'()*+,;=%%])", function(c)
        return string.format("%%%02X", c:byte())
    end))
end

local function decode_path(path)
    return (path:gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end))
end

local function xml_unescape(s)
    if not s then return nil end
    s = s:gsub("&lt;", "<"):gsub("&gt;", ">")
        :gsub("&quot;", '"'):gsub("&apos;", "'")
        :gsub("&#(%d+);", function(n) return string.char(tonumber(n)) end)
        :gsub("&amp;", "&")
    return s
end

local MONTHS = { Jan=1, Feb=2, Mar=3, Apr=4, May=5, Jun=6,
    Jul=7, Aug=8, Sep=9, Oct=10, Nov=11, Dec=12 }

-- "Wed, 17 Dec 2026 01:00:00 GMT" / ISO8601 を epoch 秒へ (UTCとして解釈)
local function parse_http_date(s)
    if not s then return nil end
    local d, mon, y, hh, mm, ss =
        s:match("(%d+)%s+(%a+)%s+(%d+)%s+(%d+):(%d+):(%d+)")
    if d and MONTHS[mon] then
        -- os.time はローカル時刻として解釈するため、UTCとの差を補正する
        local t = os.time{ year = tonumber(y), month = MONTHS[mon],
            day = tonumber(d), hour = tonumber(hh),
            min = tonumber(mm), sec = tonumber(ss), isdst = false }
        if not t then return nil end
        local utc_offset = os.difftime(t, os.time(os.date("!*t", t)))
        return math.floor(t + utc_offset)
    end
    local yy, mo, dd, h2, m2, s2 =
        s:match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
    if yy then
        local t = os.time{ year = tonumber(yy), month = tonumber(mo),
            day = tonumber(dd), hour = tonumber(h2),
            min = tonumber(m2), sec = tonumber(s2), isdst = false }
        if not t then return nil end
        local utc_offset = os.difftime(t, os.time(os.date("!*t", t)))
        return math.floor(t + utc_offset)
    end
    return nil
end

-- PROPFIND応答 (multistatus XML) を解析する。
-- 戻り値: entries = { {href=, is_dir=, size=, mtime=, etag=}, ... }
local function parse_propfind(xml)
    local entries = {}
    if type(xml) ~= "string" then return entries end
    for block in xml:gmatch("<[^>]*:?response[^>]*>(.-)</[^>]*:?response>") do
        local href = block:match("<[^>]*:?href[^>]*>(.-)</[^>]*:?href>")
        if href then
            href = xml_unescape(trim(href))
            local is_dir = block:match("<[^>]*:?collection%s*/>") ~= nil
                or block:match("<[^>]*:?collection[^>]*>") ~= nil
                or href:sub(-1) == "/"
            local size = tonumber(block:match(
                "<[^>]*:?getcontentlength[^>]*>(%d+)</"))
            local mtime_raw = block:match(
                "<[^>]*:?getlastmodified[^>]*>(.-)</")
            local etag = block:match("<[^>]*:?getetag[^>]*>(.-)</")
            if etag then etag = xml_unescape(trim(etag)) end
            entries[#entries + 1] = {
                href = href,
                is_dir = is_dir,
                size = size,
                mtime = parse_http_date(mtime_raw and trim(mtime_raw)),
                etag = etag,
            }
        end
    end
    return entries
end

local function base64(data)
    local ok, mime = pcall(require, "mime")
    if ok and mime and mime.b64 then
        return (mime.b64(data):gsub("%s", ""))
    end
    -- mime が無い環境向けの素朴な実装
    local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        .. "abcdefghijklmnopqrstuvwxyz0123456789+/"
    local out = {}
    for i = 1, #data, 3 do
        local a = data:byte(i)
        local b = data:byte(i + 1)
        local c = data:byte(i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        out[#out + 1] = chars:sub(math.floor(n / 262144) % 64 + 1,
            math.floor(n / 262144) % 64 + 1)
        out[#out + 1] = chars:sub(math.floor(n / 4096) % 64 + 1,
            math.floor(n / 4096) % 64 + 1)
        out[#out + 1] = b and chars:sub(math.floor(n / 64) % 64 + 1,
            math.floor(n / 64) % 64 + 1) or "="
        out[#out + 1] = c and chars:sub(n % 64 + 1, n % 64 + 1) or "="
    end
    return table.concat(out)
end

-- href (絶対URLまたは絶対パス) から、base_url 以下の相対パスを取り出す
local function href_to_relpath(href, base_path)
    local path = href:match("^https?://[^/]+(/.*)$") or href
    path = decode_path(path)
    if base_path and path:sub(1, #base_path) == base_path then
        path = path:sub(#base_path + 1)
    end
    return (path:gsub("^/+", ""))
end

-- 更新が必要か判定する。
-- remote: {size, mtime, etag}, local_attr: lfs.attributes 結果 or nil,
-- record: 前回記録 {size, mtime, etag} or nil
-- 戻り値: true/false, 理由 ("new"/"etag"/"size"/"mtime"/"same"/"unknown")
local function needs_update(remote, local_attr, record)
    if not local_attr then return true, "new" end
    if record and remote.etag and record.etag then
        if remote.etag ~= record.etag then return true, "etag" end
        -- ETagが同じでも端末側サイズが違えば取り直す
        if remote.size and local_attr.size ~= remote.size then
            return true, "size"
        end
        return false, "same"
    end
    if remote.size and local_attr.size ~= remote.size then
        return true, "size"
    end
    if remote.mtime and local_attr.modification
            and remote.mtime > local_attr.modification + 2 then
        -- 端末側の日時が異常 (未来) な場合はこの判定では拾えないが、
        -- ETag記録があればそちらで拾える。記録が無い初回は
        -- サイズ一致なら同じものとみなす。
        return true, "mtime"
    end
    if not remote.size and not remote.mtime and not remote.etag then
        return false, "unknown"
    end
    return false, "same"
end

local function ensure_dir(path)
    if lfs.attributes(path, "mode") == "directory" then return true end
    local parent = path:match("^(.*)/[^/]+$")
    if parent and parent ~= "" and parent ~= path then
        if not ensure_dir(parent) then return false end
    end
    local ok = lfs.mkdir(path)
    return ok and true
        or lfs.attributes(path, "mode") == "directory"
end

local function defer(fn)
    if UIManager.scheduleIn then
        local ok = pcall(UIManager.scheduleIn, UIManager, 0.02, fn)
        if ok then return end
    end
    fn()
end

----------------------------------------------------------------------
-- 設定
----------------------------------------------------------------------

function KoofrSync:getSetting(key, default)
    local v = G_reader_settings:readSetting("koofrsync_" .. key)
    if v == nil then return default end
    return v
end

function KoofrSync:setSetting(key, value)
    G_reader_settings:saveSetting("koofrsync_" .. key, value)
end

function KoofrSync:baseUrl()
    local url = trim(self:getSetting("base_url", DEFAULT_BASE_URL))
    if url == "" then url = DEFAULT_BASE_URL end
    if url:sub(-1) ~= "/" then url = url .. "/" end
    return url
end

function KoofrSync:basePath()
    return self:baseUrl():match("^https?://[^/]+(/.*)$") or "/"
end

function KoofrSync:isConfigured()
    return trim(self:getSetting("email", "")) ~= ""
        and trim(self:getSetting("password", "")) ~= ""
        and trim(self:getSetting("remote_folder", "")) ~= ""
        and trim(self:getSetting("local_folder", "")) ~= ""
end

-- 前回同期の記録 (relpath -> {size, mtime, etag})
function KoofrSync:loadRecords()
    local ok, DataStorage = pcall(require, "datastorage")
    if not ok or not DataStorage then return {} end
    local path = DataStorage:getSettingsDir()
        .. "/koofrsync_records.lua"
    local fn = loadfile(path)
    if not fn then return {} end
    local ok2, data = pcall(fn)
    if ok2 and type(data) == "table" then return data end
    return {}
end

function KoofrSync:saveRecords(records)
    local ok, DataStorage = pcall(require, "datastorage")
    if not ok or not DataStorage then return end
    local path = DataStorage:getSettingsDir()
        .. "/koofrsync_records.lua"
    local f = io.open(path, "w")
    if not f then return end
    f:write("return {\n")
    for rel, rec in pairs(records) do
        f:write(string.format("  [%q] = { size = %s, mtime = %s,"
            .. " etag = %s },\n",
            rel,
            rec.size and tostring(rec.size) or "nil",
            rec.mtime and tostring(rec.mtime) or "nil",
            rec.etag and string.format("%q", rec.etag) or "nil"))
    end
    f:write("}\n")
    f:close()
end

----------------------------------------------------------------------
-- WebDAV通信 (LuaSocket、同期処理)
----------------------------------------------------------------------

-- 戻り値: body_or_true, http_code, error_message
-- dest_path 指定時はファイルへ書いて true を返す。
function KoofrSync:davRequest(method, url, opts)
    opts = opts or {}
    local ok_https, https = pcall(require, "ssl.https")
    local ok_http, http = pcall(require, "socket.http")
    local ok_ltn12, ltn12 = pcall(require, "ltn12")
    if not ok_ltn12 then
        return nil, nil, "通信用モジュール (ltn12) が読み込めません"
    end
    local scheme = url:match("^(https?)://")
    local client = scheme == "https" and ok_https and https
        or ok_http and http
    if not client then
        return nil, nil, (scheme or "?")
            .. " 通信用モジュールが読み込めません"
    end
    local ok_su, socketutil = pcall(require, "socketutil")
    if ok_su and socketutil and socketutil.set_timeout then
        pcall(socketutil.set_timeout, socketutil,
            socketutil.FILE_BLOCK_TIMEOUT or 15,
            opts.total_timeout or 300)
    end
    local headers = {
        ["User-Agent"] = "KOReader-KoofrSync/0.3",
        ["Authorization"] = "Basic " .. base64(
            trim(self:getSetting("email", "")) .. ":"
            .. trim(self:getSetting("password", ""))),
    }
    if opts.depth ~= nil then
        headers["Depth"] = tostring(opts.depth)
    end
    if opts.range_start ~= nil then
        headers["Range"] = string.format("bytes=%d-%d",
            opts.range_start, opts.range_end)
    end
    local source
    if opts.body then
        headers["Content-Type"] = "application/xml; charset=utf-8"
        headers["Content-Length"] = tostring(#opts.body)
        source = ltn12.source.string(opts.body)
    end
    local chunks, file, sink
    if opts.dest_path then
        file = io.open(opts.dest_path, opts.append and "ab" or "wb")
        if not file then
            return nil, nil, "保存先ファイルを開けません: "
                .. opts.dest_path
        end
        -- 受信バイト数を数え、進捗 (state.bytes) と
        -- ウォッチドッグ用 last_activity を更新する
        sink = function(chunk, err)
            if chunk then
                local okw, werr = file:write(chunk)
                if not okw then return nil, werr end
                if opts.on_bytes then opts.on_bytes(#chunk) end
            elseif err then
                return nil, err
            end
            return 1
        end
    else
        chunks = {}
        sink = ltn12.sink.table(chunks)
    end
    local ok, _, code = pcall(client.request, {
        url = url,
        method = method,
        headers = headers,
        source = source,
        sink = sink,
        redirect = false,
    })
    if ok_su and socketutil and socketutil.reset_timeout then
        pcall(socketutil.reset_timeout, socketutil)
    end
    if not ok then
        if file then pcall(function() file:close() end) end
        return nil, nil, "通信に失敗しました: " .. tostring(code)
    end
    code = tonumber(code)
    if not code then
        if file then pcall(function() file:close() end) end
        return nil, nil, "通信に失敗しました: " .. tostring(code)
    end
    if opts.dest_path then
        if file then pcall(function() file:close() end) end
        if code >= 200 and code < 300 then return true, code end
        os.remove(opts.dest_path)
        return nil, code, "HTTP " .. code
    end
    local body = table.concat(chunks)
    if code >= 200 and code < 300 then return body, code end
    local detail = trim(body:gsub("<[^>]+>", " ")):sub(1, 200)
    return nil, code, "HTTP " .. code
        .. (detail ~= "" and (": " .. detail) or "")
end

local PROPFIND_BODY = '<?xml version="1.0" encoding="utf-8"?>'
    .. '<propfind xmlns="DAV:"><prop>'
    .. '<resourcetype/><getcontentlength/>'
    .. '<getlastmodified/><getetag/>'
    .. '</prop></propfind>'

-- フォルダ直下の一覧。rel は base_url 以下の相対パス (末尾 / 任意)。
-- 戻り値: entries or nil, error
function KoofrSync:listFolder(rel)
    rel = (rel or ""):gsub("^/+", "")
    if rel ~= "" and rel:sub(-1) ~= "/" then rel = rel .. "/" end
    local url = self:baseUrl() .. encode_path(rel)
    local body, code, err = self:davRequest("PROPFIND", url, {
        depth = 1, body = PROPFIND_BODY, total_timeout = 60,
    })
    if not body then
        if code == 401 or code == 403 then
            err = err .. " (メールアドレスかアプリパスワードが"
                .. "違う可能性があります)"
        end
        return nil, err
    end
    local entries = parse_propfind(body)
    local base_path = self:basePath()
    local result = {}
    for _, e in ipairs(entries) do
        local erel = href_to_relpath(e.href, base_path)
        -- 自分自身 (対象フォルダそのもの) は除く
        if erel ~= rel and erel ~= rel:gsub("/$", "") then
            e.rel = erel
            e.name = erel:gsub("/$", ""):match("([^/]+)$") or erel
            result[#result + 1] = e
        end
    end
    return result
end

----------------------------------------------------------------------
-- 同期本体
----------------------------------------------------------------------

function KoofrSync:showMessage(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

function KoofrSync:sync(opts)
    opts = opts or {}
    if self._syncing then
        if not opts.quiet then
            self:showMessage("Koofrから書籍を更新: 実行中です", 3)
        end
        return
    end
    if not self:isConfigured() then
        if not opts.quiet then
            self:showMessage("Koofrから書籍を更新:\n"
                .. "メールアドレス、アプリパスワード、対象フォルダ、"
                .. "保存先フォルダを設定してください。\n"
                .. "ツール →「Koofrから書籍を更新」から設定できます。")
        end
        return
    end
    self._syncing = true
    local state = {
        folders = { { rel = trim(self:getSetting("remote_folder", "")),
                      depth = 0 } },
        files = {},
        checked = 0, downloaded = 0, skipped = 0,
        failed = 0, fail_reasons = {}, first_error = nil,
        records = self:loadRecords(),
        local_root = trim(self:getSetting("local_folder", ""))
            :gsub("/+$", ""),
        remote_root = trim(self:getSetting("remote_folder", ""))
            :gsub("^/+", ""):gsub("/+$", ""),
        quiet = opts.quiet,
        -- 読書中 (documentが開いている) または自動実行は
        -- バックグラウンド: ポップアップを出さず完了時だけ通知
        background = opts.quiet
            or (self.ui ~= nil and self.ui.document ~= nil),
        deferred = 0,
        last_activity = os.time(),
        folders_done = 0,
    }
    if not ensure_dir(state.local_root) then
        self._syncing = false
        if not opts.quiet then
            self:showMessage("Koofrから書籍を更新:\n"
                .. "保存先フォルダを作れません: " .. state.local_root)
        end
        return
    end
    self:_showProgress(state, "フォルダを確認しています…", true)
    defer(function() self:_scanStep(state) end)
end

-- 進捗ポップアップ。走査開始から完了まで出し続け、
-- タップ・キー・タイムアウトでは消えない (dismissable=false、
-- timeoutなし、modal)。更新時は新しい表示を先に出してから
-- 古い方を閉じる。あわせて透明な入力シールドで、表示切り替えの
-- 瞬間も含め下の画面へタップを通さない。
local InputShield
if InputContainer and InputContainer.extend then
    local ok_shield, shield_class = pcall(function()
        return InputContainer:extend{ modal = true }
    end)
    if ok_shield and shield_class then
        InputShield = shield_class
        function InputShield:handleEvent(event)
            if event and (event.handler == "Gesture"
                    or event.handler == "KeyPress") then
                return true
            end
            return InputContainer.handleEvent(self, event)
        end
    end
end

function KoofrSync:_showShield(state)
    if state.background or state.shield or not InputShield then return end
    local ok, shield = pcall(function() return InputShield:new{} end)
    if ok and shield then
        state.shield = shield
        UIManager:show(shield)
    end
end

function KoofrSync:_progressText(state, phase)
    local lines = { "Koofrから書籍を更新", phase }
    if state.total then
        local done = state.done or 0
        local percent = state.total > 0
            and math.floor(done * 100 / state.total + 0.5) or 100
        local filled = math.floor(percent / 10 + 0.5)
        lines[#lines + 1] = string.rep("■", filled)
            .. string.rep("□", 10 - filled)
        lines[#lines + 1] = string.format("%d / %d 冊（%d%%）",
            done, state.total, percent)
        if state.bytes and state.bytes > 0 then
            lines[#lines + 1] = string.format("受信 %.1f MB",
                state.bytes / 1048576)
        end
    else
        lines[#lines + 1] = string.format(
            "フォルダ %d 件確認 / EPUB %d 冊発見",
            state.folders_done or 0, #state.files)
    end
    lines[#lines + 1] = "終わるまでお待ちください"
    return table.concat(lines, "\n")
end

function KoofrSync:_showProgress(state, phase, force)
    state.last_activity = os.time()
    if state.background then return end
    self:_showShield(state)
    local now = os.time()
    -- e-inkの再描画を抑えるため1秒に1回まで (最初・最後・
    -- フェーズ切り替えは force で必ず表示)
    if not force and state.dialog and now == state.last_shown
            and not (state.total and (state.done or 0) >= state.total) then
        return
    end
    state.last_shown = now
    local dialog = InfoMessage:new{
        text = self:_progressText(state, phase),
        timeout = nil, -- 自動で消えない
        dismissable = false, -- タップ/キーで消えない
        modal = true,
    }
    local old = state.dialog
    state.dialog = dialog
    UIManager:show(dialog)
    if old then UIManager:close(old) end
end

function KoofrSync:_closeProgress(state)
    if state.dialog then
        UIManager:close(state.dialog)
        state.dialog = nil
    end
    if state.shield then
        local shield = state.shield
        state.shield = nil
        pcall(function() UIManager:close(shield) end)
    end
end

-- ウォッチドッグ: 通信・処理が180秒以上進んでいなければ中断する
function KoofrSync:_watchdog(state)
    if os.time() - (state.last_activity or 0) > 180 then
        self:_fail(state, "通信が進まないため中断",
            "180秒以上進まなかったため中断しました")
        self:_finish(state, false, true)
        return true
    end
    return false
end

function KoofrSync:_fail(state, reason, err)
    state.failed = state.failed + 1
    state.fail_reasons[reason] = (state.fail_reasons[reason] or 0) + 1
    if not state.first_error and err then
        state.first_error = err
    end
end

-- フォルダを1つずつ走査してEPUB一覧を作る (時間スライス分割)
function KoofrSync:_scanStep(state)
    if self:_watchdog(state) then return end
    local folder = table.remove(state.folders, 1)
    if not folder then
        -- 走査完了。更新対象を絞る
        state.queue = {}
        for _, f in ipairs(state.files) do
            local local_path = state.local_root .. "/" .. f.rel_local
            local attr = lfs.attributes(local_path)
            local need = needs_update(f, attr, state.records[f.rel])
            state.checked = state.checked + 1
            local open_path = self.ui and self.ui.document
                and self.ui.document.file
            if need and open_path and open_path == local_path then
                -- 開いている本を置き換えると読書位置が壊れる恐れが
                -- あるため後回し。記録も更新しないので、本を閉じた
                -- 後の次回同期で取り込まれる。
                state.deferred = state.deferred + 1
            elseif need then
                f.local_path = local_path
                state.queue[#state.queue + 1] = f
            else
                state.skipped = state.skipped + 1
                -- 記録が無ければ今の状態を記録しておく (次回ETag判定用)
                if not state.records[f.rel] then
                    state.records[f.rel] = { size = f.size,
                        mtime = f.mtime, etag = f.etag }
                end
            end
        end
        state.total = #state.queue
        state.done = 0
        if state.total == 0 then
            return self:_finish(state, false)
        end
        state.bytes = 0
        self:_showProgress(state, "更新分をダウンロードしています…", true)
        return defer(function() self:_downloadStep(state) end)
    end
    self:_showProgress(state, "フォルダを確認しています…")
    local entries, err = self:listFolder(folder.rel)
    state.folders_done = state.folders_done + 1
    state.last_activity = os.time()
    if not entries then
        self:_fail(state, "フォルダ一覧の取得失敗", err)
        return defer(function() self:_scanStep(state) end)
    end
    for _, e in ipairs(entries) do
        if e.is_dir then
            if folder.depth < MAX_DEPTH then
                state.folders[#state.folders + 1] =
                    { rel = e.rel, depth = folder.depth + 1 }
            end
        elseif e.name:lower():match("%.epub$") then
            if #state.files < MAX_FILES then
                -- 保存先での相対パス (対象フォルダ以下を再現)
                local rel_local = e.rel
                if state.remote_root ~= ""
                        and rel_local:sub(1, #state.remote_root + 1)
                            == state.remote_root .. "/" then
                    rel_local = rel_local:sub(#state.remote_root + 2)
                end
                e.rel_local = rel_local
                state.files[#state.files + 1] = e
            end
        end
    end
    defer(function() self:_scanStep(state) end)
end

-- ダウンロードを256KBごとに区切って進める。区切りの合間に
-- UIへ制御を戻すため、読書中でもページ送りを妨げない。
-- サーバーがRangeに対応していない (200で全体が返る) 場合は
-- その1冊は一括で受け取り、完了として扱う。
function KoofrSync:_downloadStep(state)
    if self:_watchdog(state) then return end
    local cur = state.current
    if not cur then
        local f = table.remove(state.queue, 1)
        if not f then return self:_finish(state, false) end
        local dir = f.local_path:match("^(.*)/[^/]+$")
        if dir and not ensure_dir(dir) then
            self:_fail(state, "保存先フォルダ作成失敗", dir)
            state.done = state.done + 1
            self:_showProgress(state, "更新分をダウンロードしています…",
                #state.queue == 0)
            return defer(function() self:_downloadStep(state) end)
        end
        cur = { file = f, offset = 0, part = f.local_path .. ".part" }
        os.remove(cur.part)
        state.current = cur
    end
    local f = cur.file
    local url = self:baseUrl() .. encode_path(f.rel)
    local range_start, range_end
    if f.size and f.size > CHUNK_SIZE then
        range_start = cur.offset
        range_end = math.min(f.size - 1, cur.offset + CHUNK_SIZE - 1)
    end
    local total_timeout = 180
    if range_start then
        total_timeout = 60
    elseif f.size then
        total_timeout = math.min(1800,
            math.max(180, math.floor(f.size / 51200)))
    end
    local received = 0
    local ok, code, err = self:davRequest("GET", url, {
        dest_path = cur.part, total_timeout = total_timeout,
        append = cur.offset > 0,
        range_start = range_start, range_end = range_end,
        on_bytes = function(n)
            received = received + n
            state.bytes = (state.bytes or 0) + n
            state.last_activity = os.time()
        end,
    })
    state.last_activity = os.time()
    if not ok then
        os.remove(cur.part)
        self:_fail(state, "ダウンロード失敗 (HTTP "
            .. tostring(code or "?") .. ")", err)
        state.current = nil
        state.done = state.done + 1
    elseif range_start and code == 206 then
        cur.offset = cur.offset + received
        if received == 0 or cur.offset >= f.size then
            self:_completeDownload(state, cur)
        end
    else
        -- Rangeなしの一括受信、またはRangeを無視して200で
        -- 全体が返った場合。そのまま完了として扱う。
        self:_completeDownload(state, cur)
    end
    self:_showProgress(state, "更新分をダウンロードしています…",
        state.current == nil and #state.queue == 0)
    defer(function() self:_downloadStep(state) end)
end

-- .part のサイズ照合と置き換え、記録更新
function KoofrSync:_completeDownload(state, cur)
    local f = cur.file
    local attr = lfs.attributes(cur.part)
    if f.size and attr and attr.size ~= f.size then
        os.remove(cur.part)
        self:_fail(state, "サイズ不一致",
            string.format("期待 %d バイト、実際 %d バイト",
                f.size, attr.size))
    else
        os.remove(f.local_path)
        local renamed, rerr = os.rename(cur.part, f.local_path)
        if renamed then
            state.downloaded = state.downloaded + 1
            state.records[f.rel] = { size = f.size,
                mtime = f.mtime, etag = f.etag }
            if f.mtime and lfs.touch then
                pcall(lfs.touch, f.local_path, f.mtime, f.mtime)
            end
        else
            os.remove(cur.part)
            self:_fail(state, "置き換え失敗", tostring(rerr))
        end
    end
    state.current = nil
    state.done = state.done + 1
end

function KoofrSync:_finish(state, cancelled, timed_out)
    self._syncing = false
    self:_closeProgress(state)
    self:saveRecords(state.records)
    if state.quiet and state.downloaded == 0 and state.failed == 0 then
        return
    end
    if state.background and not state.quiet
            and state.downloaded == 0 and state.failed == 0
            and state.deferred == 0 then
        self:showMessage("Koofrから書籍を更新: 変更はありませんでした", 3)
        return
    end
    local lines = { "Koofrから書籍を更新" }
    if timed_out then lines[#lines + 1] = "通信が進まないため中断しました。" end
    lines[#lines + 1] = string.format(
        "確認 %d 冊 / 更新 %d 冊 / 変更なし %d 冊 / 失敗 %d 件",
        state.checked, state.downloaded, state.skipped, state.failed)
    if state.deferred and state.deferred > 0 then
        lines[#lines + 1] = string.format(
            "開いているため後回し: %d 冊 (閉じた後の次回同期で取り込みます)",
            state.deferred)
    end
    for reason, n in pairs(state.fail_reasons) do
        lines[#lines + 1] = string.format("  %s: %d 件", reason, n)
    end
    if state.first_error then
        lines[#lines + 1] = "最初のエラー: " .. state.first_error
    end
    self:showMessage(table.concat(lines, "\n"),
        state.background and 5 or nil)
    if state.downloaded > 0 and self.ui and self.ui.file_chooser then
        pcall(function()
            self.ui.file_chooser:refreshPath()
        end)
    end
end

----------------------------------------------------------------------
-- 対象フォルダ選択 (WebDAVをたどる)
----------------------------------------------------------------------

function KoofrSync:browseRemote(rel)
    rel = (rel or ""):gsub("^/+", ""):gsub("/+$", "")
    self:showMessage("フォルダ一覧を取得しています…", 2)
    defer(function()
        local entries, err = self:listFolder(rel)
        if not entries then
            self:showMessage("フォルダ一覧を取得できませんでした:\n"
                .. tostring(err))
            return
        end
        local items = {}
        items[#items + 1] = {
            text = "✓ このフォルダを対象にする"
                .. (rel == "" and " (ルート)" or ""),
            callback = function()
                self:setSetting("remote_folder", rel)
                self:showMessage("対象フォルダを設定しました:\n/"
                    .. rel)
            end,
        }
        if rel ~= "" then
            local parent = rel:match("^(.*)/[^/]+$") or ""
            items[#items + 1] = {
                text = "⬆ 上のフォルダへ",
                callback = function() self:browseRemote(parent) end,
            }
        end
        local dirs, epub_count = {}, 0
        for _, e in ipairs(entries) do
            if e.is_dir then
                dirs[#dirs + 1] = e
            elseif e.name:lower():match("%.epub$") then
                epub_count = epub_count + 1
            end
        end
        table.sort(dirs, function(a, b) return a.name < b.name end)
        for _, e in ipairs(dirs) do
            local target = e.rel:gsub("/+$", "")
            items[#items + 1] = {
                text = "📁 " .. e.name,
                callback = function() self:browseRemote(target) end,
            }
        end
        if epub_count > 0 then
            items[#items + 1] = {
                text = string.format("(このフォルダ直下にEPUB %d 冊)",
                    epub_count),
                callback = function() end,
            }
        end
        if #dirs == 0 and epub_count == 0 then
            items[#items + 1] = {
                text = "(フォルダもEPUBもありません)",
                callback = function() end,
            }
        end
        local menu
        menu = Menu:new{
            title = "対象フォルダを選ぶ: /" .. rel,
            item_table = items,
            is_popout = false,
            onMenuSelect = function(_, item)
                UIManager:close(menu)
                if item.callback then item.callback() end
                return true
            end,
        }
        UIManager:show(menu)
    end)
end

----------------------------------------------------------------------
-- 設定画面
----------------------------------------------------------------------

function KoofrSync:editTextSetting(title, key, hint, is_password)
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = is_password and ""
            or self:getSetting(key, ""),
        input_hint = hint,
        buttons = {
            {
                {
                    text = "キャンセル",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = "保存",
                    is_enter_default = true,
                    callback = function()
                        local value = trim(dialog:getInputText())
                        if value ~= "" or not is_password then
                            self:setSetting(key, value)
                        end
                        UIManager:close(dialog)
                        self:showMessage(title .. "を保存しました。", 2)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function KoofrSync:chooseLocalFolder()
    local ok, PathChooser = pcall(require, "ui/widget/pathchooser")
    if not ok or not PathChooser then
        self:editTextSetting("保存先フォルダ", "local_folder",
            "/storage/…")
        return
    end
    local start = trim(self:getSetting("local_folder", ""))
    if start == "" or not lfs.attributes(start, "mode") then
        start = G_reader_settings:readSetting("home_dir") or "/"
    end
    local chooser = PathChooser:new{
        title = "保存先フォルダを選ぶ",
        path = start,
        select_directory = true,
        select_file = false,
        show_files = false,
        onConfirm = function(path)
            self:setSetting("local_folder", path)
            self:showMessage("保存先フォルダを設定しました:\n" .. path)
        end,
    }
    UIManager:show(chooser)
end

function KoofrSync:diagnose()
    self:showMessage("接続を確認しています…", 2)
    defer(function()
        local entries, err = self:listFolder("")
        if not entries then
            self:showMessage("Koofrから書籍を更新: 診断\n"
                .. "ルート一覧の取得に失敗しました:\n"
                .. tostring(err))
            return
        end
        local dirs, files = 0, 0
        for _, e in ipairs(entries) do
            if e.is_dir then dirs = dirs + 1 else files = files + 1 end
        end
        self:showMessage(string.format(
            "Koofrから書籍を更新: 診断\n"
            .. "接続できました。ルート直下: フォルダ %d 件 / "
            .. "ファイル %d 件\n"
            .. "対象フォルダ: /%s\n保存先: %s",
            dirs, files,
            trim(self:getSetting("remote_folder", "(未設定)")),
            trim(self:getSetting("local_folder", "(未設定)"))))
    end)
end

function KoofrSync:addToMainMenu(menu_items)
    menu_items.koofr_sync = {
        text = "Koofrから書籍を更新",
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = "今すぐ更新する",
                callback = function() self:sync() end,
            },
            {
                text_func = function()
                    local rel = trim(self:getSetting("remote_folder", ""))
                    return "対象フォルダ: "
                        .. (rel == "" and "(未設定)" or "/" .. rel)
                end,
                callback = function()
                    if trim(self:getSetting("email", "")) == ""
                            or trim(self:getSetting("password", ""))
                                == "" then
                        self:showMessage("先にメールアドレスと"
                            .. "アプリパスワードを設定してください。")
                        return
                    end
                    self:browseRemote(
                        trim(self:getSetting("remote_folder", "")))
                end,
            },
            {
                text_func = function()
                    local path = trim(self:getSetting("local_folder", ""))
                    return "保存先フォルダ: "
                        .. (path == "" and "(未設定)" or path)
                end,
                callback = function() self:chooseLocalFolder() end,
            },
            {
                text = "メールアドレスを設定",
                callback = function()
                    self:editTextSetting("メールアドレス", "email",
                        "you@example.com")
                end,
            },
            {
                text = "アプリパスワードを設定",
                callback = function()
                    self:editTextSetting("アプリパスワード", "password",
                        "Koofrで生成したアプリパスワード", true)
                end,
            },
            {
                text = "WebDAV URLを設定 (通常は変更不要)",
                callback = function()
                    self:editTextSetting("WebDAV URL", "base_url",
                        DEFAULT_BASE_URL)
                end,
            },
            {
                text = "起動時に自動で更新する",
                checked_func = function()
                    return self:getSetting("auto_on_start", false)
                end,
                callback = function()
                    self:setSetting("auto_on_start",
                        not self:getSetting("auto_on_start", false))
                end,
            },
            {
                text = "接続診断",
                callback = function() self:diagnose() end,
            },
            {
                text = "使い方",
                callback = function()
                    self:showMessage(
                        "1. KoofrのWebサイトで Preferences → Password"
                        .. " → App passwords からアプリパスワードを"
                        .. "生成します。\n"
                        .. "2. メールアドレスとアプリパスワードを"
                        .. "設定します。\n"
                        .. "3. 対象フォルダを選びます (連携した"
                        .. "Google Driveのフォルダが見える場合は"
                        .. "それを選べます)。\n"
                        .. "4. 保存先フォルダを選び、「今すぐ更新"
                        .. "する」を実行します。\n\n"
                        .. "更新があったEPUBだけをダウンロードし、"
                        .. "端末側のファイルは削除しません。"
                        .. "本を読んでいる間に実行した場合は、"
                        .. "ページ送りを妨げずに裏で進み、完了時"
                        .. "だけ結果が出ます。開いている本の更新は"
                        .. "閉じた後の次回同期で取り込みます。"
                        .. "アプリパスワードは設定ファイルに平文で"
                        .. "保存されます。")
                end,
            },
        },
    }
end

function KoofrSync:init()
    self.ui.menu:registerToMainMenu(self)
    if self:getSetting("auto_on_start", false) and self:isConfigured() then
        -- 起動直後の重さを避けて遅らせる。静かに実行し、
        -- 更新があった時だけ結果を出す。
        if UIManager.scheduleIn then
            pcall(UIManager.scheduleIn, UIManager, 20, function()
                self:sync{ quiet = true }
            end)
        end
    end
end

-- スタブ検証用に内部関数を公開する
KoofrSync._internals = {
    parse_propfind = parse_propfind,
    parse_http_date = parse_http_date,
    needs_update = needs_update,
    href_to_relpath = href_to_relpath,
    encode_path = encode_path,
    decode_path = decode_path,
    base64 = base64,
}

return KoofrSync
