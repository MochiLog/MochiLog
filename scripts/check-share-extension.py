#!/usr/bin/env python3
"""共有拡張の登録条件と各言語の表示リソースを確認する。"""
from pathlib import Path
import plistlib
import re

root = Path(__file__).resolve().parents[1]
extension = plistlib.loads((root / "MochiLogShareExtension/Info.plist").read_bytes())["NSExtension"]
assert extension["NSExtensionPointIdentifier"] == "com.apple.ui-services", "Keep the file-import action in the actions list"
rule = extension["NSExtensionAttributes"]["NSExtensionActivationRule"]
assert rule["NSExtensionActivationDictionaryVersion"] == 2, "Use Apple's documented matching-version key"
assert "NSExtensionActivationRuleVersion" not in rule, "The old unrecognized key silently uses strict matching"
assert rule["NSExtensionActivationSupportsFileWithMaxCount"] == 100
print("PASS: action placement, documented v2 matching and 100-file maximum")

languages = plistlib.loads((root / "Info.plist").read_bytes())["CFBundleLocalizations"]
directory = root / "MochiLogShareExtension"
assert len(set(languages)) == 12
assert {path.stem for path in directory.glob("*.lproj")} == set(languages)
for language in languages:
    folder = directory / f"{language}.lproj"
    display = (folder / "InfoPlist.strings").read_text(encoding="utf-8")
    assert re.fullmatch(r'"CFBundleDisplayName"\s*=\s*"MochiLog[^"]+";\s*', display), language
    strings = (folder / "Share.strings").read_text(encoding="utf-8")
    keys = re.findall(r'^"([^"]+)"\s*=\s*"[^"]+";', strings, re.M)
    assert len(keys) == 8 and set(keys) == {
        "done", "cancel", "storage_unavailable", "receiving", "received", "next", "none", "save_failed"
    }, language
print("PASS: 共有拡張の表示名と操作メッセージを全 12 言語で確認")
