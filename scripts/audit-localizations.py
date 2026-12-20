"""翻訳の欠落、プレースホルダー、参照キー、UI テストの期待値を監査する。"""

import ast
import collections
import json
from pathlib import Path
import re
import sys

root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[1]
languages = {"en", "ja", "zh-Hans", "zh-Hant", "ko", "es", "fr", "de", "pt-BR", "vi", "th", "tr"}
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
    f"and placeholders checked; {checked_calls} literal lookups verified; "
    f"{checked_labels} UI labels verified"
)
