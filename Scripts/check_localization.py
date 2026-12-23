#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""FileHear 本地化一致性检查。

用法：
    python3 Scripts/check_localization.py [仓库根目录]

检查项：
1. Swift 源码里出现的 L("key") 是否都在 en / zh-Hans 两份 Localizable.strings 中；
2. 两份 .strings 的键集合是否完全一致（多一个、少一个都算失败）；
3. 单个 .strings 内是否有重复键；
4. 同一个键在两份语言中的格式占位符（%@ / %d / %f ...）数量是否一致；
5. InfoPlist.strings 是否只包含允许的键（CFBundleDisplayName / CFBundleName）。

退出码 0 = 全部通过，1 = 有失败项。
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

STRING_KEY_RE = re.compile(r'^\s*"((?:[^"\\]|\\.)+)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;')
CALL_KEY_RE = re.compile(r'\bL\(\s*"((?:[^"\\]|\\.)+)"')
SPECIFIER_RE = re.compile(r'%(?:\d+\$)?[-+ #0]*[\d.]*(?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfFeEgGcsSp]')

ALLOWED_INFO_PLIST_KEYS = {
    "CFBundleDisplayName",
    "CFBundleName",
    "NSCameraUsageDescription",
    "NSFaceIDUsageDescription",
}


def parse_strings(path: Path):
    keys = []
    values = {}
    duplicates = []
    with path.open("r", encoding="utf-8") as handle:
        for line in handle:
            match = STRING_KEY_RE.match(line)
            if not match:
                continue
            key, value = match.group(1), match.group(2)
            if key in values:
                duplicates.append(key)
            keys.append(key)
            values[key] = value
    return keys, values, duplicates


def unescape(value: str) -> str:
    return value.replace('\\n', '\n').replace('\\"', '"').replace('\\\\', '\\')


def specifier_count(value: str) -> int:
    return len(SPECIFIER_RE.findall(unescape(value)))


def scan_calls(text: str):
    """扫描源码里所有 L("key", ...) 调用，返回 [(key, 参数个数, 行号)]。

    只认真正的函数调用：跳过注释与字符串字面量内部，并统计调用括号内
    顶层逗号的数量（嵌套括号/闭包里的逗号不算）。
    """
    calls = []
    i, n = 0, len(text)
    line = 1
    in_block_comment = False
    while i < n:
        ch = text[i]
        if in_block_comment:
            if text.startswith("*/", i):
                in_block_comment = False
                i += 2
                continue
            if ch == "\n":
                line += 1
            i += 1
            continue
        if text.startswith("//", i):
            while i < n and text[i] != "\n":
                i += 1
            continue
        if text.startswith("/*", i):
            in_block_comment = True
            i += 2
            continue
        if ch == '"':
            # 跳过普通字符串；三引号也一并跳过
            triple = text.startswith('"""', i)
            quote = '"""' if triple else '"'
            i += len(quote)
            while i < n:
                if text[i] == "\\":
                    i += 2
                    continue
                if text.startswith(quote, i):
                    i += len(quote)
                    break
                if text[i] == "\n":
                    line += 1
                i += 1
            continue
        # 识别标识符 L，且后面紧跟 ( 与字符串字面量
        if ch == "L" and (i == 0 or not (text[i - 1].isalnum() or text[i - 1] == "_")):
            j = i + 1
            while j < n and text[j] in " \t":
                j += 1
            if j < n and text[j] == "(":
                k = j + 1
                while k < n and text[k] in " \t\n":
                    k += 1
                if k < n and text[k] == '"' and not text.startswith('"""', k):
                    start_line = line
                    key_start = k + 1
                    k = key_start
                    while k < n and text[k] != '"':
                        if text[k] == "\\":
                            k += 1
                        k += 1
                    key = text[key_start:k]
                    k += 1  # 跳过收尾引号
                    depth = 1
                    commas = 0
                    while k < n and depth > 0:
                        c = text[k]
                        if c == '"':
                            triple = text.startswith('"""', k)
                            q = '"""' if triple else '"'
                            k += len(q)
                            while k < n:
                                if text[k] == "\\":
                                    k += 2
                                    continue
                                if text.startswith(q, k):
                                    k += len(q)
                                    break
                                if text[k] == "\n":
                                    line += 1
                                k += 1
                            continue
                        if c == "\n":
                            line += 1
                        elif c in "([{":
                            depth += 1
                        elif c in ")]}":
                            depth -= 1
                        elif c == "," and depth == 1:
                            commas += 1
                        k += 1
                    calls.append((key, commas, start_line))
                    i = k
                    continue
        if ch == "\n":
            line += 1
        i += 1
    return calls


def main() -> int:
    root = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent
    failures = []
    warnings = []

    en_path = root / "FileHear/Resources/en.lproj/Localizable.strings"
    zh_path = root / "FileHear/Resources/zh-Hans.lproj/Localizable.strings"
    for path in (en_path, zh_path):
        if not path.exists():
            print("FAIL 缺少文件: {}".format(path))
            return 1

    en_keys, en_values, en_dups = parse_strings(en_path)
    zh_keys, zh_values, zh_dups = parse_strings(zh_path)

    for name, dups in (("en", en_dups), ("zh-Hans", zh_dups)):
        for key in sorted(set(dups)):
            failures.append("{} 中键重复: {}".format(name, key))

    en_set, zh_set = set(en_keys), set(zh_keys)
    for key in sorted(zh_set - en_set):
        failures.append("en 缺少键: {}".format(key))
    for key in sorted(en_set - zh_set):
        failures.append("zh-Hans 缺少键: {}".format(key))

    # 空值
    for name, values in (("en", en_values), ("zh-Hans", zh_values)):
        for key, value in values.items():
            if not value.strip():
                failures.append("{} 中键 {} 的值为空".format(name, key))

    # 占位符数量在两语言间必须一致
    for key in sorted(en_set & zh_set):
        en_count = specifier_count(en_values[key])
        zh_count = specifier_count(zh_values[key])
        if en_count != zh_count:
            failures.append(
                "键 {} 的格式占位符数量不一致: en={} zh={}".format(key, en_count, zh_count)
            )

    # 源码里用到的键
    swift_files = sorted((root / "FileHear").rglob("*.swift"))
    used = {}
    for path in swift_files:
        text = path.read_text(encoding="utf-8")
        for key, arg_count, line_no in scan_calls(text):
            relative = str(path.relative_to(root))
            used.setdefault(key, set()).add(relative)

            # 调用传参个数必须与文案里的占位符个数一致，否则界面上会直接显示 %d / %@
            if key in en_values:
                expected = specifier_count(en_values[key])
                if expected != arg_count:
                    failures.append(
                        "{}:{} 调用 L(\"{}\") 传入 {} 个参数，但文案有 {} 个占位符".format(
                            relative, line_no, key, arg_count, expected)
                    )

    for key in sorted(set(used) - en_set):
        where = ", ".join(sorted(used[key])[:3])
        failures.append("源码使用了未定义的键: {}（{}）".format(key, where))
    for key in sorted(en_set - set(used)):
        warnings.append("定义了但没有源码使用: {}".format(key))

    # InfoPlist.strings
    for code in ("en", "zh-Hans"):
        info_path = root / "FileHear/Resources/{}.lproj/InfoPlist.strings".format(code)
        if not info_path.exists():
            failures.append("缺少 InfoPlist.strings: {}".format(code))
            continue
        keys, _, dups = parse_strings(info_path)
        for key in dups:
            failures.append("{}/InfoPlist.strings 中键重复: {}".format(code, key))
        for key in keys:
            if key not in ALLOWED_INFO_PLIST_KEYS:
                failures.append("{}/InfoPlist.strings 含不支持的键: {}".format(code, key))
        if "CFBundleDisplayName" not in keys:
            failures.append("{}/InfoPlist.strings 缺少 CFBundleDisplayName".format(code))

    print("Swift 源文件: {} 个".format(len(swift_files)))
    print("en 键: {} 个 / zh-Hans 键: {} 个 / 源码引用: {} 个".format(
        len(en_set), len(zh_set), len(used)))

    for item in warnings:
        print("WARN " + item)
    for item in failures:
        print("FAIL " + item)

    if failures:
        print("\n本地化检查失败，共 {} 项。".format(len(failures)))
        return 1
    print("\n本地化检查通过（警告 {} 项）。".format(len(warnings)))
    return 0


if __name__ == "__main__":
    sys.exit(main())