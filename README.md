# FileHear · 离线听文档

把你自己拥有的文档变成可以「听」的内容：导入 PDF / EPUB / DOCX / TXT / Markdown，App 在本机把文字提取出来、切成句子，用 **iOS 端侧语音合成** 逐句朗读，并逐词高亮当前念到的位置。

- **英文名**：FileHear ｜ **中文名**：离线听文档
- **Bundle ID**：`com.filehear`
- **语言**：简体中文 / English，默认跟随系统语言
- **平台**：iPhone + iPad，iOS 18.0 起
- **销售方式**：App Store 一次性买断 **US$8.99**（无内购、无订阅、无免费档）
- **技术前提**：完全离线。App 内没有任何网络请求代码，飞行模式下行为完全一致

---

## 一、为什么是「离线」

这类工具最容易被质疑的一点是：朗读时文字会不会被上传？FileHear 的答案是代码层面就不存在这条通路。

| 维度 | 做法 |
| --- | --- |
| 语音合成 | `AVSpeechSynthesizer`（iOS 内置端侧神经网络音色），不下载模型、不调用云 TTS |
| 网络能力 | 源码中无 `URLSession` / `WKWebView` / `Network.framework` / 任何第三方网络库，CI 会静态扫描并阻断 |
| 文档存储 | 只存本 App 沙盒：`Application Support/FileHear/{library.json, docs/, files/}`，卸载即清空 |
| 隐私清单 | `PrivacyInfo.xcprivacy`：不追踪、不收集任何数据类型 |
| 加密声明 | `ITSAppUsesNonExemptEncryption=false`（无出口加密，免交 CCATS） |

设置页内置「**离线自检**」，四项全过才记录「已验证离线」：本机中英音色是否齐备 → 语音引擎能否启动 → 文档处理链路能否跑通示例 → 构建产物里是否真的没有网络代码。

## 二、功能矩阵

| 能力 | 说明 |
| --- | --- |
| 导入 | App 内多选导入（Files）、iPad 拖放、其它 App「用 FileHear 打开」、文件 App 共享；单文件上限 50 MB |
| 格式 | PDF（逐页文本层 + 页眉页脚剔除）、EPUB（container/OPF/spine 按原书分章）、DOCX（w:p / w:pStyle / 表格）、TXT / Markdown（`#` 分章） |
| 处理链路 | 编码嗅探（UTF-8 → GB18030 → UTF-16LE → Latin-1）→ HTML 提纯 → 段落重排（中文不加空格、英文补空格、断词连字符）→ 句级切分（偏移与原文逐字对齐） |
| 分章 | 按文字量（约 6000 字/章）切分，保留原书标题，续章标注「续 N」 |
| 朗读 | 逐句朗读、逐词高亮（来自 `willSpeakRangeOfSpeechString` 的真实字符区间，不是按字数估算） |
| 交互 | 点正文任意字 → 从该句开始读；上一句 / 下一句 / 语速 0.6–2.0x（改速不丢位置）；单句复读；自动接下一章 |
| 后台 | 锁屏与切 App 继续朗读，锁屏/控制中心显示标题与进度，支持耳机与 CarPlay 式远程控制（播放/暂停/上下句/±15s） |
| 定时 | 15/30/45/60 分钟，或「播完本章停止」，面板显示剩余时间 |
| 可访问性 | 正文字号三档、高对比度（纯黑底亮白字）、触感反馈、朗读时保持屏幕常亮、VoiceOver 友好的原生控件 |
| 进度 | 每篇文档记录「章 / 段 / 章内字符偏移」，重启后自动续播；书库显示章节级进度条 |
| 回书库不中断 | 返回书库后底部仍常驻迷你播放条（进度 + 上/播放/下一句），点标题直接回到阅读位置 |
| 双语 | `en.lproj` / `zh-Hans.lproj`，`CFBundleLocalizations` 声明两种语言，App 名随语言变化（FileHear / 离线听文档） |

## 三、代码地图

```
filehear/
├── project.yml                        # XcodeGen 工程定义（唯一真源，.xcodeproj 不入库）
├── FileHear/
│   ├── FileHearApp.swift              # @main；注入 4 个 EnvironmentObject；处理 onOpenURL
│   ├── Info.plist                     # 文档类型、后台音频、UILaunchScreen、无 ATS 例外
│   ├── PrivacyInfo.xcprivacy          # 隐私清单（不追踪 / 不收集 / Required Reason）
│   ├── App/
│   │   ├── Localization.swift         # AppLanguage + LanguageManager + 全局 L()
│   │   ├── AppSettings.swift          # UserDefaults 封装（fh.* 命名空间）
│   │   └── AppTheme.swift             # 主题色、高对比度调色板、通用小组件
│   ├── Models/                        # FHDocument / FHChapter / FHSegment / FHProgress / 解析中间类型
│   ├── Services/
│   │   ├── Parsing/                   # TextDecoding / ZipArchive / HTMLTextExtractor / Reflow
│   │   │                              # SentenceSplitter / DocumentParser / TextPipeline
│   │   ├── PlaybackController.swift    # 朗读引擎外壳（队列、进度、定时、远程控制）
│   │   ├── VoiceCatalog.swift          # 系统音色枚举与语种匹配
│   │   ├── AudioSessionManager.swift   # .playback + .spokenAudio + longFormAudio
│   │   ├── LibraryStore.swift          # 书库持久化、导入、进度、存储统计
│   │   ├── SpeechEstimator.swift       # 时长估算（中 5.2 字/秒，英 14 字符/秒）
│   │   └── OfflineAudit.swift          # 四项离线自检
│   ├── Views/                         # RootView / LibraryView / ReaderView / ChapterTextView
│   │                                  # PlayerBar / PlayerSheet / VoicePickerView / SettingsView
│   │                                  # StorageView / OfflineCheckView / LegalView / OnboardingView
│   └── Resources/
│       ├── Assets.xcassets/           # AppIcon（1024×1024，无 alpha）、AccentColor
│       ├── en.lproj/ zh-Hans.lproj/   # Localizable.strings（167 键，两侧严格一致）+ InfoPlist.strings
│       ├── Legal/                     # 隐私政策、用户协议（中英各一份 .txt，随包）
│       └── Samples/                   # 示例文档（中英），用于首次体验与离线自检
├── Scripts/check_localization.py      # 键集合 / 占位符 / InfoPlist 键 三向校验
└── .github/
    ├── workflows/ios-testflight.yml   # 打包 + 上传 TestFlight
    └── scripts/validate.sh            # 构建前静态校验（8 组）
```

**依赖：零。** 不引入任何第三方库（连 ZIP 解压都是自己实现的：EOCD → 中央目录 → 本地头，method 0/8，`compression_decode_buffer` + `COMPRESSION_ZLIB`）。这样 CI 不会因为拉包失败或隐私声明复杂化而中断。

## 四、本地开发

```bash
# 需要 macOS + Xcode 27+（iOS 27 SDK）+ XcodeGen
brew install xcodegen
xcodegen generate          # 生成 FileHear.xcodeproj（不入库）
open FileHear.xcodeproj

# 本地静态校验（工程文件、plist、本地化、离线红线、图标）
bash .github/scripts/validate.sh

# 只跑本地化键集合检查（任意平台，需要 python3）
python3 Scripts/check_localization.py
```

`.xcodeproj` 故意不入库：工程由 `project.yml` 生成，避免 pbxproj 合并冲突。

## 五、GitHub Actions 打包并上传 TestFlight

### 1. 四个 Secret

仓库 **Settings → Secrets and variables → Actions → New repository secret**：

| Secret | 内容 |
| --- | --- |
| `APPLE_TEAM_ID` | 开发者账号 Team ID（10 位） |
| `ASC_API_KEY_ID` | App Store Connect → Users and Access → Integrations 里 Key 的 ID |
| `ASC_API_ISSUER_ID` | 同页面上方的 Issuer ID（UUID 形式） |
| `ASC_API_PRIVATE_KEY` | `AuthKey_XXXXXXXXXX.p8` **文件全文**，包含 `-----BEGIN PRIVATE KEY-----` 与 `-----END PRIVATE KEY-----` |

> 该 Key 需要 **App Manager** 或 **Admin** 角色，否则无法创建分发证书与描述文件。

三个容易踩的点（日志里都能一眼看出）：

- **必须建在「Secrets」标签页**，不是隔壁的 **Variables** 页。建错位置时日志里 `Team ID=[] Key ID=[]` 全是空的；真设过会显示 `***`。
- 建在 **Environment secrets** 里读不到，除非在 job 上声明 `environment: <环境名>`。本工作流没用 environment，所以请建 Repository secret。
- 值不要带换行/空格：`TEAM_ID`/`KEY_ID`/`ISSUER_ID` 会被自动去掉空白后再校验（`TEAM_ID`、`KEY_ID` 必须 10 位字母数字，`ISSUER_ID` 必须 UUID），`.p8` 会做 CRLF→LF 归一，避免 Windows 换行把签名搞坏。

### 2. 运行

Actions → **iOS TestFlight Build & Upload** → Run workflow：

- `market_version`：市场版本，首次 `1.0.0`（后续必须高于已上传版本）
- `build_number`：构建号，每次上传都要**递增**（`1`、`2`、`3`…）
- `export_method`：保持 `app-store-connect`
- `upload_testflight`：勾选才会真正上传

流水线顺序：`validate.sh` → 选 Xcode 27 并校验 SDK ≥ 27 → 检查 4 个 Secret → `xcodegen generate`（并 grep 校验资源真的进了工程）→ `agvtool` 写版本号 → 写 p8 到 `~/.appstoreconnect/private_keys/` → `archive`（ad-hoc + 云签名参数）→ **校验 archive 的 SDK** → `exportArchive`（`app-store-connect`）→ 校验 IPA（Bundle ID / Apple Distribution 签名 / **SDK 版本** / Assets.car / CFBundleIconName / UILaunchScreen / 双语资源 / 中文显示名）→ 上传 IPA 为 artifact → `altool` 上传，**必须出现 `UPLOAD SUCCEEDED`** 才算成功。

编译失败时会上传 `archive.log`（含前 80 行 error 与编译器异常摘要），便于定位。

### 3. iOS 27 SDK / Apple 错误 90725

Apple 的通知原文：**自 2027 年 4 月起，上传到 App Store Connect 或提交分发的 iOS/iPadOS App 必须用 iOS 27 SDK 或更高版本构建（即 Xcode 27+）**；用旧 SDK 构建的包会收到 `90725: SDK version issue`。

本工作流用三道闸门把它挡在本地，绝不会出现「上传完才发现 SDK 不够」：

| 闸门 | 位置 | 判据 |
| --- | --- | --- |
| ① 工具链 | `选择 Xcode 并校验 iOS SDK` | 枚举 `/Applications/Xcode*.app`，逐个读该 Xcode 自带的 `iphoneos` SDK 版本，只接受主版本 ≥ `MIN_SDK_MAJOR`（job env，当前 `27`）；跳过 beta（App Store Connect 不收 beta 构建），同主版本优先正式版；一个都不满足就 `exit 1` 并打印完整清单 |
| ② 产物 | `校验 archive 产物的 SDK` | 读 `FileHear.app/Info.plist` 的 `DTPlatformVersion` / `DTSDKName`，主版本 < 27 直接失败 |
| ③ 待上传包 | `校验 IPA 的 SDK 版本（Apple 90725）` | 导出后再次读 IPA 内同一组键，不达标就在 `altool` 之前失败 |

配套细节：

- 选中的 Xcode 通过 `DEVELOPER_DIR` 写入 `$GITHUB_ENV`，后续 `xcodegen` / `xcodebuild` / `agvtool` / `altool` 全部走这条工具链；因此 **runner 不允许免密 sudo 也不影响**（`xcode-select -s` 失败只降级为 warning）。
- `deploymentTarget` 仍是 iOS 18.0 —— 那是最低可运行系统版本，与「用哪个 SDK 构建」是两件事，不需要为了 SDK 27 抬高。
- iOS 26 SDK 起要求 App 采用 UIScene 生命周期，`Info.plist` 已声明 `UIApplicationSceneManifest`，满足。
- 若 runner（`runs-on: xcode-27`）上的 Xcode 还停在 26.x，第 ① 步会失败并在日志里打出每个 Xcode 的 SDK 版本；把该机器 Xcode 升级到 27+ 正式版即可，工作流代码不用改。
- 未来 Apple 再把门槛提到 28，只改 `ios-testflight.yml` 里 job env 的 `MIN_SDK_MAJOR: 27` 一处。

本地复核某个已构建包用了哪个 SDK：

```bash
/usr/libexec/PlistBuddy -c "Print :DTPlatformVersion" Payload/FileHear.app/Info.plist
/usr/libexec/PlistBuddy -c "Print :DTSDKName"           Payload/FileHear.app/Info.plist   # 形如 iphoneos27.0
```

### 4. 作业一起来就失败（页面只显示 This job failed）

这种情况**不是编译错误**——报错里没有任何步骤日志，说明作业连「Set up job」都没过。按顺序看：

1. **看顶部红框 / Annotations 的原文**。如果是 `No runner matching the specified labels: xcode-27`，就是构建机标签问题（最常见）：`xcode-27` 这个 self-hosted runner 没注册在**本仓库**上，或者注册了但只挂在另一个仓库（例如 chirography）上。修法二选一：
   - 本仓库 Settings → Actions → Runners → New self-hosted runner，在 Mac 上注册并给它打 `xcode-27` 标签；
   - 或者重跑 Run workflow 时把 **`runner_label`** 填成本仓库实际存在的标签（默认值仍为 `xcode-27`，不改代码）。
2. **看 `preflight` 作业**（跑在 GitHub 托管机上）：它只查 4 个 Secret、关键文件、目标标签。它**绿**而 `build` 在 Set up job 就红 → 确定是 runner 标签；它**红** → 按它打出的 `::error::` 修 Secret / 文件（它失败不会阻断 `build`）。
3. 若标签匹配但作业仍立刻失败，检查该 runner 是否 **offline**（机器休眠、Actions 服务未启动：在 Mac 上 `./run.sh` 是否在跑）以及仓库 Actions 是否被限制。

`runs-on` 的判定只有「标签完全匹配」一条，多标签是与关系，写 `[self-hosted, xcode-27]` 会更严格而不是更宽松。

### 5. 首次实跑踩到的两处（已修）

| 现象 | 真实原因 | 处理 |
|---|---|---|
| `preflight` 报 4 个 `缺少 Secret`，日志里 `Team ID=[] Key ID=[]` | 4 个 Secret 没建，或建在了 Variables / Environment secrets | 见「五·1」；`build` 的环境自检已提到第 2 步，缺 Secret 在 10 秒内失败，不再先跑完 `validate.sh` 和 XcodeGen |
| `validate.sh` 第 8 组 `FAIL git 索引中存在包含私钥内容的文件` | 自匹配：脚本里那行 `git grep "BEGIN PRIVATE KEY"` 和 workflow 里的同名校验，让它们**自己**命中了自己 | 探针改成运行时拼接 `printf -- '-----BEGIN %s KEY-----' PRIVATE`，源码里不再出现完整 PEM 头，只对真正的 PEM 块命中 |

## 六、上架与定价

1. **App Store Connect 新建 App**：Bundle ID 选 `com.filehear`，名称 `FileHear`，主语言 English (U.S.)，副语言 Simplified Chinese。
2. **定价**：App Store Connect → Pricing and Availability → 价格档位选择对应 **US$8.99** 的档（中国区由 Apple 自动换算为 ¥58 一档，可手动调整）。买断制：**不创建任何内购商品**。
3. **元数据建议**（可直接用）：
   - 英文副标题：`Read any document aloud, offline`
   - 中文副标题：`导入文档，端侧朗读，飞行模式也能听`
   - 英文关键词：`text to speech, read aloud, pdf reader, epub, offline, tts, listen, document, voice`
   - 中文关键词：`朗读,听书,文字转语音,PDF朗读,离线,EPUB,Word,听文档,语音合成`
   - 分类：Productivity（主）/ Books（次）
4. **隐私问卷**：全部选「不收集」，与 `PrivacyInfo.xcprivacy` 一致；加密问题选「不适用」（`ITSAppUsesNonExemptEncryption=false`）。
5. **审核备注**：可写明「All speech synthesis uses the on-device AVSpeechSynthesizer; the app contains no networking code and imports only user-selected files.」并可提示审核员点「试听示例文档」即可体验完整流程，无需自备文件。

## 七、与产品需求文档的两处偏离

`docs/` 下的 PRD 与这份 `README.md` 都是内部文档，**不随仓库上传**（`.gitignore` 已排除，CI 也会校验 `git ls-files` 不含 `docs/` 与 `README.md`）。其中两处设计在「一次构建、$8.99 买断、纯离线」的约束下做了替换：

1. **TTS 引擎：Kokoro-82M + sherpa-onnx → AVSpeechSynthesizer**
   PRD 方案需首次下载 300–400 MB 模型并集成 ONNX Runtime + 中文 G2P，既有体积与审核风险，也与「不联网」冲突。现方案用 iOS 内置端侧音色：零下载、零网络、系统级音质与多语种、支持真实音素区间（`willSpeakRangeOfSpeechString`）实现逐词高亮。`PlaybackController` 被设计成可替换引擎的外壳——只在 `pump()` 里换合成实现，UI、进度、定时、远程控制都不用动。

2. **导入入口：不做 Share Extension**
   分享扩展需要 App Group + 第二个 Bundle ID 的签名配置，在云签名流水线里失败面较大。现改为：App 内 `fileImporter` 多选 + iPad `dropDestination` 拖放 + `onOpenURL`（「用 FileHear 打开」）+ `CFBundleDocumentTypes` / `LSSupportsOpeningDocumentsInPlace` / `UIFileSharingEnabled`（文件 App 集成）。用户侧仍是三条路径可用，且都能直接验证。

## 八、构建前核实结论（2026-12-23）

本地是 Windows，没有 Xcode/Swift，因此无法本地编译。所有结论来自静态分析与对**已跑通**的 `chirography` 工程逐项对照：

| 检查项 | 方法 | 结果 |
| --- | --- | --- |
| 成员访问 | 抽取 `player.` / `library.` / `settings.` / `audit.` 全部访问点（212 处）与 4 个类声明比对 | 全部命中，无缺失成员或拼写错误 |
| 构造参数 | 抽取自定义类型的 memberwise init 标签与全部调用点比对 | 一致（`FHDocument` 11 参、`FHDocumentSummary` 12 参、`FHChapter`/`FHSegment` 7 参） |
| import 完备性 | 按框架符号表逐文件比对 | 补 2 处缺失的 `import Combine` |
| 格式化占位符 | `check_localization.py` 新增：解析 `L("k", a, b)` 实参个数 vs 文案 `%@/%d` 个数 | 33 处带参调用全部匹配 |
| 括号/引号平衡 | 剥离字符串与注释后逐字符配对 | 31 个文件 0 处不匹配 |
| Info.plist / PrivacyInfo | `plistlib` 解析 + 24 个键逐项断言 | 通过 |
| .strings 格式 | 逐行匹配 `"k" = "v";`（等价 `plutil -lint`） | 4 个文件通过 |
| 离线红线 | 复刻 `validate.sh` 的三条 grep（网络 API / 硬编码 URL / WebKit） | 0 命中 |
| 图标 | 解析 PNG 头 | 1024×1024、8bit、colortype 2（无 alpha）、1.21 MB |
| 文件清单 | 解析 `validate.sh` 的 50 项必需文件并逐一查盘 | 50/50 存在 |
| 行尾 | 全部文本文件字节扫描 | 0 个 CRLF（配合 `.gitattributes` 的 `eol=lf` 双保险） |
| 工程结构 | 与 `chirography` 对照 | 同为 `sources: - path: <目录>` + `INFOPLIST_FILE` + 多 lproj；scheme 由 XcodeGen 自动生成（该项目同样未写 `schemes:` 却能 `xcodebuild -scheme`） |
| SDK 门槛（90725） | 解析 workflow 的三道 SDK 闸门 + 逐个 `run:` 块做 `if/fi`、`for/done`、`case/esac` 配平 | 19 个 step 全部配平，`MIN_SDK_MAJOR=27` 生效，archive 与 IPA 各复核一次 |

本轮修掉的真实缺陷：

1. `Localization.swift`、`OfflineAudit.swift` 用了 `@Published` 却只 `import Foundation` → 补 `import Combine`（否则编译必错）。
2. 书库页没有播放控制：从阅读页返回书库后音频继续播，却无处暂停 → 新增 `NowPlayingMiniBar`。
3. 播放条触控目标 52pt → 56pt，符合 PRD F7 的「≥56×56」。
4. 离线自检的合成探针：`AVSpeechSynthesizer.delegate` 是 weak，局部变量可能被提前释放 → 改由 `OfflineAudit` 强持有合成器与 delegate，避免误报「合成失败」。
5. 删除正在朗读的文档时先 `player.stop()`，避免朗读一篇已删除的内容。
6. `validate.sh` 四处硬化：`CFBundleLocalizations` 前导 Tab 导致 `grep -qx` 误判（先 `sed` 去空白）；图标检查改用 macOS 自带 `sips`；私钥扫描 `xargs grep` → `git grep`（空输入不会挂起）；必需文件清单从 37 项补到 50 项（覆盖全部 Swift 源，README 不再计入）。

## 九、已知边界

- **扫描版 PDF 不能读**：没有文字层就没有可朗读的文本。导入时会明确提示「N/M 页没有文字层」，不会静默失败；OCR 属于后续版本。
- **音色取决于系统**：音色列表来自 `AVSpeechSynthesisVoice.speechVoices()`，用户可在「设置 → 辅助功能 → 朗读内容」下载更多高清音色，App 会自动优先选 premium/enhanced。
- **复杂版式会简化**：多栏排版、表格、脚注按线性顺序读出，不保证与视觉顺序完全一致。
- **DRM 保护文件不支持**：带 FairPlay 的 EPUB、加密 PDF 会在导入时报错。

## 十、License

私有项目，未授权不可分发。示例文档与法律文本均为本项目原创内容。

---

联系：support@filehear.com