# WebSearch 原生 Windows 部署交接

更新日期：2026-10-26（Asia/Shanghai）。Windows 原生迁移已经完成；后续 WebSearch 源码、配置、启停、升级、备份、诊断和正式验收均以本项目为唯一维护位置。

## 当前运行状态

- 项目：`D:\codex\projects\websearch-mcpserver`
- 生产 MCP：`http://127.0.0.1:8338/mcp`
- 控制台：`http://127.0.0.1:8338/dashboard/`
- 生产版本：官方 v3.10.2 Windows x86_64 HTTP daemon；项目运行目录在被 Git 忽略的 `runtime/`
- 进程由当前用户下的 PowerShell 7.6.9 计划任务监督；任务名 `WebSearchMCPServer-Native-Recovery`
- 原 Docker 容器 `websearch-mcpserver` 已停止并保留，原镜像与卷保留；本机备份位于 `D:\CodexBackups\websearch-mcpserver\`

## 维护入口

- 启停、状态、自启动、升级、备份和 Docker 回退命令：[`docs/local/maintenance.md`](docs/local/maintenance.md)
- 本次迁移的快照、摘要、工具实测、恢复证据及限制：[`docs/local/acceptance/2026-10-26-windows-native.md`](docs/local/acceptance/2026-10-26-windows-native.md)
- PowerShell 7.6.9 与 qpdf 位于 `runtime/bin/`；不要依赖 PowerShell 5.1，不要把 runtime 数据或凭证提交入库。
- 新版本需先在临时端口与独立数据副本验收，再使用 `ops/windows/Update-WebSearch.ps1 -Apply` 切换。保留迁移前冷归档，直到用户不再需要 Docker 回退点。

## 回退和已知边界

`ops/windows/Restore-WebSearchDocker.ps1` 会验证原容器 ID、镜像、挂载与端口后恢复旧 Docker 服务，不会创建替代容器。旧卷是迁移前快照，不包含切换后新增的原生数据库事件。不得让 Docker 和原生进程同时打开同一份 SQLite 数据。

五工具、长正文续读、本机文件检索、PDF 文本回退、控制台 HTTP、调用归属及受控进程异常恢复均已实测。MinerU 精准结果 ZIP 上游 CDN 下载遇到 EOF，未确认精准解析完成；实际注销/登录、重启 Windows、浏览器视觉交互、Docker 实际回切和新版升级仍未验证。

## PZXM 索引

PZXM 仅保留迁出说明与路径索引：[WebSearch 迁出记录](C:/Users/yitian.li/Documents/ChatGPT/PZXM/docs/components/websearch/migration.md)。旧审计材料作为历史依据保留，不再代表生产配置或日常操作入口。
