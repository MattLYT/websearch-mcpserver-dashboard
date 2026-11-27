# Windows 原生实例维护

本机正式实例由本项目独立维护。生产入口为 `http://127.0.0.1:8348/mcp`，控制台为 `http://127.0.0.1:8348/dashboard/`；只绑定 loopback。

隔离验收时，用独立端口和独立数据副本启动候选程序，并传入 `-no-shortcuts`，避免验收进程同步当前用户的桌面或开始菜单快捷方式。

## 位置与数据边界

| 内容 | 位置 | 维护约定 |
| --- | --- | --- |
| 源码基线 | `codex/operate-dashboard` 提交 `5d1d308`，正式控制中心为内嵌 Operate 桌面界面 | 正式二进制从已验证的本地源码提交构建，构建来源与验收见下文 |
| 运行配置 | `runtime/config/config.yaml`、`runtime/config/dashboard.yaml` | Git 忽略；凭证只通过当前用户的 Windows 环境变量注入，密钥覆盖文件留在受 ACL 保护的 runtime |
| 程序与依赖 | `runtime/bin/v3.10.9+local.operate.4/`、`runtime/bin/pwsh-7.6.9/`、`runtime/bin/qpdf-12.4.2/` | WebSearch 为本地构建的 Windows x86_64 HTTP daemon，PDFium 和许可证取自官方 v3.10.9 包；脚本继续使用项目内 PowerShell，qpdf 由启动脚本加入子进程 PATH |
| 持久数据 | `runtime/data/` | Dashboard/调用记录、搜索缓存、抓取正文与备份均在此；不要与 Docker 卷并行打开 SQLite |
| 运行日志 | `runtime/logs/` | 服务 stdout/stderr、监督与停止请求状态 |
| 迁移与原生备份 | `D:\CodexBackups\websearch-mcpserver\` | 仅当前用户与 SYSTEM 可访问；回退和备份说明见验收记录 |

`runtime/` 已加入 `.gitignore`。不要把运行 YAML、密钥、数据库、抓取文件、日志、备份归档或 rollback 元数据提交到 Git。`Common.ps1` 读取当前登录用户的环境变量，不输出变量值，并按本机代理配置运行；该实例以原用户交互登录身份运行，不使用 SYSTEM。

## PowerShell 7 维护入口

在 Windows PowerShell 7.6.9 中运行下列命令。项目脚本会拒绝 Windows PowerShell 5.1。也可从 PowerShell 7 命令行执行：

```powershell
$pwsh = 'D:\codex\projects\websearch-mcpserver\runtime\bin\pwsh-7.6.9\pwsh.exe'
$ops = 'D:\codex\projects\websearch-mcpserver\ops\windows'
& $pwsh -NoLogo -NoProfile -File "$ops\Get-WebSearchStatus.ps1"
& $pwsh -NoLogo -NoProfile -File "$ops\Start-WebSearch.ps1"
& $pwsh -NoLogo -NoProfile -File "$ops\Stop-WebSearch.ps1"
& $pwsh -NoLogo -NoProfile -File "$ops\Ensure-WebSearch.ps1"
```

状态脚本显示版本、地址、服务健康、监听进程 ID、监督任务状态及维护停机标记，不打印任何认证值。停止脚本会核验监听进程确实是本项目对应版本的二进制；如果端口由其他进程占用，它会拒绝停止该进程。启动/确保脚本使用本项目的 PowerShell 7 监督任务。

### 直接设置管理密码

运行 `ops/windows/Set-WebSearchPassword.ps1` 会打开本机密码输入框。输入两次新密码后点击“设置并生效”，脚本会备份独立 Dashboard 配置到受保护的 `runtime/backups/password-<时间戳>/`，仅更新密码字段并保存 SHA-256 哈希，通过既有停止/启动脚本重启，然后验证新密码通过且空密码被拒绝。验证请求使用空设置预览，不修改业务设置；失败时尝试恢复原配置与服务。关闭未提交的输入框不会修改配置。

```powershell
& $pwsh -NoLogo -NoProfile -File "$ops\Set-WebSearchPassword.ps1"
```

本机入口使用当前用户已安装的 Python（含 tkinter 与 PyYAML），不要求旧密码；密码仅在输入框进程内处理，不进入命令参数或终端输出。此入口只服务于本机 `runtime/config/dashboard.yaml` 部署；配置了其他 overlay 路径时会拒绝操作。

### 登录自启与恢复

计划任务 `WebSearchMCPServer-Native-Recovery` 以当前登录用户的最低权限运行，调度优先级为 4（Normal），使用电池时也能启动并继续运行。登录会启动隐藏的 PowerShell 7 监督进程。Windows 每 5 分钟还会触发一次，已运行时跳过，监督进程意外退出后可重新启动。计划任务需要该用户处于登录状态。

监督进程启动后脱离 Windows 控制台，避免附着的控制台关闭时收到 `CTRL_CLOSE_EVENT` 并以 `0xC000013A` 退出。关闭隔离伪控制台已复现该退出码，脱离控制台的对照进程继续运行。

监督进程默认每 10 秒检查健康，确认二进制路径后可直接接管现有监听进程。服务自行退出或控制中心请求重启时，监督进程会拉起服务。`Stop-WebSearch.ps1` 留下按端口区分的维护停机标记（8348 沿用 `stop.request`），使登录和定时触发都继续保持停机。`Start-WebSearch.ps1` 清除标记并恢复运行。

修改注册脚本后需重新注册任务才能应用新设置。通过以下命令检查或重新注册：

```powershell
Get-ScheduledTask -TaskName WebSearchMCPServer-Native-Recovery
& $pwsh -NoLogo -NoProfile -File "$ops\Register-WebSearchTask.ps1"
```

已验证计划任务启动、正常停止/启动，以及精确终止 WebSearch 进程后的监督恢复。尚未实际注销、重新登录或重启 Windows；计划任务配置已核对，但这些系统级触发场景仍需后续维护窗口补验。

维护时可执行以下恢复回归：脚本先核验监听进程归属，再请求服务优雅关闭，要求监督器自动启动新的健康进程且继续运行。此过程会短暂中断目标实例，覆盖控制中心重启使用的关闭链路，不需要管理员密码。可一并传入隔离实例的 `-Port`、`-ConfigPath` 和 `-TaskName`，以同样的方式验证隔离实例。

```powershell
& $pwsh -NoLogo -NoProfile -File "$ops\Test-WebSearchRecovery.ps1"
```

### 备份

```powershell
& $pwsh -NoLogo -NoProfile -File "$ops\Backup-WebSearch.ps1"
```

正常运行时脚本会先优雅停止原生实例，确认服务和监督器均退出后，归档配置、数据、二进制、版本标记及 Docker 回退元数据；逐项计算 SHA-256、读回 ZIP 校验，并恢复原先的服务状态。备份目录默认位于受限 ACL 的 `D:\CodexBackups\websearch-mcpserver\native-<时间戳>\`。只有明确需要在停止状态取备份时才使用 `-LeaveStopped`，并负责之后检查是否应重新启动。

迁移前快照和当前原生备份的实际路径、大小、摘要、SQLite 检查结果见 [`acceptance/2026-10-26-windows-native.md`](acceptance/2026-10-26-windows-native.md)。

### 官方版本升级

升级只使用上游正式 Release 的 `websearch-mcpserver-windows-amd64.exe` 和同一 Release 的 `.sha256`；不要安装 `-cli` 或 `-registry` 资产。先在隔离端口用独立数据副本完成验收，再切正式版本：

```powershell
& $pwsh -NoLogo -NoProfile -File "$ops\Update-WebSearch.ps1" -Version 3.10.9
# 先用隔离配置、隔离数据副本及临时端口完成验收，再执行：
& $pwsh -NoLogo -NoProfile -File "$ops\Update-WebSearch.ps1" -Version 3.10.9 -Apply
```

第一条下载、核对官方校验和与二进制自报版本并暂存。如果正式发行包附带 PDFium 动态库和许可证，应同样核对 ZIP 的官方校验和并安装随附的 `third_party/`，再做隔离验收。`-Apply` 会先制作原生运行时备份，再切换版本并做健康检查，失败时恢复先前版本并停止失败进程。升级后复验本机实际使用的功能和 Dashboard，再更新验收记录。

用户明确授权的本地修复使用独立的 `+local.<名称>.<序号>` 版本，从目标 Release 的干净源码构建并完成隔离验收后，通过同一升级入口安装：

```powershell
& $pwsh -NoLogo -NoProfile -File "$ops\Update-WebSearch.ps1" -Version '3.10.6+local.pdfmemfix.1' -LocalBinary '<已验证的本地 exe 路径>'
# 隔离验收通过后，使用相同参数追加 -Apply 切换正式实例。
```

`-LocalBinary` 必须与 `+local` 版本同时使用；本地程序必须自报同一版本。其校验和用于确认复制后的文件一致，来源、构建基线、依赖变更和验证结果记录在对应验收文档中。官方 Release 与本地修复分别保留在各自版本目录；同一本地版本不能被不同内容的程序覆盖。

## Docker 回退

旧容器 `websearch-mcpserver`、镜像及命名卷仍保留，容器处于停止状态，Docker Desktop 和其他容器保持运行。若原生服务出现影响使用的故障，执行受保护的回退脚本：

```powershell
& $pwsh -NoLogo -NoProfile -File "$ops\Restore-WebSearchDocker.ps1"
```

脚本会核对备份的确切容器 ID、镜像 ID/标签、数据卷、绑定挂载、`127.0.0.1:8338` 发布端口和重启策略；只恢复原容器，不重建替代容器。脚本先停用原生计划任务，并只在监听进程确认为本项目二进制时停止它。恢复旧 Docker 后，原容器仍使用迁移前的数据卷快照；迁移后新增的原生调用记录不会自动合并进旧卷。需要回到原生运行时，应重新注册计划任务，再使用 `Start-WebSearch.ps1`。

旧 Docker 的 MCP 地址仍为 `http://127.0.0.1:8338/mcp`；回退后客户端需切回该地址，恢复原生服务后再切回 8348。

不删除旧容器、旧卷或旧镜像，也不停止 Docker Desktop 或其他服务。迁移后的新旧数据库不应同时被两端打开。

## 日常验收

```powershell
Invoke-RestMethod 'http://127.0.0.1:8348/__admin/health'
Invoke-WebRequest 'http://127.0.0.1:8348/dashboard/' -UseBasicParsing
Invoke-WebRequest 'http://127.0.0.1:8348/metrics' -UseBasicParsing
```

真实 MCP 调用、`result_ref` 续读、调用归属、PDF 文本回退与 MinerU 状态均应按照验收记录区分。PDF 文本回退成功不能记为 MinerU 精准解析成功。PZXM 只保留项目路径和本次迁出说明，不再提供日常启停、升级、运行配置或验收入口。

当前安装见 [2026-11-27 Operate 桌面控制中心正式切换](acceptance/2026-11-27-operate4.md)。上一版见 [2026-11-26 控制中心更新](acceptance/2026-11-26-dashboard35.md)。[v3.10.9 Release](https://github.com/daidaiJ/websearch-mcpserver/releases/tag/v3.10.9) · [上游安装说明](https://github.com/daidaiJ/websearch-mcpserver/blob/v3.10.9/docs/installation.md)

## 历史安装与过程文件清理

2026-11-16 已切换到官方 `v3.10.7`，删除旧本地修订版安装、本轮构建工具链和缓存、临时 PR 工作树、解包及隔离启动目录和旧验收程序，共释放约 1.81 GiB。当前程序、PowerShell/qpdf、正式配置与数据库、抓取资料、已有评测原始结果以及升级备份继续保留。

历史安装与清理记录见 [2026-11-16 上游正式版切换](acceptance/2026-11-16-upstream-v3.10.7.md)。
