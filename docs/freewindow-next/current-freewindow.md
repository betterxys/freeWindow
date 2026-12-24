# FreeWindow 本地项目现状只读摸底（S1-1）

- **摸底时间**：2026-12-24 17:52 Asia/Shanghai（CST）
- **实机位置**：公司 Mac `TencentDaneel`（`6cbf1aa5-bf83-4d40-a0df-dcd789681ba3`）→ `/Users/danneel/src/freeWindow`（远端 `https://github.com/betterxys/freeWindow.git`）
- **运行与安装态**：`/Applications/FreeWindow.app` 已安装，当前**未运行**（`pgrep FreeWindow` 为空）。
- **Git 现状（Step 2 开发前须注意）**：
  - 当前分支：`cursor/capture-quality-improvements`（最新提交 `b0fcc14`，2026-08-12）。
  - 工作区**非干净**：存在 36 个已修改文件与 10+ 未跟踪目录/文件（含本地上下文采集实验、Codex 会话导入脚本及仓库根目录下的无关 `finance-private/` 目录）；Step 2 严禁直接在脏工作区覆盖，需基于干净分支/独立目录推进。

---

## 一、技术栈与工程架构

- **纯原生 macOS App**：Swift 5.9（`FreeWindow/Package.swift`），最低 macOS 13，基于 **AppKit + SwiftUI + Carbon 全局快捷键 + Accessibility API**，零 Electron / Hammerspoon 外部运行时依赖。
- **模块化分层清晰**：
  - `FreeWindowCore`（纯逻辑库，无 AppKit 依赖）：可由独立 `FreeWindowTestRunner`（无 XCTest 依赖）直接跑单测。
  - `FreeWindow`（App 可执行目标）：包含 `App/`、`Features/`、`Services/`、`UI/`，配套 `Scripts/build-dmg.sh`、`install.sh`、`setup-signing.sh` 及 E2E 脚本（`e2e-pomodoro-*.swift`、`e2e-window-cross-screen.swift`）。

---

## 二、现有核心能力盘点（重点区分「已有」与「膨胀项」）

### 1. 现有窗口能力（`WindowManagerCoordinator.swift` + `Actions.swift` + `Geometry.swift` + `LayoutSnapshot.swift`）
- **交互方式**：全局 Carbon 快捷键（`Hyper` = `⌃⌥⌘`，`Hyper Shift` = `⌃⌥⌘⇧`）+ 浮层快捷键速查表（`Hyper + /`）+ 菜单栏单图标入口（`FreeWindowStatusItemController`）+ Toast 轻提示。
- **实际能力**：针对当前聚焦窗口的**位置排布、尺寸微调、跨屏移动与布局存取**：
  - 半屏（`Hyper + H/L/K/J`）、四象限（`U/I/N/M`）、最大化（`Return`）、居中（`C`）、三等分/三分之二（`Hyper Shift + H/J/L/U/O`）、3×3 网格（`Hyper Shift + 1…9`）、微调/伸缩（方向键 / `[` `]`）；
  - 跨显示器移动：发送到指定屏（`Hyper + 1/2/3`）、切到下一/上一屏（`Hyper + . / ,`），按物理位置从左到右排序；
  - 默认布局保存与恢复（`Hyper + S / R`，落盘 `~/.freewindow/layouts/default.json`）。
- **关键边界（提请产品/红队确认）**：
  - 现有代码做的是**窗口排布、跨屏移动与布局恢复**，**并不包含** Alt-Tab / 窗口焦点切换器（Window Switcher）UI。

### 2. 现有番茄钟能力（`Pomodoro.swift` + `PomodoroController.swift` + `BreakReminderService.swift` + `BusyDetect.swift`）
- **交互方式**：
  - 快捷键：`⌃⇧S`（开始/暂停/继续）、`Hyper Shift + .`（跳过当前阶段）、`Hyper Shift + X`（取消）、`Hyper Shift + /`（查看状态）；
  - 菜单栏右侧常驻实时倒计时（`PomodoroMenuBarState`）；
  - 工作结束时冻结计时并弹出休息决策提示：**Start break（开始休息）/ Snooze（延后）/ Skip once（跳过一次）**。
- **已有策略能力**：默认 25 分钟工作 / 5 分钟短休 / 每 4 轮 15 分钟长休；支持 `BreakDiscipline`（`gentle` / `firm` / `strict`）、可选息屏/锁屏（`ScreenLockService`）及会议/忙碌检测避让（`BusySignalCollector`）。

### 3. 现网仓库已严重膨胀的非核心模块（50+ 文件）
当前 `FreeWindow` 除窗口管理与番茄钟外，已堆叠大量重型功能：
- 本地 Ollama VLM 屏幕感知（`ScreenAwarenessService.swift` 54 KB、`ScreenAwareness.swift` 55 KB）
- 本地大模型对话教练（`AssistantService` / `AssistantPanel` / `OllamaChatClient` / `LiteLLMChatClient`）
- 剪贴板历史（`ClipboardManager`）、截图贴图（`ScreenshotPinManager`）
- 日计划/小时摘要/上下文采集/Codex 会话导入（`DayPlanPanel`、`DigestScheduler`、`LocalContextCaptureService`、`CodexSessionIngestService`、`CalendarStore`、`MemoryPressureGate`）及内置捆绑 `Ice.app`。
- **直接副作用**：权限面扩大到 Accessibility + Screen Recording + EventKit，菜单栏被 ScreenAwareness 与 Pomodoro 共用，启动还绑定了 `~/.freewindow` 本地采集锁（`LocalCollectorInstanceLease`）。

---

## 三、供 S1-2 / S1-3 重点讨论的 3 个关键问题

1. **产品定位**：本次是要基于 `FreeWindowCore` **做减法/轻量化提纯**（剥离 AI 教练、屏幕感知、剪贴板、摘要采集等重模块，只保留纯粹的「窗口能力 + 番茄钟」，仅需 Accessibility 权限），还是在现网大套件上增量叠加？
2. **「窗口切换」语义对齐**：是指复用 FreeWindow 现有的**窗口排布 + 跨屏移动 + 布局恢复**，还是额外需要**多窗口/工作区焦点切换**？
3. **两者协同而非硬拼**：窗口能力与番茄钟除了共享菜单栏和轻量常驻外，是否有自然的协同点（例如工作态/休息态布局联动，或极简克制不互相打扰），还是应该避免过度联动？

---

## 四、对照用户 11 条预期（`docs/user-expectations.md`）的技术可行性与边界评估

> 结合 2026-12-24 18:00 用户语音口述的 11 条完整预期，补充对原仓库可复用资产与新增能力的技术摸底结论：

| 预期项 | 现有仓库可复用资产 | 技术可行性与实现路径 | 关键技术边界 / 风险提示 |
|---|---|---|---|
| **1. 跨屏窗口切换（MacBook + 外接显示器）** | `AccessibilityService`（`focusedWindow`/`visibleWindows`/`AXEnhancedUserInterface` 补丁）、`ScreenService`（按物理从左到右排序显示器）、`Geometry`/`Actions` | **完全可行（仅需 Accessibility 权限）**。除现有「把当前窗移到指定/另一屏 + 排布」外，可直接基于 `visibleWindows()` + `AXUIElementPerformAction(kAXRaiseAction)` + `NSRunningApplication.activate` 补齐**跨屏焦点切换**（一键切到另一屏活跃窗、同屏/跨屏窗口快速切换）。 | 需处理全屏 Space 窗口、Electron/Chromium 缩放补偿与外接显示器热插拔。 |
| **2. 全自动番茄钟（45m、键鼠+屏幕+开会自动暂停）** | `Pomodoro.swift` / `PomodoroController.swift`；`BusySignalCollector.swift`（已有 **CoreAudio 麦克风占用检测** + 屏幕共享/镜像检测 + 会议进程检测，**无需 EventKit**） | **完全可行**。键鼠活跃度用原生 `CGEventSource.secondsSinceLastEventType`（零新权限）；开会自动暂停直接复用 `BusySignalCollector` 麦克风+共享屏幕+会议 App 信号；「盯着屏幕不敲键盘也计时」可结合下方摄像头低频在席检测。 | 纯键鼠无法区分「专注看文档」与「离开座位」，摄像头在席检测可补齐此盲区；外接屏合盖无摄像头时需自动退回键鼠+前台窗口活跃判断。 |
| **3. 强制全屏覆盖休息 + 阶段汇总建议** | `BreakReminderService.swift`（已有全屏遮罩 `backdrop: NSWindow` + 面板 `NSPanel`） | **完全可行**。重构为**多屏同步全屏遮罩**（每块连接的显示器各盖一个高优先级遮罩窗），休息界面直接展示本 45 分钟窗口切换/应用分布统计 + AI 生成的简短建议。 | 必须保留明确的紧急退出/逃生口（如长按快捷键或紧急延后），防止全屏死锁；AI 接口超时/断网时须降级为纯本地统计，不阻塞休息界面。 |
| **4. 专注分析模型（OpenAI API、可换模型）** | `LiteLLMChatClient.swift`（已是标准 OpenAI-compatible Chat Completions 客户端） | **完全可行**。精简为原生 OpenAI API Client，支持配置 `model` / `baseURL`，API Key 走环境变量或 Keychain（严禁写死仓库）。仅在阶段结束汇总和晚间日志分析时调用，token 消耗极低，远在 $100/月 额度内。 | 需明确发给 OpenAI 的输入仅限结构化摘要（App 名、停留时长、切屏次数、任务标签），避免原始敏感内容无脱敏外发。 |
| **5. 桌宠形态（带倒计时时钟）** | AppKit `NSPanel` + SwiftUI 视图体系 | **完全可行**。用无边框透明 `.nonactivatingPanel`（`level = .floating`，`collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`）实现桌面悬浮桌宠 + 实时倒计时，支持拖动/吸附/右键菜单，**绝不抢键盘焦点**。 | 需支持全屏/开会时一键隐藏或自动避让，防止挡住演示内容。 |
| **6. 摄像头识别坐姿与屏幕距离** | 无现成模块（需新增） | **原生可行（需 `NSCameraUsageDescription`）**。用 macOS 原生 `AVFoundation` + `Vision`（`VNDetectFaceRectanglesRequest` / `VNDetectFaceLandmarksRequest` / `VNDetectHumanBodyPoseRequest`）纯端侧低频采样（如每 3–5 秒 1 帧，不存图），省电且无需外部 ML 运行时。 | ① 普通单目摄像头无深度传感器，**无法测绝对厘米数**，须通过「标准坐姿一键校准」用人脸框宽度/眼距比例与头部偏斜做**相对过近/低头提醒**；② 采样期间 macOS 硬件摄像头绿灯会亮起（可做成独立开关，并作为选配模块分期或可关闭）。 |
| **7. 频繁来回切屏/无意义操作提醒（进阶，非必须）** | `AccessibilityService` 窗口焦点变化监听 | **可行**。基于窗口/屏幕切换时间戳滑动窗口（如 60 秒内跨屏往返 ≥ N 次且单次停留 < X 秒）触发轻量桌宠气泡提醒。 | 阈值容易误报（如边查文档边写代码双屏对照），适合作为进阶可调开关，默认保守阈值或二期启用。 |
| **8. 任务标签、统计与 MemoryHub 对接** | `FreeWindowCore` 纯数据模型 + JSON 本地落盘 | **完全可行**。桌面/菜单栏支持轻量选择或输入当前任务标签，阶段结束后以结构化 JSONL 落盘 `~/.freewindow/logs/YYYY-MM-DD.jsonl`，后续可直接对接 MemoryHub / Hindsight 汇总。 | 首期保持标签低摩擦（可选不强制阻塞计时）。 |
| **9. 全量使用日志 + 工作日晚间定时分析** | 本地 JSONL 日志 + Grok Bot 定时例程 / 本机脚本 | **完全可行**。App 记录完整运行心跳、切窗/切屏频次、番茄完成/跳过/暂停原因、异常事件；每个工作日晚上由定时任务汇总当日日志并生成优化建议，次日推送给用户确认后再改代码/配置。 | 需设定日志轮转/保留周期（如 30 天），避免长期无上限增长。 |
| **10. 重构底线与独立 `.app` 交付** | `Scripts/build-dmg.sh`、`install.sh`、`setup-signing.sh` | **完全可行**。用户已确认允许重构且快捷键无历史包袱；Step 2 严禁直接修改 `/Users/danneel/src/freeWindow` 脏工作区（36 个未提交修改 + `finance-private/`），应从干净基线拉独立分支/独立精简 Target 复用 `FreeWindowCore` 核心算法，产出独立可安装 `.app`。 | 打包签名须沿用本地开发者证书或自签流程，确保重装后 Accessibility 权限不频繁失效。 |
