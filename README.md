<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/app-icon-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/logo/app-icon-light.png">
    <img src="assets/logo/app-icon-light.png" width="128" alt="Naiwa">
  </picture>
</p>

<h1 align="center">奶蛙 Naiwa</h1>

<p align="center">
  开源的 Personal Agent —— 对标 Muse 等个人助理产品，原生 iOS 客户端 + 云端 Agent 后端，完全开源、可自部署。
</p>

<p align="center"><b>中文</b> · <a href="README.en.md">English</a></p>

<table>
  <tr>
    <td align="center" width="20%"><img src="assets/screenshots/chat.png" alt="聊天"><br><sub><b>聊天</b><br>简单的直接回，费时的转成任务卡片</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/tasks.png" alt="任务"><br><sub><b>任务</b><br>进行中、等你回复、已完成</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/approvals.png" alt="审批"><br><sub><b>审批</b><br>发邮件、订票、下单前先问你</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/computer.png" alt="云电脑"><br><sub><b>云电脑</b><br>实时看它操作，需要登录时你来接手</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/about.png" alt="关于你"><br><sub><b>关于你</b><br>记忆和证件夹</sub></td>
  </tr>
</table>

<sub>截图用的是 App 内置的演示数据。</sub>

## 这是什么

像 Muse 这样的 Personal Agent，让手机上的 AI 不再只是一个聊天框——它连着你的日历、邮件、健康数据和个人证件，记住你的习惯，能把耗时的事放到后台用云电脑自己跑完，遇到发邮件、订票、下单这类关键动作再找你点一下确认。

但个人助理接触的是你最私密的数据和账号权限。**奶蛙想做的，就是这个品类的开源版本**：完整可跑的原生 iOS App + Cloudflare 云端后端，用你自己的模型 API、存你自己的数据库，代码和记忆都在你手里，想怎么改就怎么改。

## 为什么叫奶蛙

奶蛙是网友从奶龙二创出来的形象。一般的说法是 AI 把奶龙画歪了，大家接着画、接着做表情包，就长成了现在的样子。它没有单一作者，也不属于哪家公司，谁都可以拿去改成自己的版本。

开源精神也是这样——一个真正属于个人的 Agent，应该能被每个人拿去改造成自己的样子。所以就用了它的名字。

<sub>本项目与奶龙及其版权方无关。</sub>

## App 结构

登录后有三个标签页：

- **奶蛙**：和 Agent 聊天。后台任务的结果、追问和审批都回到聊天里。
- **发现**：每天或每周五运行的定时任务结果，以及 RSS 订阅的新文章。可以收藏、带回聊天，或整理成空间。一次性提醒仍发到聊天和推送。
- **我的**：收藏、空间（清单、行程、学习、心愿）、RSS 订阅，以及记忆、任务、连接器和设置。在其他 App 里用系统分享菜单选「奶蛙」，可以把图文或链接存进收藏。

收藏、空间和 RSS 订阅目前只保存在本机，按账号区分。

## 核心能力

- **对话与后台任务**：每个用户有一个路由 Agent，简单问题直接回答，耗时的事自动转成**后台任务**（Cloudflare Workflows），可以拆成子任务并行跑，做完再回到聊天里汇报。
- **云电脑**：每个任务可以按需分到一台用完即弃的 Linux 桌面（E2B + Chrome），在 App 里能实时看它操作，需要登录或验证时由你直接接手。
- **审批**：凡是替你发送、预订、购买或写入的操作，都要你点一下才执行。单个工具可以设为「总是允许」，子任务的审批也汇总在同一个列表里。
- **记忆与证件夹**：从聊天和任务结果里记住你的偏好、认识的人、常去的地方和习惯；内置证件夹存放护照、身份证、驾照、会员卡和地址供填表使用，每次读取都会写明用途并留下可查记录。
- **连接器与定时任务**：接入 Google 日历、Outlook、Gmail、Notion，并从手机同步 Apple 日历、提醒事项和健康数据；支持按所在时区准点运行的定时任务与推送通知。
- **按住说话**：语音转文字使用豆包 Seed-ASR，不可用时自动退回到 Apple 本地识别。

## 目录结构

- `ios/`：iOS App（SwiftUI，iOS 17+）。`xcodegen generate` 会根据 `project.yml` 生成 `Naiwa.xcodeproj`。
- `worker/`：主后端，Cloudflare Worker + D1 + Durable Objects + Workflows + R2。
- `worker/computer-template/`：任务云电脑用的 E2B 模板。
- `server/`：可选的独立 Node/Hono + SQLite 服务端（Docker、`fly.toml`、`render.yaml`）。
- `eval/`：聊天 agent 的评测工具（用 promptfoo 跑真实的 worker 提示词和工具，见 `eval/README.md`）。
- `assets/`：App 图标和贴纸。

## 自己部署

### 1. 后端（Cloudflare Worker）

需要一个 Cloudflare 账号，Workers 免费版就够用。

```sh
cd worker
npm install
cp wrangler.example.toml wrangler.toml   # 编辑 [vars]：APPLE_BUNDLE_ID、LLM_PROVIDER / LLM_BASE_URL / LLM_MODEL
npx wrangler login
./scripts/deploy-cf.sh                   # 创建 D1 和 R2，导入 schema.sql，然后部署
npx wrangler secret put LLM_API_KEY      # 以及下面按需添加的其他密钥
```

所有密钥都列在 [`worker/.dev.vars.example`](worker/.dev.vars.example) 里。聊天只需要 `LLM_API_KEY`，没配的话 worker 会以演示模式回复。其余每组密钥各开一个功能：Google 登录、语音输入、推送（APNs）、连接器（Microsoft、Composio）、云电脑（E2B）。

本地开发：把 `.dev.vars.example` 复制成 `.dev.vars`，然后运行 `npm run db:init:local && npm run dev`。

云电脑还需要先构建一次 E2B 模板：`cd worker/computer-template && npm install && E2B_API_KEY=… SANDBOX_API_KEY=… npm run build`。

### 2. iOS App

需要 Xcode 16+ 和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```sh
cd ios
cp Config/Local.xcconfig.example Config/Local.xcconfig   # 填你的 bundle ID、team ID 和 worker 地址
xcodegen generate
open Naiwa.xcodeproj
```

Apple 登录、推送通知和 HealthKit 需要 Apple 开发者账号，并给你的 bundle ID 打开对应能力。worker 的 `APPLE_BUNDLE_ID` 要和 `NAIWA_BUNDLE_ID` 一致。

真机分享扩展还需为主 App 和 `$(NAIWA_BUNDLE_ID).Share` 配置同一个 App Group，名称为 `group.$(NAIWA_BUNDLE_ID).life`。在 Apple 后台把变量替换为实际 bundle ID。

## 许可证

[MIT](LICENSE)
