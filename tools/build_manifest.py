#!/usr/bin/env python3
"""zip再作成とmanifest.json更新をまとめて行うスクリプト。

使い方: リポジトリのルートで `python3 tools/build_manifest.py`

- plugins/<名前>/<名前>.koplugin/ の中身から <名前>.koplugin.zip を作り直す
- _meta.lua の version を読み取り、manifest.json の version と sha256 を合わせる
- notes はそのバージョンの変更点だけを manifest に載せる
  (notes.txt に複数版分あっても該当版だけ。履歴全体は各README)
- README があれば readme_url (manifest からの相対パス) も載せる
- バージョンが前回と同じなのにzipの中身（main.lua/_meta.lua）が
  変わっている場合は、バージョン上げ忘れとして警告して終了する
"""
import hashlib
import json
import pathlib
import re
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
# 既知プラグインの表示順。plugins/ 配下に新しいプラグインを
# 追加すれば、ここへ足さなくても自動で対象に増える
# (既知の並びの後ろに名前順で付く)。
PLUGIN_ORDER = [
    "unifysettings",
    "readestbulksync",
    "fixepubdates",
    "booksearch",
    "localbackup",
    "dictselect",
    "jatranslation",
    "pluginupdater",
]


def discover_plugins():
    """plugins/<名前>/<名前>.koplugin/_meta.lua を探して一覧を返す。

    戻り値: [(名前, 表示名), ...]。表示名は _meta.lua の fullname。
    """
    found = {}
    plugins_dir = ROOT / "plugins"
    for meta_path in sorted(plugins_dir.glob("*/*.koplugin/_meta.lua")):
        name = meta_path.parent.name[: -len(".koplugin")]
        if meta_path.parent.parent.name != name:
            sys.exit(f"エラー: {meta_path} のフォルダ名が一致しません")
        text = meta_path.read_text(encoding="utf-8")
        m = re.search(r'fullname\s*=\s*"([^"]+)"', text)
        found[name] = m.group(1) if m else name
    if not found:
        sys.exit("エラー: plugins/ 配下にプラグインが見つかりません")
    ordered = [(n, found[n]) for n in PLUGIN_ORDER if n in found]
    ordered += [(n, found[n]) for n in sorted(found)
                if n not in PLUGIN_ORDER]
    return ordered


def read_version(meta_path):
    text = meta_path.read_text(encoding="utf-8")
    m = re.search(r'version\s*=\s*"([^"]+)"', text)
    if not m:
        sys.exit(f"エラー: {meta_path} に version がありません")
    version = m.group(1)
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        sys.exit(f"エラー: {meta_path} の version '{version}' が x.y.z 形式ではありません")
    return version


def build_zip(name, src_dir, zip_path):
    # 決定的zip: 日時・属性を固定し、ソースが同じなら毎回同じsha256にする
    # (GitHub Actionsで再生成しても、変わっていないプラグインは差分にならない)
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for fname in ("main.lua", "_meta.lua"):
            info = zipfile.ZipInfo(f"{name}.koplugin/{fname}", date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            z.writestr(info, (src_dir / fname).read_bytes())


def notes_for_version(text, version):
    """変更点メモから、そのバージョンの分だけを取り出す。

    notes.txt は行頭の "vX.Y.Z:" で版ごとに区切る。該当版が
    無ければ先頭 (最新) の分だけ、区切りが無ければそのまま。
    バージョンごとの履歴全体は各プラグインのREADMEに載せる。
    """
    text = (text or "").strip()
    if not text:
        return ""
    starts = [(m.start(), m.group(1))
              for m in re.finditer(r"(?m)^v(\d+\.\d+\.\d+)\s*:", text)]
    if not starts:
        return text
    chosen = next((s for s in starts if s[1] == version), starts[0])
    later = [s[0] for s in starts if s[0] > chosen[0]]
    end = min(later) if later else len(text)
    return text[chosen[0]:end].strip()


def read_notes(name, old_entry, version):
    # 更新メモは plugins/<名前>/notes.txt (テキスト) に書く。
    # manifest にはそのバージョンの変更点だけを載せる。
    # 無ければ旧manifestのnotesを引き継ぐ (その場合も絞る)。
    notes_path = ROOT / "plugins" / name / "notes.txt"
    if notes_path.exists():
        text = notes_path.read_text(encoding="utf-8")
    else:
        text = (old_entry or {}).get("notes", "")
    return notes_for_version(text, version)


def zip_source_hashes(zip_path):
    """zip内のmain.lua/_meta.luaの内容ハッシュを返す（無い場合はNone）。"""
    if not zip_path.exists():
        return None
    hashes = {}
    with zipfile.ZipFile(zip_path) as z:
        for info in z.infolist():
            base = pathlib.PurePosixPath(info.filename).name
            if base in ("main.lua", "_meta.lua"):
                hashes[base] = hashlib.sha256(z.read(info)).hexdigest()
    return hashes


def main():
    manifest_path = ROOT / "manifest.json"
    old = {}
    if manifest_path.exists():
        old = {e["name"]: e for e in json.loads(manifest_path.read_text(encoding="utf-8"))["plugins"]}

    entries = []
    for name, fullname in discover_plugins():
        src_dir = ROOT / "plugins" / name / f"{name}.koplugin"
        version = read_version(src_dir / "_meta.lua")
        zip_path = ROOT / f"{name}.koplugin.zip"

        # バージョン上げ忘れチェック:
        # 旧manifestと同バージョンなのにソースが変わっていたら止める
        old_entry = old.get(name)
        if old_entry and old_entry.get("version") == version and zip_path.exists():
            old_hashes = zip_source_hashes(zip_path)
            new_hashes = {
                f: hashlib.sha256((src_dir / f).read_bytes()).hexdigest()
                for f in ("main.lua", "_meta.lua")
            }
            if old_hashes != new_hashes:
                sys.exit(
                    f"警告: {name} はバージョン {version} のまま中身が変わっています。\n"
                    f"  _meta.lua の version を上げてから再実行してください。"
                )

        build_zip(name, src_dir, zip_path)
        sha = hashlib.sha256(zip_path.read_bytes()).hexdigest()
        entry = {
            "name": name,
            "fullname": fullname,
            "version": version,
            "zip_url": f"{name}.koplugin.zip",
            "sha256": sha,
            "notes": read_notes(name, old_entry, version),
        }
        # バージョンごとの変更履歴はREADME側。ダウンロードできる
        # よう、manifest (リポジトリのルート) からの相対パスを載せる。
        if (ROOT / "plugins" / name / "README.md").exists():
            entry["readme_url"] = f"plugins/{name}/README.md"
        entries.append(entry)
        print(f"{name} v{version} sha256={sha[:12]}...")

    manifest = {
        "manifest_version": 1,
        "generated_at": __import__("datetime").date.today().isoformat(),
        "plugins": entries,
    }
    manifest_path.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print("manifest.json を更新しました")


if __name__ == "__main__":
    main()
