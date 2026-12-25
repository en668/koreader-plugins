--[[--
Koofrから書籍を更新するプラグイン (koofrsync)

DriveSyncの代わりとして、KoofrのWebDAV経由で指定フォルダ内の
EPUBのうち、更新があったものだけを端末へダウンロードする。
Koofrに連携したGoogle DriveのフォルダがWebDAVのルート
(https://app.koofr.net/dav/) 配下に見える場合は、そのフォルダを
対象に選ぶことでGoogle Drive上のEPUBを直接取り込める。
変更履歴は notes.txt / README.md に置き、ここには現在の仕様だけを
書く。

現在の仕様:
  - 通信はノンブロッキングsocketの非同期処理。接続・TLS
    ハンドシェイク・送信・受信を細かく区切り、合間にディレイを
    入れてUIへ制御を戻す。進捗ポップアップは無く、上部メニューの
    更新マーク「⟲」タブ先頭の「Koofr更新の状況」で確認する
    (画面を閉じても更新は続き、中止はできない)。
  - フォルダ一覧 (PROPFIND) は受信の刻みごとに1件ずつ逐次解析し、
    応答全体と解析結果を同時に抱えない。再試行で取り直しても
    発見分は重複しない。
  - 無応答45秒や接続断では接続を張り直して最大2回再試行する。
    ダウンロードは一時ファイルの続きからRangeで受け、サーバーが
    Range非対応ならその1冊だけ最初から受け直す。再試行しても
    駄目な本は失敗として記録し、済んだ分は保存して残りは次回。
  - 処理の途中経過をチェックポイントとして原子的に残し、途中で
    落ちても次回の状況画面に最後の段階・件数・受信量・再試行
    回数・最初のエラーが見える (題名・パスワードは記録しない)。
  - 起動時自動更新は1日1回まで。実際に開始した日を記録し、
    手動で開始した日も実施済みにする。Wi-Fi OFFの見送りや
    設定不足で開始できなかった場合は実施済みにしない。開始後の
    失敗・中断・クラッシュでは同日の自動再試行をしない
    (手動再試行は常時可)。状況画面に本日実施済み/未実施を出す。
  - Wi-FiがOFFの時は取得しない (手動は理由表示、自動は静かに
    見送り)。実行途中でWi-Fiが切れた場合も安全に中断し、済んだ
    分の記録を保存して残りは次回に回す。対象フォルダ選択と
    接続診断も同様。判定できない環境では試みて実際のエラーを出す。
  - 起動時の自動処理同士は共通ロック
    (settings/kai_startup_serial.lock、所有者名+開始時刻) で
    直列化する。自動更新はバックアップ優先・完了後20秒待ちの後に
    ロック取得を試み、他者が保持中 (更新時刻10分以内) なら
    10秒ごとに再確認して待つ。10分以上古いロックは残骸として
    奪う。処理中は段階の区切りでheartbeatし、終了・中止・
    例外時は自分が所有者の場合のみ消す。待ち上限30分超えは
    その起動では見送る (本日実施済みにしない)。手動実行は
    ロックに縛られず開始でき、実行中はロックを取る。
    実行順序の目安はバックアップ → Koofr/プラグイン更新確認
    → EPUB修正。更新途中でバックアップが始まった場合も
    フォルダ/書籍の区切りで待機する (最大15分)。
  - 更新記録 (サイズ・更新日時・ETag) は変わった時だけ保存し、
    ダウンロード中は15秒に1回まで・終了時にまとめる。走査が
    全フォルダ成功した時だけ古い記録を掃除する。
  - 本の置き換えでは、最後に読んだ日 (atime) を、EPUB修正が
    記録する共有記録 (settings/fixepubdates_lastread.lua) の
    last_read を最優先に、次に読書履歴、次に置き換え前のatime
    の順で保ち (読書履歴順の表示と揃える。共有記録が無い/壊れて
    いる/相手未導入なら従来どおり)、mtimeだけをクラウド側
    更新日時へする。日時は一時ファイルへ付けてからrenameし、
    置き換え後に確かめてずれていれば付け直す。直らない場合は
    失敗件数として表示する。開いている本は後回しにする。
  - 起動時自動更新の通信・走査スライスは手動より軽くする
    (自動: 予算10ms・間隔120ms・受信48KB/スライス、一覧8KB。
    手動は従来の20ms・50ms・128KB、一覧16KB)。停滞検知・
    再試行・チェックポイント等の約束は自動でも変えない。
  - 更新マークのタブには「Koofr更新の状況」「今すぐ更新する」に
    加え、更新系プラグイン (自作プラグインの更新・Readest一括
    同期) のメニューをメニュー順序の入れ替えだけでまとめる
    (相手のコードは変更せず、未導入でも問題ない)。⟲アイコンは
    SVGを書き出して使い、初回は本体同梱アイコンで代用する。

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
    バックグラウンドで動作し、状況画面は開かない。読書を中断
    しないため、同期完了・失敗の通知が読書中に来たら保留し、
    本を閉じてファイルブラウザへ戻った後に少し遅らせて表示する
    (次の本を開いていたらさらに保留する。状況画面を開いている
    場合は従来どおり通知しない)。手動操作への即時エラー表示
    (Wi-Fi OFF等) は従来どおりその場で出す。現在開いている本が
    更新対象の場合は、読書位置を壊さないため置き換えを後回しに
    し、次回同期 (本を閉じた後) で取り込む。
  6. 通信が長時間進まない場合は無応答タイムアウトと
    ウォッチドッグで中断し、ロックを必ず解除する。

設定 (ツール →「Koofrから書籍を更新」):
  - メールアドレスとアプリパスワード (Koofrの
    Preferences → Password → App passwords で生成したもの。
    アカウントのパスワードは使えない)
  - 対象フォルダ (WebDAV上をたどって選ぶ)
  - 保存先フォルダ (端末側。SDカード等)
  - WebDAV URL (既定 https://app.koofr.net/dav/ 。通常は変更不要)
  - 起動時に自動で更新するか (既定オフ。オンでも1日1回まで)

注意:
  - アプリパスワードはKOReaderの設定ファイルに平文で保存される。
    端末やバックアップの取り扱いに注意。不要になったらKoofr側で
    そのアプリパスワードを削除すれば無効化できる。
  - パスワードはログやエラー表示には出さない。
  - EPUB以外のファイルは対象にしない。
  - HTTPプロキシ経由の接続には対応していない (従来のssl.httpsも同様)。
  - 名前解決 (DNS) だけは接続開始時に短く止まることがある。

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
local InfoMessage = safe_require("ui/widget/infomessage")
local InputDialog = safe_require("ui/widget/inputdialog")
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
-- 非同期通信の刻み: 1スライスでUIを止める上限と、スライス間の
-- ディレイ。Androidの「応答していません」は数秒UIが止まると出る
-- ため、スライスは30ms程度に抑え、合間に必ず制御を戻す。
local SLICE_BUDGET = 0.02 -- 秒 (手動)
local POLL_DELAY = 0.05 -- 秒 (手動)
local RECV_SIZE = 8192
local SLICE_MAX_BYTES = 128 * 1024 -- 手動
local LIST_SLICE_MAX_BYTES = 16 * 1024 -- 手動 (フォルダ一覧)
-- 起動時自動更新は読書の邪魔をしないよう占有率を下げる。
-- 占有率の目安は予算/(予算+間隔): 手動 約29% → 自動 約8%。
-- 受信量の上限も下げ、自動時の転送速度の山を抑える。手動実行と
-- 対象フォルダ選択・接続診断は従来の刻みのまま。
local AUTO_SLICE_BUDGET = 0.01 -- 秒
local AUTO_POLL_DELAY = 0.12 -- 秒
local AUTO_SLICE_MAX_BYTES = 48 * 1024
local AUTO_LIST_SLICE_MAX_BYTES = 8 * 1024
local function slice_profile(auto)
    if auto then
        return {
            budget = AUTO_SLICE_BUDGET,
            poll_delay = AUTO_POLL_DELAY,
            max_bytes = AUTO_SLICE_MAX_BYTES,
            list_max_bytes = AUTO_LIST_SLICE_MAX_BYTES,
        }
    end
    return {
        budget = SLICE_BUDGET,
        poll_delay = POLL_DELAY,
        max_bytes = SLICE_MAX_BYTES,
        list_max_bytes = LIST_SLICE_MAX_BYTES,
    }
end
local INACTIVITY_TIMEOUT = 45 -- 秒 (通信が全く進まない場合)
-- 進まなくなったら接続を張り直して再試行する回数と待ち時間。
-- サーバー側 (連携先の取得等) の待ちで45秒止まることがあるため、
-- 1回の無応答でその本/フォルダを失敗にしない。
local MAX_RETRIES = 2
local RETRY_DELAYS = { 2, 5 } -- 秒
-- PROPFIND応答の上限。1フォルダ分の一覧なので数MBあれば十分で、
-- 異常な応答でメモリを圧迫しないようにする。
local MAX_PROPFIND_BODY = 4 * 1024 * 1024
local MAX_BODY = MAX_PROPFIND_BODY -- ファイル以外 (本文) の上限
-- サイズ不明のダウンロードの上限。期待サイズが分かる場合は
-- そのサイズを超えた時点で中断する。
local MAX_DOWNLOAD_BYTES = 1024 * 1024 * 1024
local MAX_CHUNKED_LINE = 8192 -- chunkedのサイズ行/トレーラ行の上限
local MAX_FOLDERS = 1000 -- 走査するフォルダ総数の上限
-- フォルダ一覧の逐次解析で保持する未解析分の上限。1件分は
-- 通常数百バイトで、これを超える応答は異常として中断する。
local MAX_PROPFIND_ENTRY = 256 * 1024
local MAX_PROPFIND_ENTRIES = 50000 -- 1フォルダ分の一覧件数の上限

local KoofrSync = WidgetContainer:extend{
    name = "koofrsync",
    is_doc_only = false,
}

-- ファイルマネージャと読書画面でプラグインのインスタンスが
-- 別々に作られるため、実行中フラグ等の状態はモジュール共有に
-- する。インスタンス単位だと二重同期や自動更新の二重予約が
-- 起きる。
local shared = {
    syncing = false,
    sync_state = nil,
    status = nil, -- 実行中はstate、完了後は要約だけを保持する
    status_menu = nil,
    status_sig = nil, -- 状況画面の表示内容の署名 (無駄な刷新防止)
    auto_scheduled = false, -- 起動時自動更新は1起動1回だけ予約
    aux_busy = false, -- 対象フォルダ選択/接続診断の取得中
    aux_req = nil,
    open_path = nil, -- 現在開いている本 (読書画面のinitで更新)
    reading = false, -- 読書中か (init/onReaderReady/onCloseDocumentで更新)
    pending_message = nil, -- 読書中に保留した完了・失敗通知 {text, timeout}
    pending_scheduled = false,
    instance = nil, -- 最新のインスタンス (保留通知の表示用)
    icon_name = nil, -- ⟲アイコンの判定結果 (メニュー構築で再判定しない)
    checkpoint_loaded = false, -- 前回記録の読み込みは1起動1回
    last_status_refresh = 0,
    backup_installed = nil, -- ローカルバックアップ有無の判定結果
    backup_tmp_checked_at = 0,
    backup_tmp_active = false,
    serial_lock_held = false, -- 起動時順番待ちロックを保持中か
    serial_lock_started = nil,
    serial_lock_heartbeat = 0,
}

local unpack = unpack or table.unpack

----------------------------------------------------------------------
-- 小物
----------------------------------------------------------------------

local function shallow_copy(t)
    local out = {}
    for k, v in pairs(t or {}) do out[k] = v end
    return out
end

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function now_seconds()
    local ok, socket = pcall(require, "socket")
    if ok and socket and socket.gettime then
        return socket.gettime()
    end
    return os.time()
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

-- 数値文字参照をUTF-8へ。string.charは255超で例外になるため、
-- 日本語等 (&#12354; 形式) でも落ちないよう符号化する。
local function utf8_char(cp)
    cp = tonumber(cp)
    if not cp or cp < 0 or cp > 0x10FFFF
            or (cp >= 0xD800 and cp <= 0xDFFF) then
        return ""
    end
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40),
            0x80 + cp % 0x40)
    end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000),
            0x80 + math.floor(cp / 0x40) % 0x40,
            0x80 + cp % 0x40)
    end
    return string.char(0xF0 + math.floor(cp / 0x40000),
        0x80 + math.floor(cp / 0x1000) % 0x40,
        0x80 + math.floor(cp / 0x40) % 0x40,
        0x80 + cp % 0x40)
end

local function xml_unescape(s)
    if not s then return nil end
    s = s:gsub("&lt;", "<"):gsub("&gt;", ">")
        :gsub("&quot;", '"'):gsub("&apos;", "'")
        :gsub("&#x(%x+);", function(h)
            return utf8_char(tonumber(h, 16)) end)
        :gsub("&#(%d+);", utf8_char)
        :gsub("&amp;", "&")
    return s
end

local MONTHS = { Jan=1, Feb=2, Mar=3, Apr=4, May=5, Jun=6,
    Jul=7, Aug=8, Sep=9, Oct=10, Nov=11, Dec=12 }
-- UTCとの差は1回だけ求める (一覧の件数分 os.date を呼ばない)。
local utc_offset_cache = nil
local function utc_offset(t)
    if utc_offset_cache == nil then
        utc_offset_cache =
            os.difftime(t, os.time(os.date("!*t", t)))
    end
    return utc_offset_cache
end

-- "Wed, 17 Dec 2026 01:00:00 GMT" / ISO8601 を epoch 秒へ (UTCとして解釈)
local function parse_http_date(s)
    if not s then return nil end
    local d, mon, y, hh, mm, ss =
        s:match("(%d+)%s+(%a+)%s+(%d+)%s+(%d+):(%d+):(%d+)")
    if d and MONTHS[mon] then
        local t = os.time{ year = tonumber(y), month = MONTHS[mon],
            day = tonumber(d), hour = tonumber(hh),
            min = tonumber(mm), sec = tonumber(ss), isdst = false }
        if not t then return nil end
        return math.floor(t + utc_offset(t))
    end
    local yy, mo, dd, h2, m2, s2 =
        s:match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
    if yy then
        local t = os.time{ year = tonumber(yy), month = tonumber(mo),
            day = tonumber(dd), hour = tonumber(h2),
            min = tonumber(m2), sec = tonumber(s2), isdst = false }
        if not t then return nil end
        return math.floor(t + utc_offset(t))
    end
    return nil
end

-- PROPFIND応答の1件分 (response要素) を解析する。
local function parse_propfind_entry(block)
    local href = block:match("<[^>]*:?href[^>]*>(.-)</[^>]*:?href>")
    if not href then return nil end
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
    return {
        href = href,
        is_dir = is_dir,
        size = size,
        mtime = parse_http_date(mtime_raw and trim(mtime_raw)),
        etag = etag,
    }
end

-- PROPFIND応答の逐次解析器。受信した塊ごとに、完結した
-- response要素だけを1件ずつ on_entry へ渡す。応答全体
-- (最大4MB) と全件の表を同時に抱えず、解析の山も受信の
-- 刻みごとに分散する。保持するのは未完結の1件分だけ。
-- feed(data) -> true / nil, err。finish() -> true / nil, err
-- (途中で切れた応答はエラーにする)。
local function new_propfind_parser(on_entry)
    local buf = ""
    local count = 0
    local parser = {}
    function parser:feed(data)
        if not data or data == "" then return true end
        buf = buf .. data
        local pos = 1
        while true do
            local s, e = buf:find("</[^>]*:?response%s*>", pos)
            if not s then break end
            count = count + 1
            if count > MAX_PROPFIND_ENTRIES then
                return nil, "フォルダ一覧の件数が多すぎます ("
                    .. MAX_PROPFIND_ENTRIES .. "件超)"
            end
            local entry = parse_propfind_entry(buf:sub(pos, e))
            pos = e + 1
            if entry then on_entry(entry) end
        end
        buf = buf:sub(pos)
        -- 次のresponse開始より前の前置き (multistatus開始等) は
        -- 捨てる。開始タグが塊の境界で分かれる場合に備え、
        -- 見つからない時は末尾だけ残す。
        local start = buf:find("<[^>]*:?response[%s>]")
        if start then
            if start > 1 then buf = buf:sub(start) end
        elseif #buf > 4096 then
            buf = buf:sub(-1024)
        end
        if #buf > MAX_PROPFIND_ENTRY then
            return nil, "フォルダ一覧の1件分が大きすぎます"
        end
        return true
    end
    function parser:finish()
        -- 未完結のresponseが残っていたら途中で切れた応答。
        if buf:find("<[^>]*:?response[%s>]") then
            return nil, "フォルダ一覧の応答が途中で切れています"
        end
        return true
    end
    function parser:count() return count end
    return parser
end

-- PROPFIND応答 (multistatus XML) を解析する (一括版。逐次解析器
-- を使うため、通常の取得経路では応答全体を抱えない)。
-- 戻り値: entries = { {href=, is_dir=, size=, mtime=, etag=}, ... }
local function parse_propfind(xml)
    local entries = {}
    if type(xml) ~= "string" then return entries end
    local parser = new_propfind_parser(function(entry)
        entries[#entries + 1] = entry
    end)
    parser:feed(xml)
    return entries
end

local function base64(data)
    local ok, mime = pcall(require, "mime")
    if ok and mime and mime.b64 then
        return (mime.b64(data):gsub("%s", ""))
    end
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

-- 遅延実行を予約する。予約に失敗したら fn を即時実行せず
-- false を返す。即時実行すると、再予約の連鎖がその場で再帰的に
-- 進んで暴走する (呼び出し側はエラー終了/見送りにする)。
local function schedule(delay, fn)
    if UIManager.scheduleIn then
        local ok, err = pcall(UIManager.scheduleIn, UIManager, delay, fn)
        if ok then return true end
        logger.warn("KoofrSync: scheduleIn failed:", tostring(err))
    else
        logger.warn("KoofrSync: UIManager.scheduleIn unavailable")
    end
    return false
end

-- 読書中判定。init時にui.documentがあれば読書中、onReaderReadyで
-- 読書中、onCloseDocumentとファイルブラウザ側initで読書中で
-- なくなる。既存のshared.open_pathも併せて見る (閉じた本と
-- 開いている本がずれた場合に、読書中の通知を誤って出さないため)。
local function is_reading()
    return shared.reading or shared.open_path ~= nil
end

-- 本を閉じた直後は画面遷移中なので、少し遅らせてから表示する。
-- 表示直前に読書中でないことを再確認し、次の本を開いていたら
-- 保留を続ける。
local DEFERRED_MESSAGE_DELAY_SECONDS = 3

-- 保留中の完了・失敗通知を出す試み。状況画面を開いている場合は
-- そこで結果が見えるため、保留分も出さずに捨てる。scheduleInが
-- 無い/失敗した場合は保留したままにし、allow_directの時
-- (ファイルブラウザ側init) だけその場で表示する。
local function flush_pending_message(allow_direct)
    if is_reading() or not shared.pending_message
            or shared.pending_scheduled then
        return
    end
    if shared.status_menu then
        shared.pending_message = nil
        return
    end
    local function show_pending()
        if is_reading() or not shared.pending_message then return end
        if shared.status_menu then
            shared.pending_message = nil
            return
        end
        local msg = shared.pending_message
        shared.pending_message = nil
        local inst = shared.instance
        if inst and inst.showMessage then
            inst:showMessage(msg.text, msg.timeout)
        end
    end
    shared.pending_scheduled = true
    if schedule(DEFERRED_MESSAGE_DELAY_SECONDS, function()
            shared.pending_scheduled = false
            show_pending()
        end) then
        return
    end
    shared.pending_scheduled = false
    if allow_direct then show_pending() end
end

-- 同期完了・失敗の通知用 (_finishから)。読書中なら保留し、
-- 本を閉じた後にflush_pending_messageで表示する。読書中で
-- なければ従来どおりその場で表示する。手動操作への即時エラー
-- 表示はここを通さず、従来どおりshowMessageを直接使う。
local function notify_finish_message(self, text, timeout)
    if self then shared.instance = self end
    if is_reading() then
        -- 最新の結果だけ残す (古い通知を重ねて出さない)。
        shared.pending_message = { text = text, timeout = timeout }
        return
    end
    self:showMessage(text, timeout)
end

----------------------------------------------------------------------
-- 非同期HTTPクライアント (ノンブロッキングsocket + 時間スライス)
--
-- 同期HTTP (ssl.https.request) は受信が終わるまでUIスレッドを
-- 塞ぐため、回線が遅いと「応答していません」になる。ここでは
-- 接続・TLSハンドシェイク・送信・受信をすべて settimeout(0) で
-- 行い、UIManager:scheduleIn のディレイを挟んで少しずつ進める。
----------------------------------------------------------------------

local function parse_url(url)
    local scheme, host, port, path =
        url:match("^(https?)://([^/:]+):?(%d*)(/.*)$")
    if not scheme then
        scheme, host, port = url:match("^(https?)://([^/:]+):?(%d*)$")
        path = "/"
    end
    if not scheme then return nil end
    port = tonumber(port) or (scheme == "https" and 443 or 80)
    return { scheme = scheme, host = host, port = port, path = path }
end

-- レスポンスヘッダ部を解析する。戻り値: code, headers(小文字キー)
local function parse_response_head(head)
    local code = tonumber(head:match("^HTTP/%d%.%d%s+(%d+)"))
    local headers = {}
    for line in head:gmatch("[^\r\n]+") do
        local k, v = line:match("^([^:]+):%s*(.*)$")
        if k then headers[k:lower()] = trim(v) end
    end
    return code, headers
end

-- chunked transfer-encoding の逐次デコーダ。
-- feed(data) -> done(bool), err。on_data(chunk) で本文を渡す。
local function new_chunked_decoder(on_data)
    -- bufにはサイズ行/トレーラ行の途中だけを保持し、本文は
    -- 受け取った塊から直接渡す。大きなchunkでも文字列全体を
    -- 繰り返しコピーしない (メモリとCPUの山を避ける)。
    local buf = ""
    local state = "size" -- size / data / crlf / trailer / done
    local remaining = 0
    local crlf_left = 0
    local decoder = {}
    function decoder:feed(data)
        if state == "done" then return true end
        local pos = 1
        local len = #data
        while pos <= len do
            if state == "size" or state == "trailer" then
                -- 行末の \r と \n が塊の境界で分かれた場合
                if buf:sub(-1) == "\r"
                        and data:sub(pos, pos) == "\n" then
                    buf = buf:sub(1, -2) .. "\r\n"
                    -- 下の行処理で拾えるよう、保持分を先頭に置く
                    data = buf .. data:sub(pos + 1)
                    buf = ""
                    len = #data
                    pos = 1
                end
                local line_end = data:find("\r\n", pos, true)
                if not line_end then
                    -- 行末の \r だけが次の塊に分かれる場合に備え、
                    -- 末尾1文字を残して保持する。
                    buf = buf .. data:sub(pos)
                    if #buf > MAX_CHUNKED_LINE then
                        return false, "chunked応答の行が長すぎます"
                    end
                    return false
                end
                local line = buf .. data:sub(pos, line_end - 1)
                buf = ""
                pos = line_end + 2
                if state == "trailer" then
                    if line == "" then
                        state = "done"
                        return true
                    end
                else
                    local size = tonumber(line:match("^%s*(%x+)"), 16)
                    if not size then
                        return false,
                            "chunked応答の解析に失敗しました: "
                            .. line:sub(1, 80)
                    end
                    if size == 0 then
                        state = "trailer"
                    else
                        remaining = size
                        state = "data"
                    end
                end
            elseif state == "data" then
                -- 大きなchunkでも一度に渡さず8KBずつ渡す
                -- (書き込み/解析の山を作らない)。
                local take = math.min(len - pos + 1, remaining, 8192)
                on_data(data:sub(pos, pos + take - 1))
                pos = pos + take
                remaining = remaining - take
                if remaining == 0 then
                    state = "crlf"
                    crlf_left = 2
                end
            elseif state == "crlf" then
                local take = math.min(len - pos + 1, crlf_left)
                pos = pos + take
                crlf_left = crlf_left - take
                if crlf_left == 0 then state = "size" end
            else
                return true
            end
        end
        return state == "done"
    end
    function decoder:is_done() return state == "done" end
    return decoder
end

-- req: { method, url, body, headers(table), dest_path,
--        on_bytes(n), on_done(body_or_true, code, err) }
-- 戻り値: 中断用ハンドル { abort = function() end }
local async_http_request -- 前方宣言 (再試行ラッパー)
local function async_http_request_once(req)
    local handle = { aborted = false }
    -- コールバックの例外で後片付けが止まらないよう包む。
    -- 同期側のコールバックは自前でもpcallして終了処理を通す。
    local function call_on_done(...)
        local ok, err = pcall(req.on_done, ...)
        if not ok then
            logger.warn("KoofrSync: on_done callback failed:",
                tostring(err))
        end
    end
    -- 開始直後のエラー通知。予約できなければその場で通知する
    -- (呼び出し側の再予約が失敗すれば終了処理へ回るため、
    -- 再帰的に進み続けることはない)。
    local function notify_later(...)
        local args = { ... }
        local n = select("#", ...)
        if not schedule(0.01, function()
                call_on_done(unpack(args, 1, n))
            end) then
            call_on_done(...)
        end
    end
    local parsed = parse_url(req.url)
    if not parsed then
        notify_later(nil, nil, "URLを解釈できません: " .. req.url)
        return handle
    end
    local ok_socket, socket = pcall(require, "socket")
    if not ok_socket or not socket or not socket.tcp then
        notify_later(nil, nil,
            "通信用モジュール (socket) が読み込めません")
        return handle
    end

    local conn, file
    local stage = "connect" -- connect/handshake/send/recv/done
    local send_data, send_pos = nil, 1
    local recv_buf = ""
    local head_done = false
    local code, headers
    local body_chunks, body_len = {}, 0
    -- 続きから受ける場合 (Range) は既に一時ファイルにある分
    local resume_from = req.dest_path and (req.resume_from or 0) or 0
    local received_len = resume_from
    local append_mode = false
    -- 受信上限: 期待サイズが分かればそれを超えた時点で中断。
    -- 分からなければダウンロードは1GB、本文 (PROPFIND等) は
    -- 数MBを上限にする。
    local max_bytes
    if req.expected_size then
        max_bytes = req.expected_size
    elseif req.max_bytes then
        max_bytes = req.max_bytes
    elseif req.dest_path then
        max_bytes = MAX_DOWNLOAD_BYTES
    else
        max_bytes = MAX_BODY
    end
    local content_remaining = nil
    local chunked = nil
    local last_progress = now_seconds()
    local redirects = req.redirects or 0
    local function notify_stage(name)
        if req.on_stage then
            pcall(req.on_stage, name, received_len)
        end
    end

    local function cleanup()
        if file then pcall(function() file:close() end) file = nil end
        if conn then pcall(function() conn:close() end) conn = nil end
    end
    handle.abort = function()
        -- 完了後のabortで完成した一時ファイルを消さない
        -- (リダイレクト先が進行中の場合だけ後片付けする)。
        if stage == "done" and not handle.next then return end
        handle.aborted = true
        cleanup()
        if req.dest_path then os.remove(req.dest_path) end
    end

    local function fail(err, http_code, retryable, reset_part)
        if stage == "done" then return end
        local failed_stage = stage
        stage = "done"
        cleanup()
        -- 再試行する場合は一時ファイルを残し、続きから受ける。
        if req.dest_path and not req.keep_dest_on_fail then
            os.remove(req.dest_path)
        end
        call_on_done(nil, http_code, err, {
            stage = failed_stage,
            received_len = received_len,
            retryable = retryable and true or false,
            reset_part = reset_part and true or false,
        })
    end

    local function succeed()
        if stage == "done" then return end
        stage = "done"
        cleanup()
        if req.dest_path then
            if (code >= 200 and code < 300)
                    or (code == 416 and resume_from > 0
                        and req.expected_size
                        and resume_from >= req.expected_size) then
                call_on_done(true, code)
            else
                os.remove(req.dest_path)
                call_on_done(nil, code, "HTTP " .. tostring(code))
            end
        else
            local body = table.concat(body_chunks)
            if code >= 200 and code < 300 then
                call_on_done(body, code)
            else
                local detail = trim(body:gsub("<[^>]+>", " ")):sub(1, 200)
                call_on_done(nil, code, "HTTP " .. tostring(code)
                    .. (detail ~= "" and (": " .. detail) or ""))
            end
        end
    end

    local function deliver_body(data)
        if stage == "done" then return false end
        if #data == 0 then return true end
        received_len = received_len + #data
        if received_len > max_bytes then
            fail(string.format(
                "受信サイズが上限を超えたため中断しました"
                .. " (上限 %d バイト)", max_bytes))
            return false
        end
        last_progress = now_seconds()
        if req.on_bytes then
            local ok_cb, cb_err = pcall(req.on_bytes, #data)
            if not ok_cb then
                fail("受信コールバックでエラー: " .. tostring(cb_err))
                return false
            end
        end
        if req.on_body_chunk and code and code >= 200
                and code < 300 then
            -- 本文を抱えず、受け取った塊ごとに処理する
            -- (フォルダ一覧の逐次解析)。
            local ok_cb, cb_err = pcall(req.on_body_chunk, data)
            if not ok_cb then
                fail("受信データの処理でエラー: "
                    .. tostring(cb_err), code)
                return false
            end
            return true
        end
        if req.dest_path then
            if not file then
                file = io.open(req.dest_path,
                    append_mode and "ab" or "wb")
                if not file then
                    fail("保存先ファイルを開けません: " .. req.dest_path)
                    return false
                end
                if file.setvbuf then
                    pcall(file.setvbuf, file, "full", 65536)
                end
            end
            local okw, werr = file:write(data)
            if not okw then
                fail("ファイルへ書けません: " .. tostring(werr))
                return false
            end
        else
            -- エラー応答の詳細表示用。成功応答は逐次処理する
            -- ため、ここに溜まるのは上限までで十分。
            if body_len < 8192 then
                body_len = body_len + #data
                body_chunks[#body_chunks + 1] = data
            end
        end
        return true
    end

    -- 受信データを処理する。戻り値: 完了したら true
    local function feed(data)
        if not head_done then
            recv_buf = recv_buf .. data
            local head_end = recv_buf:find("\r\n\r\n", 1, true)
            if not head_end then
                if #recv_buf > 65536 then
                    fail("応答ヘッダが大きすぎます")
                    return true
                end
                return false
            end
            local head = recv_buf:sub(1, head_end - 1)
            local rest = recv_buf:sub(head_end + 4)
            recv_buf = ""
            code, headers = parse_response_head(head)
            if not code then
                fail("応答を解釈できません: " .. head:sub(1, 120))
                return true
            end
            head_done = true
            last_progress = now_seconds()
            if code == 416 and resume_from > 0
                    and req.expected_size
                    and resume_from >= req.expected_size then
                succeed()
                return true
            end
            -- リダイレクト (最大3回)。ホストが変わる場合は
            -- Authorizationを落とす。
            local location = headers["location"]
            if location and (code == 301 or code == 302 or code == 303
                    or code == 307 or code == 308) then
                if redirects >= 3 then
                    fail("リダイレクトが多すぎます", code)
                    return true
                end
                local next_url = location
                if not location:match("^https?://") then
                    next_url = parsed.scheme .. "://" .. parsed.host
                        .. (parsed.port ~= (parsed.scheme == "https"
                            and 443 or 80)
                            and (":" .. parsed.port) or "")
                        .. (location:sub(1, 1) == "/" and location
                            or "/" .. location)
                end
                local next_parsed = parse_url(next_url)
                local next_headers = {}
                for k, v in pairs(req.headers or {}) do
                    if not (k:lower() == "authorization" and next_parsed
                            and next_parsed.host ~= parsed.host) then
                        next_headers[k] = v
                    end
                end
                stage = "done"
                cleanup()
                local next_req = shallow_copy(req)
                next_req.url = next_url
                next_req.headers = next_headers
                next_req.redirects = redirects + 1
                if code == 303 then
                    next_req.method = "GET"
                    next_req.body = nil
                end
                local ok_next, next_handle = pcall(
                    async_http_request_once, next_req)
                if not ok_next then
                    if req.dest_path then os.remove(req.dest_path) end
                    call_on_done(nil, code,
                        "リダイレクト先への接続開始に失敗しました: "
                        .. tostring(next_handle))
                    return true
                end
                handle.next = next_handle
                local orig_abort = handle.abort
                handle.abort = function()
                    orig_abort()
                    if handle.next and handle.next.abort then
                        handle.next.abort()
                    end
                end
                return true
            end
            -- 続きから受ける要求への応答確認。
            if resume_from > 0 then
                if code == 206 then
                    local range_start = tonumber(
                        (headers["content-range"] or "")
                        :match("bytes%s+(%d+)%-"))
                    if range_start ~= resume_from then
                        fail("続きからの取得位置が合いません"
                            .. " (Content-Range: "
                            .. tostring(headers["content-range"])
                            .. ")", code, true, true)
                        return true
                    end
                    append_mode = true
                elseif code >= 200 and code < 300 then
                    -- サーバーがRangeを受け付けず最初から送る形。
                    -- 一時ファイルを作り直してこの応答をそのまま使う。
                    if req.on_restart then
                        pcall(req.on_restart, resume_from)
                    end
                    resume_from = 0
                    received_len = 0
                    append_mode = false
                end
            end
            local te = headers["transfer-encoding"] or ""
            if te:lower():find("chunked", 1, true) then
                chunked = new_chunked_decoder(function(chunk)
                    deliver_body(chunk)
                end)
            elseif headers["content-length"] then
                content_remaining = tonumber(headers["content-length"])
            end
            if content_remaining
                    and received_len + content_remaining > max_bytes then
                fail(string.format(
                    "受信サイズが上限を超えています"
                    .. " (Content-Length %d バイト、上限 %d バイト)",
                    content_remaining, max_bytes), code)
                return true
            end
            if rest ~= "" then return feed(rest) end
            if content_remaining == 0 then
                succeed()
                return true
            end
            return false
        end
        -- 本文
        if chunked then
            local done, err = chunked:feed(data)
            if err then fail(err, code) return true end
            if done then succeed() return true end
            return false
        elseif content_remaining then
            local take = math.min(#data, content_remaining)
            if not deliver_body(data:sub(1, take)) then return true end
            content_remaining = content_remaining - take
            if content_remaining <= 0 then
                succeed()
                return true
            end
            return false
        else
            -- Connection: close まで読む
            if not deliver_body(data) then return true end
            return false
        end
    end

    local function build_request()
        local lines = {
            string.format("%s %s HTTP/1.1", req.method, parsed.path),
            "Host: " .. parsed.host
                .. (parsed.port ~= (parsed.scheme == "https" and 443 or 80)
                    and (":" .. parsed.port) or ""),
            "Connection: close",
        }
        for k, v in pairs(req.headers or {}) do
            lines[#lines + 1] = k .. ": " .. v
        end
        if resume_from > 0 then
            lines[#lines + 1] = "Range: bytes="
                .. resume_from .. "-"
        end
        if req.body then
            lines[#lines + 1] = "Content-Length: " .. #req.body
        end
        return table.concat(lines, "\r\n") .. "\r\n\r\n"
            .. (req.body or "")
    end

    local step
    step = function()
        if handle.aborted or stage == "done" then return end
        if now_seconds() - last_progress > INACTIVITY_TIMEOUT then
            fail("通信が" .. INACTIVITY_TIMEOUT
                .. "秒以上進まないため中断しました", code, true)
            return
        end
        local slice_start = now_seconds()
        local slice_bytes = 0
        -- 1スライス: 予算秒 / 受信量上限まで進める (自動時は
        -- req 側で小さい値が渡る。未指定は手動の従来値)
        local slice_budget = req.slice_budget or SLICE_BUDGET
        while stage ~= "done" and not handle.aborted do
            if stage == "connect" then
                if not conn then
                    local ok_tcp, tcp = pcall(socket.tcp)
                    if not ok_tcp or not tcp then
                        fail("ソケットを作れません")
                        return
                    end
                    conn = tcp
                    notify_stage("connect")
                    pcall(conn.settimeout, conn, 0)
                    -- 名前解決だけはここで短く止まることがある
                    local ok_call, okc, err = pcall(conn.connect,
                        conn, parsed.host, parsed.port)
                    if not ok_call then
                        fail("接続に失敗しました: " .. tostring(okc), nil, true)
                        return
                    end
                    if okc then
                        stage = parsed.scheme == "https"
                            and "handshake" or "send"
                        if stage == "send" then
                            send_data = build_request()
                        end
                        last_progress = now_seconds()
                    elseif err == "timeout"
                            or err == "Operation already in progress"
                            or err == "already connected" then
                        if err == "already connected" then
                            stage = parsed.scheme == "https"
                                and "handshake" or "send"
                            if stage == "send" then
                                send_data = build_request()
                            end
                        end
                        break -- 次のスライスで接続完了を待つ
                    else
                        fail("接続に失敗しました: " .. tostring(err), nil, true)
                        return
                    end
                else
                    -- 接続完了待ち: 書き込み可能 + getpeernameで判定
                    local writable = false
                    if socket.select then
                        local ok_sel, _, sendt = pcall(socket.select,
                            nil, { conn }, 0)
                        writable = ok_sel and sendt and sendt[1] == conn
                    end
                    local ok_peer, peer = pcall(conn.getpeername, conn)
                    if not ok_peer then peer = nil end
                    if peer then
                        stage = parsed.scheme == "https"
                            and "handshake" or "send"
                        if stage == "send" then
                            send_data = build_request()
                        end
                        last_progress = now_seconds()
                    elseif writable then
                        fail("接続に失敗しました (相手に届きません)", nil, true)
                        return
                    else
                        break
                    end
                end
            elseif stage == "handshake" then
                if not handle._wrapped then
                    notify_stage("handshake")
                    local ok_ssl, ssl = pcall(require, "ssl")
                    if not ok_ssl or not ssl or not ssl.wrap then
                        fail("TLS用モジュール (ssl) が読み込めません")
                        return
                    end
                    local ok_wrap, wrapped, werr = pcall(ssl.wrap,
                        conn, {
                        mode = "client",
                        protocol = "any",
                        verify = "none",
                        options = { "all", "no_sslv2", "no_sslv3",
                            "no_tlsv1" },
                    })
                    if not ok_wrap then
                        fail("TLS接続を作れません: "
                            .. tostring(wrapped))
                        return
                    end
                    if not wrapped then
                        fail("TLS接続を作れません: " .. tostring(werr))
                        return
                    end
                    conn = wrapped
                    handle._wrapped = true
                    if conn.sni then pcall(conn.sni, conn, parsed.host) end
                    pcall(conn.settimeout, conn, 0)
                end
                local ok_call, okh, herr = pcall(conn.dohandshake, conn)
                if not ok_call then
                    fail("TLSハンドシェイクに失敗しました: "
                        .. tostring(okh), nil, true)
                    return
                end
                if okh then
                    stage = "send"
                    send_data = build_request()
                    last_progress = now_seconds()
                elseif herr == "wantread" or herr == "wantwrite"
                        or herr == "timeout" then
                    break -- 次のスライスで再試行
                else
                    fail("TLSハンドシェイクに失敗しました: "
                        .. tostring(herr), nil, true)
                    return
                end
            elseif stage == "send" then
                if not handle._send_notified then
                    handle._send_notified = true
                    notify_stage("send")
                end
                local ok_call, sent, serr, partial = pcall(conn.send,
                    conn, send_data, send_pos)
                if not ok_call then
                    fail("送信に失敗しました: " .. tostring(sent), nil, true)
                    return
                end
                if sent then
                    send_pos = sent + 1
                    last_progress = now_seconds()
                    if send_pos > #send_data then
                        stage = "recv"
                    end
                elseif serr == "timeout" or serr == "wantwrite"
                        or serr == "wantread" then
                    if partial then send_pos = partial + 1 end
                    break
                else
                    fail("送信に失敗しました: " .. tostring(serr), nil, true)
                    return
                end
            elseif stage == "recv" then
                if not handle._recv_notified then
                    handle._recv_notified = true
                    notify_stage("recv")
                end
                local ok_call, data, rerr, partial = pcall(conn.receive,
                    conn, RECV_SIZE)
                if not ok_call then
                    fail("受信に失敗しました: " .. tostring(data), code, true)
                    return
                end
                if data then
                    last_progress = now_seconds()
                    slice_bytes = slice_bytes + #data
                    if feed(data) then return end
                elseif partial and #partial > 0 then
                    last_progress = now_seconds()
                    slice_bytes = slice_bytes + #partial
                    if feed(partial) then return end
                    if rerr == "closed" then
                        -- close区切りの本文ならここで完了
                        if head_done and not chunked
                                and not content_remaining then
                            succeed()
                        else
                            fail("接続が途中で切れました", code, true)
                        end
                        return
                    end
                    break
                elseif rerr == "timeout" or rerr == "wantread"
                        or rerr == "wantwrite" then
                    break
                elseif rerr == "closed" then
                    if head_done and not chunked
                            and not content_remaining then
                        succeed()
                    elseif head_done and content_remaining == 0 then
                        succeed()
                    else
                        fail("接続が途中で切れました", code, true)
                    end
                    return
                else
                    fail("受信に失敗しました: " .. tostring(rerr), code, true)
                    return
                end
            end
            if now_seconds() - slice_start > slice_budget
                    or slice_bytes > (req.slice_max_bytes
                        or SLICE_MAX_BYTES) then
                break
            end
        end
        if stage ~= "done" and not handle.aborted then
            if not schedule(req.poll_delay or POLL_DELAY, step) then
                fail("処理の再予約に失敗したため中断しました"
                    .. " (scheduleIn)", code)
            end
        end
    end
    -- ステップ内の例外 (ソケット操作等) でロックやファイルが
    -- 残らないよう、必ず fail 経由で後片付けと通知を通す。
    local step_body = step
    step = function()
        local ok, err = pcall(step_body)
        if not ok then
            logger.warn("KoofrSync: async step failed:",
                tostring(err))
            fail("内部エラーで中断しました: " .. tostring(err), code)
        end
    end
    if not schedule(0.01, step) then
        fail("処理の予約に失敗したため中断しました (scheduleIn)")
    end
    return handle
end

-- 再試行ラッパー: 通信が進まない/途中で切れた場合は接続を
-- 張り直して再試行する。ダウンロードは一時ファイルの続きから
-- Rangeで受け、サーバーがRange非対応ならその1冊だけ最初から
-- 受け直す。HTTPエラー等の再試行しても直らない失敗はそのまま返す。
async_http_request = function(req)
    local handle = { aborted = false }
    local attempt = 0
    local current = nil
    handle.abort = function()
        handle.aborted = true
        if current and current.abort then
            pcall(current.abort)
        end
        if req.dest_path then os.remove(req.dest_path) end
    end
    local function start()
        if handle.aborted then return end
        attempt = attempt + 1
        local attempt_req = shallow_copy(req)
        attempt_req.keep_dest_on_fail = true
        if req.dest_path and attempt > 1 then
            local attr = lfs and lfs.attributes(req.dest_path)
            attempt_req.resume_from = attr and attr.size or 0
            if req.expected_size
                    and attempt_req.resume_from > req.expected_size then
                os.remove(req.dest_path)
                attempt_req.resume_from = 0
            end
        end
        attempt_req.on_done = function(result, code, err, info)
            if handle.aborted then return end
            if not result and info and info.retryable
                    and attempt <= MAX_RETRIES then
                if info.reset_part and req.dest_path then
                    os.remove(req.dest_path)
                end
                local resume = 0
                if req.dest_path then
                    local attr = lfs
                        and lfs.attributes(req.dest_path)
                    resume = attr and attr.size or 0
                end
                if req.on_retry_reset then
                    pcall(req.on_retry_reset)
                end
                if req.on_retry then
                    pcall(req.on_retry, attempt, err, resume,
                        info.stage)
                end
                local delay = RETRY_DELAYS[attempt] or 5
                if not schedule(delay, start) then
                    if req.dest_path then
                        os.remove(req.dest_path)
                    end
                    req.on_done(nil, code,
                        tostring(err)
                        .. " (再試行の予約にも失敗しました)",
                        info)
                end
                return
            end
            if not result and req.dest_path then
                os.remove(req.dest_path)
            end
            req.on_done(result, code, err, info)
        end
        local ok, h = pcall(async_http_request_once, attempt_req)
        if not ok then
            if req.dest_path then os.remove(req.dest_path) end
            req.on_done(nil, nil,
                "通信の開始に失敗しました: " .. tostring(h))
            return
        end
        current = h
    end
    start()
    return handle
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

-- 自動更新は1日1回まで。実際に更新を開始した日
-- (koofrsync_last_sync_date、YYYY-MM-DD) を記録し、同日の
-- 起動では自動実行しない。手動実行はいつでもできるが、手動で
-- 開始した日も記録してその日の自動更新を重ねない。
-- Wi-Fi OFFの見送り等、開始できなかった場合は記録しない。
local function today_string(now)
    return os.date("%Y-%m-%d", now or os.time())
end

local function auto_sync_due(last_date, today)
    -- 記録が今日と一致する時だけ見送る。端末の日時異常等で
    -- 未来日付や壊れた記録が残っても、止まり続けないよう
    -- 一致以外は実行する側に倒す。
    return last_date ~= (today or today_string())
end

function KoofrSync:_lastSyncDate()
    local ok, value = pcall(self.getSetting, self,
        "last_sync_date", nil)
    if ok and type(value) == "string" and value ~= "" then
        return value
    end
    return nil
end

function KoofrSync:_autoSyncDue(today)
    return auto_sync_due(self:_lastSyncDate(), today)
end

-- 今日分として記録する。途中で落ちても同日の自動再試行を
-- しないよう、設定ファイルへすぐ書き出す (flush)。
function KoofrSync:_markSyncToday(today)
    today = today or today_string()
    if self:_lastSyncDate() == today then return true end
    local ok, err = pcall(function()
        self:setSetting("last_sync_date", today)
        if type(G_reader_settings.flush) == "function" then
            G_reader_settings:flush()
        end
    end)
    if not ok then
        logger.warn("KoofrSync: cannot record sync date:",
            tostring(err))
    end
    return ok
end

-- 状況画面用の1行。自動更新がオフの時は出さない。
function KoofrSync:_autoStatusLine()
    local ok, enabled = pcall(self.getSetting, self,
        "auto_on_start", false)
    if not ok or not enabled then return nil end
    if self:_autoSyncDue() then
        return "自動更新: 本日未実施 (1日1回まで)"
    end
    return "自動更新: 本日実施済み (次回は明日以降の起動時)"
end

-- DataStorage のディレクトリ取得を1か所にまとめる。読めない環境では
-- nil を返し、呼び出し側は従来どおり「使えない」として進める。
local function data_storage_dir(method)
    local ok, DataStorage = pcall(require, "datastorage")
    if not ok or not DataStorage
            or type(DataStorage[method]) ~= "function" then
        return nil
    end
    local ok_dir, dir = pcall(DataStorage[method], DataStorage)
    if not ok_dir or type(dir) ~= "string" or dir == "" then
        return nil
    end
    return dir:gsub("/+$", "")
end

local function settings_path(name)
    local dir = data_storage_dir("getSettingsDir")
    return dir and (dir .. "/" .. name) or nil
end

----------------------------------------------------------------------
-- 起動時の自動処理の順番待ち (共通プロトコル)
--
-- 自動バックアップ・自作プラグイン更新の自動確認・EPUB修正の
-- 自動処理と同時に動かないよう、共通ロックファイルで直列化する。
--   ロック: DataStorage:getSettingsDir()
--           .. "/kai_startup_serial.lock"
--           1行目=所有者名、2行目=開始時刻 (epoch) のテキスト
--   取得: 自動処理の開始前に試み、他者が保持中 (ファイルがあり
--         更新時刻が10分以内) なら10秒ごとに再確認して待つ。
--         10分以上古いロックは残骸として奪ってよい。
--   保持中: 段階の区切りで更新時刻を新しくする (heartbeat)。
--   解放: 終了・中止・例外時に、自分が所有者の場合のみ消す。
--   待ち上限30分を超えたらその起動では自動処理を見送る。
--   手動実行はロックに縛られないが、実行中はロックを取る
--   (他者が保持中なら空いた時点で取る)。
-- 実行順序の目安: バックアップ優先 → Koofr/プラグイン更新確認
-- → EPUB修正の自動処理。Koofr側は既存のバックアップ優先・
-- 完了後20秒待ちの後にロック取得を試みる。
----------------------------------------------------------------------

local SERIAL_LOCK_OWNER = "koofrsync"
local SERIAL_LOCK_STALE_SECONDS = 600 -- 10分
local SERIAL_LOCK_WAIT_SECONDS = 1800 -- 待ち上限30分
local SERIAL_LOCK_RETRY_SECONDS = 10

local function serial_lock_path()
    return settings_path("kai_startup_serial.lock")
end

-- ロックファイルを読む。戻り値: owner, started_at, mtime
-- (ファイルが無ければ owner=nil)
local function read_serial_lock()
    local path = serial_lock_path()
    if not path then return nil end
    local f = io.open(path, "r")
    if not f then return nil end
    local owner = f:read("*l")
    local started = tonumber(f:read("*l") or "")
    f:close()
    local attr = lfs.attributes and lfs.attributes(path)
    return trim(owner or ""), started,
        attr and attr.modification or nil
end

-- ロック取得を試みる。戻り値: acquired(bool), holder(owner名)
-- ロックの場所が判定できない環境では、自動更新を止め続けない
-- よう取得できたものとして進む (保持記録だけ付ける)。
local function try_acquire_serial_lock()
    if shared.serial_lock_held then
        return false, SERIAL_LOCK_OWNER
    end
    local path = serial_lock_path()
    if not path then
        shared.serial_lock_held = true
        shared.serial_lock_started = os.time()
        shared.serial_lock_heartbeat = now_seconds()
        return true
    end
    local attr = lfs.attributes and lfs.attributes(path)
    if attr then
        local mtime = attr.modification
        if not mtime
                or os.time() - mtime
                    < SERIAL_LOCK_STALE_SECONDS then
            local owner = read_serial_lock()
            return false, owner ~= "" and owner or "他の自動処理"
        end
        -- 10分以上古いロックは残骸として奪う
    end
    local started = os.time()
    local f = io.open(path, "w")
    if not f then
        -- 書けない場合は順番待ちなしで進む (自動更新を止めない)
        logger.warn("KoofrSync: cannot write serial lock:",
            path)
        shared.serial_lock_held = true
        shared.serial_lock_started = started
        shared.serial_lock_heartbeat = now_seconds()
        return true
    end
    f:write(SERIAL_LOCK_OWNER .. "\n" .. started .. "\n")
    f:close()
    local owner = read_serial_lock()
    if owner ~= SERIAL_LOCK_OWNER then
        return false, owner ~= "" and owner or "他の自動処理"
    end
    shared.serial_lock_held = true
    shared.serial_lock_started = started
    shared.serial_lock_heartbeat = now_seconds()
    return true
end

-- 自分が所有者の場合のみロックを消す。
local function release_serial_lock()
    if not shared.serial_lock_held then return end
    shared.serial_lock_held = false
    shared.serial_lock_started = nil
    local path = serial_lock_path()
    if not path then return end
    local owner = read_serial_lock()
    if owner == SERIAL_LOCK_OWNER then
        os.remove(path)
    end
end

-- 保持中ロックの更新時刻を新しくする (30秒に1回まで)。
-- 所有者が変わっていたら保持を失ったものとして扱う。
local function heartbeat_serial_lock()
    if not shared.serial_lock_held then return end
    local now = now_seconds()
    if now - (shared.serial_lock_heartbeat or 0) < 30 then
        return
    end
    shared.serial_lock_heartbeat = now
    local path = serial_lock_path()
    if not path then return end
    local owner = read_serial_lock()
    if owner ~= SERIAL_LOCK_OWNER then
        shared.serial_lock_held = false
        shared.serial_lock_started = nil
        return
    end
    local touched = false
    if lfs.touch then
        local t = os.time()
        touched = pcall(lfs.touch, path, t, t)
    end
    if not touched then
        local f = io.open(path, "w")
        if f then
            f:write(SERIAL_LOCK_OWNER .. "\n"
                .. tostring(shared.serial_lock_started
                    or os.time()) .. "\n")
            f:close()
        end
    end
end

-- 実行中の段階の区切りで呼ぶ。保持中ならheartbeatし、
-- 手動実行で他者のロック待ちだった場合は空いていれば取る
-- (10秒に1回まで確認する)。
function KoofrSync:_serialLockTick(state)
    if not state then return end
    if state.serial_lock then
        heartbeat_serial_lock()
        if not shared.serial_lock_held then
            state.serial_lock = false
            state.serial_lock_pending = true
            state.serial_lock_next_try = 0
        end
    elseif state.serial_lock_pending then
        local now = now_seconds()
        if now < (state.serial_lock_next_try or 0) then return end
        state.serial_lock_next_try =
            now + SERIAL_LOCK_RETRY_SECONDS
        if try_acquire_serial_lock() then
            state.serial_lock = true
            state.serial_lock_pending = false
        end
    end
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

function KoofrSync:loadRecords()
    local path = settings_path("koofrsync_records.lua")
    if not path then return {} end
    local fn = loadfile(path)
    if not fn then return {} end
    local ok2, data = pcall(fn)
    if ok2 and type(data) == "table" then return data end
    return {}
end

function KoofrSync:saveRecords(records)
    local path = settings_path("koofrsync_records.lua")
    if not path then return false end
    local lines = { "return {\n" }
    for rel, rec in pairs(records or {}) do
        lines[#lines + 1] = string.format(
            "  [%q] = { size = %s, mtime = %s, etag = %s },\n",
            rel,
            rec.size and tostring(rec.size) or "nil",
            rec.mtime and tostring(rec.mtime) or "nil",
            rec.etag and string.format("%q", rec.etag) or "nil")
    end
    lines[#lines + 1] = "}\n"
    -- 一時ファイルへ書いてからrenameし、途中で落ちても
    -- 記録ファイルが壊れないようにする。
    local tmp = path .. ".tmp"
    local f, ferr = io.open(tmp, "w")
    if not f then
        logger.warn("KoofrSync: cannot open records tmp:",
            tostring(ferr))
        return false
    end
    local wok, werr = f:write(table.concat(lines))
    local cok, cerr = f:close()
    if not wok or (cok == nil and cerr ~= nil) then
        os.remove(tmp)
        logger.warn("KoofrSync: cannot write records:",
            tostring(werr or cerr))
        return false
    end
    local renamed, rerr = os.rename(tmp, path)
    if not renamed then
        os.remove(tmp)
        logger.warn("KoofrSync: cannot replace records:",
            tostring(rerr))
        return false
    end
    return true
end

----------------------------------------------------------------------
-- WebDAV通信 (非同期)
----------------------------------------------------------------------

local PROPFIND_BODY = '<?xml version="1.0" encoding="utf-8"?>'
    .. '<propfind xmlns="DAV:"><prop>'
    .. '<resourcetype/><getcontentlength/>'
    .. '<getlastmodified/><getetag/>'
    .. '</prop></propfind>'

function KoofrSync:authHeaders(extra)
    local headers = {
        ["User-Agent"] = "KOReader-KoofrSync/0.6.13",
        ["Authorization"] = "Basic " .. base64(
            trim(self:getSetting("email", "")) .. ":"
            .. trim(self:getSetting("password", ""))),
    }
    for k, v in pairs(extra or {}) do headers[k] = v end
    return headers
end

-- フォルダ直下の一覧を非同期で取得する。応答は受信の刻み
-- ごとに逐次解析し、1件ごとに処理する (応答全体を抱えない)。
-- on_entry があれば1件ごとに渡し、完了時は callback(true)。
-- 無ければ一覧を集めて callback(entries)。失敗時は
-- callback(nil, err)。再試行で取り直す場合は、集めた一覧と
-- 解析状態を捨てる (on_entry 側は重複を避けること)。
-- 戻り値: 中断用ハンドル
function KoofrSync:listFolderAsync(rel, callback, on_stage, on_retry,
        on_entry, auto)
    rel = (rel or ""):gsub("^/+", "")
    if rel ~= "" and rel:sub(-1) ~= "/" then rel = rel .. "/" end
    local url = self:baseUrl() .. encode_path(rel)
    local base_path = self:basePath()
    local list = {}
    local parse_err = nil
    local function handle_entry(e)
        local erel = href_to_relpath(e.href, base_path)
        if erel == rel or erel == rel:gsub("/$", "") then
            return -- フォルダ自身
        end
        e.rel = erel
        e.name = erel:gsub("/$", ""):match("([^/]+)$") or erel
        if on_entry then
            on_entry(e)
        else
            list[#list + 1] = e
        end
    end
    local parser = new_propfind_parser(handle_entry)
    return async_http_request{
        method = "PROPFIND",
        url = url,
        body = PROPFIND_BODY,
        max_bytes = MAX_PROPFIND_BODY,
        -- 解析も受信スライス内で行うため、1スライスの受信量を
        -- ダウンロードより小さく刻む。自動時はさらに小さく、
        -- 予算・間隔も自動用に落とす (手動・フォルダ選択・
        -- 接続診断は auto 未指定で従来どおり)。
        slice_max_bytes = slice_profile(auto).list_max_bytes,
        slice_budget = slice_profile(auto).budget,
        poll_delay = slice_profile(auto).poll_delay,
        on_stage = on_stage,
        on_retry = on_retry,
        on_retry_reset = function()
            list = {}
            parse_err = nil
            parser = new_propfind_parser(handle_entry)
        end,
        on_body_chunk = function(data)
            if parse_err then return end
            local ok, err = parser:feed(data)
            if not ok then parse_err = err end
        end,
        headers = self:authHeaders{
            ["Depth"] = "1",
            ["Content-Type"] = "application/xml; charset=utf-8",
        },
        on_done = function(body, code, err)
            if not body then
                if code == 401 or code == 403 then
                    err = tostring(err) .. " (メールアドレスか"
                        .. "アプリパスワードが違う可能性があります)"
                end
                callback(nil, err)
                return
            end
            if not parse_err then
                local ok, ferr = parser:finish()
                if not ok then parse_err = ferr end
            end
            if parse_err then
                callback(nil, "フォルダ一覧の解析に失敗しました: "
                    .. tostring(parse_err))
                return
            end
            if on_entry then
                callback(true)
            else
                callback(list)
            end
        end,
    }
end

----------------------------------------------------------------------
-- 途中経過の記録 (チェックポイント)
--
-- 更新の途中でアプリが落ちても、次回起動後の状況画面で
-- 「どこまで進んで、どの段階で終わったか」が分かるよう、
-- 小さな記録を原子的に残す。題名・パス・パスワードは入れない。
----------------------------------------------------------------------

local function checkpoint_path()
    return settings_path("koofrsync_last_run.lua")
end

local function save_checkpoint_table(t)
    local path = checkpoint_path()
    if not path then return false end
    local fields = {
        "phase", "detail", "folders_done", "found", "checked",
        "total", "done", "downloaded", "skipped", "failed",
        "deferred", "duplicates", "bytes", "current_size",
        "current_received", "started_at", "updated_at",
        "finished_at", "first_error", "retries",
        "current_attempt", "scan_entries",
        "folders_queued",
    }
    local lines = { "return {\n" }
    for _, k in ipairs(fields) do
        local v = t[k]
        if type(v) == "string" then
            lines[#lines + 1] = string.format("  %s = %q,\n", k, v)
        elseif type(v) == "number" then
            lines[#lines + 1] = string.format("  %s = %s,\n",
                k, tostring(v))
        end
    end
    lines[#lines + 1] = string.format("  finished = %s,\n",
        t.finished and "true" or "false")
    lines[#lines + 1] = "}\n"
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return false end
    local wok = f:write(table.concat(lines))
    local cok = f:close()
    if not wok or cok == nil then
        os.remove(tmp)
        return false
    end
    if not os.rename(tmp, path) then
        os.remove(tmp)
        return false
    end
    return true
end

local function load_checkpoint_table()
    local path = checkpoint_path()
    if not path then return nil end
    local fn = loadfile(path)
    if not fn then return nil end
    local ok, data = pcall(fn)
    if ok and type(data) == "table" then return data end
    return nil
end

-- state の途中経過を記録する。force でなければ2秒に1回まで。
function KoofrSync:_checkpoint(state, force)
    if not state then return end
    -- 段階の区切り: 順番待ちロックのheartbeat / 空き確認
    pcall(self._serialLockTick, self, state)
    local now = now_seconds()
    if not force and state.last_checkpoint
            and now - state.last_checkpoint < 2 then
        return
    end
    state.last_checkpoint = now
    pcall(save_checkpoint_table, {
        phase = state.phase,
        detail = state.detail,
        folders_done = state.folders_done,
        found = state.found,
        checked = state.checked,
        total = state.total,
        done = state.done,
        downloaded = state.downloaded,
        skipped = state.skipped,
        failed = state.failed,
        deferred = state.deferred,
        duplicates = state.duplicates,
        bytes = state.bytes,
        current_size = state.current_size,
        current_received = state.current_received,
        started_at = state.started_at,
        updated_at = os.time(),
        finished_at = state.finished_at,
        first_error = state.first_error,
        retries = state.retries,
        current_attempt = state.current_attempt,
        scan_entries = state.scan_entries,
        folders_queued = state.folders_queued,
        finished = state.finished and true or false,
    })
end

-- 起動時に1回だけ前回の記録を読み、終わっていない記録が
-- あれば「前回途中で終了」として状況画面へ出す。
function KoofrSync:_loadCheckpointOnce()
    if shared.checkpoint_loaded then return end
    shared.checkpoint_loaded = true
    local ok, cp = pcall(load_checkpoint_table)
    if not ok or type(cp) ~= "table" then return end
    if cp.finished then return end
    if shared.syncing then return end
    cp.phase = "crashed"
    cp.fail_reasons = {}
    shared.status = cp
    logger.warn("KoofrSync: previous run did not finish:",
        tostring(cp.detail), tostring(cp.done), "/",
        tostring(cp.total))
end

----------------------------------------------------------------------
-- 更新の状況 (タブ画面) と状態管理
----------------------------------------------------------------------

function KoofrSync:_setStatus(state)
    shared.status = state
    if shared.status_menu then
        self:_refreshStatusMenu()
    end
end

function KoofrSync:_statusLines()
    local st = shared.status
    if not st then
        local empty = { "まだ更新を実行していません" }
        local auto_line = self:_autoStatusLine()
        if auto_line then empty[#empty + 1] = auto_line end
        return empty
    end
    local lines = {}
    local phase_label = {
        scanning = "走査中",
        downloading = "ダウンロード中",
        done = "完了",
        failed = "失敗・中断",
        skipped_wifi = "Wi-FiがOFFのため取得しませんでした",
        crashed = "前回途中で終了しました (落ちた可能性)",
        waiting_backup = "バックアップ完了待ち",
        waiting_serial = "他の自動処理の完了待ち",
        skipped_serial = "他の自動処理が終わらなかったため"
            .. "自動更新を見送りました",
    }
    lines[#lines + 1] = "状態: "
        .. (phase_label[st.phase] or tostring(st.phase))
    if st.detail then
        lines[#lines + 1] = "段階: " .. tostring(st.detail)
    end
    if st.phase == "crashed" then
        if st.current_size then
            lines[#lines + 1] = string.format(
                "途中の本: 受信 %.1f / %.1f MB",
                (st.current_received or 0) / 1048576,
                st.current_size / 1048576)
        end
        lines[#lines + 1] = "済んだ分は保存済みです。"
            .. "もう一度更新すると残りから取得します。"
        if st.updated_at then
            lines[#lines + 1] = "最後の記録: "
                .. os.date("%m/%d %H:%M:%S", st.updated_at)
        end
    end
    if st.phase == "scanning" or st.phase == "crashed" then
        if (st.folders_done or 0) > 0 or (st.found or 0) > 0
                or st.phase == "scanning" then
            lines[#lines + 1] = string.format(
                "フォルダ %d 件確認 / EPUB %d 冊発見",
                st.folders_done or 0, st.found or 0)
        end
        if st.scan_entries and st.scan_entries > 0 then
            lines[#lines + 1] = string.format(
                "取得中のフォルダ: %d 件受信",
                st.scan_entries)
        end
    end
    if st.phase == "downloading" and st.current_size then
        lines[#lines + 1] = string.format(
            "途中の本: 受信 %.1f / %.1f MB",
            (st.current_received or 0) / 1048576,
            st.current_size / 1048576)
    end
    if st.retries and st.retries > 0 then
        lines[#lines + 1] = string.format(
            "通信の再試行: %d 回", st.retries)
    end
    if st.total then
        local done = st.done or 0
        local percent = st.total > 0
            and math.floor(done * 100 / st.total + 0.5) or 100
        local filled = math.floor(percent / 10 + 0.5)
        lines[#lines + 1] = string.rep("■", filled)
            .. string.rep("□", 10 - filled)
            .. string.format("  %d / %d 冊（%d%%）",
                done, st.total, percent)
        if st.bytes and st.bytes > 0 then
            lines[#lines + 1] = string.format("受信 %.1f MB",
                st.bytes / 1048576)
        end
    end
    lines[#lines + 1] = string.format(
        "確認 %d 冊 / 更新 %d 冊 / 変更なし %d 冊 / 失敗 %d 件",
        st.checked or 0, st.downloaded or 0,
        st.skipped or 0, st.failed or 0)
    if st.deferred and st.deferred > 0 then
        lines[#lines + 1] = string.format(
            "開いているため後回し: %d 冊", st.deferred)
    end
    if st.duplicates and st.duplicates > 0 then
        lines[#lines + 1] = string.format(
            "同名のため対象外: %d 冊", st.duplicates)
    end
    if st.folders_skipped and st.folders_skipped > 0 then
        lines[#lines + 1] = string.format(
            "フォルダが多すぎるため省略: %d 件", st.folders_skipped)
    end
    if st.date_restore_failed and st.date_restore_failed > 0 then
        lines[#lines + 1] = string.format(
            "最後に読んだ日付を戻せなかった: %d 冊",
            st.date_restore_failed)
    end
    for reason, n in pairs(st.fail_reasons or {}) do
        lines[#lines + 1] = string.format("  %s: %d 件", reason, n)
    end
    if st.first_error then
        lines[#lines + 1] = "最初のエラー: " .. st.first_error
    end
    if st.wifi_note then
        lines[#lines + 1] = st.wifi_note
    end
    if st.finished_at then
        lines[#lines + 1] = "終了: "
            .. os.date("%H:%M:%S", st.finished_at)
    end
    local auto_line = self:_autoStatusLine()
    if auto_line then lines[#lines + 1] = auto_line end
    return lines
end

function KoofrSync:_statusItems()
    local items = {}
    for _, line in ipairs(self:_statusLines()) do
        items[#items + 1] = {
            text = line,
            callback = function() end,
        }
    end
    items[#items + 1] = {
        text = shared.syncing and "更新中です (閉じても続きます)"
            or "今すぐ更新する",
        callback = function()
            if not shared.syncing then self:sync() end
        end,
    }
    items[#items + 1] = {
        text = "閉じる",
        callback = function()
            if shared.status_menu then
                UIManager:close(shared.status_menu)
            end
        end,
    }
    return items
end

function KoofrSync:_statusSignature()
    local ok, sig = pcall(function()
        return table.concat(self:_statusLines(), "\n")
            .. "|" .. tostring(shared.syncing)
    end)
    if ok then return sig end
    return nil
end

-- 状況画面を刷新する。内容が変わっていない時は触らず
-- (1秒ごとの無駄な再描画防止)、ページ位置は保持する。
-- 表示側の例外で同期を止めないよう全体をpcallで包む。
function KoofrSync:_refreshStatusMenu(force)
    local ok, err = pcall(function()
        local menu = shared.status_menu
        if not menu or not menu.switchItemTable then return end
        -- 閉じた直後など、画面に出ていないメニューは触らない。
        local stack = UIManager._window_stack
        if type(stack) == "table" then
            local shown = false
            for _, w in ipairs(stack) do
                if w.widget == menu or w == menu then
                    shown = true
                    break
                end
            end
            if not shown then return end
        end
        if not force then
            local now = now_seconds()
            if now - (shared.last_status_refresh or 0) < 0.9 then
                return
            end
            shared.last_status_refresh = now
        end
        local sig = self:_statusSignature()
        if not force and sig and sig == shared.status_sig then
            return
        end
        local items = self:_statusItems()
        -- switchItemTableの第3引数は項目番号。現在のページ
        -- 先頭の項目番号を渡してページを保持する。
        local index = 1
        if type(menu.itemnumber) == "number"
                and menu.itemnumber >= 1 then
            index = menu.itemnumber
        elseif type(menu.page) == "number"
                and type(menu.perpage) == "number"
                and menu.perpage > 0 then
            index = (menu.page - 1) * menu.perpage + 1
        end
        if index > #items then index = math.max(1, #items) end
        menu:switchItemTable("Koofrから書籍を更新: 状況",
            items, index)
        shared.status_sig = sig
    end)
    if not ok then
        logger.warn("KoofrSync: status menu refresh failed:",
            tostring(err))
    end
end

-- 状況タブを開く。開いている間は1秒ごとに表示を確認し、
-- 内容が変わった時だけ刷新する。閉じても更新処理は続く。
function KoofrSync:showStatusTab()
    if shared.status_menu then
        self:_refreshStatusMenu(true)
        return
    end
    local ok, err = pcall(function()
        local menu
        menu = Menu:new{
            title = "Koofrから書籍を更新: 状況",
            item_table = self:_statusItems(),
            is_popout = false,
            close_callback = function()
                if shared.status_menu == menu then
                    shared.status_menu = nil
                    shared.status_sig = nil
                end
            end,
            onMenuSelect = function(_, item)
                if item.callback then
                    local ok_cb, cb_err = pcall(item.callback)
                    if not ok_cb then
                        logger.warn(
                            "KoofrSync: status item failed:",
                            tostring(cb_err))
                    end
                end
                return true
            end,
        }
        shared.status_menu = menu
        shared.status_sig = self:_statusSignature()
        UIManager:show(menu)
        local function tick()
            if shared.status_menu ~= menu then return end
            self:_refreshStatusMenu()
            if not schedule(1, tick) then
                logger.warn(
                    "KoofrSync: status tick schedule failed")
            end
        end
        schedule(1, tick)
    end)
    if not ok then
        shared.status_menu = nil
        shared.status_sig = nil
        logger.warn("KoofrSync: showStatusTab failed:",
            tostring(err))
        self:showMessage("状況画面を開けませんでした:\n"
            .. tostring(err))
    end
end

----------------------------------------------------------------------
-- 同期本体
----------------------------------------------------------------------

-- Wi-Fi接続中かどうか。戻り値: true=Wi-Fi接続中、
-- false=Wi-Fiではない (OFF/未接続/モバイルデータのみ等)、
-- nil=判定できない (この場合は従来どおり試みる)。
-- AndroidのNetworkMgr:isWifiOn()はisConnected()と同じで
-- モバイルデータでも真になるため、接続種別を直接見る
-- (android.getNetworkInfo() の2つ目の値: 0=なし、1=Wi-Fi、
-- 2=モバイル、3=Ethernet。KOReader本体の
-- device/android/device.lua の retrieveNetworkInfo と同じ)。
local function wifi_state()
    local ok_android, android = pcall(require, "android")
    if ok_android and type(android) == "table"
            and type(android.getNetworkInfo) == "function" then
        local ok, connected, conn_type = pcall(android.getNetworkInfo)
        if ok then
            connected = tonumber(connected)
            conn_type = tonumber(conn_type)
            if connected ~= nil and conn_type ~= nil then
                if connected == 1 and conn_type == 1 then
                    return true
                end
                return false
            end
        end
        return nil
    end
    local ok_mgr, NetworkMgr = pcall(require, "ui/network/manager")
    if ok_mgr and type(NetworkMgr) == "table"
            and type(NetworkMgr.isWifiOn) == "function" then
        local ok, on = pcall(NetworkMgr.isWifiOn, NetworkMgr)
        if ok and type(on) == "boolean" then
            if not on then return false end
            if type(NetworkMgr.isConnected) == "function" then
                local ok2, connected = pcall(
                    NetworkMgr.isConnected, NetworkMgr)
                if ok2 and type(connected) == "boolean" then
                    return connected
                end
            end
            return true
        end
    end
    return nil
end

----------------------------------------------------------------------
-- ローカルバックアップとの重なり回避
--
-- ローカルバックアップ (凍結中・変更しない) の自動バックアップは
-- 起動20秒後・1日1回で、zip作成は同期処理のため、Koofr更新と
-- 重なると画面停止・I/O競合・通信停滞の原因になり得る。
-- Koofr側で譲る: 自動更新はバックアップ未実施なら完了後20秒
-- 待って開始し、更新途中でも区切りで待機する。
-- 判定材料 (相手の設定キーと一時ファイル。無ければ判定不能として
-- 待つ側に倒す):
--   localbackup_auto_daily       自動バックアップのオン/オフ
--                                (未設定時は既定オン)
--   localbackup_last_backup      最終バックアップ時刻 (epoch)
--   localbackup_last_auto_attempt 自動試行日 (YYYY-MM-DD。
--                                実行開始前に記録される)
--   <保存先>/localbackup-*.zip.tmp 作成中の一時ファイル
----------------------------------------------------------------------

local function backup_plugin_installed()
    if shared.backup_installed ~= nil then
        return shared.backup_installed
    end
    local dir = data_storage_dir("getDataDir")
    local installed = dir ~= nil and lfs.attributes(
        dir .. "/plugins/localbackup.koplugin/main.lua") ~= nil
    shared.backup_installed = installed
    return installed
end

-- バックアップ作成中の一時ファイルがあるか。戻り値:
-- true=作成中, false=無い, nil=判定できない。5秒間キャッシュ。
local function backup_tmp_active()
    local now = now_seconds()
    if now - (shared.backup_tmp_checked_at or 0) < 5 then
        return shared.backup_tmp_active
    end
    shared.backup_tmp_checked_at = now
    local folder = nil
    local ok_set, saved = pcall(function()
        return G_reader_settings:readSetting("localbackup_folder")
    end)
    if ok_set and type(saved) == "string" and saved ~= "" then
        folder = saved:gsub("/+$", "")
    else
        local dir = data_storage_dir("getDataDir")
        if dir then folder = dir .. "/backups" end
    end
    if not folder or not lfs.dir then
        shared.backup_tmp_active = nil
        return nil
    end
    local active = false
    local ok_dir = pcall(function()
        for name in lfs.dir(folder) do
            if type(name) == "string"
                    and name:match("^localbackup%-.*%.zip%.tmp$")
                    or (type(name) == "string"
                        and name:match("^snapshot%-.*%.zip%.tmp$")) then
                local attr = lfs.attributes(folder .. "/" .. name)
                -- 30分以上前の残骸は作成中とみなさない
                if not attr or not attr.modification
                        or os.time() - attr.modification < 1800 then
                    active = true
                    break
                end
            end
        end
    end)
    if not ok_dir then
        -- フォルダが無い等。作成中ではないとみなす
        shared.backup_tmp_active = false
        return false
    end
    shared.backup_tmp_active = active
    return active
end

-- 自動バックアップの状態。戻り値:
-- "absent"   ローカルバックアップ未導入 (待たない)
-- "disabled" 自動バックアップがオフ (待たない)
-- "done"     今日実施済み (待たない)
-- "pending"  今日未実施で、まだ始まっていない
-- "attempted" 今日の試行記録あり (実行中か、失敗/見送りで終了)
-- "unknown"  判定できない (待つ側に倒す)
local function backup_auto_state()
    if not backup_plugin_installed() then return "absent" end
    local ok, enabled = pcall(function()
        return G_reader_settings:readSetting("localbackup_auto_daily")
    end)
    if not ok then return "unknown" end
    if enabled == false then return "disabled" end
    local today = os.date("%Y-%m-%d")
    local ok_last, last = pcall(function()
        return G_reader_settings:readSetting("localbackup_last_backup")
    end)
    if ok_last and tonumber(last)
            and os.date("%Y-%m-%d", tonumber(last)) == today then
        return "done"
    end
    local ok_att, attempt = pcall(function()
        return G_reader_settings:readSetting(
            "localbackup_last_auto_attempt")
    end)
    if ok_att and attempt == today then return "attempted" end
    if not ok_last and not ok_att then return "unknown" end
    return "pending"
end

local function ffi_realpath(path)
    local ok, ffiUtil = pcall(require, "ffi/util")
    if ok and ffiUtil and type(ffiUtil.realpath) == "function" then
        local ok2, real = pcall(ffiUtil.realpath, path)
        if ok2 and type(real) == "string" and real ~= "" then
            return real
        end
    end
    return nil
end

-- パスを正規化する (シンボリックリンク・相対表記の違いを吸収)。
-- ファイルがまだ無い場合は親フォルダを正規化してつなぐ。
local function normalized_path(path)
    if not path then return nil end
    local real = ffi_realpath(path)
    if real then return real end
    local dir, name = path:match("^(.*)/([^/]+)$")
    if dir and dir ~= "" then
        local rdir = ffi_realpath(dir)
        if rdir then return rdir .. "/" .. name end
    end
    return (path:gsub("/+$", ""):gsub("//+", "/"))
end

-- local_path が現在開いている本かどうか。読書画面のインスタンス
-- (shared.open_path) と自インスタンスの両方を見る。
function KoofrSync:_isOpenBook(local_path)
    local open_path = shared.open_path
        or (self.ui and self.ui.document and self.ui.document.file)
    if not open_path or not local_path then return false end
    if shared._open_norm_raw ~= open_path then
        shared._open_norm_raw = open_path
        shared._open_norm = normalized_path(open_path)
    end
    return shared._open_norm == normalized_path(local_path)
end

function KoofrSync:showMessage(text, timeout)
    local ok, err = pcall(function()
        UIManager:show(InfoMessage:new{
            text = text, timeout = timeout })
    end)
    if not ok then
        logger.warn("KoofrSync: showMessage failed:", tostring(err))
    end
end

-- 戻り値: 実際に更新を開始したら true。開始できなかった場合は
-- false (自動実行で先に取った順番待ちロックを解放するため)。
function KoofrSync:sync(opts)
    local ok, result = pcall(self._syncImpl, self, opts)
    if not ok then
        logger.warn("KoofrSync: sync failed to start:",
            tostring(result))
        if shared.syncing and shared.sync_state
                and not shared.sync_state.finished then
            self:_abortSync(shared.sync_state, result)
        elseif not (opts and opts.quiet) then
            self:showMessage("Koofrから書籍を更新:\n"
                .. "開始できませんでした: " .. tostring(result))
        end
        return false
    end
    return result and true or false
end

function KoofrSync:_syncImpl(opts)
    opts = opts or {}
    if shared.syncing then
        if not opts.quiet then self:showStatusTab() end
        return false
    end
    if shared.aux_busy then
        if not opts.quiet then
            self:showMessage("Koofrから書籍を更新:\n"
                .. "フォルダ一覧などを取得中です。"
                .. "終わってからもう一度実行してください。")
        end
        return false
    end
    if opts.auto and not self:_autoSyncDue() then
        -- 本日実施済み (自動・手動どちらでも)。状況画面は
        -- 実施した時の結果をそのまま残し、静かに見送る。
        -- バックアップ待ちの間に手動実行された場合もここで止まる。
        return false
    end
    if wifi_state() == false then
        -- Wi-Fi OFF時は取得しない。状況画面には残し、手動実行
        -- 時だけ理由を出す。自動実行時は静かに見送る。
        -- 取得できていないので本日実施済みにはせず、Wi-Fiに
        -- 接続した次回起動で自動更新を試せる形にする。
        self:_setStatus({
            phase = "skipped_wifi",
            checked = 0, downloaded = 0, skipped = 0, failed = 0,
            fail_reasons = {},
            wifi_note = "Wi-FiがOFFのため取得しませんでした。"
                .. "Wi-Fiに接続してからもう一度実行してください。",
            finished_at = os.time(),
        })
        if not opts.quiet then
            self:showMessage("Koofrから書籍を更新:\n"
                .. "Wi-FiがOFFのため取得しません。\n"
                .. "Wi-Fiに接続してからもう一度実行してください。")
        end
        return false
    end
    if not self:isConfigured() then
        if not opts.quiet then
            self:showMessage("Koofrから書籍を更新:\n"
                .. "メールアドレス、アプリパスワード、対象フォルダ、"
                .. "保存先フォルダを設定してください。\n"
                .. "ツール →「Koofrから書籍を更新」から設定できます。")
        end
        return false
    end
    local state = {
        phase = "scanning",
        folders = { { rel = trim(self:getSetting("remote_folder", "")),
                      depth = 0 } },
        files = {},
        found = 0,
        checked = 0, downloaded = 0, skipped = 0,
        failed = 0, fail_reasons = {}, first_error = nil,
        records = self:loadRecords(),
        local_root = trim(self:getSetting("local_folder", ""))
            :gsub("/+$", ""),
        remote_root = trim(self:getSetting("remote_folder", ""))
            :gsub("^/+", ""):gsub("/+$", ""),
        quiet = opts.quiet,
        auto = opts.auto and true or false,
        records_dirty = false, -- 更新記録が変わった時だけ保存する
        last_records_save = 0,
        scan_failed = false, -- フォルダ一覧の取得失敗があったか
        serial_lock = false, -- 順番待ちロック保持中か
        serial_lock_pending = false, -- 他者保持中で空き待ちか
        serial_lock_next_try = 0,
        -- 読書中または自動実行はバックグラウンド: 状況画面を開かず、
        -- 完了・失敗の通知は読書中なら本を閉じた後まで保留する
        background = opts.quiet
            or (self.ui ~= nil and self.ui.document ~= nil),
        deferred = 0,
        last_activity = os.time(),
        folders_done = 0,
        bytes = 0,
        folders_seen = {},
        folders_queued = 1,
        folders_skipped = 0,
        current_req = nil,
        current_part = nil,
        finished = false,
        detail = "走査の開始",
        started_at = os.time(),
        current_size = nil,
        current_received = nil,
        retries = 0,
        current_attempt = nil,
    }
    state.folders_seen[state.remote_root] = true
    local ok_dir, dir_result = pcall(ensure_dir, state.local_root)
    if not ok_dir or not dir_result then
        if not opts.quiet then
            self:showMessage("Koofrから書籍を更新:\n"
                .. "保存先フォルダを作れません: " .. state.local_root
                .. (not ok_dir
                    and ("\n" .. tostring(dir_result)) or ""))
        end
        return false
    end
    shared.syncing = true
    shared.sync_state = state
    -- 順番待ちロック: 自動実行は開始前に取得済み (opts.serial_lock)。
    -- 手動実行はロックに縛られず開始するが、実行中に自動処理が
    -- 割り込まないようここで取得を試み、他者が保持中なら空いた
    -- 時点で取る (段階の区切りで確認する)。
    if opts.serial_lock and shared.serial_lock_held then
        state.serial_lock = true
    else
        local acquired = try_acquire_serial_lock()
        state.serial_lock = acquired and true or false
        state.serial_lock_pending = not acquired
    end
    -- 実際に開始した時点で今日分として記録する (自動・手動とも)。
    -- Wi-Fi OFF・設定不足・保存先作成失敗など開始前の見送りは
    -- ここへ来ないので記録されず、次回起動で試せる。開始後の
    -- 失敗・中断・クラッシュでは同日の自動再試行をしない
    -- (手動ではいつでも再試行できる)。
    self:_markSyncToday()
    self:_checkpoint(state, true)
    self:_setStatus(state)
    if not state.background then
        self:showStatusTab()
    end
    self:_deferStep(state, function() self:_scanStep(state) end)
    return true
end

-- 同期ステップを遅延実行する。ステップ内の例外と予約失敗の
-- どちらでも、後片付けと終了処理を必ず通す。
function KoofrSync:_deferStep(state, fn)
    if state.finished then return end
    -- 段階の区切り: 順番待ちロックのheartbeat / 空き確認
    pcall(self._serialLockTick, self, state)
    -- バックアップ作成中はフォルダ/書籍の区切りで待機し、
    -- 重い処理同士を重ねない。通信中の1件分はそのまま進む
    -- (相手のzip作成は同期処理で、その間はこちらも止まるため、
    -- 終わった後の再試行で続きから取得する)。最大15分で再開。
    if backup_tmp_active() == true then
        state.backup_wait_since = state.backup_wait_since
            or now_seconds()
        if now_seconds() - state.backup_wait_since < 900 then
            state.detail = "バックアップと重ならないよう待機中"
            state.last_activity = os.time()
            self:_checkpoint(state, false)
            self:_setStatus(state)
            if not schedule(10, function()
                    self:_deferStep(state, fn)
                end) then
                self:_abortSync(state,
                    "処理の再予約に失敗しました (scheduleIn)")
            end
            return
        end
    end
    state.backup_wait_since = nil
    local ok = schedule(slice_profile(state.auto).poll_delay,
        function()
            if state.finished then return end
            local ok_step, err = pcall(fn)
            if not ok_step then
                self:_abortSync(state, err)
            end
        end)
    if not ok then
        self:_abortSync(state,
            "処理の再予約に失敗しました (scheduleIn)")
    end
end

-- 実行中の通信があれば止めて参照を消す
local function abort_current_req(state)
    if state.current_req and state.current_req.abort then
        pcall(state.current_req.abort)
    end
    state.current_req = nil
end

-- 例外等で同期を中断する。通信と一時ファイルを片付け、
-- 実際のエラー文を状況画面に残して終了処理を通す。
function KoofrSync:_abortSync(state, err)
    if state.finished then return end
    logger.warn("KoofrSync: sync aborted:", tostring(err))
    abort_current_req(state)
    if state.current_part then
        os.remove(state.current_part)
        state.current_part = nil
    end
    self:_fail(state, "内部エラーで中断", tostring(err))
    self:_finish(state, true)
end

function KoofrSync:_fail(state, reason, err)
    state.failed = state.failed + 1
    state.fail_reasons[reason] = (state.fail_reasons[reason] or 0) + 1
    if not state.first_error and err then
        state.first_error = err
    end
end

-- ウォッチドッグ: 180秒以上進んでいなければ中断する
function KoofrSync:_watchdog(state)
    if state.finished then return true end
    if os.time() - (state.last_activity or 0) > 180 then
        abort_current_req(state)
        self:_fail(state, "通信が進まないため中断",
            "180秒以上進まなかったため中断しました")
        self:_finish(state, true)
        return true
    end
    return false
end

-- 実行途中でWi-Fiが切れたら安全に中断する。済んだ分の記録は
-- _finish で保存され、残りは次回同期で再試行される。
function KoofrSync:_wifiLost(state)
    if state.finished then return true end
    if wifi_state() ~= false then return false end
    abort_current_req(state)
    state.wifi_note = "途中でWi-Fiが切れたため中断しました。"
        .. "済んだ分は保存済みで、残りは次回に取得します。"
    self:_fail(state, "Wi-Fiが切れたため中断",
        "Wi-Fi接続が切れたため中断しました")
    self:_finish(state, true)
    return true
end

-- フォルダを1つずつ走査してEPUB一覧を作る (非同期+ディレイ)
function KoofrSync:_scanStep(state)
    if state.finished then return end
    if self:_watchdog(state) then return end
    if self:_wifiLost(state) then return end
    local folder = table.remove(state.folders, 1)
    if not folder then
        return self:_filterStep(state, 1)
    end
    state.detail = "フォルダ一覧の取得"
    state.scan_entries = 0
    -- 取得開始の段階を必ず記録する。ここで落ちても次回の
    -- 状況画面に確認済みフォルダ数と発見EPUB数が残る。
    self:_checkpoint(state, true)
    self:_setStatus(state)
    state.files_seen = state.files_seen or {}
    local function on_entry(e)
        -- 受信の刻みごとに1件ずつ呼ばれる。ここでは重い処理を
        -- せず、フォルダの予約とEPUBの取り込みだけを行う。
        state.scan_entries = state.scan_entries + 1
        state.last_activity = os.time()
        if e.is_dir then
            if folder.depth < MAX_DEPTH then
                -- 訪問済み集合で循環と重複を防ぎ、フォルダ総数
                -- にも上限を付ける。再試行で同じ一覧を取り直して
                -- も重複しない。
                local key = e.rel:gsub("/+$", "")
                if not state.folders_seen[key] then
                    if state.folders_queued < MAX_FOLDERS then
                        state.folders_seen[key] = true
                        state.folders_queued =
                            state.folders_queued + 1
                        state.folders[#state.folders + 1] =
                            { rel = e.rel,
                              depth = folder.depth + 1 }
                    else
                        state.folders_skipped =
                            state.folders_skipped + 1
                        if not state.folder_limit_noted then
                            state.folder_limit_noted = true
                            self:_fail(state,
                                "フォルダが多すぎるため一部を省略",
                                "フォルダ数が上限 " .. MAX_FOLDERS
                                .. " 件を超えたため、残りの"
                                .. "フォルダは対象外にしました")
                        end
                    end
                end
            end
        elseif e.name:lower():match("%.epub$") then
            -- 再試行で同じ一覧を取り直しても二重に数えない。
            if not state.files_seen[e.rel]
                    and #state.files < MAX_FILES then
                state.files_seen[e.rel] = true
                local rel_local = e.rel
                if state.remote_root ~= ""
                        and rel_local:sub(1,
                            #state.remote_root + 1)
                            == state.remote_root .. "/" then
                    rel_local = rel_local:sub(
                        #state.remote_root + 2)
                end
                e.rel_local = rel_local
                state.files[#state.files + 1] = e
                state.found = #state.files
            end
        end
        if state.scan_entries % 200 == 0 then
            -- 件数が多いフォルダでも途中経過を残す
            -- (記録自体は2秒に1回までに制限される)。
            self:_checkpoint(state, false)
            self:_setStatus(state)
        end
    end
    state.current_req = self:listFolderAsync(folder.rel,
        function(ok_list, err)
            if state.finished then return end
            local ok_cb, cb_err = pcall(function()
                state.current_req = nil
                state.folders_done = state.folders_done + 1
                state.last_activity = os.time()
                if not ok_list then
                    state.scan_failed = true
                    self:_fail(state, "フォルダ一覧の取得失敗", err)
                end
                state.found = #state.files
                self:_checkpoint(state, false)
                self:_setStatus(state)
                if collectgarbage then
                    pcall(collectgarbage, "step", 200)
                end
                self:_deferStep(state,
                    function() self:_scanStep(state) end)
            end)
            if not ok_cb then
                self:_abortSync(state, cb_err)
            end
        end, function(stage_name)
            local labels = {
                connect = "接続中", handshake = "TLS接続中",
                send = "送信中", recv = "受信中",
            }
            state.detail = "フォルダ一覧の取得 ("
                .. (labels[stage_name] or stage_name) .. ")"
            state.last_activity = os.time()
            self:_checkpoint(state, false)
        end, function(attempt, err)
            state.retries = (state.retries or 0) + 1
            state.current_attempt = attempt + 1
            state.scan_entries = 0
            state.last_activity = os.time()
            state.detail = string.format(
                "フォルダ一覧の取得を再試行中 (%d回目): %s",
                attempt, tostring(err))
            self:_checkpoint(state, true)
            self:_setStatus(state)
        end, on_entry, state.auto)
end

-- 更新対象の絞り込み。冊数が多くても止まらないよう刻む。
function KoofrSync:_filterStep(state, index)
    if state.finished then return end
    if self:_watchdog(state) then return end
    state.queue = state.queue or {}
    state.seen_local = state.seen_local or {}
    local slice_start = now_seconds()
    local slice_budget = slice_profile(state.auto).budget
    while index <= #state.files do
        local f = state.files[index]
        index = index + 1
        local local_path = state.local_root .. "/" .. f.rel_local
        -- 前回途中で終わった時の .part 残留を掃除する
        os.remove(local_path .. ".part")
        -- クラウド側に同名ファイルが複数ある場合 (Google Driveは
        -- 同名を許す) や、大文字小文字だけ違う名前がSDカード上で
        -- 同じファイルになる場合は、1つだけを対象にして
        -- 上書き合戦と重複を防ぐ。残りは次回も対象外になる。
        local seen_key = f.rel_local:lower()
        if state.seen_local[seen_key] then
            state.checked = state.checked + 1
            state.duplicates = (state.duplicates or 0) + 1
            if now_seconds() - slice_start > slice_budget then
                break
            end
        else
        state.seen_local[seen_key] = true
        local attr = lfs.attributes(local_path)
        local need = needs_update(f, attr, state.records[f.rel])
        state.checked = state.checked + 1
        if need and self:_isOpenBook(local_path) then
            -- 開いている本は後回し。記録も更新しないので、
            -- 本を閉じた後の次回同期で取り込まれる。
            state.deferred = state.deferred + 1
        elseif need then
            f.local_path = local_path
            state.queue[#state.queue + 1] = f
        else
            state.skipped = state.skipped + 1
            if not state.records[f.rel] then
                state.records[f.rel] = { size = f.size,
                    mtime = f.mtime, etag = f.etag }
                state.records_dirty = true
            end
        end
        end -- seen_local
        if now_seconds() - slice_start > slice_budget then
            break
        end
    end
    state.last_activity = os.time()
    if index <= #state.files then
        return self:_deferStep(state,
            function() self:_filterStep(state, index) end)
    end
    -- 走査が全フォルダ成功した時だけ、クラウド側に無くなった
    -- 本の古い記録を掃除する (記録ファイルが増え続けないため)。
    -- 一部でも取得に失敗・省略した場合は、見えていないだけの
    -- 本の記録を消して次回再ダウンロードにならないよう残す。
    if not state.scan_failed
            and (state.folders_skipped or 0) == 0
            and #state.files < MAX_FILES
            and type(state.files_seen) == "table" then
        local stale = {}
        for rel in pairs(state.records) do
            if not state.files_seen[rel] then
                stale[#stale + 1] = rel
            end
        end
        for _, rel in ipairs(stale) do
            state.records[rel] = nil
        end
        if #stale > 0 then state.records_dirty = true end
    end
    state.total = #state.queue
    state.done = 0
    state.phase = "downloading"
    state.detail = "ダウンロードの開始"
    self:_checkpoint(state, true)
    self:_setStatus(state)
    if state.total == 0 then
        return self:_finish(state, false)
    end
    self:_deferStep(state,
        function() self:_downloadStep(state) end)
end

-- 1冊ずつ非同期ダウンロードする。受信自体がスライス分割+
-- ディレイで進むため、大きな本でも画面は止まらない。
function KoofrSync:_downloadStep(state)
    if state.finished then return end
    if self:_watchdog(state) then return end
    if self:_wifiLost(state) then return end
    local f = table.remove(state.queue, 1)
    if not f then return self:_finish(state, false) end
    -- 絞り込み後に開かれた本も後回しにする (開始直前に再確認)。
    if self:_isOpenBook(f.local_path) then
        state.deferred = state.deferred + 1
        state.done = state.done + 1
        self:_setStatus(state)
        return self:_deferStep(state,
            function() self:_downloadStep(state) end)
    end
    local dir = f.local_path:match("^(.*)/[^/]+$")
    if dir and not ensure_dir(dir) then
        self:_fail(state, "保存先フォルダ作成失敗", dir)
        state.done = state.done + 1
        self:_setStatus(state)
        return self:_deferStep(state,
            function() self:_downloadStep(state) end)
    end
    local part = f.local_path .. ".part"
    os.remove(part)
    state.current_part = part
    state.current_size = f.size
    state.current_received = 0
    state.detail = string.format("ダウンロード %d/%d冊目の接続",
        (state.done or 0) + 1, state.total or 0)
    self:_checkpoint(state, true)
    local url = self:baseUrl() .. encode_path(f.rel)
    state.current_req = async_http_request{
        method = "GET",
        url = url,
        headers = self:authHeaders(),
        dest_path = part,
        expected_size = f.size,
        slice_max_bytes = slice_profile(state.auto).max_bytes,
        slice_budget = slice_profile(state.auto).budget,
        poll_delay = slice_profile(state.auto).poll_delay,
        on_stage = function(stage_name)
            local labels = {
                connect = "接続中", handshake = "TLS接続中",
                send = "送信中", recv = "受信中",
            }
            state.detail = string.format(
                "ダウンロード %d/%d冊目: %s",
                (state.done or 0) + 1, state.total or 0,
                labels[stage_name] or stage_name)
            self:_checkpoint(state, false)
        end,
        on_restart = function(prev_bytes)
            -- Range非対応で最初から受け直す分を差し引く
            state.bytes = math.max(0,
                (state.bytes or 0) - (prev_bytes or 0))
            state.current_received = 0
            self:_checkpoint(state, true)
        end,
        on_retry = function(attempt, err, resume)
            state.retries = (state.retries or 0) + 1
            state.current_attempt = attempt + 1
            state.current_received = resume or 0
            state.last_activity = os.time()
            state.detail = string.format(
                "ダウンロード %d/%d冊目を再試行中 (%d回目、"
                .. "受信 %.1f MBから): %s",
                (state.done or 0) + 1, state.total or 0,
                attempt, (resume or 0) / 1048576, tostring(err))
            self:_checkpoint(state, true)
            self:_setStatus(state)
        end,
        on_bytes = function(n)
            state.bytes = (state.bytes or 0) + n
            state.current_received =
                (state.current_received or 0) + n
            state.last_activity = os.time()
            self:_checkpoint(state, false)
        end,
        on_done = function(ok, code, err)
            if state.finished then return end
            local ok_cb, cb_err = pcall(function()
                state.current_req = nil
                state.last_activity = os.time()
                if not ok then
                    os.remove(part)
                    self:_fail(state, "ダウンロード失敗 (HTTP "
                        .. tostring(code or "?") .. ")", err)
                else
                    self:_completeDownload(state, f, part)
                end
                state.current_part = nil
                state.current_size = nil
                state.current_received = nil
                state.done = state.done + 1
                -- 更新記録は全冊分の書き直しになるため、変わった
                -- 時だけ・15秒に1回まで保存する (終了時にも保存)。
                -- 途中で落ちた場合は直近15秒分までの記録が無く、
                -- その分は次回再ダウンロードになることがあるが、
                -- 元の本が壊れることはない。
                if state.records_dirty
                        and now_seconds()
                            - (state.last_records_save or 0)
                            >= 15 then
                    if self:saveRecords(state.records) then
                        state.records_dirty = false
                        state.last_records_save = now_seconds()
                    end
                end
                -- 次の本の開始時と終了時に必ず記録するため、
                -- ここは2秒に1回までの形で十分。
                self:_checkpoint(state, false)
                if collectgarbage then
                    pcall(collectgarbage, "step", 200)
                end
                self:_setStatus(state)
                self:_deferStep(state,
                    function() self:_downloadStep(state) end)
            end)
            if not ok_cb then
                self:_abortSync(state, cb_err)
            end
        end,
    }
end

-- 最後に読んだ日の共有記録 (EPUBの異常な日時を修正が書く
-- settings/fixepubdates_lastread.lua) を読む。形式は LuaSettings
-- 形式で、records テーブルのキー=正規化パス、値={last_read=
-- epoch秒, name=ファイル名, size=バイト}。書き手は相手だけで、
-- こちらは読むだけ。ファイルが無い/壊れている/相手未導入なら
-- 空として従来動作 (読書履歴 → 置き換え前atime) に倒す。
-- 再読込はファイルの更新日時 (mtime) が変わった時だけ行い、
-- 本ごとに全記録を読み直さない。
local shared_lastread_cache = { loaded = false }
local function shared_lastread_records()
    local path = settings_path("fixepubdates_lastread.lua")
    if not path then return {} end
    local attr = lfs.attributes and lfs.attributes(path) or nil
    local mtime = attr and attr.modification or nil
    if shared_lastread_cache.loaded
            and shared_lastread_cache.path == path
            and shared_lastread_cache.mtime == mtime then
        return shared_lastread_cache.records
    end
    local records = {}
    if attr then
        local fn = loadfile(path)
        if fn then
            local ok, data = pcall(fn)
            if ok and type(data) == "table" then
                local raw = type(data.records) == "table"
                    and data.records or data
                for key, rec in pairs(raw) do
                    if type(key) == "string" and key ~= ""
                            and type(rec) == "table"
                            and type(rec.last_read) == "number" then
                        records[key] = {
                            last_read = rec.last_read,
                            name = type(rec.name) == "string"
                                and rec.name or nil,
                            size = type(rec.size) == "number"
                                and rec.size or nil,
                        }
                    end
                end
            end
        end
    end
    shared_lastread_cache = {
        loaded = true, path = path, mtime = mtime,
        records = records,
    }
    return records
end

-- 共有記録の日時として使えるか (書き手側の異常判定と揃える:
-- 2000年より前・未来1日超・NaNは使わない)。
local function valid_shared_last_read(t, now)
    return type(t) == "number" and t == t
        and t >= 946684800 -- 2000-01-01T00:00:00Z
        and t <= (now or os.time()) + 86400
end

-- 共有記録から1冊分の最後に読んだ日時を引く (無ければ nil)。
-- キーは正規化パス。移動・改名した本は、読書履歴順の表示と
-- 同じくファイル名+サイズが一意で旧パスがもう無い場合だけ
-- 引き継ぐ (size は置き換え前のサイズを渡す)。
local function shared_last_read_time(path, size)
    if type(path) ~= "string" or path == "" then return nil end
    local records = shared_lastread_records()
    local real = ffi_realpath(path)
    local rec = records[path]
        or (real and records[real])
        or records[normalized_path(path)]
    if rec then
        if valid_shared_last_read(rec.last_read) then
            return rec.last_read
        end
        return nil -- 記録はあるが異常値: 従来動作へ倒す
    end
    if type(size) ~= "number" then return nil end
    local name = path:match("([^/]+)$")
    if not name then return nil end
    local found = nil
    for key, candidate in pairs(records) do
        if candidate.name == name and candidate.size == size
                and not (lfs.attributes
                    and lfs.attributes(key, "mode") == "file") then
            if found then return nil end -- 一意でなければ推測しない
            found = candidate
        end
    end
    if found and valid_shared_last_read(found.last_read) then
        return found.last_read
    end
    return nil
end

-- 置き換え後に付ける atime を決める。優先順位は共有記録 →
-- 読書履歴 → 置き換え前の atime → fallback (新規の本は
-- クラウド側更新日時)。読書履歴・旧atime の妥当性判定は
-- 従来どおり (履歴は未来1日超を除く、旧atimeは正の値のみ)。
local function choose_restore_atime(shared_time, history_time,
        old_atime, fallback, now)
    now = now or os.time()
    if valid_shared_last_read(shared_time, now) then
        return shared_time
    end
    if type(history_time) == "number" and history_time > 0
            and history_time <= now + 86400 then
        return history_time
    end
    if type(old_atime) == "number" and old_atime > 0 then
        return old_atime
    end
    return fallback
end

-- 読書履歴 (history.lua) に記録された「最後に読んだ日時」を返す。
-- 本体の履歴表示はこの日時を使うが、ファイルブラウザの
-- 「最後に読んだ日付」並び替え・表示はファイルのアクセス日時
-- (atime) を使う。本を開いた時に本体が atime へ現在時刻を
-- 付け直すため、通常は両者が一致する。履歴の方が確実なので
-- 優先し、無ければ置き換え前の atime を使う。
local function history_last_read_time(path, state)
    -- 1冊ごとに履歴全体をなめると、更新冊数×履歴冊数の
    -- 比較になる。1回の更新で最初に表を作って使い回す。
    if state and state.history_map then
        local real = ffi_realpath(path) or path
        return state.history_map[path]
            or state.history_map[real]
    end
    local ok, ReadHistory = pcall(require, "readhistory")
    if not ok or type(ReadHistory) ~= "table"
            or type(ReadHistory.hist) ~= "table" then
        if state then state.history_map = {} end
        return nil
    end
    if state then
        local map = {}
        for _, v in ipairs(ReadHistory.hist) do
            if type(v) == "table" and type(v.file) == "string"
                    and map[v.file] == nil then
                map[v.file] = v.time
            end
        end
        state.history_map = map
        local real = ffi_realpath(path) or path
        return map[path] or map[real]
    end
    local real = ffi_realpath(path) or path
    for _, v in ipairs(ReadHistory.hist) do
        if v.file == path or v.file == real then
            return v.time
        end
    end
    return nil
end

-- .part のサイズ照合と置き換え、記録更新
function KoofrSync:_completeDownload(state, f, part)
    state.detail = "受信した本の置き換え"
    self:_checkpoint(state, true)
    local attr = lfs.attributes(part)
    if not attr then
        os.remove(part)
        self:_fail(state, "ダウンロード失敗",
            "一時ファイルがありません: " .. part)
        return
    end
    if f.size and attr.size ~= f.size then
        os.remove(part)
        self:_fail(state, "サイズ不一致",
            string.format("期待 %d バイト、実際 %d バイト",
                f.size, attr.size))
        return
    end
    -- ダウンロード中に開かれた本は置き換え直前にも再確認し、
    -- 後回しにする (記録も更新しないので次回取り込まれる)。
    if self:_isOpenBook(f.local_path) then
        os.remove(part)
        state.deferred = state.deferred + 1
        return
    end
    -- 置き換え前の日時を控える。アクセス日時 (atime) は本体の
    -- 「最後に読んだ日付」なので、更新で書き換えてはいけない。
    -- 共有記録 (読書履歴順の表示と同じ正本) を最優先し、次に
    -- 読書履歴、次に置き換え前の atime。新規の本は従来どおり
    -- クラウド側の更新日時を付ける。
    local old_attr = lfs.attributes(f.local_path)
    local atime = choose_restore_atime(
        shared_last_read_time(f.local_path,
            old_attr and old_attr.size),
        history_last_read_time(f.local_path, state),
        old_attr and old_attr.access,
        f.mtime or os.time())
    -- 更新日時 (mtime) はクラウド側の更新日時にする。
    -- ファイルブラウザや著書一覧の「更新日」表示と、
    -- 次回の更新判定はこの日時を使うため。
    local mtime = f.mtime
        or (old_attr and old_attr.modification) or os.time()
    local function touch_dates(path)
        if not lfs.touch then return false end
        local ok, result = pcall(lfs.touch, path, atime, mtime)
        return ok and result and true or false
    end
    -- 日時は置き換え前に .part へ付けておく。rename では
    -- 日時が変わらないため、置き換え後の touch が失敗しても
    -- 最後に読んだ日付が更新日に化けない。
    touch_dates(part)
    -- .partは保存先と同じフォルダにあるため、renameで原子的に
    -- 置き換わる。先に元ファイルを消すと、rename失敗時に元の
    -- ファイルまで失うので消さない。
    local renamed, rerr = os.rename(part, f.local_path)
    if renamed then
        state.downloaded = state.downloaded + 1
        state.records[f.rel] = { size = f.size,
            mtime = f.mtime, etag = f.etag }
        state.records_dirty = true
        -- 日時が付いているか確かめ、ずれていれば付け直す
        -- (FAT の2秒丸めは許容)。直らなければ失敗件数に出す。
        local function dates_ok()
            local a = lfs.attributes(f.local_path)
            return a and type(a.access) == "number"
                and type(a.modification) == "number"
                and math.abs(a.access - atime) <= 2
                and math.abs(a.modification - mtime) <= 2
        end
        if not dates_ok() then
            touch_dates(f.local_path)
            if not dates_ok() then
                state.date_restore_failed =
                    (state.date_restore_failed or 0) + 1
            end
        end
    else
        os.remove(part)
        self:_fail(state, "置き換え失敗", tostring(rerr))
    end
end

function KoofrSync:_finish(state, timed_out)
    if state.finished then return end
    state.finished = true
    shared.syncing = false
    if shared.sync_state == state then
        shared.sync_state = nil
    end
    abort_current_req(state)
    if state.current_part then
        os.remove(state.current_part)
        state.current_part = nil
    end
    state.phase = (timed_out or (state.failed > 0
        and state.downloaded == 0 and state.checked == 0))
        and "failed" or "done"
    state.finished_at = os.time()
    state.detail = state.phase == "done" and "完了" or "失敗・中断"
    -- 日をまたいで終わった場合も、終了日を本日実施済みにして
    -- 直後の起動で自動更新を重ねない (開始日は開始時に記録済み)。
    self:_markSyncToday()
    self:_checkpoint(state, true)
    -- 記録が変わっていない時は全冊分の書き直しをしない。
    if state.records_dirty then
        local ok_save, saved = pcall(
            self.saveRecords, self, state.records)
        if ok_save and saved then
            state.records_dirty = false
        else
            logger.warn("KoofrSync: saveRecords failed:",
                tostring(saved))
        end
    end
    -- 終了・中止・例外のいずれでもここを通る。順番待ちロックは
    -- 自分が所有者の場合のみ消し、次の自動処理へ譲る。
    if state.serial_lock then
        pcall(release_serial_lock)
        state.serial_lock = false
    end
    state.serial_lock_pending = false
    -- 完了後は状態全体 (ファイル一覧・記録等) を保持せず、
    -- 状況画面用の要約だけ残す。
    shared.status = {
        phase = state.phase,
        folders_done = state.folders_done,
        found = state.found,
        total = state.total,
        done = state.done,
        bytes = state.bytes,
        checked = state.checked,
        downloaded = state.downloaded,
        skipped = state.skipped,
        failed = state.failed,
        deferred = state.deferred,
        duplicates = state.duplicates,
        folders_skipped = state.folders_skipped,
        date_restore_failed = state.date_restore_failed,
        fail_reasons = state.fail_reasons,
        first_error = state.first_error,
        retries = state.retries,
        wifi_note = state.wifi_note,
        finished_at = state.finished_at,
        detail = state.detail,
    }
    state.files = nil
    state.queue = nil
    state.folders = nil
    state.folders_seen = nil
    state.files_seen = nil
    state.seen_local = nil
    state.records = nil
    state.history_map = nil
    if shared.status_menu then
        self:_refreshStatusMenu()
    end
    if state.downloaded > 0 and self.ui and self.ui.file_chooser then
        pcall(function()
            self.ui.file_chooser:refreshPath()
        end)
    end
    -- 状況画面を開いている場合はそこで結果が見えるため通知しない。
    -- 自動実行で変化が無ければ無表示。読書中は通知を保留し、
    -- 本を閉じた後に表示する (notify_finish_message)。
    if shared.status_menu then return end
    if state.quiet and state.downloaded == 0 and state.failed == 0 then
        return
    end
    if state.background and not state.quiet
            and state.downloaded == 0 and state.failed == 0
            and state.deferred == 0 then
        notify_finish_message(self,
            "Koofrから書籍を更新: 変更はありませんでした", 3)
        return
    end
    local lines = { "Koofrから書籍を更新" }
    if state.wifi_note then
        lines[#lines + 1] = state.wifi_note
    elseif timed_out then
        lines[#lines + 1] = "通信が進まないため中断しました。"
    end
    lines[#lines + 1] = string.format(
        "確認 %d 冊 / 更新 %d 冊 / 変更なし %d 冊 / 失敗 %d 件",
        state.checked, state.downloaded, state.skipped, state.failed)
    if state.deferred and state.deferred > 0 then
        lines[#lines + 1] = string.format(
            "開いているため後回し: %d 冊 (閉じた後の次回同期で取り込みます)",
            state.deferred)
    end
    if state.date_restore_failed and state.date_restore_failed > 0 then
        lines[#lines + 1] = string.format(
            "最後に読んだ日付を戻せなかった: %d 冊",
            state.date_restore_failed)
    end
    if state.retries and state.retries > 0 then
        lines[#lines + 1] = string.format(
            "通信の再試行: %d 回", state.retries)
    end
    for reason, n in pairs(state.fail_reasons) do
        lines[#lines + 1] = string.format("  %s: %d 件", reason, n)
    end
    if state.first_error then
        lines[#lines + 1] = "最初のエラー: " .. state.first_error
    end
    notify_finish_message(self, table.concat(lines, "\n"), 5)
end

----------------------------------------------------------------------
-- 対象フォルダ選択 (WebDAVをたどる、非同期)
----------------------------------------------------------------------

-- 対象フォルダ選択と接続診断で共通の補助取得。更新中・取得中・
-- Wi-Fi OFF のガード、非同期取得の開始と失敗表示をまとめる。
-- opts: title, syncing_tail, start_text, show_fail_text,
--       start_fail_text, log_name
-- on_entries(entries, err) は取得結果の表示だけを担う。
function KoofrSync:_auxList(rel, opts, on_entries)
    if shared.syncing then
        self:showMessage(opts.title .. "\n更新中です。"
            .. opts.syncing_tail)
        return
    end
    if shared.aux_busy then
        self:showMessage(opts.title .. "\n"
            .. "取得中です。少し待ってからもう一度"
            .. "実行してください。")
        return
    end
    if wifi_state() == false then
        self:showMessage(opts.title .. "\n"
            .. "Wi-FiがOFFのため取得しません。\n"
            .. "Wi-Fiに接続してからもう一度実行してください。")
        return
    end
    shared.aux_busy = true
    self:showMessage(opts.start_text, 2)
    local ok_req, req_or_err = pcall(self.listFolderAsync, self, rel,
        function(entries, err)
        shared.aux_busy = false
        shared.aux_req = nil
        local ok_cb, cb_err = pcall(on_entries, entries, err)
        if not ok_cb then
            logger.warn("KoofrSync: " .. opts.log_name .. " failed:",
                tostring(cb_err))
            self:showMessage(opts.show_fail_text .. "\n"
                .. tostring(cb_err))
        end
        end)
    if not ok_req then
        shared.aux_busy = false
        shared.aux_req = nil
        logger.warn("KoofrSync: " .. opts.log_name .. " failed:",
            tostring(req_or_err))
        self:showMessage(opts.start_fail_text .. "\n"
            .. tostring(req_or_err))
        return
    end
    if shared.aux_busy then
        shared.aux_req = req_or_err
    end
end

function KoofrSync:browseRemote(rel)
    rel = (rel or ""):gsub("^/+", ""):gsub("/+$", "")
    self:_auxList(rel, {
        title = "Koofrから書籍を更新:",
        syncing_tail = "終わってから対象フォルダを選んでください。",
        start_text = "フォルダ一覧を取得しています…",
        show_fail_text = "フォルダ一覧の表示に失敗しました:",
        start_fail_text = "フォルダ一覧を取得できませんでした:",
        log_name = "browseRemote",
    }, function(entries, err)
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
                if item.callback then
                    local ok_item, item_err = pcall(item.callback)
                    if not ok_item then
                        logger.warn(
                            "KoofrSync: browse item failed:",
                            tostring(item_err))
                        self:showMessage(
                            "処理に失敗しました:\n"
                            .. tostring(item_err))
                    end
                end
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
    self:_auxList("", {
        title = "Koofrから書籍を更新: 診断",
        syncing_tail = "終わってから診断してください。",
        start_text = "接続を確認しています…",
        show_fail_text = "Koofrから書籍を更新: 診断\n診断に失敗しました:",
        start_fail_text = "Koofrから書籍を更新: 診断\n"
            .. "接続確認を開始できませんでした:",
        log_name = "diagnose",
    }, function(entries, err)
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


----------------------------------------------------------------------
-- メニュー配置: 更新マークの新しいタブを先頭側へ
----------------------------------------------------------------------
-- 上部メニューに更新マーク「⟲」のタブを新しく作る。配置は先頭側の2番目:
-- 1番目に置くと、置き場の無い他プラグインの項目がMenuSorterの
-- 孤児処理でこのタブへ流れ込むため (Bookshelfプラグインの型)。
-- タブの中身は「Koofr更新の状況」(先頭、件数表示、タップで
-- 状況画面) と「今すぐ更新する」、そして更新系プラグイン
-- 「自作プラグインの更新」(plugin_updater) と
-- 「Readest進捗・履歴を一括同期」(readest_bulk_sync、凍結中) の
-- メニューそのもの。相手のコードは変更せず、メニュー順序で
-- このタブへ移すだけなので、未導入なら出ず、相手を止めても
-- 影響しない。ツールタブでは従来どおり
-- 「Koofrから書籍を更新」(設定・実行) が先頭に来る。
-- ユーザー設定のメニュー順序で既定リストが置き換えられても
-- タブが消えないよう、MenuSorter:sort の直前に入れ直す
-- (著者・著書検索プラグインの🔎タブ先頭の型)。
local MENU_KEY = "koofr_sync"
local STATUS_MENU_KEY = "koofr_sync_status"
local SYNC_NOW_KEY = "koofr_sync_now"
local TAB_KEY = "koofr_sync_tab"
-- タブのマークは「⟲」。タブバーは文字ではなくアイコン画像で
-- 表示されるため、⟲を描いたSVGを端末の icons フォルダへ
-- 書き出して使う (フォントに⟲が無くても表示できる)。
local TAB_ICON = "koofr.update"
local TAB_ICON_FALLBACK = "cre.render.reload"
local TAB_ICON_SVG = [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">]]
    .. [[<path d="M20.5 12a8.5 8.5 0 1 1-2.5-6.1" fill="none" ]]
    .. [[stroke="black" stroke-width="2.4" stroke-linecap="round"/>]]
    .. [[<path d="M21 2.8v5h-5" fill="none" stroke="black" ]]
    .. [[stroke-width="2.4" stroke-linecap="round" ]]
    .. [[stroke-linejoin="round"/></svg>]]

-- ⟲アイコンを用意し、今回使えるアイコン名を返す。
-- アイコン探索先は本体起動時に決まるため、書き出した直後の
-- 起動では拾えないことがある。その回は本体同梱の再読み込み
-- アイコンで代用し、次回起動から⟲になる。
local function install_tab_icon()
    -- メニュー構築のたびに判定・書き直しをしない。
    if shared.icon_name then return shared.icon_name end
    local data_dir = data_storage_dir("getDataDir")
    if not data_dir then return TAB_ICON_FALLBACK end
    local dir = data_dir .. "/icons"
    local path = dir .. "/" .. TAB_ICON .. ".svg"
    local existed = lfs.attributes(path, "mode") == "file"
    if existed then
        local f = io.open(path, "rb")
        local content = f and f:read("*a")
        if f then f:close() end
        if content == TAB_ICON_SVG then
            shared.icon_name = TAB_ICON
            return TAB_ICON
        end
    end
    -- 無い/内容が違う時だけ書き直す。
    local written = false
    pcall(function()
        if lfs.attributes(dir, "mode") ~= "directory" then
            lfs.mkdir(dir)
        end
        local f = io.open(path, "wb")
        if f then
            written = f:write(TAB_ICON_SVG) ~= nil
            f:close()
        end
    end)
    if not written then
        return TAB_ICON_FALLBACK
    end
    shared.icon_name = existed and TAB_ICON or TAB_ICON_FALLBACK
    return shared.icon_name
end
-- 更新タブにまとめる相手プラグインのメニューキー
local GROUPED_KEYS = { "plugin_updater", "readest_bulk_sync" }

local function remove_from_list(list, key)
    for i = #list, 1, -1 do
        if list[i] == key then table.remove(list, i) end
    end
end

local function remove_from_other_tabs(order, keep_tab, key)
    for tab_key, list in pairs(order) do
        if tab_key ~= keep_tab and tab_key ~= "KOMenu:menu_buttons"
                and type(list) == "table" then
            remove_from_list(list, key)
        end
    end
end

local function ensure_first(order, tab, key)
    if type(order) ~= "table" or type(order[tab]) ~= "table" then
        return false
    end
    remove_from_other_tabs(order, tab, key)
    remove_from_list(order[tab], key)
    table.insert(order[tab], 1, key)
    return true
end

-- 更新タブを menu_buttons の2番目 (先頭側) に入れ、
-- タブの中身の並びも整える。
local function ensure_tab(order)
    if type(order) ~= "table"
            or type(order["KOMenu:menu_buttons"]) ~= "table" then
        return false
    end
    local buttons = order["KOMenu:menu_buttons"]
    remove_from_list(buttons, TAB_KEY)
    table.insert(buttons, math.min(2, #buttons + 1), TAB_KEY)
    if type(order[TAB_KEY]) ~= "table" then
        order[TAB_KEY] = {}
    end
    local keys = { STATUS_MENU_KEY, SYNC_NOW_KEY }
    for _, key in ipairs(GROUPED_KEYS) do
        keys[#keys + 1] = key
    end
    for _, key in ipairs(keys) do
        remove_from_other_tabs(order, TAB_KEY, key)
        remove_from_list(order[TAB_KEY], key)
    end
    for i = #keys, 1, -1 do
        table.insert(order[TAB_KEY], 1, keys[i])
    end
    return true
end

local function ensure_menu_order(order)
    if type(order) ~= "table" then return false end
    local ok_tab = ensure_tab(order)
    local ok_tools = ensure_first(order, "tools", MENU_KEY)
    return ok_tab or ok_tools
end

local function ensure_default_orders()
    local ok_r, reader_order = pcall(require,
        "ui/elements/reader_menu_order")
    if ok_r then ensure_menu_order(reader_order) end
    local ok_f, fm_order = pcall(require,
        "ui/elements/filemanager_menu_order")
    if ok_f then ensure_menu_order(fm_order) end
end

local function hook_menu_sorter()
    local ok, MenuSorter = pcall(require, "ui/menusorter")
    if not ok or type(MenuSorter) ~= "table"
            or type(MenuSorter.sort) ~= "function" then
        return false
    end
    if MenuSorter._koofrsync_hooked then return true end
    local original_sort = MenuSorter.sort
    MenuSorter.sort = function(sorter, item_table, order, ...)
        if type(item_table) == "table"
                and (item_table[MENU_KEY]
                    or item_table[STATUS_MENU_KEY]
                    or item_table[TAB_KEY]) then
            local ok_ensure, err = pcall(ensure_menu_order, order)
            if not ok_ensure then
                logger.warn("KoofrSync: menu order fix failed", err)
            end
        end
        return original_sort(sorter, item_table, order, ...)
    end
    MenuSorter._koofrsync_hooked = true
    return true
end

pcall(ensure_default_orders)
pcall(hook_menu_sorter)

-- 更新中なら件数入りのメニュー表示名にする
local function syncing_label(base)
    if shared.syncing and type(shared.status) == "table" then
        local st = shared.status
        if st.total then
            return string.format("%s (更新中 %d/%d冊)",
                base, st.done or 0, st.total)
        end
        return base .. " (走査中)"
    end
    return base
end

function KoofrSync:addToMainMenu(menu_items)
    if type(menu_items) ~= "table" then return end
    pcall(ensure_default_orders)
    pcall(hook_menu_sorter)
    -- 更新マーク「⟲」の新しいタブ (先頭側)。
    -- タブを開くと状況と実行が出る。
    menu_items[TAB_KEY] = {
        icon = install_tab_icon(),
        text = "⟲ Koofr更新",
    }
    menu_items[STATUS_MENU_KEY] = {
        text_func = function()
            return syncing_label("Koofr更新の状況")
        end,
        sorting_hint = TAB_KEY,
        callback = function() self:showStatusTab() end,
    }
    menu_items[SYNC_NOW_KEY] = {
        text_func = function()
            if shared.syncing then
                return "更新中です (閉じても続きます)"
            end
            return "今すぐ更新する"
        end,
        sorting_hint = TAB_KEY,
        callback = function()
            if not shared.syncing then self:sync() end
        end,
    }
    menu_items[MENU_KEY] = {
        text_func = function()
            return syncing_label("Koofrから書籍を更新")
        end,
        sorting_hint = "tools",
        sub_item_table = {
            {
                text_func = function()
                    if shared.syncing then
                        return "更新の状況を見る (更新中)"
                    end
                    return "更新の状況を見る"
                end,
                callback = function() self:showStatusTab() end,
            },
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
                text = "起動時に自動で更新する (1日1回まで)",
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
                        .. "更新の進み具合は上部メニューの更新マークのタブ先頭の「Koofr更新の状況」画面"
                        .. "で確認できます。画面を閉じても更新は"
                        .. "続きます。起動時の自動更新は1日1回までで、"
                        .. "手動の「今すぐ更新する」はいつでも実行"
                        .. "できます (手動で更新した日は自動更新を"
                        .. "重ねません)。本を読んでいる間に実行した"
                        .. "場合は裏で進み、結果は本を閉じた後に"
                        .. "出ます (読書中は通知で中断しません)。"
                        .. "開いている本の更新は閉じた後の次回同期"
                        .. "で取り込みます。端末側のファイルは削除"
                        .. "しません。アプリパスワードは設定"
                        .. "ファイルに平文で保存されます。")
                end,
            },
        },
    }
end

function KoofrSync:init()
    shared.instance = self
    pcall(function() self:_loadCheckpointOnce() end)
    pcall(ensure_default_orders)
    pcall(hook_menu_sorter)
    if self.ui and self.ui.document then
        shared.reading = true
        if self.ui.document.file then
            shared.open_path = self.ui.document.file
        end
    elseif self.ui and self.ui.file_chooser then
        -- ファイルマネージャ側のinitは本を閉じて戻った時なので、
        -- 開いている本の記録を消す (古い記録で後回し続けない)。
        shared.reading = false
        shared.open_path = nil
    end
    if self.ui and self.ui.menu
            and self.ui.menu.registerToMainMenu then
        local ok, err = pcall(self.ui.menu.registerToMainMenu,
            self.ui.menu, self)
        if not ok then
            logger.warn("KoofrSync: registerToMainMenu failed:",
                tostring(err))
        end
    end
    -- 起動時自動更新は、ファイルマネージャと読書画面の両方で
    -- initされても1起動につき1回だけ予約し、さらに1日1回まで。
    -- 本日実施済み (自動・手動どちらでも) なら予約自体しない。
    -- ローカルバックアップの自動バックアップ (起動20秒後) が
    -- 未実施ならそちらを優先し、完了を確認してから20秒待って
    -- 開始する。実施済み/オフ/未導入なら起動20秒後に開始する。
    -- その後に共通ロック (kai_startup_serial.lock) の取得を試み、
    -- 他の自動処理 (プラグイン更新の自動確認・EPUB修正等) が
    -- 保持中なら10秒ごとに再確認して順番を待つ。待ち上限30分を
    -- 超えたらその起動では見送る (本日実施済みにはしない)。
    -- 実行順序の目安: バックアップ → Koofr/プラグイン更新確認
    -- → EPUB修正の自動処理。
    if not shared.auto_scheduled
            and self:getSetting("auto_on_start", false)
            and self:isConfigured()
            and self:_autoSyncDue() then
        local lock_wait_since = nil
        local function start_sync()
            if not self:_autoSyncDue() then
                -- 待っている間に手動更新が実施された等
                return
            end
            local acquired, holder = try_acquire_serial_lock()
            if not acquired then
                lock_wait_since = lock_wait_since
                    or now_seconds()
                if now_seconds() - lock_wait_since
                        > SERIAL_LOCK_WAIT_SECONDS then
                    logger.warn("KoofrSync: serial lock wait"
                        .. " timed out, skipping auto sync"
                        .. " (holder: " .. tostring(holder)
                        .. ")")
                    if not shared.syncing then
                        self:_setStatus({
                            phase = "skipped_serial",
                            detail = "他の自動処理 ("
                                .. tostring(holder)
                                .. ") が終わらなかったため、"
                                .. "この起動では自動更新を"
                                .. "見送りました。手動の"
                                .. "「今すぐ更新する」はいつでも"
                                .. "実行できます。",
                            checked = 0, downloaded = 0,
                            skipped = 0, failed = 0,
                            fail_reasons = {},
                            finished_at = os.time(),
                        })
                    end
                    return
                end
                if not shared.syncing then
                    self:_setStatus({
                        phase = "waiting_serial",
                        detail = "他の自動処理 ("
                            .. tostring(holder)
                            .. ") の完了を待っています",
                        checked = 0, downloaded = 0, skipped = 0,
                        failed = 0, fail_reasons = {},
                    })
                end
                if not schedule(SERIAL_LOCK_RETRY_SECONDS,
                        start_sync) then
                    logger.warn("KoofrSync: cannot schedule"
                        .. " serial lock retry, skipping"
                        .. " auto sync")
                end
                return
            end
            local ok, started = pcall(self.sync, self,
                { quiet = true, auto = true,
                  serial_lock = true })
            if not ok then
                logger.warn("KoofrSync: auto sync failed:",
                    tostring(started))
            end
            if not ok or not started then
                -- Wi-Fi OFF等で開始できなかった場合はロックを
                -- 解放し、次の自動処理へ譲る (本日実施済みにも
                -- しないため、次回起動で再び試せる)。
                pcall(release_serial_lock)
            end
        end
        local waited = false
        local wait_since = nil
        local idle_checks = 0
        local function check_backup()
            if not self:_autoSyncDue() then
                -- 待っている間に手動更新が実施された等。
                -- 本日分は済んでいるので自動更新はしない。
                return
            end
            local state = backup_auto_state()
            local tmp = backup_tmp_active()
            if state == "done" or state == "disabled"
                    or state == "absent" then
                if tmp == true then
                    -- 手動バックアップ作成中も重ねない
                    state = "pending"
                else
                    if waited then
                        -- バックアップ完了後20秒待って開始
                        if not schedule(20, start_sync) then
                            start_sync()
                        end
                    else
                        start_sync()
                    end
                    return
                end
            end
            -- pending / attempted / unknown: バックアップ優先で待つ
            if not waited then
                waited = true
                wait_since = now_seconds()
                if not shared.syncing then
                    self:_setStatus({
                        phase = "waiting_backup",
                        detail = "バックアップを優先して待機中",
                        checked = 0, downloaded = 0, skipped = 0,
                        failed = 0, fail_reasons = {},
                    })
                end
            end
            if state == "attempted" and tmp ~= true then
                -- 試行記録があり作成中でもない: 失敗/見送りで
                -- 終わったとみなす前に、少し様子を見る
                idle_checks = idle_checks + 1
                if idle_checks >= 3 then
                    if not schedule(20, start_sync) then
                        start_sync()
                    end
                    return
                end
            else
                idle_checks = 0
            end
            if wait_since
                    and now_seconds() - wait_since > 1800 then
                -- 判定できないまま30分待ったら開始する
                logger.warn("KoofrSync: backup wait timed out,"
                    .. " starting auto sync")
                start_sync()
                return
            end
            if not schedule(5, check_backup) then
                start_sync()
            end
        end
        if schedule(20, check_backup) then
            shared.auto_scheduled = true
        end
    end
    -- 読書中に保留した完了・失敗通知があれば、ファイルブラウザへ
    -- 戻ったここで表示を試みる (少し遅らせて再確認する)。
    if self.ui and self.ui.file_chooser and not self.ui.document then
        flush_pending_message(true)
    end
end

function KoofrSync:onReaderReady()
    shared.instance = self
    shared.reading = true
    if self.ui and self.ui.document and self.ui.document.file then
        shared.open_path = self.ui.document.file
    end
end

function KoofrSync:onCloseDocument()
    shared.reading = false
    local file = self.ui and self.ui.document
        and self.ui.document.file
    if file and shared.open_path == file then
        shared.open_path = nil
    end
    -- 本を閉じた後、少し遅らせて保留通知を出す。次の本を
    -- 開いていたら表示直前の再確認で保留が続く。
    flush_pending_message(false)
end

-- スタブ検証用に内部関数を公開する
KoofrSync._internals = {
    parse_propfind = parse_propfind,
    new_propfind_parser = new_propfind_parser,
    xml_unescape = xml_unescape,
    parse_http_date = parse_http_date,
    needs_update = needs_update,
    href_to_relpath = href_to_relpath,
    encode_path = encode_path,
    decode_path = decode_path,
    base64 = base64,
    parse_url = parse_url,
    parse_response_head = parse_response_head,
    new_chunked_decoder = new_chunked_decoder,
    async_http_request = async_http_request,
    ensure_menu_order = ensure_menu_order,
    wifi_state = wifi_state,
    today_string = today_string,
    auto_sync_due = auto_sync_due,
    serial_lock_path = serial_lock_path,
    read_serial_lock = read_serial_lock,
    try_acquire_serial_lock = try_acquire_serial_lock,
    release_serial_lock = release_serial_lock,
    heartbeat_serial_lock = heartbeat_serial_lock,
    history_last_read_time = history_last_read_time,
    shared_last_read_time = shared_last_read_time,
    shared_lastread_records = shared_lastread_records,
    choose_restore_atime = choose_restore_atime,
    slice_profile = slice_profile,
    backup_auto_state = backup_auto_state,
    backup_tmp_active = backup_tmp_active,
    shared = shared,
    schedule = schedule,
    is_reading = is_reading,
    flush_pending_message = flush_pending_message,
    notify_finish_message = notify_finish_message,
    deferred_message_delay_seconds = DEFERRED_MESSAGE_DELAY_SECONDS,
    normalized_path = normalized_path,
    install_tab_icon = install_tab_icon,
    save_checkpoint_table = save_checkpoint_table,
    load_checkpoint_table = load_checkpoint_table,
}

return KoofrSync
