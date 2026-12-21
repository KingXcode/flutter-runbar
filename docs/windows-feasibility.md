# Runbar Windows 端可行性分析

评估日期：2026 年 11 月 12 日。代码基线：`8ee2179`，当前 Mac 功能版本为 `0.20.0`。目标是在保留现有 macOS 原生端的同时，增加可独立使用和维护的 Windows 客户端。

## 结论与建议

**技术上可行，适合分阶段实施。建议先用 Flutter Windows、Dart 业务层和小型 Win32 原生模块验证核心能力，再确定正式技术栈。** 第一轮验证应集中在可靠管理进程树、持续写入和浏览大日志，以及 Flutter 工具的交互控制。

可直接共用的主要是诊断 Skill、VS Code 插件的大部分 JavaScript、MCP 和 Bridge 的协议约定，以及测试场景。现有 SwiftUI、AppKit 界面需要重新实现，Swift 业务代码则主要提供算法、数据结构和行为参考。不能把本次工作估算成更换构建目标或给现有工程增加一个平台。

如果 Windows 原生控件与系统交互优先，且有稳定的 C# 维护能力，C# 与 WPF 或 WinUI 3 是强替代方案。UI 框架的最终选择以同一 Windows 机器上的进程和日志原型结果为依据。

当前结论来自源码核对与官方平台资料，尚不包含 Windows 编译、安装或端到端测试结果。下文的周期是工程初估，需在原型完成后修订。

## 首发范围与假设

| 项目 | 首轮评估基线 |
| --- | --- |
| 系统与架构 | Windows 11 x64；Windows 10、ARM64 单独扩展验收 |
| 使用方式 | 当前用户的普通桌面应用，支持托盘常驻；默认不要求管理员权限 |
| 目标任务 | 本机项目命令、Flutter Debug 运行、日志、网络记录、AI 诊断和 VS Code 调试 |
| Mac 端 | 继续保留 `macos/` 原生实现，Windows 开发不要求先重写 Mac |
| 数据 | 两端分别保存本地数据；协议和可移植数据格式保持兼容 |
| 命令环境 | 首期明确支持一种 Windows shell，建议从 `cmd.exe` 起步；PowerShell 按版本追加 |
| 日志编码 | P1 完整文本功能先以 UTF-8 验收；其他编码保留原始字节并明确能力限制 |
| 远程环境 | WSL、SSH、容器及跨电脑调试不计入第一版 |
| 分发 | 先验证普通桌面安装方式和干净机器运行，再确定正式安装器；商店上架单独评估 |

Windows 11 x64 是缩小首发范围的选择。Flutter 官方目前列出 Windows 10、11 的 x64 和 ARM64 支持；附带抓包引擎、原生模块与插件仍需各自验证。开发和构建需要 Windows 上的 Visual Studio 及 C++ 桌面开发工作负载，现有 Mac 构建链不能直接生成可验收的 Windows 产品。[Flutter 支持平台](https://docs.flutter.dev/reference/supported-platforms)、[Windows 开发环境](https://docs.flutter.dev/platform-integration/windows/setup)

## 当前功能的迁移判断

阶段标记：P0 为技术原型，P1 为可用首版，P2 为调试与 AI 接入，P3 为代理抓包和高级功能，P4 为正式分发加固。

| 功能 | 可保留的内容 | Windows 需要实现或验证的部分 | 建议阶段 |
| --- | --- | --- | --- |
| 项目列表、命令预设、运行历史 | 配置概念、会话状态、交互规则 | 新 UI、Windows 路径和平台命令模板 | P1 |
| 多项目并行运行 | 每项目一条活动命令、会话隔离 | Win32 启动、Job Object、句柄与退出收尾 | P0、P1 |
| 前置主命令后置工作流 | 工作流模型、变量和失败分支语义 | zsh 脚本生成器改为对应 Windows shell 实现 | P3；P1 先运行单条命令 |
| 实时与历史日志 | 原始字节、时间索引、增量解析、磁盘查询算法 | 编码处理、新日志控件、选择复制、滚动和换行 | P0、P1 |
| 日志筛选与全文搜索 | 有界读取、命中索引、取消和增量更新规则 | Dart 或 C# 实现及 Windows 文件行为测试 | P1 |
| 托盘、全局快捷键、窗口唤起 | 用户交互和配置 | 托盘生命周期、热键冲突、DPI、窗口前置限制 | P1 |
| Flutter 热重载与热重启 | `r/R` 控制及能力检测规则 | `.bat` 启动链、stdin、管道或控制台语义 | P0、P1 |
| Flutter 分离运行 | 已有 detached 状态定义 | 与 Job 生命周期和代理生命周期协调 | P3，单独验收 |
| 关联已有 Flutter App | VM Service、PID 校验、日志订阅协议 | Windows 应用识别与认证地址发现 | P2 先支持手动地址，自动发现后补 |
| DevTools HTTP 采集 | 请求模型、正文分页、缓存和筛选规则 | Windows SDK 路径、VM/DDS 连接、存储适配 | P2 |
| 代理 HTTP 与 WebSocket | Python addon 大部分事件处理、数据库结构、UI 语义 | Windows 引擎、进程回收、证书和文件控制通道 | P3 |
| WebSocket 发送和连接筛选 | 连接 ID、发送确认、缓存和检索语义 | 活动连接检查、超时、关闭和重复发送验证 | P3 |
| MCP | 工具名称、参数、返回格式、分页和只读边界 | Windows HTTP 宿主、凭据权限、独立数据快照 | P1 日志接口，P2 HTTP，P3 WebSocket |
| 诊断 Skill | Markdown 指令及工具使用流程 | Windows 安装说明、功能可用性说明和安装器 | P1 手动安装，P2 向导 |
| VS Code 插件 | JavaScript、短时票据和 Dart attach 流程 | Windows 路径、平台限制、Bridge 宿主和编辑器定位 | P2 |
| AI 客户端一键配置 | 备份、保留其他配置、只管理 Runbar 条目的规则 | 各客户端 Windows 路径、JSON/TOML 转义和权限 | P2，逐个客户端验收 |
| 更新与分发 | 版本比较和哈希校验的设计 | Windows 安装器、签名、文件占用和平台更新通道 | P1 手动安装，P4 升级闭环 |
| 清空 macOS App 沙盒 | 功能目的可供后续参考 | Windows 没有对应的 macOS 容器语义 | Windows 版不提供同名操作 |

当前网络能力有两条来源：DevTools 的 HTTP 采集，以及代理的 HTTP/WebSocket 采集。现有 MCP 的 HTTP 工具读取 DevTools 缓存，WebSocket 工具读取代理缓存，代理 HTTP 尚未接入 MCP。Windows 对齐时应保持这一边界；扩充代理 HTTP 的 MCP 接口属于另一个功能变更。[现有 MCP 数据范围](mcp-service.md#websocket-消息与增量读取)

## 技术选型

| 方案 | 对本项目的优势 | 主要成本与限制 | 判断 |
| --- | --- | --- | --- |
| Flutter Windows 加 Dart 和 Win32 模块 | 符合维护者的 Flutter 开发背景；UI、JSON、HTTP、VM Service 与查询逻辑可放在熟悉的技术栈中 | Swift 业务层需要移植；长日志展示和进程控制需要专门实现与验证 | 默认候选，先做 P0 |
| C# 与 .NET 10 加 WPF | Windows 工具型应用、后台任务和 Win32 互操作可集中维护 | 引入 C#、XAML 技能；现有 UI 和多数业务代码仍需重写 | 有 C# 维护者时很合适 |
| C# 与 .NET 10 加 WinUI 3 | Windows 原生视觉和 Windows App SDK 集成 | 分发与运行时要纳入设计；托盘和进程管理仍需要系统适配 | 原生视觉优先时评估 |
| Tauri 2 加 Rust 和 Web UI | 后台流式 I/O、数据库和平台适配边界清晰 | 同时维护 Rust 与 Web 前端；需控制 IPC 和 DOM 更新量，依赖 WebView2 | 有相应团队经验时可选 |
| Swift Windows | 部分纯模型与解析逻辑有机会抽出共享 | SwiftUI、AppKit、Apple Network 等不能原样迁移；还要另选 Windows UI | 不作为首版主路线 |

截至评估日，.NET 10 是仍受支持的 LTS，官方支持期至 2028 年 11 月 14 日。WPF 仅用于 Windows；WinUI 3 是 Windows App SDK 的原生 UI 框架。Swift 已有官方 Windows 工具链，语言本身并非阻碍，阻碍来自当前仓库的框架与系统绑定。[.NET 支持政策](https://dotnet.microsoft.com/en-us/platform/support/policy)、[WPF](https://learn.microsoft.com/en-us/dotnet/desktop/wpf/overview/)、[WinUI 3](https://learn.microsoft.com/en-us/windows/apps/winui/winui3/)、[Swift Windows](https://www.swift.org/install/windows/)

Tauri 的 Windows 环境使用 WebView2，也需要原生构建工具。其更新签名能力不能替代 Windows 安装包的代码签名。以上适配判断来自项目需求，未对各框架做性能排名。[Tauri 前置条件](https://v2.tauri.app/start/prerequisites/)、[Tauri 更新插件](https://v2.tauri.app/plugin/updater/)

## 建议的内部结构

首期在一个用户级桌面应用中划分模块：UI、会话管理、日志与网络存储、查询引擎、Windows 系统适配。MCP 与 VS Code Bridge 是同一会话模型的两个入口，不能各自保存另一套运行状态。

```mermaid
flowchart TB
    UI[Windows 界面与托盘] --> Session[项目与会话管理]
    Session --> Runner[Win32 进程与系统适配]
    Runner --> Storage[原始日志与网络缓存]
    Session --> Capture[VM Service 与代理采集]
    Capture --> Storage
    UI --> Query[分页与检索引擎]
    Query --> Storage
    AI[AI 客户端与 Skill] --> MCP[MCP 只读服务]
    MCP --> Query
    MCP --> Session
    VSCode[VS Code 插件] --> Bridge[本机 Bridge]
    Bridge --> Session
    VSCode --> Dart[Dart 调试器与 Flutter VM]
```

Flutter 方案中，大文件扫描、JSON 正文处理和检索应使用长期运行的后台 isolate 或原生后台模块；UI 只接收有界的可见窗口和批次更新。原始日志持续落盘，UI 可以合并刷新，落盘失败则必须进入明确错误状态，不能把丢弃日志隐藏成显示优化。[Flutter 后台 isolate](https://docs.flutter.dev/perf/isolates)

这里的后台模块不等于 Windows Service。当前需求围绕登录用户的项目、编辑器和桌面；首期保持模块可测试即可。关闭窗口并隐藏到托盘仍可由同一进程完成。若未来明确要求退出 UI 进程后仍持续运行，再设计独立用户级后台进程、IPC、崩溃恢复和升级协调。

仓库继续保留 `macos/`、`extensions/` 和 `skills/`。Windows 客户端增加独立工程目录；后续可新增共享协议与测试样例目录，用同一批脱敏样例检验两端。提取共享文件时同步修改 Mac 打包路径，避免另存两份逐渐分叉。

## 核心难点与处理原则

### 进程树与交互命令

现有执行器默认 `/bin/zsh`，底层通过 POSIX 进程组、管道和信号管理运行。Windows 建议每次运行建立一个 Job Object，挂起创建根进程，加入 Job 后再恢复。必须验证 Flutter、Node、Gradle、MSBuild 的真实后代关系、嵌套 Job 和失败收尾。仅保存 PID 或调用一次 kill 不足以实现当前产品的任务隔离。[当前执行器](../macos/Sources/RunbarCore/ProcessRunner.swift#L67)、[当前 C 后端](../macos/Sources/RunbarProcess/process.c#L119)、[Windows Job Objects](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects)

温和停止和强制停止要分开实现。`CTRL_C_EVENT` 不能定向指定进程组，`CTRL_BREAK_EVENT` 也有共享控制台条件，不能机械映射现有 SIGINT、SIGTERM、SIGKILL 阶段。先验证控制台 helper 或 ConPTY 的实际行为，超时后再终止所属 Job。[Windows 控制台事件](https://learn.microsoft.com/en-us/windows/console/generateconsolectrlevent)

普通命令可以先使用重定向管道。确有终端需求时再接 ConPTY，并明确区分管道采集的原始字节与终端转写记录；ConPTY 不能保证提供原程序 stdout 的逐字节副本。输入和输出通道需要独立处理，避免阻塞导致死锁。[重定向管道](https://learn.microsoft.com/en-us/windows/win32/procthread/creating-a-child-process-with-redirected-input-and-output)、[ConPTY 会话](https://learn.microsoft.com/en-us/windows/console/creating-a-pseudoconsole-session)

“分离运行”要单独设计。若 Job 设置关闭最后句柄即终止成员进程，Flutter 执行 `d` 后仍可能被 Runbar 收尾逻辑杀掉；进程加入 Job 后也不能直接移除关联。该功能未通过所有权转交和异常退出验证前，首期隐藏。[当前分离控制](../macos/Sources/RunbarCore/FlutterRunControls.swift#L3)

命令记录应包含 shell 类型。Windows 的 `.bat/.cmd`、路径引号、环境变量、PATH 分隔符与 zsh 不同；旧命令可以导入供用户查看，但不能自动当成可执行的 Windows 命令。PowerShell 7 不能假定已安装，不通过修改全局执行策略来实现默认工作流。[CreateProcessW](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-createprocessw)

### 大日志与编码

应保留现有的增量读取、磁盘索引、有限窗口、搜索取消和完整原始记录。Windows 全量文本控件、Flutter 的无限增长字符串或一次性加载全部历史都不能替代这套设计。

当前 Mac 性能记录是在 Apple Silicon 上，以约 20 MB 初始日志和约 20 KB/s 追加量测得的主线程延迟；不能推导 Windows 吞吐或内存指标。P0 先复现该负载，再增加 500 MiB 历史日志、10 MiB 单行、突发写入和多项目并发，记录原始字节完整性、内存趋势、界面响应和查询取消时间。[已有性能记录](performance/live-log-results.json)、[日志查询设计](log-query.md)

Windows 工具输出可能使用 UTF-8 或本地代码页，PowerShell 版本也会影响输出。建议每个会话记录编码选择，保留原始字节及偏移，显示解码不覆盖源文件。跨块中文、Emoji、ANSI、回车刷新、无换行输出都要进入样例集。[PowerShell 字符编码](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_character_encoding)

现有 MCP 日志搜索按 UTF-8 字面量匹配原始字节，不能直接用于 GBK 日志。建议 P0、P1 对 UTF-8 提供完整显示、筛选及 MCP 文本读取和搜索；非 UTF-8 输出仍保存原始字节，但明确提示文本能力暂不支持，不能把无法匹配误报成没有错误。后续增加其他编码时，应实现编码感知查询或维护解码视图到原始字节区间的映射，不得把转码后文件的偏移当作原始日志偏移返回。工具说明、Skill 和分页样例同时更新。[现有 MCP 搜索实现](../macos/Sources/RunbarCore/RunbarMCPDataSource.swift#L222)

### Flutter 监听与调试

优先支持 Runbar 自己启动的 Flutter 任务：从启动输出取得完整认证地址，并核验 VM 与会话的关系。已有 App 的关联先支持用户选择目标和手动粘贴地址，再评估 Windows 进程、端口及 DDS 发现；发现一个监听端口不等于取得 VM 认证地址。

热重载和热重启沿用现有能力条件。Runbar 自己启动的任务由原 Flutter 工具编译；关联 App 只有在原 IDE 或 Flutter 工具仍提供编译服务时才能热更新，独立的 VM 连接不能替代编译器。[现有热更新边界](../macos/Sources/RunbarCore/ApplicationFlutterControls.swift#L3)、[应用监听规则](application-attachment.md)

MCP 与 VS Code Bridge 是两套不同接口。插件当前在 `extension.js` 拒绝非 macOS，`bridge.js` 只接受 `/` 开头的路径，Windows 还缺少 Bridge 宿主。适配需覆盖盘符、大小写、中文空格、URI 唤起、新窗口接力、工作区信任和失效票据；仅移除平台判断不足以完成连接。[插件平台限制](../extensions/runbar-vscode/extension.js#L61)、[路径校验](../extensions/runbar-vscode/bridge.js#L65)

### 网络采集与代理

DevTools 采集优先沿用已实现的 HTTP profiling 调用和缓存语义；目标必须提供相应调试能力。当前 Runbar 的 DevTools 代码未实现 WebSocket 采集，不能把官方 DevTools 的完整能力直接算作现有 Runbar 功能。[现有采集实现](../macos/Sources/RunbarCore/NetworkCapture.swift#L86)、[DevTools 网络工具](https://docs.flutter.dev/tools/devtools/network)

mitmproxy 官方提供 Windows 安装器和独立二进制，代理方案具备可行基础；独立二进制启动时可能需要解压临时文件，须验证冷启动、临时目录和安全软件环境。现有锁文件只有 Mac 引擎，Windows 需要独立固定版本、架构和哈希，不复用 `.app` 内部布局。[mitmproxy 安装说明](https://docs.mitmproxy.org/stable/overview/installation/)、[当前引擎锁文件](../macos/scripts/proxy-engine.lock.json)

Python addon 可以复用事件处理逻辑，但宿主退出检测必须改造：目前 `watch_parent` 依赖 `os.getppid()` 变化，Python 文档说明 Windows 父进程退出后仍返回原 PID。Windows 应用需通过 Job、父进程句柄或控制通道管理代理的存活。[当前看门狗](../macos/Resources/ProxyCapture/runbar_capture.py#L158)、[Python getppid](https://docs.python.org/3/library/os.html#os.getppid)

代理环境变量只影响愿意采用它们的网络库。Windows 版本仍不能承诺自动抓到所有进程、原生网络库或具有证书固定的 HTTPS 流量。首期保持按任务设置代理、HTTPS/WSS 默认透传、解密由用户开启并配置信任的方式；证书管理用 Windows 机制重新实现。WebSocket 主动发送继续只属于用户界面，MCP 保持只读。[当前代理边界](proxy-capture.md)、[mitmproxy 证书说明](https://docs.mitmproxy.org/stable/concepts/certificates/)

### MCP Skill 与数据兼容

MCP 查询层已有数据目录和快照回调，是可复用的模块边界。Windows 需要新的监听与凭据实现，同时保留回环监听、Host/Origin 检查、Bearer 鉴权、队列和响应上限。P1 先提供来源、会话和日志的五个接口，后续补 HTTP 三个和 WebSocket 四个；工具列表只公布已经实现的能力，Skill 明确阶段差异。[查询层](../macos/Sources/RunbarCore/RunbarMCPDataSource.swift#L35)、[MCP 接口定义](../macos/Sources/RunbarCore/RunbarMCPProtocol.swift#L15)、[MCP 传输规范](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports)

Skill 本体保留一份，接入说明增加 Windows 分支。安装器要验证盘符路径、用户目录和自定义配置位置，不能沿用 `/` 前缀判断与 POSIX 权限；Windows 令牌文件使用当前用户的访问控制。客户端配置格式和发现路径按各客户端实际 Windows 版本验证，不假设与 Mac 相同。

JSON 和 SQLite 结构可以作为兼容目标，但需要明确 schema 版本、日期单位、字符串 ID、原始字节偏移和缺失字段含义。Mac 绝对路径、App Bundle 标识、shell 命令和活动 PID 不能直接成为 Windows 可运行配置。跨端历史导入应使用一致性快照或导出包，重新绑定源码路径；两端不共同写入同一个活动数据库。Windows 文件占用和替换语义另测。[会话模型](../macos/Sources/RunbarCore/Models.swift)、[网络缓存](../macos/Sources/RunbarCore/NetworkStore.swift)、[WebSocket 缓存](../macos/Sources/RunbarCore/ProxyWebSocketStore.swift)

活动缓存建议放在本机 LocalAppData 下的 Runbar 数据目录，即使项目位于网络盘，也不把缓存放到 UNC、SMB 或双机同步目录。现有 WebSocket 数据库使用 WAL，SQLite 明确不支持在网络文件系统上使用 WAL。[SQLite WAL 限制](https://www.sqlite.org/wal.html)

### 安装升级与两端发布

先提供不依赖开发 SDK 的普通桌面安装包，验证运行库、SQLite 和抓包引擎齐全。正式安装器、签名和自动更新需要 Windows 专用流程；更新时先完成任务停止与日志保存，再交由外部安装器处理被占用文件，保留用户数据并验证失败恢复。MSIX 或商店可作为后续路线，不能仅凭打包格式判定任意命令和代理引擎的全部兼容性。[Flutter Windows 分发](https://docs.flutter.dev/deployment/windows)

**Windows 单独发版不能直接替换仓库现有的 latest。** Mac 客户端固定查询 `/releases/latest`，只解析 `v版本+整数` 标签，并只选择名称匹配的 macOS 安装包。规范命名的 Windows 包不会被误装，但 Windows-only Release 若占据 latest，会造成 Mac 提示有更新却没有可用包；不同标签格式还会触发解析失败。[版本与资产解析](../macos/Sources/RunbarCore/AppUpdates.swift#L64)、[更新提示判断](../macos/Sources/FlutterRunbar/AppUpdateView.swift#L34)

初期 Windows 使用独立的平台更新清单和发布标签，发布时显式不设为 latest，或使用预发布通道；仓库 latest 继续指向有效 Mac 稳定包。未来若统一发布，必须在同一版本的 Mac 与 Windows 包都构建验证完毕后再公开，不能用旧 Mac 包改名凑齐资产。现有 Mac 发布脚本包含 codesign、lipo 和 Mac 文件名校验，Windows 需要自己的构建发布入口。

## 原型验证与准入条件

建议投入 **1 至 2 人周**做 P0，输出可运行的 Windows 原型、可复现测试数据和测量报告。测试只使用自建项目及本地网络服务。

| 验证项 | 必须满足的结果 |
| --- | --- |
| 实际工具启动 | 中文和空格路径下运行 Flutter/FVM、Node 与一个多层子进程测试任务，命令与退出码对应正确 |
| 多任务与停止 | 停止 A 不影响 B；根进程提前退出、忽略中断、管道未关和崩溃收尾均有确定结果 |
| 日志完整性 | 管道模式落盘字节与测试发送端一致；显示限流不丢原始日志；磁盘写入失败可见 |
| 大文件查询 | 完成 500 MiB 历史、10 MiB 单行和多项目持续追加测试；内存不随历史总量持续线性增长，查询可取消 |
| UI 可用性 | 滚动、选择复制、搜索跳转、换行、托盘和 DPI 可用；在约定硬件上记录 P95 延迟，P0 后确定正式数值门槛 |
| Flutter 控制 | Debug 任务热重载与热重启成功；原工具不可用时显示能力不可用，不假报成功 |
| 干净环境 | 没有 Flutter、Xcode、Python 开发环境的 Windows 测试机可启动 Runbar；执行某类项目命令时才要求对应工具链 |

P0 另设有限时间检查 MCP 客户端连接、VS Code URI 接入方式和 Windows 代理引擎能否独立启动；这些属于依赖验证，不把完整链路纳入 1 至 2 人周的完成门槛。发现阻断时单列追加验证投入，并重新估算后续阶段。

P2 正式验收 MCP 鉴权、历史读取和 VS Code 附加到预期 VM。P3 正式验收本地 HTTP、HTTPS/WSS 透传与授权解密、WebSocket 采集和一次主动发送及回包，同时覆盖私有文件控制通道的 UTF-8、原子替换、超时，以及宿主退出后代理正确收尾。

若 Flutter 的日志交互未达标，应先判断是算法、控件或跨层数据传递的问题，再用相同数据评估 C# 对照原型；不可通过缩减历史或丢日志来宣布通过。

## 实施阶段与投入估算

以下为一名熟悉 Flutter、能够实现 Win32 适配的开发者全职投入，并有 Windows 测试机和阶段性测试支持时的人周估计。范围包括开发与模块测试，不包括证书采购等待、商店审核、完整 WSL/远程支持、ARM64 全面适配和大量业务项目兼容排查。

| 阶段 | 交付范围 | 估计投入 |
| --- | --- | --- |
| P0 技术原型 | 进程树、日志、Flutter 交互、基本启动试验；限时检查 MCP/Bridge/代理依赖 | 1 至 2 人周 |
| P1 可用首版 | 项目、单条命令、并行任务、可靠停止、历史日志和搜索、托盘、基本热更新、日志 MCP、手动 Skill 安装与安装包 | 3 至 5 人周 |
| P2 调试与 AI | 手动关联 App、DevTools HTTP、VS Code Bridge、HTTP MCP、逐个客户端安装配置 | 2 至 4 人周 |
| P3 代理与高级能力 | 代理 HTTP/WebSocket、连接及正文筛选、发送、WebSocket MCP、证书交互、工作流和分离能力验收 | 3 至 5 人周 |
| P4 分发加固 | 签名与升级闭环、Windows CI、干净机和长期运行回归、两端发布兼容 | 1 至 2 人周 |

合计约 **10 至 18 人周**；预留 20% 至 30% 的平台适配与回归余量，规划约 **12 至 24 人周**。在上述单人全职假设下，P0 加 P1 的可用首版可先按约 **5 至 9 周**规划，已含上述余量。多人并行不能简单按人数除工期，进程、数据模型和协议仍有依赖。

主要增量成本来自 Windows 构建与测试环境、安装包签名和维护测试矩阵。若每名维护者都要同时掌握 Swift、Dart/C++ 或 C#/XAML，长期成本会高于首版开发；共享协议样例和双端回归是控制后续分叉的重要投入。具体证书、CI 和硬件费用应在工具链确定后按实际方案询价。

## 风险与阶段决策

| 风险 | 影响 | 处理与决策 |
| --- | --- | --- |
| 停止遗漏后代或误伤无关进程 | 项目任务失控、日志不完整 | P0 验证 Job 与控制台方案，未通过不进入功能扩展 |
| 分离运行与自动回收冲突 | 本应保留的 Flutter App 被结束 | 单独定义所有权，未验收不开放该功能 |
| 大日志使主线程阻塞 | 工具在主要使用场景不可用 | 有界窗口和后台查询，同数据比较候选 UI |
| 编码转换破坏原始偏移 | 搜索漏报或 MCP 返回错误位置 | 明确编码能力，保留原始字节，转码索引维护偏移映射 |
| 自动发现无法取得 VM 认证地址 | 已运行 App 无法一键连接 | 先提供手动地址和 PID 核验，逐步补发现能力 |
| 代理没有覆盖目标网络栈 | 用户误以为没有请求 | 明示 DevTools、代理和目标能力，提供本地验证示例 |
| 旧 Mac 更新器被 Windows 发布影响 | Mac 用户更新报错或无包 | Windows 独立通道，新增资产选择回归样例 |
| 两端相同工具返回不同语义 | Skill 结论和历史查询不一致 | 共享协议、样例和兼容测试；平台差异显式表达 |
| Windows 文件锁和权限差异 | 更新、缓存清理或配置写入失败 | 测试句柄关闭、用户级 ACL、备份与恢复；不默认提权 |

建议下一步只实施 P0。P0 结束时确定 UI 技术栈、首发 shell、日志性能门槛、代理引擎分发方式和可靠停止方案，再把 P1 拆为开发任务。Windows 10、ARM64、自动 App 发现、分离运行及远程环境保留为明确的范围决策，避免首版在未验证的兼容性上扩张。
