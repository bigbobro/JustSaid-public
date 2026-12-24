<div align="center">

<img src="https://github.com/user-attachments/assets/b8b5f33c-ca2e-4f9e-9200-c3114b83d1db" width="96" height="96" alt="JustSaid 图标">

# JustSaid

**刚说的，在这儿。**

开源的 macOS 会议记录工具：本机实时转写，边开会边把讨论整理成表格、时间线和要点，会后用你自己的模型出纪要。

[下载最新版](https://github.com/bigbobro/JustSaid-public/releases/latest) · [更新日志](https://github.com/bigbobro/JustSaid-public/blob/main/CHANGELOG.md) · [反馈问题](https://github.com/bigbobro/JustSaid-public/issues) · [English](https://github.com/bigbobro/JustSaid-public/blob/main/README.en.md)

[![最新版本](https://img.shields.io/github/v/release/bigbobro/JustSaid-public?label=%E7%89%88%E6%9C%AC)](https://github.com/bigbobro/JustSaid-public/releases/latest)
![平台](https://img.shields.io/badge/macOS-15%2B%20%C2%B7%20Apple%20Silicon-lightgrey)
[![许可](https://img.shields.io/badge/%E8%AE%B8%E5%8F%AF-MIT-blue)](https://github.com/bigbobro/JustSaid-public/blob/main/LICENSE)

</div>

<div align="center">

https://github.com/user-attachments/assets/727ede23-8b84-4038-97d8-15843f28d2a2

</div>

## 它能做什么

- **本机实时转写。** 麦克风和系统声音两路同时转写，用本机运行的 Qwen3-ASR，会中转写不上传音频。
- **分得清谁在说。** 可选的本机区分发言人，把对方那一路的不同说话人标成「发言人 1」「发言人 2」。
- **边开会边整理。** 读实时小结了解刚才的讨论，看整场进展和分段小结回顾前因后果。适合的内容会整理成表格、时间线、关键数字、架构图或流程图。
- **持续关注一个问题（实验性）。** 在会中右栏的「视角」页添加，或从已回答的问题点「设为视角」。确认后从本场开头补看，随后跟进新发言。可随时暂停，散会后在「会中记录 → 我的视角」回看。
- **被点名时接得住。** 有人叫到你的名字，悬浮小窗提醒你，并告诉你刚才在聊什么。
- **答应的事有人记。** 会上说到的承诺和待办单独记下，标出归属和时限；会后进「我的待办」，可以在四象限里排轻重缓急。
- **开会就提醒。** 会议软件开始通话时，顶部弹出提醒，点一下开始记录；由提醒开始的记录默认只录这个会议软件的声音。
- **会后一页看完。** 散会后在本机把会中速记整理成完整转写，不上传录音；再生成纪要和行动清单。模型用你自己的 API Key，也可以直接用你的 ChatGPT 订阅。需要时可以改用你自己的云端识别服务精转。云端精转排队时，会议页会显示已经等了多久。

<table>
  <tr>
    <td width="50%"><img src="https://github.com/user-attachments/assets/e5447013-99ed-4c5f-a126-6bb4acee4cea" alt="会中页：分段小结里已经整理出表格和步骤，右边是补充记录和替你记下的事"><br><sub>会还没开完，表先出来了</sub></td>
    <td width="50%"><img src="https://github.com/user-attachments/assets/bb81e76a-7f3e-40df-8f40-217c5c846bd5" alt="首页：选好客户、项目和麦克风，打开点名提醒，点开始记录；下面是最近的会议"><br><sub>填好客户和项目就能开始，点名提醒也在这里开</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="https://github.com/user-attachments/assets/191ced50-d5c6-46a9-b642-519bdb726f04" alt="会议页：关键结论、待确认事项和行动清单"><br><sub>结论、没定的事和行动清单，一页看完</sub></td>
    <td width="50%"><img src="https://github.com/user-attachments/assets/ba2d15c2-5e52-49d8-b802-4599ff6758ec" alt="会议库：按天排列的会议，左边可以按状态、客户、项目和时间筛选"><br><sub>开过的会，按客户、项目或时间找</sub></td>
  </tr>
</table>

<sub>图中的会议都是示例。</sub>

## 下载与安装

需要 Apple Silicon 的 Mac，macOS 15 或更高版本。

1. 到 [Releases](https://github.com/bigbobro/JustSaid-public/releases/latest) 下载最新的 `JustSaid-<版本>-b<构建号>-arm64.dmg`。
2. 打开 DMG，把 `JustSaid.app` 拖到旁边的「Applications」。
3. JustSaid 由作者自签名，没有经过 Apple 公证，第一次打开会被 macOS 拦下：在「应用程序」里双击一次 JustSaid，在提示框点「完成」，再到「系统设置 → 隐私与安全性」的「安全性」一栏点「仍要打开」。不需要关闭 Gatekeeper，也不需要执行命令。
4. 第一次录制时，按系统提示允许麦克风和「屏幕与系统音频录制」。首次启动会提示下载本地识别模型（Qwen3-ASR 与 Silero VAD），点了「下载并安装」才会联网。

<details>
<summary>核对安装包（可选）</summary>

在 DMG 所在目录打开「终端」：

```sh
shasum -a 256 JustSaid-*.dmg
```

输出应与同一个 Release 页上 `.dmg.sha256` 文件里的值完全一致。DMG 根目录的 `VERSION.txt` 写着这个包对应的源码提交；到本仓库对应版本 tag 下的 `PUBLIC_EXPORT_MANIFEST.json` 里，`source_sha` 应与它相同。三处都对上，说明安装包出自这里公开的源码。

</details>

## 首次配置

应用不预置任何云端账号或密钥。会中速记和散会后的转写默认都用本地模型，装好就能用。会中总结、会后纪要和可选的云端精转用你自己的服务，在「设置」（`⌘,`）的「模型与服务」里按角色配置：

| 角色 | 需要准备什么 |
| --- | --- |
| 会中速记 | 不用准备，默认使用本地 Qwen3-ASR；「区分发言人」打开时会下载一个本机模型 |
| 会后转写 | 不用准备，默认「用会中速记」在本机整理；选「云端精转」时才需要下一行 |
| 会后精转（可选） | 火山引擎「豆包录音文件识别」的凭证，加一个你自己的 Cloudflare R2 存储桶，用来临时中转音频 |
| 会中快总结、会中慢总结 | OpenAI 兼容的对话模型服务（接口地址、模型名、API Key），或用你的 ChatGPT 订阅登录 |
| 会后纪要 | 同上，可以为每种用途分别选择渠道、模型和推理档位 |
| 会中和会后问答、视角（可选） | 共用问答模型，默认跟随会中慢总结，可单独配置 |

**用 ChatGPT 订阅：** 在「模型与服务」点「新建渠道」，「服务商」选「ChatGPT 计划用量」，点右下「保存」后再点「Continue with ChatGPT」在浏览器里登录，然后为各个角色选模型。总结和纪要计入你的 ChatGPT 计划用量；云端精转仍用上面单独配置的识别服务。

要用云端精转时，豆包录音文件识别与 Cloudflare R2 的申请步骤随包附在 DMG 根目录的 `docs/` 文件夹里，App 设置页「会后精转」里的「怎么申请」也能打开。密钥只保存在这台 Mac 的钥匙串里；建议给凭证只授予本应用需要的最小权限。

## 数据在哪里处理

| 环节 | 在哪里 | 说明 |
| --- | --- | --- |
| 录音与会中实时转写 | 本机 | Qwen3-ASR 在本机运行，会中音频不上传 |
| 散会后的转写（默认） | 本机 | 由会中速记整理而成，不上传录音 |
| 区分发言人 | 本机 | 可选，模型在本机运行 |
| 声纹认名（实验性） | 本机 | 主动登记，档案和声音比对只在本机，朗读录音不保存 |
| 回声消除 | 本机 | 会中和会后各做一次，原始录音保留 |
| 会议资料 | 本机 `~/JustSaid/meetings` | 录音、转写、纪要和笔记按会议分文件夹保存，可以直接备份或删除 |
| 会中总结、会后纪要 | 你配置的模型服务或 ChatGPT | 发送转写文本。生成纪要时还会参考补充记录。 |
| 会中和会后问答（可选） | 你配置的问答模型 | 发送问题和本场转写，还可能带上话题、补充记录、最近 5 轮问答和同项目之前的纪要。会后提问会跳过已排除的原话，存进补充记录的内容仍可能随记录发出。明确要求联网时，支持搜索的渠道可查询网页。 |
| 视角（可选） | 同一个问答模型 | 确认添加后，分批发送问题、本场转写片段、先前判断和要点。不会搜索网页。补看已有发言时，即使没有新发言也可能计费。 |
| 云端精转（可选） | 你的 R2 存储桶和识别服务 | 录音临时上传，识别结束后由 JustSaid 删除中转对象；精转中断时，读取地址约一天后失效，到时也会删。没删掉不影响会后处理，会议页会提示，App 在启动时、存储设置保存后和运行期间定时自动再删；可按 R2 教程给存储桶设一条 3 天自动删除规则兜底 |
| API Key 与 ChatGPT 登录 | 本机钥匙串 | 两者分开存放 |
| 检查更新 | 本仓库的公开更新清单 | 不发送会议内容或系统信息 |

由提醒开始的记录默认只采集该会议软件的系统声音（浏览器里的会议采集整个浏览器）；按 App 采集失败时改为采集全部系统声音并提示。手动开始的记录采集全部系统声音。各服务对数据的保留规则以你所选服务商和账号设置为准。

<details>
<summary>更多功能</summary>

- **点名提醒。** 在「设置 → 点名提醒」添加名字或昵称，只在录制中生效；复用本机实时转写，有几秒延迟，也可能漏认。悬浮显示可选侧边吸附、悬浮小窗或关闭；强提醒会单独显示名字与「知道了」，关闭悬浮显示时也能用。会中左侧栏的「点名」按钮可以暂停或恢复提醒。
- **补充记录与标记重点。** 可以随手记一句，或用快捷键标记当前时刻。会中、会后都可以逐条删除补充记录，10 秒内能撤销。
- **分享问答和视角。** 在一条回答或视角判断上点「存为补充记录」，这条记录就会随会议包导出，下次生成纪要也会参考。没存的问答和视角记录只保存在会议文件夹里，不随会议包导出。
- **闲聊不进纪要。** 录制中点「实时转写」标题右边的「闲聊」或按 `⌥⌘X` 开始，再按一次结束；这段照常录音和转写，只是不进纪要。会后也可以在「完整转写」里把某几段设为不进纪要。
- **认名。** 散会整理出转写后，从对话里找出谁是谁（自我介绍、被人叫到名字），附上原话作证据；文字建议只有在你点「采纳」后才会改名。
- **本机声纹认名（实验性）。** 在「模型与服务 → 会中速记」下载声纹模型，在「声纹管理」朗读登记本人。核对发言人时可另行登记熟人，之后可自动显示昵称。识别可能出错，可手动纠正、暂停或忘记。
- **会议页三个页签。** 在「这场会」看纪要、勾待办、跳回原话，在「完整转写」核对发言人，在「会中记录」回看会中整理、补充记录、问答和视角。
- **散会后接着问。** 有了完整转写，在会议页点「问这一场」或按 `⌘J`。回看问答免费，每次提问都会用你选的问答模型，可能产生费用。
- **会议库。** 按时间排列，支持全文搜索、按客户和项目归类、导出会议包。
- **导入录音。** 已有的音频或视频文件（mp3、m4a、wav 等）直接拖到首页，选本机转写或云端精转，再生成纪要。
- **我的待办。** 手工新增，或从会议页的「待办候选」核对后加入；按今天、逾期、待补全等智能视图或客户、项目查看，列表和四象限之间切换。
- **词典与新词候选。** 维护常用专名和它们的不同叫法，用于精转与纪要；生成纪要时发现的新专名先进「新词候选」，由你决定是否并入。

</details>

## 应用更新

在 JustSaid 菜单里选「检查更新…」，或在「设置 → 通用 → 应用更新」打开自动检查。发现新版后由你决定安装：选「立即安装并重启」会马上换成新版，选「稍后」会在下次主动退出 App 时安装（关闭主窗口只是转到后台，不算退出）。录制、会后处理、导入或模型准备进行中时，更新会提示等它们完成后再试。1.0.3 及更早版本需要先从 Releases 手动安装一次带更新功能的版本。

## 已知限制

- **每次更新后会再要一次钥匙串授权。** 更新后，macOS 可能再次请求访问已保存的 API Key 或 ChatGPT 登录，并要求输入登录钥匙串密码。请在系统弹窗里允许；即使之前选过「始终允许」，下次更新仍可能再问。如果误点了「拒绝」，重新保存一次或重启 JustSaid 后再允许即可，已保存的密钥不会丢。
- **没有经过 Apple 公证。** 第一次打开需要按上面的步骤在「隐私与安全性」里允许。
- **只支持 Apple Silicon、macOS 15 及以上。**
- **点名提醒有延迟。** 依赖实时转写，通常晚几秒，也可能漏认名字。

## 从源码构建

本仓库使用 Swift Package Manager。在 Apple Silicon、macOS 15 及以上、装有 Xcode 命令行工具的机器上：

```sh
swift package resolve
swift build --build-system native --product JustSaid
```

构建产物是未打包的可执行文件；Releases 上的 DMG 才是打包并签名后的版本。

<details>
<summary>依赖与本仓库的范围</summary>

依赖固定版本的 sherpa-onnx、Sparkle、WebRTC Audio Processing、transcribe.cpp 与 FluidAudio（只编入区分发言人用到的部分）。SwiftPM 会从独立的 `deps-webrtc-apm-2.1` Release 下载约 1.25 MB 的 arm64 静态 XCFramework，以及从 `deps-transcribe-cpp-0.4.0-js1` Release 下载 transcribe.cpp 0.4.0（含 ggml，MIT，打了一个 ggml-metal 本地补丁）编成的 arm64 动态 XCFramework，同样校验锁定的 SHA-256；下载 App 时仍选 App 版本的 DMG。

这里是作者从开发仓库中选定并导出的产品源码：应用本体与它的两个库。功能验证夹具、内部研发记录和真实会议材料不在其中。每次导出都会生成 `PUBLIC_EXPORT_MANIFEST.json`，记录对应的源码提交与文件清单；导出边界见 `docs/publication/PUBLIC_SCOPE.md`。请不要向本仓库提交录音、凭证、签名材料或任何会议数据。

</details>

## 反馈

使用问题和建议请到 [Issues](https://github.com/bigbobro/JustSaid-public/issues) 提交，附上「设置」页底部显示的版本与构建号；不要附带 API Key、Access Key 或完整录音。

## 致谢

感谢 [Linux.do](https://linux.do) 社区的交流、反馈与支持。

也感谢 JustSaid 所依赖的开源项目，包括 Qwen3-ASR、sherpa-onnx、transcribe.cpp、ggml、Silero VAD、FluidAudio、NVIDIA Nemotron 3 Diarization、Sparkle 与 WebRTC Audio Processing。

## 许可

源码以 MIT 许可发布，见 [LICENSE](https://github.com/bigbobro/JustSaid-public/blob/main/LICENSE)。第三方组件与本地模型的许可见 `Support/ThirdPartyNotices.txt` 与 `Support/ThirdPartyLicenses/`。
