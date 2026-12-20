"""翻訳の欠落、プレースホルダー、参照キー、UI テストの期待値を監査する。"""

import ast
import collections
import json
from pathlib import Path
import plistlib
import re
import sys

root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[1]
language_order = ["en", "ja", "zh-Hans", "zh-Hant", "ko", "es", "fr", "de", "pt-BR", "vi", "th", "tr"]
languages = set(language_order)
pattern = re.compile(
    r"%(?:(\d+)\$)?(?:[-+#0]*)(?:\d+)?(?:\.\d+)?(hh|ll|h|l|z|j|t|L)?([@diuoxXfFeEgGaAcCsSp%])"
)


def placeholders(value):
    # 位置指定で引数の順序が変わっても、各引数の型は維持する。
    result = collections.Counter()
    ordinal = 0
    for match in pattern.finditer(value):
        # 「100% capacity」などの本文中の百分率は除外する。
        if match.start() > 0 and value[match.start() - 1].isdigit():
            continue
        position, length, kind = match.groups()
        if kind == "%":
            continue
        ordinal += 1
        result[(int(position) if position else ordinal, (length or "") + kind)] += 1
    for key in re.findall(r"\{[a-zA-Z_]+\}", value):
        result[key] += 1
    return result


errors = []
count = 0
paths = (
    sorted(root.glob("MochiLog/Resources/strings/*.xcstrings"))
    + sorted(root.glob("MochiLog/Resources/InfoPlist.xcstrings"))
    + sorted(root.glob("MochiLog Watch App/*.xcstrings"))
    + sorted(root.glob("MochiLogWidget/*.xcstrings"))
    + sorted(root.glob("Shared/*.xcstrings"))
)
catalogs = {path: json.loads(path.read_text(encoding="utf-8"))["strings"] for path in paths}
for path, strings in catalogs.items():
    for key, entry in strings.items():
        count += 1
        loc = entry.get("localizations", {})
        missing = languages - loc.keys()
        if missing:
            errors.append(f"{path.name} / {key}: missing {sorted(missing)}")
            continue
        expected = placeholders(loc["en"]["stringUnit"]["value"])
        for language in sorted(languages):
            unit = loc[language].get("stringUnit", {})
            if unit.get("state") != "translated":
                errors.append(f"{path.name} / {key} / {language}: not translated")
            value = unit.get("value", "")
            if placeholders(value) != expected:
                errors.append(
                    f"{path.name} / {key} / {language}: placeholder mismatch {value!r} vs {loc['en']['stringUnit']['value']!r}"
                )
            if not value and loc["en"]["stringUnit"]["value"]:
                errors.append(f"{path.name} / {key} / {language}: empty translation")


def check_app_shortcuts():
    directory = root / "MochiLog/Resources/strings"
    # iOS 16 では AppShortcuts だけは言語別の .strings が必要。
    if (directory / "AppShortcuts.xcstrings").exists():
        errors.append("AppShortcuts.xcstrings: use localized AppShortcuts.strings for iOS 16")

    source = (root / "MochiLog/Intents/MochiLogShortcuts.swift").read_text(encoding="utf-8")
    token = "${applicationName}"
    # Swift のパラメータのキーパスをメタデータ抽出時の表記に合わせる。
    parameter = re.compile(r"\\\(\\\.\$(\w+)\)")
    keys = {
        parameter.sub(r"${\1}", phrase.replace(r"\(.applicationName)", token))
        for phrases in re.findall(r"\bphrases:\s*\[(.*?)\]", source, re.S)
        for phrase in re.findall(r'"((?:\\.|[^"\\])*)"', phrases)
    }
    if not keys or any(key.count(token) != 1 or r"\(" in key for key in keys):
        errors.append("MochiLogShortcuts.swift: missing phrases or invalid applicationName")
    for title in re.findall(r'\bshortTitle:\s*"([^"]+)"', source):
        if title not in catalogs[directory / "Localizable.xcstrings"]:
            errors.append(f"MochiLogShortcuts.swift: missing short title {title}")

    # 1 行 1 組の形式を読み取り、辞書に変換すると失われる重複キーも検出する。
    pair = re.compile(r'("(?:\\.|[^"\\])*")\s*=\s*("(?:\\.|[^"\\])*")\s*;')
    tokens = re.compile(r"\$\{[^}]*\}")
    checked = 0
    for language in sorted(languages):
        path = directory / f"{language}.lproj/AppShortcuts.strings"
        if not path.is_file():
            errors.append(f"{path}: missing file")
            continue
        seen = set()
        for line, text in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            text = text.strip()
            if not text:
                continue
            match = pair.fullmatch(text)
            if not match:
                errors.append(f"{path}:{line}: invalid strings entry")
                continue
            try:
                key, value = map(json.loads, match.groups())
            except json.JSONDecodeError as error:
                errors.append(f"{path}:{line}: {error}")
                continue
            if key in seen:
                errors.append(f"{path}:{line}: duplicate key {key}")
            seen.add(key)
            if not value.strip():
                errors.append(f"{path}:{line}: empty translation for {key}")
            elif language == "en" and value != key:
                errors.append(f"{path}:{line}: English phrase differs from source {key}")
            elif sorted(tokens.findall(value)) != sorted(tokens.findall(key)):
                errors.append(f"{path}:{line}: placeholder mismatch for {key}")
            checked += 1
        if seen != keys:
            errors.append(f"{path}: missing {sorted(keys - seen)}, unexpected {sorted(seen - keys)}")
    return checked


def check_bundle_resources():
    for relative in ("Info.plist", "MochiLog Watch App/Info.plist"):
        declared = plistlib.loads((root / relative).read_bytes()).get("CFBundleLocalizations", [])
        if declared != language_order:
            errors.append(f"{relative}: invalid CFBundleLocalizations {declared}")

    for language in sorted(languages):
        # 日本語だけは規約・ポリシーの読み込み側と同じく接尾辞を付けない。
        suffix = "" if language == "ja" else f"_{language}"
        for document in ("TermsOfUse", "PrivacyPolicy"):
            path = root / f"MochiLog/Resources/{document}{suffix}.md"
            if not path.is_file() or not path.read_text(encoding="utf-8").strip():
                errors.append(f"{path}: missing or empty document")
        path = root / f"MochiLogShareExtension/{language}.lproj/InfoPlist.strings"
        if not path.is_file() or not re.search(
            r'^"CFBundleDisplayName"\s*=\s*"[^"]+?"\s*;', path.read_text(encoding="utf-8"), re.M
        ):
            errors.append(f"{path}: missing CFBundleDisplayName")


check_bundle_resources()
checked_shortcuts = check_app_shortcuts()

# 翻訳の有無だけでは見つからない、アプリ側の参照キーの誤記を検出する。
checked_calls = 0
for directory in ["MochiLog", "MochiLog Watch App", "MochiLogWidget", "Shared"]:
    for swift in (root / directory).rglob("*.swift"):
        source = swift.read_text(encoding="utf-8")
        if directory == "MochiLogWidget":
            # 拡張にはアプリ本体や Shared の翻訳テーブルは同梱されない。
            lookups = (
                r'(?:\bl10n\.string\(|@Parameter\(title:\s*|'
                r'(?:TypeDisplayRepresentation|LocalizedStringResource)\s*=\s*)"([^"]+)"'
            )
            for match in re.finditer(lookups, source):
                key = match[1]
                checked_calls += 1
                if key not in catalogs.get(root / directory / "Localizable.xcstrings", {}):
                    line = source.count("\n", 0, match.start()) + 1
                    errors.append(f"{swift.relative_to(root)}:{line}: missing lookup Localizable/{key}")
            continue
        for match in re.finditer(r"L10n\.(?:string|text)\(", source):
            start = match.end()
            depth, quoted, escaped = 1, False, False
            end = start
            while end < len(source) and depth:
                char = source[end]
                if quoted:
                    if escaped:
                        escaped = False
                    elif char == "\\":
                        escaped = True
                    elif char == '"':
                        quoted = False
                elif char == '"':
                    quoted = True
                elif char == "(":
                    depth += 1
                elif char == ")":
                    depth -= 1
                end += 1
            arguments = source[start : end - 1]
            literal = re.match(r'\s*("(?:\\.|[^"\\])*")', arguments)
            if not literal or "\\(" in literal.group(1):
                continue
            key = json.loads(literal.group(1))
            table_match = re.search(r'\btable:\s*"([^"]+)"', arguments)
            table = table_match.group(1) if table_match else "Localizable"
            if directory == "Shared":
                candidates = [path for path in paths if path.parent.name != "MochiLogWidget"]
            else:
                candidates = [
                    path
                    for path in paths
                    if path.relative_to(root).parts[0] in [directory, "Shared"]
                ]
            available = set().union(*(catalogs[path] for path in candidates if path.stem == table))
            checked_calls += 1
            if key not in available:
                line = source.count("\n", 0, match.start()) + 1
                errors.append(f"{swift.relative_to(root)}:{line}: missing lookup {table}/{key}")


def check_ui_labels(test, directory, mappings):
    # Swift の辞書のうち、文字列と文字列のタプルだけをリテラルとして読み取る。
    source = (root / test).read_text(encoding="utf-8")
    checked = 0
    for name, keys in mappings.items():
        match = re.search(rf"\blet {name}\b[^=]*=\s*\[(.*?)\n\s*\]", source, re.S)
        if not match:
            errors.append(f"{test}: missing label dictionary {name}")
            continue
        try:
            literal = ast.parse("{" + match[1] + "}", mode="eval").body
            labels = ast.literal_eval(literal)
        except (SyntaxError, ValueError):
            errors.append(f"{test}: invalid label dictionary {name}")
            continue
        if not isinstance(labels, dict) or len(literal.keys) != len(labels):
            errors.append(f"{test} / {name}: invalid or duplicate language keys")
            continue
        if labels.keys() != languages:
            errors.append(f"{test} / {name}: language mismatch {sorted(labels.keys() ^ languages)}")
        for language in sorted(languages & labels.keys()):
            values = labels[language]
            if isinstance(values, str):
                values = (values,)
            if not isinstance(values, tuple) or len(values) != len(keys):
                errors.append(f"{test} / {name} / {language}: expected {len(keys)} labels")
                continue
            for (table, key), actual in zip(keys, values):
                path = root / directory / f"{table}.xcstrings"
                entry = catalogs.get(path, {}).get(key, {})
                unit = entry.get("localizations", {}).get(language, {}).get("stringUnit", {})
                expected = unit.get("value")
                if actual != expected:
                    errors.append(
                        f"{test} / {name} / {language} / {table}.{key}: {actual!r} != {expected!r}"
                    )
                checked += 1
    return checked


# 画面が実際に参照するテーブルを指定し、空白や大文字小文字も含めて完全一致を確認する。
checked_labels = check_ui_labels(
    "UITests/LanguageAndLayoutTests.swift",
    "MochiLog/Resources/strings",
    {
        "screenTitles": [
            ("Home", "view_sample_data"),
            ("Records", "detail"),
            ("Analytics", "tab_analytics"),
            ("Settings", "tab_settings"),
        ],
        "cancelTitles": [("Common", "cancel")],
        "deleteTitles": [("Common", "delete")],
        "activityLogTitles": [("Settings", "diagnostic_logs_title")],
        "lastPageTitles": [("MacTransfer", "mt_log_last")],
        "collectionTitles": [("MacTransfer", "auto_collection_title")],
        "setupTitles": [("MacTransfer", "auto_setup_title"), ("MacTransfer", "auto_setup_open")],
        "batteryTitles": [("MacTransfer", "live_title")],
        "checkNames": [("Settings", "catalog_check_now")],
    },
)
# Watch のサイクル数には iOS と異なる訳文がある。
checked_labels += check_ui_labels(
    "WatchUITests/WatchLayoutTests.swift",
    "MochiLog Watch App",
    {"cycleLabels": [("Localizable", "cycle_count")]},
)
if errors:
    print("\n".join(errors))
    raise SystemExit(f"FAIL: {len(errors)} errors")
print(
    f"PASS: {count} strings across {len(paths)} catalogs, all {len(languages)} languages "
    f"including bundle declarations, legal documents, Share names and placeholders checked; {checked_calls} literal lookups verified; "
    f"{checked_shortcuts} AppShortcuts translations and {checked_labels} UI labels verified"
)
