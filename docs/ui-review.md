# 奶蛙 Naiwa iOS · UI 体检报告

> 范围：`ios/Naiwa` 下全部 SwiftUI 视图（约 1.5 万行），基于当前工作区代码（含未提交的 Life / Discover 改动）。
> 方法：逐文件阅读主要页面 + 全局 grep 统计（字体、颜色、圆角、无障碍修饰符、手势、动画）。只出报告，未改源码。
> 优先级：**高** = 影响可用性、可达性或有误操作风险；**中** = 明显影响观感或一致性；**低** = 打磨项。
> 成本：**S** ≤ 半天，**M** 1–3 天，**L** 需要跨页面重构。

---

## 0. 总体印象

做得好的地方（建议保留）：

- 有一套统一的中性色板 `NaiwaPalette`（`Theme/StickerTheme.swift:68`），深浅色都考虑到了，主要页面基本都在用。
- 触觉反馈有统一入口 `Haptics`（`Components/Haptics.swift`），语义清楚（tap/select/thud/success…），`AgentEventHaptics` 只对"现场发生的变化"震动，这个设计很克制。
- 聊天页细节到位：消息电梯（回到最新 + 未读计数）、长按浮起气泡 + 表情栏、引用回复条、按住说话上滑取消、iOS 26 Liquid Glass 有降级方案。
- 危险操作大部分有 `confirmationDialog`（清空对话、退出登录、停止任务、断开连接器、删除个人信息）。
- 发现页的滑卡片给了 `accessibilityAction`（`Life/DiscoverDemo.swift:449`），这个做法应该推广到全 App。

主要问题集中在四件事上：

1. **信息架构重复**：底部 5 个 Tab 和"头像 → Profile Sheet"里又一套 5 个 Tab，任务、审批、连接器、设置都有两个入口。
2. **字体完全没走 Dynamic Type**：约 340 处 `.font(.system(size:))`，用了 11 / 11.5 / 12 / 12.5 / 13 / 13.5 / 14 / 14.5 / 15 / 15.5 / 16 / 16.5 这 12 档字号，没有一处 `@ScaledMetric`、`dynamicTypeSize`、`accessibilityReduceMotion`。
3. **设计 token 只覆盖到颜色的一半**：视图里有 101 处直接写 `Color(hex:)`，圆角用了 18 种值，`card` / `sectionTitle` / `emptyCard` / "查看全部 N 条"这些积木在多个文件里各写一遍。
4. **状态（空 / 加载 / 错误）各页各做各的**：有的用 `ContentUnavailableView`，有的用吉祥物插画，有的用虚线卡片；错误有红字、横幅、Alert、橙色 Label，还有只 `print` 掉的。

---

## 1. Top 10 最值得改的

| # | 问题 | 位置 | 优先级 | 成本 |
|---|---|---|---|---|
| 1 | 两套 Tab 栏导致导航重复、层级混乱 | `Life/LifeHome.swift:21-40`，`Views/ChatView.swift:1355-1374` | 高 | L |
| 2 | 全站字体不支持 Dynamic Type | 全局（340 处 `.system(size:)`） | 高 | M–L |
| 3 | 聊天 `+` 菜单里的「清空对话」不经确认直接清空 | `Views/ChatView.swift:799-803` | 高 | S |
| 4 | 消息里链接色 `#5AC8FA` 放在白底上对比度只有约 1.9:1 | `Views/ChatView.swift:531, 615`，`Views/TasksView.swift` resultCard | 高 | S |
| 5 | 长按消息的操作（回复、复制、表情等）VoiceOver 用户用不了 | `Components/MessageActions.swift:41-63` | 高 | S |
| 6 | 大量点击热区不足 44pt（关闭、⋯菜单、勾选框、`+`） | 见 §3.4 清单 | 高 | S–M |
| 7 | 发送后键盘自动收起，连续对话很别扭 | `Views/ChatView.swift:934` | 中高 | S |
| 8 | 删除记忆、删除定时任务、移除收藏都没有确认，也不能撤销 | `ChatView.swift:1704, 1801, 2157`，`Life/Library.swift:83` | 中高 | S |
| 9 | 空 / 加载 / 错误状态不统一，部分错误被吞掉 | `PersonalInfoView.swift:172`，`Library.swift:180`，多处 | 中 | M |
| 10 | 颜色、圆角、组件没有 token 化，深色模式容易漏改 | 101 处 `Color(hex:)`，18 种圆角值 | 中 | M |

下面逐条展开。

### Top 1 · 两套 Tab 栏：导航重复、层级混乱 〔高 / L〕

**现在**
- 底部 TabView 有 5 个 Tab：奶蛙、发现、任务、连接器、我的（`LifeHome.swift:21-40`）。
- 聊天页顶部点头像会弹出 `NaiwaProfileSheet`，这个 Sheet **里面又是一个 5 Tab 的 TabView**：关于你、任务、审批、连接器、设置（`ChatView.swift:1355`）。
- 「我的」页再用 `embedded: true` 推入同一个 Sheet 的单页（`Me.swift:51`）。
- 结果是：任务有 3 个入口（底部 Tab、头像 Sheet、顶部活动胶囊），审批有 3 个，连接器有 2 个，设置有 2 个。Sheet 里的底部 Tab 栏和 App 本身的 Tab 栏长得一样，用户会分不清自己在哪一层。
- 「连接器」是低频配置项，却占着一个一级 Tab；「收藏 / 空间 / RSS」这些用户自己的内容反而藏在「我的」第二层。

**为什么是问题**：违反 HIG 的"Tab 栏只出现一次、代表顶层分区"原则。模态里再放 Tab 栏，返回路径不清楚，iPad / 大字号下也会挤。

**建议**
- 底部 Tab 收成 4 个：**奶蛙 / 发现 / 任务 / 我的**。「连接器」移进「我的 → 奶蛙」分组，和审批、设置放在一起。
- 头像点开后不再弹带 Tab 的 Sheet，改成直接 push（或弹出）一个**单页**「关于你与记忆」。顶部活动胶囊直接切到「任务」Tab（有待审批就跳到审批页）。
- `NaiwaProfileSheet` 拆成几个独立页面（`AboutView`、`TasksHome`、`ApprovalsView`、`SettingsView`），删掉 `tabView` 和 `embedded` 分支。

```swift
// LifeHome：4 个 Tab
TabView(selection: $state.tab) {
    Tab("奶蛙", systemImage: "bubble.left.and.bubble.right", value: 0) { ChatView(store: store) }
    Tab("发现", systemImage: "sparkles", value: 1) { DiscoverView() }
    Tab("任务", systemImage: "list.bullet.clipboard", value: 2) {
        NavigationStack { TasksHome() }
    }.badge(store.activeTasks.count + store.pendingApprovals.count)
    Tab("我的", systemImage: "person.crop.circle", value: 3) { MeView() }
}

// 聊天顶部活动胶囊
ActiveTasksPill(...) { life.tab = 2 }
```

> 顺带：iOS 18 起可以用 `Tab(...)` 新 API。`TabGlyph` 把 SF Symbol 栅格化成固定 18pt 的位图（`ChatView.swift:1150`），会让 Tab 图标不跟随「粗体文本」和「大内容查看器」。如果只是想要描边 / 填充切换，可以用 `.environment(\.symbolVariants, .none)` 代替位图。

---

### Top 2 · 字体不支持 Dynamic Type 〔高 / M–L〕

**现在**
- 约 340 处 `.font(.system(size: N))`，聊天页一个文件就有 95 处，字号从 10 到 36，很多是半磅（14.5、16.5）。
- 没有一处 `@ScaledMetric`、`dynamicTypeSize` 或 `UIFontMetrics`，用户把系统字号调大，App 里的文字完全不变。
- 固定高度的容器会在大字号下截断文字：`NaiwaPrimaryButton` / `NaiwaSecondaryButton`（`LifeHome.swift:79, 93`）的 `.frame(height: 50)`、登录页按钮 `.frame(height: 54)`、聊天顶部 `.safeAreaPadding(.top, 82)`（`ChatView.swift:334`）这类魔法数。

**为什么是问题**：在中国和日本，调大字号的老年用户比例很高。字号不跟系统走，等于把这批用户挡在门外，App Store 审核在"辅助功能"标签上也会扣分。半磅字号在像素网格上还会有轻微的发虚。

**建议**：在 `Theme/` 下新建 `Typography.swift`，所有字号映射到系统 Text Style，再分批替换。

```swift
// Theme/Typography.swift
extension Font {
    /// 34 bold，页面大标题（登录、灵感页）
    static let naiwaDisplay   = Font.system(.largeTitle, weight: .bold)
    /// 22–26 bold，详情页标题
    static let naiwaTitle     = Font.system(.title2, weight: .bold)
    /// 16–17 semibold，卡片标题、列表主文字
    static let naiwaHeadline  = Font.system(.headline)
    /// 16.5 → callout(16)，聊天气泡正文
    static let naiwaBubble    = Font.system(.callout)
    /// 15，卡片正文
    static let naiwaBody      = Font.system(.subheadline)
    /// 13–14，次要说明、时间
    static let naiwaFootnote  = Font.system(.footnote)
    /// 11–12，徽标、元信息
    static let naiwaCaption   = Font.system(.caption)
}
```

- 固定尺寸的图标、头像、间距改用 `@ScaledMetric`：

```swift
@ScaledMetric(relativeTo: .body) private var avatar: CGFloat = 56
@ScaledMetric(relativeTo: .headline) private var buttonHeight: CGFloat = 50
...
.frame(minHeight: buttonHeight)   // minHeight，不要用 height
```

- 对聊天顶部、Tab 栏这类密集的装饰区域，可以局部加 `.dynamicTypeSize(...DynamicTypeSize.accessibility2)` 限制上限，正文不要限制。
- `MarkdownMessageView(baseSize: 16.5)` 的 `baseSize` 也要改成从 `@ScaledMetric` 或 `UIFontMetrics.default.scaledValue(for:)` 计算。
- 推进方式：先换 `NaiwaPrimaryButton`、`PickRow`、聊天气泡、`sectionTitle` 这几个高频组件，覆盖面最大；然后在 Xcode Previews 里加 `.environment(\.dynamicTypeSize, .accessibility3)` 逐页检查。

---

### Top 3 · 「清空对话」没有确认 〔高 / S〕

**现在**：聊天输入框左边的 `+` 菜单里，`Button(role: .destructive) { Task { await store.clearChat() } }`（`ChatView.swift:799-803`）点了就清空。而设置页的同一个操作有 `confirmationDialog`（`ChatView.swift:1406`）。

**为什么是问题**：这个菜单离"粘贴剪贴板"只隔一项，误触概率高，而且清空后不能恢复。同一个操作在两处行为不一样，本身也不一致。

**建议**：

```swift
@State private var confirmClear = false
...
Button(role: .destructive) { confirmClear = true } label: { Label("清空对话", systemImage: "trash") }
...
.confirmationDialog("清空所有对话记录？", isPresented: $confirmClear, titleVisibility: .visible) {
    Button("清空对话", role: .destructive) { Haptics.thud(); Task { await store.clearChat() } }
} message: { Text("记忆和任务不会受影响。") }
```

更进一步，「清空对话」不是高频操作，可以从 `+` 菜单里拿掉，只留在设置里。`+` 留给附件（图片、文件、拍照），这也更符合用户对 `+` 的预期。目前 `+` 里的「记忆与预定任务」也和"添加"这个语义不搭。

---

### Top 4 · 链接色对比度不达标 〔高 / S〕

**现在**：助手气泡和任务结果里的 Markdown 链接统一 `.tint(Color(hex: 0x5AC8FA))`（`ChatView.swift:531, 615`，`TasksView.swift` resultCard）。浅色模式下气泡是白底 `#FFFFFF`，链接是浅天蓝。

**为什么是问题**：`#5AC8FA` 对白色的对比度约 **1.9:1**，WCAG AA 对正文的要求是 4.5:1。浅色模式下链接基本看不清；任务状态的蓝色 tint 也是同一个色值。

**建议**：在 `NaiwaPalette` 加一个专门的链接 token，深浅色分开：

```swift
/// 链接与可点文字。浅色 ≈ 5.6:1 on white，深色 ≈ 7:1 on #1B1B1E。
var link: Color { isDark ? Color(hex: 0x64D2FF) : Color(hex: 0x0A6FD6) }
```

然后把 `.tint(Color(hex: 0x5AC8FA))` 全部换成 `.tint(palette.link)`。另外：

- `TasksView.swift` 的 `callout`：标题用 `#C97D00` 文字，叠在 `userBubble.opacity(0.6)` 的浅黄底上，对比度约 2.8:1。建议标题改用 `palette.ink`，黄色只做左侧色条或图标。
- `softInk.opacity(0.7)` 加 11pt 字号的组合（时间戳、徽标）在浅色画布上也接近临界，建议正文性质的灰字不要再叠透明度。

---

### Top 5 · 长按消息的操作对 VoiceOver 不可达 〔高 / S〕

**现在**：`MessageLongPress` 用 `.onLongPressGesture` 弹出自定义浮层（`MessageActions.swift:41-63`），没有对应的 accessibility action。VoiceOver 下双击长按的手势不可靠，回复、复制、选择、整理成空间、分享、表情回应都用不了。按住说话（`HoldToTalkOverlay.swift`）同理，VoiceOver 用户只能切到键盘输入，这点可以接受，但应该在提示里说明。

**建议**：在 `messageCard` 上把同一组 actions 暴露成辅助功能操作（转子里可以直接选）：

```swift
.accessibilityElement(children: .combine)
.accessibilityActions {
    ForEach(actions(for: msg)) { action in
        Button(action.title) { action.run() }
    }
    if !msg.isUser {
        Button("回应 👍") { store.toggleReaction("👍", on: msg.id) }
    }
}
```

另外：
- 助手气泡里的 `TypingDotsView`（`ChatView.swift:567-574`）没有 label，应该加 `.accessibilityLabel("正在回复")`。
- 记忆卡片、审批记录行用的是 `.onTapGesture`（`ChatView.swift:1966, 2134`），VoiceOver 不会把它们读成"按钮"。改成 `Button { … } label: { … }.buttonStyle(.plain)`，或者加 `.accessibilityAddTraits(.isButton)`。

---

### Top 6 · 点击热区不足 44pt 〔高 / S–M〕

下面这些是可点击元素，视觉尺寸和可点区域都小于 44×44：

| 位置 | 元素 | 当前尺寸 |
|---|---|---|
| `ChatView.swift:715` | 回复条的取消按钮 | 26×26 |
| `ChatView.swift:808` / `887` / `857` | 输入框的 `+`、麦克风、发送 | 36 / 36 / 34 |
| `ChatView.swift:1486` | Profile Sheet 关闭按钮 | 30×30 |
| `ChatView.swift:1714, 1811, 2112` | 定时任务、记忆的 ⋯ 菜单 | 30×28、32×28、28×22 |
| `ChatView.swift:2577` | 灵感页每行的 ↗ | 28（整行可点，问题不大） |
| `Life/Discover.swift:60, 81` | 发现页 `+`，卡片 / 列表切换 | 36、34×32 |
| `Life/Spaces.swift:138-145` | 空间清单的勾选圆圈 | 约 22×22（`.borderless`） |
| `Views/ComputerScreenView.swift:148` | 云电脑关闭 | 34×34 |
| `Views/TasksView.swift` resultCard | 复制结果按钮 | 约 13pt 图标，无 frame |

**建议**：视觉尺寸不变，只扩大可点区域。

```swift
extension View {
    /// 视觉不变，把可点区域补到至少 44×44。
    func hitTarget(_ size: CGFloat = 44) -> some View {
        frame(minWidth: size, minHeight: size).contentShape(Rectangle())
    }
}

Image(systemName: "ellipsis")
    .font(.naiwaFootnote.weight(.bold))
    .foregroundStyle(softInk)
    .hitTarget()
```

勾选圆圈在 List 行里建议换成整行左侧 44pt 宽的按钮，或者直接用 `Toggle` 配自定义 `ToggleStyle`。

---

### Top 7 · 发送后键盘自动收起 〔中高 / S〕

**现在**：`send(_:)` 里 `isInputFocused = false`（`ChatView.swift:934`）。每发一条，键盘就收起；想接着补一句，得再点一次输入框。

**为什么是问题**：iMessage、微信、ChatGPT 发送后都保留键盘。这是聊天类 App 最基础的手感。

**建议**：只有"从灵感页 / 起手卡片发送"或"语音发送"时才收键盘，打字发送保留焦点：

```swift
private func send(_ raw: String, keepKeyboard: Bool = true) {
    ...
    if !keepKeyboard { isInputFocused = false }
}
// 打字发送
Button { send(draft) } ...
// 起手卡片 / 灵感
send(option, keepKeyboard: false)
```

另外，"回车 = 发送、换行要长按发送按钮"这个规则很隐蔽（`ChatView.swift:825-835, 861-869`）。建议至少在第一次使用时提示一次，或者在外接键盘下支持 ⇧↩ 换行（`.onKeyPress(.return, phases: .down)` 判断 modifiers）。

---

### Top 8 · 删除类操作没有确认或撤销 〔中高 / S〕

| 位置 | 操作 | 现状 |
|---|---|---|
| `ChatView.swift:2157` | 删除记忆 | 直接删 |
| `ChatView.swift:1704, 1801` | 删除定时任务 | 直接删 |
| `Life/Library.swift:83` | 收藏左滑「移除」 | 直接删 |
| `Life/Library.swift:213` | RSS「取消关注」 | 连同该源的文章一起删 |
| `Life/Spaces.swift:15` | 删除空间 | 左滑直接删（List 标准行为，可接受） |

**建议**：二选一，全 App 统一：
- **确认式**：`confirmationDialog`，和已有的「删除个人信息」（`PersonalInfoView.swift:533`）保持一致。
- **撤销式（更推荐）**：先删，底部弹一个 3–4 秒的 Toast「已删除 · 撤销」。体验更轻，误删也能恢复。Toast 组件还可以顺便替换 Top 9 里提到的"成功也弹 Alert"。

```swift
struct UndoToast: Equatable { let text: String; let undo: () -> Void ... }
// LifeStore / AgentStore 暴露 @Published var toast: UndoToast?
// LifeHome 根部：.overlay(alignment: .bottom) { ToastView(...) }
```

---

### Top 9 · 空 / 加载 / 错误状态不统一 〔中 / M〕

**空状态有三种写法**
- 系统 `ContentUnavailableView`：空间（`Spaces.swift:19`）、收藏（`Library.swift:88`）
- 吉祥物插画加主次按钮：发现（`Discover.swift:143`）
- 虚线卡片 `emptyCard`：任务、审批、记忆、定时（`ChatView.swift:2291`）

**错误有五种写法**
- 表单里的红字：`RoutineEditor`、`SpaceComposer`、`CaptureView`、`FeedsView`、`ModelSettings`
- 聊天顶部横幅 `bannerNotice`，图标固定是 `wifi.exclamationmark`，不管是不是网络问题（`ChatView.swift:288`）
- Alert：`LifeHome.swift:50`，标题就叫"奶蛙"，**成功提示也用它**（比如"已保存到「我的 → 空间」"，`ChatView.swift:109`）
- 橙色 Label：连接器（`ConnectorsView.swift:31`）
- **静默吞掉**：个人信息加载失败只 `print`（`PersonalInfoView.swift:172`）；RSS 拉取失败悄悄回退旧数据（`Library.swift:175-180`）；发现页首次加载没有任何 loading

**加载**：Profile 页每次打开都 `await store.refresh()`（`ChatView.swift:1385`），但没有骨架屏，内容会突然跳出来。

**建议**：在 `Components/` 新建三个组件，全 App 统一使用：

```swift
/// 空状态：可选吉祥物、标题、说明、最多两个动作
struct NaiwaEmptyState: View { var art: String? = "NaiwaIdlePhone"; let title: String; let message: String; var primary: (String, () -> Void)?; var secondary: (String, () -> Void)? }

/// 行内错误：图标、文案、重试
struct NaiwaInlineError: View { let message: String; var retry: (() async -> Void)? }

/// 成功或撤销的轻提示，替换"成功也弹 Alert"
struct NaiwaToast: View { ... }
```

- 列表首次加载用 `.redacted(reason: .placeholder)` 包几张假卡片，代替空白或突然跳出。
- 错误文案不要直接拼 `error.localizedDescription`（`Library.swift:251` 拼出来是"没读到订阅，请检查 HTTPS 地址和网络。The request timed out."，中英混排）。给出人话，原始错误放进"详情"。
- `bannerNotice` 的图标按错误类型区分，网络问题用 `wifi.exclamationmark`，其他用 `exclamationmark.triangle`。

---

### Top 10 · 设计 token 不完整 〔中 / M〕

**现状统计**
- 视图里 **101 处** `Color(hex:)` 绕过了色板。典型的有：任务状态色（`TasksView.swift:111-115`）、审批结果色（`ChatView.swift:1931-1933`）、链接蓝、云电脑的整套颜色（`ComputerViews.swift:814-925`）、`#1C1B1F`（其实就是 `onUserBubble`）出现在 3 个文件里。
- **两套色板并存**：`StickerTheme` 里的 cream、paper、tomato、frogCream、airmail 等大部分已经不用了，实际只剩 naiwaYellow、naiwaDeep、naiwaGlow 在用；`NaiwaPalette` 才是主力。新人很容易用错。
- **圆角 18 种**：20×20、16×18、14×12、10×8、22×7、24、26、18、13、12、11、5、4.5、4、2、1.5、1……
- **重复的积木**：`card`、`sectionTitle`、`emptyCard`、"查看全部 N 条 / 收起"按钮（`ChatView.swift` 里 4 处几乎一样的代码：1652、1845、1909、2041）；`dateLabel` 每次调用都新建 `DateFormatter`（1595、2344）。
- 收藏左滑「编辑」用了 `.tint(.indigo)`（`Library.swift:85`），RSS 已订阅用 `Color.green`（`Library.swift:227`），都不在品牌色系里。

**建议**

```swift
// Theme/Tokens.swift
enum Radius { static let xs: CGFloat = 6, sm: CGFloat = 10, md: CGFloat = 14, lg: CGFloat = 20, xl: CGFloat = 26 }
enum Space  { static let xs: CGFloat = 4, sm: CGFloat = 8, md: CGFloat = 12, lg: CGFloat = 16, xl: CGFloat = 20, xxl: CGFloat = 28 }

extension NaiwaPalette {
    var link: Color { ... }                 // 见 Top 4
    var success: Color { isDark ? Color(hex: 0x4CD08A) : Color(hex: 0x1F9D5C) }
    var warning: Color { isDark ? Color(hex: 0xF2C14E) : Color(hex: 0xB86E00) }
    var danger:  Color { isDark ? Color(hex: 0xFF6B5E) : Color(hex: 0xD93A2B) }
    var info:    Color { isDark ? Color(hex: 0x64D2FF) : Color(hex: 0x0A6FD6) }
}

// Components/NaiwaCard.swift
struct NaiwaCardBackground: ViewModifier { ... }       // 替代各处的 card
struct NaiwaSectionHeader: View { ... }               // 替代 sectionTitle
struct ShowAllToggle: View { let total: Int; @Binding var expanded: Bool }  // 替代 4 处"查看全部"
```

- 更进一步：把颜色搬进 Asset Catalog 的 Color Set（Any / Dark 两套），这样 UIKit 部件和 widget 也能直接用，也不用每个 View 都读 `@Environment(\.colorScheme)` 再 `NaiwaPalette(scheme)`。
- `StickerTheme` 清理掉不用的颜色，剩下的品牌色并进 `NaiwaPalette`。
- 状态 → 颜色的映射集中到一个地方（比如 `TaskStatus.tint(palette)`），聊天卡片、任务列表、审批记录共用。

---

## 2. 按页面

### 2.1 聊天 `Views/ChatView.swift`

| # | 问题 | 位置 | 建议 | 优先级 / 成本 |
|---|---|---|---|---|
| C1 | 单文件 3088 行，里面塞了聊天、Profile Sheet（含 5 个 Tab）、灵感页、Markdown 渲染、记忆编辑 | 全文件 | 按 Top 1 拆页面；`MarkdownMessageView`、`NaiwaInspirationSheet` 各自单独成文件。这不只是代码问题：改 UI 时牵一发动全身，Preview 也很难跑起来 | 中 / M |
| C2 | 顶部 `safeAreaPadding(.top, 82)`、渐变高度 112 都是魔法数，跟着头像 56 + 胶囊高度算出来 | 334、210 | 用 `.safeAreaInset(edge: .top) { floatingTopChrome }` 让系统自己算，Dynamic Type 下也不会被遮住 | 中 / S |
| C3 | 头像下的名字胶囊 `accessibilityLabel("\(store.agentName) Profile")` 中英混排 | 240 | 改成「\(agentName)，查看资料与记忆」 | 低 / S |
| C4 | 灵感页和起手卡片点了直接发送，用户没机会改（比如想把"旧金山"换成自己的城市） | 119-121、737 | 改成填入输入框并聚焦，由用户点发送；或者长按提供"编辑后发送" | 中 / S |
| C5 | 「这条没回成，再发一次试试？」只是一行灰字，没有重试按钮 | 576 | 加「重试」按钮，直接重发上一条用户消息 | 中 / S |
| C6 | 回复条标题「回复 自己」语感不对 | 700 | 用「回复你自己」或「引用你的消息」 | 低 / S |
| C7 | 输入框 placeholder「发消息… 或按住说话」，但有键盘焦点时按住不能说话，提示和行为对不上 | 772 | 空闲态保留这句，聚焦态只显示「发消息」（现在已经这样），但麦克风图标应该在聚焦时也能一键切到语音 | 低 / S |
| C8 | 起手卡片里的三条提示和灵感页内容重复 | 44-48、2385+ | 起手卡片改成"个性化"：根据已有记忆或时间段推荐（早上推"今日三件事"）；或者只放一个"看看我能做什么 →"入口 | 低 / M |
| C9 | 气泡内容没有时间戳、发送状态（发送中、失败） | messageCard | 加相邻消息间隔超过 5 分钟时的时间分隔；失败的用户消息加红色感叹号，点击重发 | 中 / M |
| C10 | 横幅「重试」按钮字号 13 且没有扩大热区 | 296-300 | `.hitTarget()`，或者整条横幅都可点 | 低 / S |

### 2.2 发现 `Life/Discover.swift`、`Life/DiscoverDemo.swift`

| # | 问题 | 位置 | 建议 | 优先级 / 成本 |
|---|---|---|---|---|
| D1 | 「演示数据」开关同时出现在发现页 `+` 菜单和设置页，正式用户看到会困惑 | `Discover.swift:55`，`ChatView.swift:2199-2213` | 包进 `#if DEBUG`，或者只放在设置底部的"开发者"分组；发现页空状态可以提供一次性的"看看示例"按钮 | 中 / S |
| D2 | 自定义头部隐藏了导航栏（`toolbar(.hidden)`），和任务 / 我的页的系统大标题风格不一致；滚动时标题不会收起 | 29、39-68 | 要么全 App 都用自定义头（并抽成组件），要么用系统 `navigationTitle` 加 `.toolbar { ToolbarItem(placement: .principal) }` 放日期。推荐后者，原生手感更好 | 中 / S |
| D3 | 首次进入没有 loading，RSS 拉取失败也没有提示 | 34 | 首次加载显示骨架卡片；失败的源在卡片列表顶部显示"2 个订阅源暂时打不开 · 查看" | 中 / S |
| D4 | 文章卡片没有缩略图、来源图标，整页都是纯文字卡，信息流比较单调 | `ArticleCard` 194-217 | 解析 RSS 里的 `media:content` / `enclosure` / 首图，右侧放 64×64 缩略图；来源加 favicon（`https://{host}/favicon.ico`，失败就用首字母） | 中 / M |
| D5 | 报告卡片标题 `lineLimit(1)`，长的定时任务名会被截断，日期也挤在同一行 | 175-178 | 标题允许 2 行，日期移到第二行的元信息里 | 低 / S |
| D6 | 卡片操作（收藏、和奶蛙聊聊、不再显示）只在 contextMenu 里，发现性差 | 105、113 | 卡片右下加一个书签按钮（最高频的操作），其余保留在长按里；或者加 `.swipeActions`（需要改成 List） | 中 / S |
| D7 | 空状态插画 150pt 高，配主次两个大按钮，在小屏（SE）上会把内容挤出首屏 | 143-160 | 插画用 `@ScaledMetric` 并限制最大高度，次要按钮改成文字链接 | 低 / S |

### 2.3 任务与审批 `Views/TasksView.swift`、`ChatView.swift` 中的 tasks / approvals 部分

| # | 问题 | 位置 | 建议 | 优先级 / 成本 |
|---|---|---|---|---|
| T1 | 任务状态颜色写死，`#E0A000` 和 `#5AC8FA` 在浅色模式下做文字或细图标都偏浅 | `TasksView.swift:111-115` | 用 Top 10 的语义色 | 中 / S |
| T2 | 任务详情「停止」用 `.foregroundStyle(#FF6B57)` 手动着色，同时 `role: .destructive` 已经会变红 | `TasksView.swift:183-184` | 去掉手动颜色，交给系统 | 低 / S |
| T3 | 定时任务卡片的 Toggle 用品牌黄 `palette.accent`，白色滑块在黄底上对比度偏低 | `ChatView.swift:1749` | 浅色模式用 `naiwaDeep`（#F5B700）或者 ink；或者保持系统绿 | 低 / S |
| T4 | 「已完成」「最近完成」「审批记录」「最近运行」四种折叠列表写法各异，折叠阈值分别是 3、5、8、3 | 1643、1839、1899、2002 | 统一成 `ShowAllToggle`，阈值统一（比如 5） | 低 / S |
| T5 | 审批记录的"已批准"用灰色、"已拒绝"也用灰色，只有失败是红色；靠颜色和图标区分，色弱用户区分困难 | 1930-1952 | 文字本身已经有"已批准 / 已拒绝"，这点 OK；建议把图标形状差异做大（✓ / ✕ / ⚠︎），并把文字放在图标旁边而不是行尾 | 低 / S |
| T6 | 待审批卡片是 App 里最关键的一步（替你发邮件），但入口分散在 3 处 | 见 Top 1 | 统一后，在「任务」Tab 顶部固定显示"待你确认 N"区块，并给 App 图标加角标 | 高（并入 Top 1） |

### 2.4 我的 / 空间 / 收藏 / RSS `Life/Me.swift`、`Spaces.swift`、`Library.swift`、`SpaceComposer.swift`

| # | 问题 | 位置 | 建议 | 优先级 / 成本 |
|---|---|---|---|---|
| M1 | 「我的」页头像用的是奶蛙 Logo，不是用户本人；"我的"页顶部却显示奶蛙头像，容易让人以为这是 Bot 资料 | `Me.swift:13` | 用户名首字母圆形头像（`Circle().fill(palette.subtleFill)` + 首字），或者 Apple / Google 登录头像 | 中 / S |
| M2 | 「我的」用系统 `List(.insetGrouped)`，点进「设置」却是自定义卡片风格（`NaiwaProfileSheet` embedded），两层风格跳变 | `Me.swift:43`，`ChatView.swift:2167` | 设置页也用 `Form` / `List`，外观选择可以用 `Picker(.segmented)` 或保留三格卡片放在 Section 里 | 中 / M |
| M3 | 收藏工具栏 `+` 没有 accessibilityLabel | `Library.swift:94` | `.accessibilityLabel("添加收藏")` | 低 / S |
| M4 | RSS「已订阅」列表直接显示 URL 字符串 | `Library.swift:210-217` | 订阅时保存 feed `<title>`，列表显示"标题 + 域名 + 最近更新时间"，失败的源标红 | 中 / S |
| M5 | RSS 添加时的 `ProgressView` 作为单独一行出现，按钮却还是"添加订阅"文字 | `Library.swift:205-206` | 按钮内切换为 ProgressView + "正在读取…" | 低 / S |
| M6 | 「推荐」订阅源用 `Color.green` 打勾，不在品牌色系 | `Library.swift:227` | `palette.success` 或 `.secondary` | 低 / S |
| M7 | 空间清单勾选没有触觉反馈；全部完成时没有任何庆祝 | `Spaces.swift:139` | 勾选 `Haptics.select()`；完成最后一项时 `Haptics.success()` + 进度条变满时轻微动画 / 奶蛙贴纸，契合品牌调性 | 低 / S |
| M8 | `SpaceComposer` 的「取消」没放在 `.cancellationAction`，跑到了右上角；「保存空间」藏在表单底部而不是导航栏 | `SpaceComposer.swift:53, 56` | 和其他 Sheet 一致：左「取消」、右「保存」（预览为空时禁用） | 中 / S |
| M9 | 「让奶蛙整理」请求中没有取消入口，失败只显示一行红字 | `SpaceComposer.swift:86-100` | 加取消（保存 Task 引用，取消时 `task.cancel()`）；失败给"改用按行整理"的回退按钮 | 低 / S |
| M10 | `CaptureView` 一行塞了多个修饰符，「丢弃这条分享」的判断每次渲染都读 SharedQueue | `Library.swift:25` | 进入时读一次存进 `@State` | 低 / S |
| M11 | `RoutineEditor` 预设「留意一个话题」的 prompt 里留了空的「」，需要用户在长文本中间找位置填 | `Discover.swift:298` | 选中这个预设时额外显示一个"话题"输入框，提交时拼进 prompt | 低 / S |

### 2.5 连接器 `Views/ConnectorsView.swift`

| # | 问题 | 位置 | 建议 | 优先级 / 成本 |
|---|---|---|---|---|
| K1 | 对普通用户暴露了实现细节："服务器还没设置 CONNECTOR_SECRET"、"通过 Composio 授权"、"Streamable HTTP" | 38-41、54、66、97 | 用户文案只讲"能做什么 / 会不会问我"。CONNECTOR_SECRET 这类改成"连接器暂不可用，请联系管理员"，技术细节放进"了解更多"或自部署文档 | 中 / S |
| K2 | Section footer 太长（「账号」那段约 120 字），而且是在教用户"点 ⋯ →「添加另一个账号」"，说明这个功能的发现性有问题 | 54 | footer 压到一句话；已连接的 App 行内直接放「添加账号」按钮 | 中 / S |
| K3 | 连接器图标 30pt，比系统设置的 29pt 风格接近，但行内的 ⋯ 菜单按钮也是 30pt | 236、251、308 | 菜单按钮补到 44pt 热区 | 低 / S |
| K4 | 错误用 `.orange` 系统色，和 App 其他错误的红色不一致 | 33 | 统一用 `palette.warning` / `NaiwaInlineError` | 低 / S |

### 2.6 云电脑 `Views/ComputerViews.swift`、`ComputerScreenView.swift`

| # | 问题 | 位置 | 建议 | 优先级 / 成本 |
|---|---|---|---|---|
| P1 | 全屏查看器固定深色（`#1B1B1E`），这是合理的；但颜色散落在各处 hex，和 `palette.card` 深色值重复 | 339、583 | 用 `NaiwaPalette(.dark).card`，或者对查看器整体加 `.environment(\.colorScheme, .dark)` | 低 / S |
| P2 | 顶部状态胶囊"Naiwa 在操作"用红点（`#FF453A`），红色通常表示录制或错误，容易让人紧张 | `ComputerScreenView.swift:173` | 奶蛙操作用品牌黄或蓝，"等你接手"才用醒目色；红色留给"出错 / 已断开" | 中 / S |
| P3 | `LoadingLine`、`LiveDot` 都是 `repeatForever`，没有响应「减弱动态效果」 | `ComputerScreenView.swift:519`，`ComputerViews.swift:416` | 见 §3.3 | 低 / S |
| P4 | 小窗卡片右下"展开"图标 26pt，并且只在 `frame != nil` 时显示 | `ComputerViews.swift:326` | 整张卡片本来就可点，图标只是暗示，可以接受；但如果它本身是独立按钮，需要扩大热区 | 低 / S |
| P5 | "好了，交还" 是全页最重要的按钮，但和"后退 / 刷新 / 键盘"放在同一行，高度一样是 44 | 312-331 | 把交还按钮单独放一行（全宽 50pt），工具按钮放上面一行，避免误触 | 中 / S |

### 2.7 登录 `Views/WelcomeAuthView.swift`

| # | 问题 | 位置 | 建议 | 优先级 / 成本 |
|---|---|---|---|---|
| W1 | "继续即表示同意 Naiwa 的条款和隐私政策"没有可点链接 | 56 | 用 `Text("继续即表示同意 [服务条款](https://…) 和 [隐私政策](https://…)")`，Markdown 链接自带点击；这也是 App Store 审核常见要求 | 高 / S |
| W2 | 标题 36pt、按钮 54pt 固定高度，大字号下会被截断 | 86、142、156 | 见 Top 2 | 中（并入 Top 2） |
| W3 | 错误红字直接显示 `error.localizedDescription`（比如 Apple 登录的英文系统错误） | 45-50、227 | 常见错误映射成中文人话；邮箱或密码格式错误在输入框下方就地提示 | 中 / S |
| W4 | 品牌名中英混用：登录页说"我是奶蛙"，同一屏又说"Naiwa 的条款" | 85、56 | 见 §3.6 | 低 / S |

### 2.8 设置与个人信息 `ChatView.swift` settings、`ModelSettingsView.swift`、`PersonalInfoView.swift`

| # | 问题 | 位置 | 建议 | 优先级 / 成本 |
|---|---|---|---|---|
| S1 | 个人信息加载失败只 `print`，用户看到的是空白 | `PersonalInfoView.swift:172-173` | 显示 `NaiwaInlineError` + 重试 | 中 / S |
| S2 | 设置里「账号 / 邮箱 / 时区」看起来像可点的行，实际点不了；「模型」行可以点，但只靠一个小 chevron 区分 | `ChatView.swift:2172-2189` | 改成 `Form` 后自然区分：只读行用 `LabeledContent`，可点行用 `NavigationLink` | 中 / S（并入 M2） |
| S3 | 时区只能看不能改；如果服务端会自动跟随设备，应该在 footer 说明 | 2189 | 加一句"跟随这台 iPhone 的时区" | 低 / S |
| S4 | 账号兜底名 "Naiwa User" 是英文 | 2172 | 用"奶蛙用户"或邮箱前缀 | 低 / S |
| S5 | 外观切换要手动调 `option.apply()` 推到每个 window，正在显示的 Sheet 可能不跟随 | 2231-2232、`Appearance.swift:42` | 在根部 `.preferredColorScheme(appearance.colorScheme)` 一处搞定（SwiftUI 会作用到 sheet），UIKit 部分再保留 override | 低 / S |

---

## 3. 按主题

### 3.1 设计一致性

- **字体**：见 Top 2。另外 `StickerTheme.rounded()`（SF Rounded）和 `postcardSerif()` 几乎没用到（全局只有 5 处），而 Discover 演示、灵感页的视觉方向又偏"贴纸 / 手账"。建议做一个决定：要么全面采用 SF Rounded 做标题字体，强化品牌感；要么删掉这些 helper，避免风格漂移。
- **颜色、圆角、间距**：见 Top 10。间距方面常用值是 4、6、8、10、12、14、16、18、20、28，没有明显的 4pt 网格，页面左右边距有 16（聊天）、18（Profile）、20（发现）三种。建议统一成 16 或 20。
- **阴影**：只有头像、贴纸、灵感行、悬浮按钮用了阴影，参数各不相同（radius 10、12、14，y 4、5、8、9）。建议定义两档：`shadow.sm`（浮起卡片）和 `shadow.lg`（悬浮按钮 / 头像）。深色模式下阴影基本看不见，应该改用 0.5pt 描边（现在 `palette.stroke` 已经在做，可以保持）。
- **按钮样式**：已有 `NaiwaPrimaryButton` / `NaiwaSecondaryButton`，但 Profile 页里的"立即运行"、"现在整理"、"添加"又各自手写了一个小胶囊按钮。建议加一个 `NaiwaChipButton` 样式统一这些。

### 3.2 层级与信息密度

- Profile 的任务页用"卡片里套列表"（`card` 包 `Divider` 行），记忆页用"一条记忆一张卡片"，审批页用"一条审批一张大卡"，同一 Sheet 里三种密度。建议列表型数据（任务、记忆、审批历史）都用 inset-grouped 的行式布局；只有需要操作的（待审批、定时任务）用卡片。
- `sectionTitle` 是 15pt semibold 的 ink 色，几乎和卡片标题（16 semibold）一样重，层级拉不开。建议分区标题用 footnote + softInk + 全大写式的小标题（中文用 13pt semibold softInk），和 iOS 系统设置一致。
- 定时任务卡片同时显示名称、状态、完整 prompt、上次结果（4 行）、运行按钮、菜单，一张卡很高；多个定时任务时要滚很久。建议 prompt 默认折叠到 2 行，上次结果移到详情页。

### 3.3 动画与减弱动态效果

当前所有循环动画都没有判断 `accessibilityReduceMotion`：

- `NaiwaMascotSticker` 呼吸摆动（`StickerComponents.swift:27`）
- `TypingDotsView`（`ChatView.swift:1025`）
- 按住说话的光晕和波形（`HoldToTalkOverlay.swift:123, 177`）
- `LiveDot`、`LoadingLine`（云电脑）
- 灵感页入场位移，滑卡片的旋转

建议统一处理：

```swift
@Environment(\.accessibilityReduceMotion) private var reduceMotion
...
.onAppear {
    guard !reduceMotion else { return }
    withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) { bobbing = true }
}
// TypingDots：reduceMotion 时用静态的 "…" 或只做透明度变化
```

另外，`.animation(.snappy, value: …)` 在 Profile 根部挂了 7 个（`ChatView.swift:1388-1394`），任何一个数据刷新都会让整页做隐式动画，后台刷新时列表会"抖"一下。建议把动画收窄到具体的子视图上，或者改用 `withAnimation` 包住用户触发的操作。

### 3.4 无障碍汇总

| 项 | 现状 | 建议 |
|---|---|---|
| Dynamic Type | 0 支持 | Top 2 |
| VoiceOver label | 全局只有约 30 处 `accessibilityLabel`，大量纯图标按钮缺失（收藏 `+`、⋯ 菜单、复制结果、发送、麦克风、`+` 附件） | 所有 `Image(systemName:)` 做 label 的 Button 都加中文 label；发送按钮"发送"，麦克风"语音输入 / 切换到键盘" |
| 自定义手势 | 长按消息、按住说话、滑卡片（已处理） | Top 5 |
| 可点元素语义 | `onTapGesture` 有 9 处 | 改 `Button` 或加 `.isButton` trait |
| 热区 | 见 Top 6 | `hitTarget()` |
| 对比度 | 链接蓝、黄底黄字 callout | Top 4 |
| 只靠颜色区分 | 任务状态圆点、云电脑红点、RSS 绿勾 | 颜色 + 形状 / 文字 |
| 减弱动态效果 | 0 支持 | §3.3 |
| 粗体文本 | `TabGlyph` 位图不跟随 | Top 1 附注 |
| 本地化 | 所有中文硬编码在代码里，没有 String Catalog | 中期把文案迁到 `Localizable.xcstrings`（Xcode 可以自动提取），顺便方便后续出英文版。对开源项目，这也能降低外部贡献者的门槛 |

### 3.5 交互细节

- **触觉**：整体很好。两处小问题：`MessageActions.swift` 里直接 `UIImpactFeedbackGenerator(style:)` 新建实例（56、192、357 行），没走 `Haptics`；`LifeHome` 已经有 `.sensoryFeedback(.selection, trigger: life.tab)`，Profile Sheet 的 Tab 切换又挂了一次。统一走 `Haptics` 或统一用 `.sensoryFeedback`，二选一。
- **键盘**：
  - 聊天，见 Top 7。
  - 任务详情的补充输入框在 `safeAreaInset` 里，没有"完成"按钮；可以加 `.toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { inputFocused = false } } }`。
  - 空间清单「添加一项」提交后会自动重新聚焦（`Spaces.swift:203`），这个连续输入体验很好，可以推广到 RSS 地址输入。
- **手势冲突**：聊天 ScrollView 上挂了 `.onTapGesture { isInputFocused = false }`（`ChatView.swift:336`），会和气泡里链接、卡片的点击竞争。建议改成只在点空白处生效（给 `LazyVStack` 的背景加手势），或者完全依赖 `scrollDismissesKeyboard(.interactively)`。
- **成功反馈**：用 Alert 提示"已保存到「我的 → 空间」"（`ChatView.swift:109`），需要用户手动点"好"。改成 Toast，带"打开"按钮直接跳过去。
- **Sheet 规范**：大部分 Sheet 用 `.presentationCornerRadius(32)`，`MemoryEditorSheet`、`ModelSettingsSheet`、`RoutineEditor`、`CaptureView` 没设，圆角不一致。建议写一个 `.naiwaSheet(detents:)` 修饰符统一。

### 3.6 文案与品牌名

- 同一个角色在界面里有三种叫法：**奶蛙**（"和奶蛙聊聊"、"奶蛙替你留意"）、**Naiwa**（"Naiwa 在操作"、"Naiwa 云端"、"Naiwa 的条款"）、**`store.agentName`**（用户可以改名，"\(agentName) 眼中的你"）。
- 问题：用户如果把助手改名成"小助"，发现页和空间里仍然写着"和奶蛙聊聊"、"请奶蛙一起规划"。
- 建议规则：
  1. 指**助手这个角色**时，一律用 `store.agentName`（默认"奶蛙"）。需要把它从 AgentStore 注入到 Life 系列视图（目前它们拿不到）。
  2. 指**产品 / 服务**时（云端、条款、服务器），统一用一个名字。中文界面建议"奶蛙"，或者"奶蛙云"。
  3. 不在用户界面里出现第三方实现名（Composio）和环境变量名（CONNECTOR_SECRET）。

### 3.7 深色模式

整体覆盖得不错，下面几处需要留意：

- `ReportCard` 的 emoji 圆底 `naiwaGlow.opacity(0.25)`，在黑底上发灰发脏（`Discover.swift:174`），建议深色下用 `naiwaYellow.opacity(0.18)`。
- `callout` 背景是 `userBubble.opacity(0.6)`，深色下变成暗黄，上面的 `#C97D00` 标题几乎看不见（Top 4）。
- `TaskStatusIcon` 的 `ProgressView().tint(palette.ink)` 叠在 `tint.opacity(0.18)` 的圆底上，深色下圆底基本看不到，只剩转圈。可以接受，但如果想更清楚，建议深色下把底色透明度提到 0.28。
- `MuseGlass*` 的 iOS 26 以下降级色写死 `#1E1E22` / `#1B1B1E`，和 `palette.card` 差一点点，建议直接用 `palette.card`。

---

## 4. 建议的推进顺序

1. **一个下午能做完的高优先级小改动**（总计约 1 天）：Top 3 清空确认、Top 4 链接色、Top 5 消息 accessibilityActions、Top 6 `hitTarget()`、Top 7 保留键盘、W1 条款链接、D1 隐藏演示开关、K1 去掉技术术语。
2. **地基**（2–3 天）：`Typography.swift`、`Tokens.swift`、语义色、`NaiwaCard` / `NaiwaSectionHeader` / `ShowAllToggle` / `NaiwaEmptyState` / `NaiwaInlineError` / `NaiwaToast`。先替换高频组件。
3. **信息架构**（3–5 天）：Top 1 的 Tab 重组，顺带拆 `ChatView.swift`，设置页改 `Form`（M2、S2）。
4. **打磨**：发现页缩略图与 favicon（D4）、删除改撤销（Top 8）、Reduce Motion（§3.3）、文案与品牌名统一（§3.6）、String Catalog。

每一步做完，建议在 Xcode Previews 里固定检查四个组合：浅色 / 深色 × 默认字号 / `accessibility3`，再开 Accessibility Inspector 跑一遍 Audit。
