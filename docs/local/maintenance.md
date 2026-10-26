# Windows 原生实例维护

本机正式实例由本项目独立维护。生产入口为 `http://127.0.0.1:8338/mcp`，控制台为 `http://127.0.0.1:8338/dashboard/`；只绑定 loopback。

## 位置与数据边界

| 内容 | 位置 | 维护约定 |
| --- | --- | --- |
| 官方源码基线 | 本仓库，`v3.10.2` / `d79e85351b806243bfd839347a2c5ed51de25757` | 本机运行二进制按官方 Release 单独核验，不从含本机状态的工作树构建替代品 |
| 运行配置 | `runtime/config/config.yaml`、`runtime/config/dashboard.yaml` | Git 忽略；凭证只通过当前用户的 Windows 环境变量注入，密钥覆盖文件留在受 ACL 保护的 runtime |
| 程序与依赖 | `runtime/bin/v3.10.2/`、`runtime/bin/pwsh-7.6.9/`、`runtime/bin/qpdf-12.4.2/` | WebSearch 是官方 Windows x86_64 HTTP daemon；脚本使用项目内 PowerShell 7.6.9；qpdf 由启动脚本加入子进程 PATH |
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

状态脚本显示版本、正式地址、健康状态及监听进程 ID，不打印任何认证值。停止脚本会核验 8338 的监听进程确实是本项目对应版本的二进制；如果端口由其他进程占用，它会拒绝停止该进程。启动/确保脚本使用本项目的 PowerShell 7 监督任务。

### 直接设置管理密码

运行 `ops/windows/Set-WebSearchPassword.ps1` 会打开本机密码输入框。输入两次新密码后点击“设置并生效”，脚本会备份独立 Dashboard 配置到受保护的 `runtime/backups/password-<时间戳>/`，仅更新密码字段并保存 SHA-256 哈希，通过既有停止/启动脚本重启，然后验证新密码通过且空密码被拒绝。验证请求使用空设置预览，不修改业务设置；失败时尝试恢复原配置与服务。关闭未提交的输入框不会修改配置。

```powershell
& $pwsh -NoLogo -NoProfile -File "$ops\Set-WebSearchPassword.ps1"
```

本机入口使用当前用户已安装的 Python（含 tkinter 与 PyYAML），不要求旧密码；密码仅在输入框进程内处理，不进入命令参数或终端输出。此入口只服务于本机 `runtime/config/dashboard.yaml` 部署；配置了其他 overlay 路径时会拒绝操作。

### 登录自启与恢复

计划任务 `WebSearchMCPServer-Native-Recovery` 以当前用户的 `LogonType=Interactive` 和最低权限运行；登录触发隐藏的 PowerShell 7 监督进程，每 10 秒检查健康。服务无维护停机标记时，无论退出码是否为零均尝试恢复，因此控制中心请求重启后也会重新拉起；`Stop-WebSearch.ps1` 写入 `stop.request` 时才会让监督程序保持停止。任务本身最多重试三次。通过以下命令检查或重新注册：

```powershell
Get-ScheduledTask -TaskName WebSearchMCPServer-Native-Recovery
& $pwsh -NoLogo -NoProfile -File "$ops\Register-WebSearchTask.ps1"
```

已验证计划任务启动、正常停止/启动，以及精确终止 WebSearch 进程后的监督恢复。尚未实际注销、重新登录或重启 Windows；计划任务配置已核对，但这些系统级触发场景仍需后续维护窗口补验。

维护时可执行以下恢复回归：脚本先核验监听进程归属，再请求服务优雅关闭，要求监督器自动启动新的健康进程且继续运行。此过程短暂中断服务，不更改密码或业务配置；回归失败时会尝试恢复服务。它覆盖控制中心重启使用的同一关闭链路，不需要管理员密码。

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
& $pwsh -NoLogo -NoProfile -File "$ops\Update-WebSearch.ps1" -Version 3.10.3
# 先用隔离配置、隔离数据副本及临时端口完成验收，再执行：
& $pwsh -NoLogo -NoProfile -File "$ops\Update-WebSearch.ps1" -Version 3.10.3 -Apply
```

第一条只下载、核对官方校验和与二进制自报版本并暂存，不切换生产；`-Apply` 会先制作原生运行时备份，再切换版本并做健康检查，失败时恢复先前版本并停止失败进程。示例 `3.10.3` 仅说明参数形式，不表示此版本已发布或已测试。升级后复验本机实际使用的功能、归属和 Dashboard，再更新验收记录。

## Docker 回退

旧容器 `websearch-mcpserver`、镜像及命名卷仍保留，容器处于停止状态，Docker Desktop 和其他容器保持运行。若原生服务出现影响使用的故障，执行受保护的回退脚本：

```powershell
& $pwsh -NoLogo -NoProfile -File "$ops\Restore-WebSearchDocker.ps1"
```

脚本会核对备份的确切容器 ID、镜像 ID/标签、数据卷、绑定挂载、`127.0.0.1:8338` 发布端口和重启策略；只恢复原容器，不重建替代容器。脚本先停用原生计划任务，并只在监听进程确认为本项目二进制时停止它。恢复旧 Docker 后，原容器仍使用迁移前的数据卷快照；迁移后新增的原生调用记录不会自动合并进旧卷。需要回到原生运行时，应重新注册计划任务，再使用 `Start-WebSearch.ps1`。

不删除旧容器、旧卷或旧镜像，也不停止 Docker Desktop 或其他服务。迁移后的新旧数据库不应同时被两端打开。

## 日常验收

```powershell
Invoke-RestMethod 'http://127.0.0.1:8338/__admin/health'
Invoke-WebRequest 'http://127.0.0.1:8338/dashboard/' -UseBasicParsing
Invoke-WebRequest 'http://127.0.0.1:8338/metrics' -UseBasicParsing
```

真实 MCP 调用、`result_ref` 续读、调用归属、PDF 文本回退与 MinerU 状态均应按照验收记录区分。PDF 文本回退成功不能记为 MinerU 精准解析成功。PZXM 只保留项目路径和本次迁出说明，不再提供日常启停、升级、运行配置或验收入口。

上游版本入口：[v3.10.2 Release](https://github.com/daidaiJ/websearch-mcpserver/releases/tag/v3.10.2)；对应安装说明：[installation.md](https://github.com/daidaiJ/websearch-mcpserver/blob/v3.10.2/docs/installation.md)。
