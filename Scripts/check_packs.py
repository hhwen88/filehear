#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""全语言包一致性检查。

遍历 FileHear/Resources/*.lproj，与 en.lproj 逐键比对：
  1. 键集合必须完全一致（不多不少）
  2. 不允许重复键、不允许空值
  3. printf 占位符数量必须与 en 一致
  4. 每个 lproj 必须有 InfoPlist.strings，且只允许 CFBundleDisplayName / CFBundleName
  5. CFBundleLocalizations 必须覆盖所有 lproj 目录名

用法：python3 Scripts/check_packs.py [项目根目录]
"""

import re
import sys
from pathlib import Path

ROOT = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent
RES = ROOT / "FileHear" / "Resources"
PLIST = ROOT / "FileHear" / "Info.plist"

LINE = re.compile(r'^\s*"((?:[^"\\]|\\.)+)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;')
SPEC = re.compile(
    r'%(?:\d+\$)?[-+ #0]*[\d.]*(?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfFeEgGcsSp]'
)
ALLOWED_INFO_KEYS = {
    "CFBundleDisplayName",
    "CFBundleName",
    "NSCameraUsageDescription",
    "NSFaceIDUsageDescription",
}
REQUIRED_INFO_KEYS = ALLOWED_INFO_KEYS


def parse(path):
    keys, values, dups = [], {}, []
    for line in path.read_text(encoding="utf-8").splitlines():
        m = LINE.match(line)
        if not m:
            continue
        key, value = m.group(1), m.group(2)
        if key in values:
            dups.append(key)
        keys.append(key)
        values[key] = value
    return keys, values, dups


def main():
    base_path = RES / "en.lproj" / "Localizable.strings"
    if not base_path.exists():
        print("FAIL 缺少基准语言包 FileHear/Resources/en.lproj/Localizable.strings")
        return 1

    base_keys, base_values, _ = parse(base_path)
    base_set = set(base_keys)
    packs = sorted(p for p in RES.glob("*.lproj") if p.is_dir())
    problems = []

    for lproj in packs:
        loc = lproj / "Localizable.strings"
        if not loc.exists():
            problems.append(f"{lproj.name}: 缺少 Localizable.strings")
            continue
        keys, values, dups = parse(loc)
        key_set = set(keys)
        if dups:
            problems.append(f"{lproj.name}: 重复键 {sorted(set(dups))[:6]}")
        if key_set != base_set:
            missing = sorted(base_set - key_set)
            extra = sorted(key_set - base_set)
            problems.append(
                f"{lproj.name}: 缺 {len(missing)} 条 {missing[:8]} / 多 {len(extra)} 条 {extra[:8]}"
            )
        for key in sorted(key_set & base_set):
            if not values[key].strip():
                problems.append(f"{lproj.name}: {key} 为空")
            if len(SPEC.findall(values[key])) != len(SPEC.findall(base_values[key])):
                problems.append(f"{lproj.name}: {key} 占位符数量不符 -> {values[key]}")

        info = lproj / "InfoPlist.strings"
        if not info.exists():
            problems.append(f"{lproj.name}: 缺少 InfoPlist.strings")
        else:
            info_keys, info_values, info_dups = parse(info)
            if info_dups:
                problems.append(f"{lproj.name}: InfoPlist 含重复键 {sorted(set(info_dups))}")
            illegal = sorted(set(info_keys) - ALLOWED_INFO_KEYS)
            if illegal:
                problems.append(f"{lproj.name}: InfoPlist 含非法键 {illegal}")
            for need in sorted(REQUIRED_INFO_KEYS):
                if need not in info_keys:
                    problems.append(f"{lproj.name}: InfoPlist 缺 {need}")
            for key in info_keys:
                if not info_values.get(key, "").strip():
                    problems.append(f"{lproj.name}: InfoPlist {key} 为空")
        print(f"{lproj.name:14s} keys={len(keys)}")

    declared = ""
    if PLIST.exists():
        text = PLIST.read_text(encoding="utf-8")
        block = re.search(r"<key>CFBundleLocalizations</key>\s*<array>(.*?)</array>", text, re.S)
        if block:
            declared = block.group(1)
    for lproj in packs:
        name = lproj.name[: -len(".lproj")]
        if declared and f"<string>{name}</string>" not in declared:
            problems.append(f"Info.plist 的 CFBundleLocalizations 未声明 {name}")

    print()
    if problems:
        for item in problems:
            print(f"FAIL {item}")
        return 1
    print(f"全部语言包一致：{len(packs)} 个语言包，各 {len(base_set)} 键")
    return 0


if __name__ == "__main__":
    sys.exit(main())