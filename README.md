<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/app-icon-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/logo/app-icon-light.png">
    <img src="assets/logo/app-icon-light.png" width="128" alt="Naiwa">
  </picture>
</p>

<h1 align="center">奶蛙 Naiwa</h1>

<p align="center">
  住在你自己 Mac 里的个人助理。<br>找一台旧 MacBook 或 Mac mini 开着，用 iPhone 指挥它干活。
</p>

<p align="center"><b>中文</b> · <a href="README.en.md">English</a></p>

<table>
  <tr>
    <td align="center" width="20%"><img src="assets/screenshots/chat.png" alt="聊天"><br><sub><b>聊天</b><br>简单的直接回，费时的转成任务</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/space.png" alt="做好的空间"><br><sub><b>小应用</b><br>一句话做出来，打勾、算账都能用</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/notices.png" alt="留意"><br><sub><b>留意</b><br>要你确认、回答或别错过的事</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/computer.png" alt="接手浏览器"><br><sub><b>接手</b><br>要登录时，在手机上操作 Mac 的浏览器</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/mac.png" alt="我的 Mac"><br><sub><b>我的 Mac</b><br>在不在线、用什么模型、登录了哪些网站</sub></td>
  </tr>
</table>

<sub>火锅清单是奶蛙实际做出来的，其余截图用的是 App 内置的演示数据。界面有中文和英文，跟随 iPhone 的语言。</sub>

## 这是什么

奶蛙是一个开源的个人助理，思路和 OpenClaw 类似：助理跑在你自己的 Mac 上，不需要租云电脑，也不用注册账号。它分两部分：

- **Mac 端**：一个常驻的后台程序，负责思考、跑任务、开浏览器、执行命令、按时提醒。
- **iPhone App**：原生 SwiftUI。扫一下 Mac 上的二维码就能连上，之后在手机上聊天、看进度、点审批。

聊天记录、记忆、收藏、证件和网站登录都存在这台 Mac 上。会离开 Mac 的，是发给你所选模型服务商的内容，以及你让它访问的网站和连接的应用。

## 开始用

需要一台 macOS 13.5 以上的 Mac（Intel 和 Apple 芯片都行）、[Node.js](https://nodejs.org) 22.18 以上、[Google Chrome](https://google.com/chrome)，以及一个模型的 API key。

**1. 在 Mac 上安装**

```sh
curl -fsSL https://raw.githubusercontent.com/williamjinq/naiwa/main/install.sh | bash
naiwa setup     # 选模型，填 API key（DeepSeek、OpenAI、Anthropic、Gemini，或本机的 Ollama）
naiwa up        # 在后台运行，以后登录 Mac 时自动启动
```

**2. 把 App 装到 iPhone**

在 iPhone（iOS 17 以上）上打开 [TestFlight 链接](https://testflight.apple.com/join/SWb6VuvV)，按提示安装。

还没装 Mac 端也可以先看看：App 首屏的「先看看演示」不需要 Mac，里面是示例数据。

<details>
<summary>想自己编译？</summary>

需要 Xcode 26 以上和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```sh
git clone https://github.com/williamjinq/naiwa.git
cd naiwa/ios
cp Config/Local.xcconfig.example Config/Local.xcconfig   # 填你的 bundle ID 和 team ID
xcodegen generate
open Naiwa.xcodeproj
```

</details>

**3. 配对**

在 Mac 上运行 `naiwa pair`，用 App 扫屏幕上的二维码。每个码 10 分钟内有效，只能连一部手机。

### 出门也能用

默认只在同一个 Wi-Fi 下能连上。想在外面用，给 Mac 和 iPhone 都装上 [Tailscale](https://tailscale.com)，再运行一次 `naiwa pair`，二维码里会带上 Tailscale 的地址。不要把端口直接映射到公网。

### 让旧 Mac 一直在线

- 插着电源。奶蛙运行时会阻止 Mac 自动睡眠；笔记本合上盖子仍会睡，除非接着显示器。
- 奶蛙在你登录 Mac 之后才启动。想让它断电重启后自己恢复，就在系统设置里打开自动登录（开着 FileVault 时用不了）。

## 它能做什么

- **空间**：说一句「做个京都行李清单」或「记一下聚餐谁付了多少」，它就写一个能用的小应用放进「空间」，可以打勾、记账、筛选。存之前会先在 Mac 上试运行，把每个按钮点一遍。之后在手机上改、在聊天里说「护照收好了」都行，两边改的是同一份数据。空间的页面自己不能联网。行程会配上真实照片和路线图；衣橱用手机拍照加衣服，抠图在手机上做，它再帮你搭每天穿什么。
- **留意**：把等你的事放到一处：要批准的操作、它问你的问题、没做成的任务，还有它每天巡查日历、邮件、提醒事项和证件时发现的事，比如护照快到期、日程冲突、有人在等你回复。巡查只读不改，会用到你的模型，可以改频率或者关掉。
- **出主意**：问它「我有一天空闲，该干嘛」，它会先翻你在手机上收藏的东西，给一个主推和一两个备选。卡片点开是为什么适合你，再点是当初收藏的原文。收藏的文字和链接会从手机同步到 Mac，照片不会。
- **聊天和后台任务**：简单的直接回答，费时的转成后台任务，可以拆开并行，做完回来汇报。Mac 重启后，没做完的任务会接着做。
- **用浏览器**：它有自己的 Chrome，和你平时用的分开。你在手机上能实时看到页面；遇到登录或验证码，它会请你接手，登录状态会留给以后的任务。
- **用命令行**：下载、处理数据、转换文件，成果放在 `~/Naiwa`，也能发到手机上。
- **定时任务**：每天早上的简报、到点提醒、隔几小时查一次。
- **记忆和证件夹**：记住你的偏好和习惯；证件加密存放，每次读取都有记录。
- **照片、文件和语音**：直接发给它；按住就能说话。
- **连接器**：Google 日历、Gmail、Outlook、Notion、MCP，以及 iPhone 上的日历、提醒事项和健康数据。

## 安全

助理会读网页和邮件，里面可能有人故意写了误导它的话，而它又跑在你真实的 Mac 上，所以默认收得很紧：

- **命令在 macOS 沙箱里执行**：只能写 `~/Naiwa`，读不到你家目录里的其他文件，不能打开应用、读钥匙串、截屏，也访问不了本机的其他服务。
- **要越过沙箱，必须你点头**：手机上会显示完整命令，每次都问，没有「总是允许」。批准之后，这条命令就有你账号的全部权限，请看清楚再点。
- **对外的操作先审批**：发邮件、建日程、写 Notion 等都要你确认。
- **只有配对过的手机能连**：没有注册入口。

也有做不到的：家里 Wi-Fi 下手机和 Mac 之间走的是未加密的 HTTP，在不信任的网络里请用 Tailscale。沙箱里的命令可以联网，所以别把不想外传的东西放进 `~/Naiwa`。

想让它能读别的文件夹，在 `~/.naiwa/config.json` 的 `readable` 里加上，比如 `["~/Documents/账单"]`，然后运行 `naiwa restart`。

## 常用命令

| 命令 | 作用 |
|---|---|
| `naiwa status` | 看是否在运行、用什么模型、手机该连哪个地址 |
| `naiwa pair` | 连接一部手机 |
| `naiwa logs` | 看日志 |
| `naiwa restart` | 改了设置或更新代码后重启 |
| `naiwa down` | 停止，并取消开机启动 |

更新：`curl -fsSL https://raw.githubusercontent.com/williamjinq/naiwa/main/install.sh | bash && naiwa restart`，数据库会自动升级。
备份：先 `naiwa down`，再复制 `~/.naiwa` 和 `~/Naiwa`。`~/.naiwa` 里有密钥和登录状态，别分享。

## 可选功能

把 key 写进 `~/.naiwa/.env` 再 `naiwa restart`，对应的功能就会打开。全部名字见 [`worker/.dev.vars.example`](worker/.dev.vars.example)。

- **连接器**：Gmail、Notion 等通过 Composio 接入，需要 `COMPOSIO_API_KEY`。
- **语音**：豆包 Seed-ASR 的 key。不填就用 iPhone 自带的识别。
- **推送**：Apple 的 APNs key。不填的话，结果要打开 App 才看得到。

## 目录结构

- `mac/`：Mac 端。常驻进程、配对、沙箱、浏览器和 `naiwa` 命令。
- `worker/`：助理的后端。用 Cloudflare 开源的 Workers 运行时在本机跑，不需要 Cloudflare 账号。
- `ios/`：iPhone App（SwiftUI，iOS 17 以上）。
- `eval/`：聊天效果的评测。

后端也可以部署到 Cloudflare（见 `worker/wrangler.example.toml`），但那样没有 Mac 可用，命令行和浏览器都不能用。

开发时跑测试：`cd mac && pnpm test && pnpm test:e2e`。

## 为什么叫奶蛙

奶蛙是网友从奶龙二创出来的形象。一般的说法是 AI 把奶龙画歪了，大家接着画、接着做表情包，就长成了现在的样子。它没有单一作者，谁都可以拿去改成自己的版本。一个真正属于个人的助理也该这样，所以用了它的名字。

<sub>本项目与奶龙及其版权方无关。</sub>

## 许可证

[MIT](LICENSE)

App 演示里的照片来自 Wikimedia Commons，作者和许可见 [SpaceDemoCredits.json](ios/Naiwa/Resources/SpaceDemo/SpaceDemoCredits.json)，各自按原许可使用。衣服是为奶蛙画的。

iPhone App 演示里的任天堂博物馆照片：[Nintendo Museum Entrance.jpg](https://commons.wikimedia.org/wiki/File:Nintendo_Museum_Entrance.jpg)，作者 Nagomijirap，[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)，缩小过，不适用本项目的 MIT 许可。
