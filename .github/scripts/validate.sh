#!/usr/bin/env bash
# FileHear / 离线听文档 — 构建前静态校验
#
# 在 GitHub Actions 的 macOS runner 上执行：bash .github/scripts/validate.sh
# 也可在本地 macOS 上直接跑。任何一项失败即退出码 1，从而阻止后续打包。
#
# 校验目标：
#   1. 工程必需文件齐全（含图标、双语字符串、法律文本、示例文档、CI 自身）
#   2. Info.plist 结构正确且满足上架要求（UILaunchScreen / 后台音频 / 文档类型 / 无 ATS 例外）
#   3. PrivacyInfo.xcprivacy 合规（不追踪、不收集数据）
#   4. project.yml 的标识与版本设置正确（com.filehear）
#   5. 本地化键集合三向一致（源码 / en / zh-Hans）
#   6. 源码中不存在任何网络 API（离线红线）
#   7. App 图标是 1024×1024、无 alpha 通道的 PNG
#   8. git 索引里没有 docs/ 与任何证书私钥

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

PLIST="FileHear/Info.plist"
PRIVACY="FileHear/PrivacyInfo.xcprivacy"
PBX_ICON="FileHear/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png"

FAILS=0
WARNS=0

section() { printf '\n== %s ==\n' "$1"; }
ok()      { printf '  \033[32mOK\033[0m   %s\n' "$1"; }
bad()     { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAILS=$((FAILS + 1)); }
warn()    { printf '  \033[33mWARN\033[0m %s\n' "$1"; WARNS=$((WARNS + 1)); }

require_file() {
  if [ -f "$1" ]; then ok "存在 $1"; else bad "缺少 $1"; fi
}

plist_get() {
  /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true
}

expect_plist() {
  local key="$1" want="$2" got
  got="$(plist_get "$key")"
  if [ "$got" = "$want" ]; then
    ok "$key = $want"
  else
    bad "$key 期望 [$want]，实际 [${got:-<缺失>}]"
  fi
}

# ---------------------------------------------------------------- 1. 文件
section "1/8 工程文件完整性"

for f in \
  "project.yml" \
  ".gitignore" \
  "FileHear/Info.plist" \
  "FileHear/PrivacyInfo.xcprivacy" \
  "FileHear/FileHearApp.swift" \
  "FileHear/App/Localization.swift" \
  "FileHear/App/AppSettings.swift" \
  "FileHear/App/AppTheme.swift" \
  "FileHear/Models/Models.swift" \
  "FileHear/Models/ParseTypes.swift" \
  "FileHear/Services/PlaybackController.swift" \
  "FileHear/Services/LibraryStore.swift" \
  "FileHear/Services/OfflineAudit.swift" \
  "FileHear/Services/AudioSessionManager.swift" \
  "FileHear/Services/SpeechEstimator.swift" \
  "FileHear/Services/VoiceCatalog.swift" \
  "FileHear/Services/PronunciationLexicon.swift" \
  "FileHear/Services/AppLock.swift" \
  "FileHear/Services/Parsing/DocumentParser.swift" \
  "FileHear/Services/Parsing/TextPipeline.swift" \
  "FileHear/Services/Parsing/TextDecoding.swift" \
  "FileHear/Services/Parsing/ZipArchive.swift" \
  "FileHear/Services/Parsing/HTMLTextExtractor.swift" \
  "FileHear/Services/Parsing/Reflow.swift" \
  "FileHear/Services/Parsing/SentenceSplitter.swift" \
  "FileHear/Views/RootView.swift" \
  "FileHear/Views/LibraryView.swift" \
  "FileHear/Views/ReaderView.swift" \
  "FileHear/Views/PlayerBar.swift" \
  "FileHear/Views/PlayerSheet.swift" \
  "FileHear/Views/VoicePickerView.swift" \
  "FileHear/Views/SeekBar.swift" \
  "FileHear/Views/ScanToDocument.swift" \
  "FileHear/Views/PronunciationSettingsView.swift" \
  "FileHear/Views/ChapterTextView.swift" \
  "FileHear/Views/SettingsView.swift" \
  "FileHear/Views/StorageView.swift" \
  "FileHear/Views/OfflineCheckView.swift" \
  "FileHear/Views/LegalView.swift" \
  "FileHear/Views/OnboardingView.swift" \
  "FileHear/Resources/Assets.xcassets/Contents.json" \
  "FileHear/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json" \
  "FileHear/Resources/Assets.xcassets/AccentColor.colorset/Contents.json" \
  "FileHear/Resources/en.lproj/Localizable.strings" \
  "FileHear/Resources/en.lproj/InfoPlist.strings" \
  "FileHear/Resources/zh-Hans.lproj/Localizable.strings" \
  "FileHear/Resources/zh-Hans.lproj/InfoPlist.strings" \
  "FileHear/Resources/Legal/legal_privacy_en.txt" \
  "FileHear/Resources/Legal/legal_privacy_zh.txt" \
  "FileHear/Resources/Legal/legal_terms_en.txt" \
  "FileHear/Resources/Legal/legal_terms_zh.txt" \
  "FileHear/Resources/Samples/sample_en.txt" \
  "FileHear/Resources/Samples/sample_zh.txt" \
  "FileHear/Resources/Samples/sample_ja.txt" \
  "FileHear/Resources/Samples/sample_ko.txt" \
  "FileHear/Resources/Samples/sample_hi.txt" \
  "FileHear/Resources/Samples/sample_es.txt" \
  "FileHear/Resources/Samples/sample_fr.txt" \
  "FileHear/Resources/Samples/sample_bn.txt" \
  "FileHear/Resources/Samples/sample_pt.txt" \
  "FileHear/Resources/Samples/sample_id.txt" \
  ".github/workflows/ios-testflight.yml" \
  "Scripts/check_localization.py" \
  "Scripts/check_packs.py"
do
  require_file "$f"
done

if [ ! -f "$PBX_ICON" ]; then
  bad "缺少 App 图标 $PBX_ICON"
fi

# ---------------------------------------------------------------- 2. Info.plist
section "2/8 Info.plist"

if plutil -lint "$PLIST" >/dev/null 2>&1; then
  ok "plist 语法合法"
else
  bad "plist 语法非法（plutil -lint 失败）"
fi

expect_plist "CFBundleDisplayName" "FileHear"
expect_plist "CFBundleIconName" "AppIcon"
expect_plist "CFBundleDevelopmentRegion" "en"
expect_plist "CFBundleIdentifier" "\$(PRODUCT_BUNDLE_IDENTIFIER)"
expect_plist "CFBundleShortVersionString" "\$(MARKETING_VERSION)"
expect_plist "CFBundleVersion" "\$(CURRENT_PROJECT_VERSION)"
expect_plist "ITSAppUsesNonExemptEncryption" "false"
expect_plist "LSSupportsOpeningDocumentsInPlace" "true"
expect_plist "UIFileSharingEnabled" "true"
expect_plist "LSRequiresIPhoneOS" "true"
expect_plist "UIApplicationSceneManifest:UIApplicationSupportsMultipleScenes" "false"

# 启动页：必须有 UILaunchScreen，且不能残留 UILaunchStoryboardName（TestFlight 90476）
if /usr/libexec/PlistBuddy -c "Print :UILaunchScreen" "$PLIST" >/dev/null 2>&1; then
  ok "存在 UILaunchScreen"
else
  bad "缺少 UILaunchScreen"
fi
if /usr/libexec/PlistBuddy -c "Print :UILaunchStoryboardName" "$PLIST" >/dev/null 2>&1; then
  bad "仍存在 UILaunchStoryboardName（会触发 TestFlight 90476）"
else
  ok "无 UILaunchStoryboardName"
fi

# 后台模式只能有 audio 一项
if /usr/libexec/PlistBuddy -c "Print :UIBackgroundModes:0" "$PLIST" 2>/dev/null | grep -qx "audio"; then
  ok "UIBackgroundModes[0] = audio"
else
  bad "UIBackgroundModes 缺少 audio"
fi
if /usr/libexec/PlistBuddy -c "Print :UIBackgroundModes:1" "$PLIST" >/dev/null 2>&1; then
  bad "UIBackgroundModes 含多余项（本 App 只允许 audio）"
else
  ok "UIBackgroundModes 仅 audio 一项"
fi

# 不允许 ATS 例外
if /usr/libexec/PlistBuddy -c "Print :NSAppTransportSecurity" "$PLIST" >/dev/null 2>&1; then
  bad "存在 NSAppTransportSecurity（离线 App 不应声明任何 ATS 例外）"
else
  ok "无 ATS 例外声明"
fi

# 界面语言包：10 个语种必须整包存在（en/zh-Hans + ja/ko/hi/es/fr/bn/pt/id）。
# 缺一个该语种就不会出现在设置里（AppLanguage.availableCases 只列整包语言）。
LOCALIZATIONS="$(plist_get "CFBundleLocalizations" | sed 's/^[[:space:]]*//')"
for lang_code in en zh-Hans ja ko hi es fr bn pt id; do
  if printf '%s\n' "$LOCALIZATIONS" | grep -qx "$lang_code"; then
    ok "CFBundleLocalizations 含 $lang_code"
  else
    bad "CFBundleLocalizations 缺少 $lang_code"
  fi
done
# 反向检查：磁盘上每个 *.lproj 都要在 Info.plist 里声明，避免打了包却"没注册"
for dir in FileHear/Resources/*.lproj; do
  [ -d "$dir" ] || continue
  lname="$(basename "$dir" .lproj)"
  if printf '%s\n' "$LOCALIZATIONS" | grep -qx "$lname"; then
    :
  else
    bad "语言目录 $lname.lproj 未在 CFBundleLocalizations 中声明"
  fi
done

# 支持的导入类型：PDF / EPUB / DOCX / 纯文本
DOC_TYPES="$(plist_get CFBundleDocumentTypes)"
for uti in com.adobe.pdf org.idpf.epub-container org.openxmlformats.wordprocessingml.document public.plain-text; do
  if printf '%s' "$DOC_TYPES" | grep -q "$uti"; then
    ok "声明文档类型 $uti"
  else
    bad "CFBundleDocumentTypes 缺少 $uti"
  fi
done

# ---------------------------------------------------------------- 3. 隐私清单
section "3/8 PrivacyInfo.xcprivacy"

if plutil -lint "$PRIVACY" >/dev/null 2>&1; then
  ok "plist 语法合法"
else
  bad "plist 语法非法（plutil -lint 失败）"
fi

TRACKING="$(/usr/libexec/PlistBuddy -c "Print :NSPrivacyTracking" "$PRIVACY" 2>/dev/null || true)"
if [ "$TRACKING" = "false" ]; then
  ok "NSPrivacyTracking = false"
else
  bad "NSPrivacyTracking 必须为 false，实际 [${TRACKING:-<缺失>}]"
fi

# 收集的数据类型必须为空数组。这里用 python 解析（PlistBuddy 对空数组的输出
# 会带换行与结尾花括号，直接比较字符串不可靠）。
if command -v python3 >/dev/null 2>&1; then
  PRIVACY_SUMMARY="$(python3 - "$PRIVACY" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as fh:
    data = plistlib.load(fh)
collected = data.get('NSPrivacyCollectedDataTypes', None)
tracking = data.get('NSPrivacyTracking', None)
tracking_domains = data.get('NSPrivacyTrackingDomains', None)
api_types = data.get('NSPrivacyAccessedAPITypes', None)
print('collected=%s' % (0 if collected is None else len(collected)))
print('tracking_domains=%s' % (0 if tracking_domains is None else len(tracking_domains)))
print('api_types=%s' % (0 if api_types is None else len(api_types)))
PY
)"
  echo "$PRIVACY_SUMMARY" | sed 's/^/       /'
  if echo "$PRIVACY_SUMMARY" | grep -qx 'collected=0'; then
    ok "NSPrivacyCollectedDataTypes 为空（不收集任何数据）"
  else
    bad "NSPrivacyCollectedDataTypes 必须为空数组"
  fi
  if echo "$PRIVACY_SUMMARY" | grep -qx 'tracking_domains=0'; then
    ok "NSPrivacyTrackingDomains 为空"
  else
    bad "NSPrivacyTrackingDomains 必须为空"
  fi
  if echo "$PRIVACY_SUMMARY" | grep -qE 'api_types=[1-9]'; then
    ok "声明了 Required Reason API 使用原因"
  else
    bad "缺少 NSPrivacyAccessedAPITypes（UserDefaults / 文件时间 / 磁盘空间需要声明）"
  fi
else
  warn "未找到 python3，跳过隐私清单内容检查"
fi

# ---------------------------------------------------------------- 4. project.yml
section "4/8 project.yml"

if grep -q "PRODUCT_BUNDLE_IDENTIFIER: com.filehear" project.yml; then
  ok "Bundle ID = com.filehear"
else
  bad "project.yml 中 PRODUCT_BUNDLE_IDENTIFIER 不是 com.filehear"
fi
if grep -q "PRODUCT_NAME: FileHear" project.yml; then
  ok "PRODUCT_NAME = FileHear"
else
  bad "project.yml 中 PRODUCT_NAME 不是 FileHear"
fi
if grep -q 'SWIFT_VERSION: "5.0"' project.yml; then
  ok "SWIFT_VERSION = 5.0（避免 Swift 6 严格并发误伤）"
else
  bad "project.yml 中 SWIFT_VERSION 不是 5.0"
fi
if grep -q 'iOS: "18.0"' project.yml; then
  ok "部署目标 iOS 18.0"
else
  bad "project.yml 部署目标不是 iOS 18.0"
fi
# 关键：target 必须把整个 FileHear 目录放进 sources，否则资源不进 bundle
if grep -qE '^[[:space:]]+- path: FileHear[[:space:]]*$' project.yml; then
  ok "sources 包含整个 FileHear 目录"
else
  bad "project.yml 的 sources 必须包含 - path: FileHear（否则 Assets/本地化不进 bundle）"
fi
if grep -qE '^[[:space:]]+resources:' project.yml; then
  warn "project.yml target 里出现了 resources: 字段（XcodeGen 会忽略，资源请全部走 sources）"
fi

# ---------------------------------------------------------------- 5. 本地化
section "5/8 本地化一致性"

for lproj in FileHear/Resources/*.lproj; do
  [ -d "$lproj" ] || continue
  for f in "$lproj/Localizable.strings" "$lproj/InfoPlist.strings"; do
    if [ ! -f "$f" ]; then
      bad "缺少 $f"
      continue
    fi
    if plutil -lint "$f" >/dev/null 2>&1; then
      ok "strings 语法合法：$f"
    else
      bad "strings 语法非法：$f"
    fi
  done
done

if command -v python3 >/dev/null 2>&1; then
  if python3 Scripts/check_localization.py "$ROOT"; then
    ok "en/zh 键集合与占位符检查通过"
  else
    bad "本地化键集合不一致（详见上方输出）"
  fi
  # check_localization.py 只管 en/zh 与源码引用；这里再横向比对全部语言包
  if python3 Scripts/check_packs.py "$ROOT"; then
    ok "全部语言包键集合与占位符一致"
  else
    bad "存在语言包缺键／多键／占位符不一致（详见上方输出）"
  fi
else
  warn "未找到 python3，跳过键集合检查"
fi

# ---------------------------------------------------------------- 6. 离线红线
section "6/8 离线红线（源码不得出现网络 API）"

NET_PATTERN='URLSession|WKWebView|WKWebSiteDataStore|Alamofire|NWConnection|CFNetwork|URLRequest|NSURLConnection|UIWebView|import[[:space:]]+Network|URLConnection|Socket|Starscream'
NET_HITS="$(grep -rnE --include='*.swift' "$NET_PATTERN" FileHear 2>/dev/null | grep -vE ':[0-9]+:[[:space:]]*//' || true)"
if [ -z "$NET_HITS" ]; then
  ok "源码中无任何网络 API"
else
  bad "源码中出现网络 API："
  printf '%s\n' "$NET_HITS" | sed 's/^/       /'
fi

HTTP_HITS="$(grep -rnE --include='*.swift' 'https?://' FileHear 2>/dev/null | grep -vE ':[0-9]+:[[:space:]]*//' || true)"
if [ -z "$HTTP_HITS" ]; then
  ok "源码中无硬编码 URL"
else
  bad "源码中出现硬编码 URL（离线 App 不应有）："
  printf '%s\n' "$HTTP_HITS" | sed 's/^/       /'
fi

if grep -q "import WebKit" -r --include='*.swift' FileHear; then
  bad "引用了 WebKit"
else
  ok "未引用 WebKit"
fi

# ---------------------------------------------------------------- 7. 图标
section "7/8 App 图标"

if [ -f "$PBX_ICON" ]; then
  # 用 macOS 自带的 sips 读尺寸与 alpha，避免依赖 Python 结构体解析。
  if command -v sips >/dev/null 2>&1; then
    ICON_W="$(sips -g pixelWidth "$PBX_ICON" 2>/dev/null | awk '/pixelWidth/ {print $2}')"
    ICON_H="$(sips -g pixelHeight "$PBX_ICON" 2>/dev/null | awk '/pixelHeight/ {print $2}')"
    ICON_A="$(sips -g hasAlpha "$PBX_ICON" 2>/dev/null | awk '/hasAlpha/ {print $2}')"
    if [ "$ICON_W" = "1024" ] && [ "$ICON_H" = "1024" ] && [ "$ICON_A" = "no" ]; then
      ok "图标 1024×1024，无 alpha 通道"
    else
      bad "图标规格不符：${ICON_W:-?}×${ICON_H:-?}，hasAlpha=${ICON_A:-?}（需 1024×1024 且无透明通道）"
    fi
  else
    warn "未找到 sips，跳过图标尺寸检查"
  fi

  ICON_BYTES="$(wc -c < "$PBX_ICON" | tr -d ' ')"
  if [ "${ICON_BYTES:-0}" -gt 30000 ]; then
    ok "图标体积 ${ICON_BYTES} 字节（不是纯色空图）"
  else
    bad "图标体积仅 ${ICON_BYTES:-0} 字节，疑似空白图"
  fi
fi

if grep -q '"filename" : "icon-1024.png"' \
  "FileHear/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json"; then
  ok "AppIcon Contents.json 引用了 icon-1024.png"
else
  bad "AppIcon Contents.json 未引用 icon-1024.png"
fi

# ---------------------------------------------------------------- 8. git 索引
section "8/8 git 索引（docs/ 与私钥不得入库）"

if git rev-parse --git-dir >/dev/null 2>&1; then
  if git ls-files | grep -qE '^docs/'; then
    bad "git 索引中包含 docs/（产品需求文档不得上传）"
  else
    ok "git 索引中无 docs/"
  fi

  if git ls-files | grep -qiE '\.(p8|p12|mobileprovision|cer|key)$'; then
    bad "git 索引中包含证书/私钥文件"
  else
    ok "git 索引中无证书私钥"
  fi

  # 探针动态拼接：脚本自身不能出现完整 PEM 头，否则 git grep 会命中本文件而永远误报。
  PEM_NEEDLE=$(printf -- '-----BEGIN %s KEY-----' PRIVATE)
  KEYHITS=$(git grep -l -F -e "$PEM_NEEDLE" -- . 2>/dev/null || true)
  if [ -n "$KEYHITS" ]; then
    bad "git 索引中存在包含私钥内容的文件：$(printf '%s' "$KEYHITS" | tr '\n' ' ')"
  else
    ok "git 索引中无私钥内容"
  fi

  if git ls-files | grep -qE '^(README\.md|docs/)'; then
    bad "git 索引中包含不该上传的本地文档（README.md / docs/）"
  else
    ok "git 索引中无 README.md 与 docs/"
  fi

  if git check-ignore -q "README.md" 2>/dev/null; then
    ok ".gitignore 已覆盖 README.md"
  else
    warn "README.md 未被 .gitignore 覆盖（容易被误提交）"
  fi

  if git check-ignore -q "docs/离线听文档-产品需求文档.md" 2>/dev/null; then
    ok ".gitignore 已覆盖 docs/ 下的文档"
  else
    warn "docs/ 下的文档未被 .gitignore 覆盖"
  fi
else
  warn "当前目录不是 git 仓库，跳过索引检查"
fi

# ---------------------------------------------------------------- 汇总
printf '\n────────────────────────────────────────\n'
if [ "$FAILS" -eq 0 ]; then
  printf '静态校验通过（警告 %d 项）。\n' "$WARNS"
  exit 0
fi
printf '静态校验失败：%d 项失败，%d 项警告。\n' "$FAILS" "$WARNS"
exit 1