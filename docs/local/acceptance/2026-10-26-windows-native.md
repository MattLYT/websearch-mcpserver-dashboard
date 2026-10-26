# WebSearch v3.10.2 Windows 原生迁移验收

日期：2026-10-26（Asia/Shanghai）
项目主目录：`D:\codex\projects\websearch-mcpserver`
生产 MCP：`http://127.0.0.1:8338/mcp`
Dashboard：`http://127.0.0.1:8338/dashboard/`

## 迁移状态

- 正式服务使用上游官方 v3.10.2 Windows x86_64 HTTP daemon，源版本提交 `d79e85351b806243bfd839347a2c5ed51de25757`。程序 SHA-256 为 `beb2198648c2825439c06695b018c227cca5c606485aff1c0e449f28018ab75c`，`version` 自报 `v3.10.2`。官方资产是 `websearch-mcpserver-windows-amd64.exe`，未使用 CLI 或 Registry 资产。
- 正式程序、配置、数据库、抓取输出和日志位于 Git 忽略的项目 `runtime/`；运行账号保持原登录用户，API 凭证从该用户环境注入，认证值没有写入 Git、验收记录或命令输出。配置只调整了迁移所需的本机绑定/路径：服务绑定 `127.0.0.1`，Everything 指向 `http://127.0.0.1:4180`，抓取、缓存和 Dashboard 状态落在项目 runtime；既有搜索意图、供应商设置、Dashboard 口令哈希、客户端项目映射与历史数据库均保留。
- 官方 PowerShell 7.6.9 x64 portable 位于 runtime，由计划任务直接调用；下载包 SHA-256 `CE7484804C0F0AD4DDA10C958E71ACDAF7EEBFB22505C1B480F89E0E9F1DA94D`。qpdf v12.4.2 下载包 SHA-256 `db87077e683630c1217e0e8f9a20a9749d952ab676e881c3689187763a5de25d`，随 WebSearch 子进程 PATH 提供；分页夹具覆盖 1/201/2 页。全局 Codex 8338 地址未改。
- PZXM 的日常维护已转至本项目；其组件索引和迁出说明仅保存主路径、runtime 与回退位置。

## 迁移前备份与数据连续性

迁移备份根目录为 `D:\CodexBackups\websearch-mcpserver\`，ACL 限当前用户和 SYSTEM。

1. 停写前在线一致性快照：`migration-20261026-123722\online-snapshot`，共 182 个条目、55,718,239 字节。Dashboard 和 search-cache SQLite 副本的 `PRAGMA integrity_check` 均为 `ok`；快照 manifest SHA-256：`ADDF04BA3C50BEA52AF99D0DEA08384E05E291E172D064877CC069D60B887AA2`。
2. 停止旧容器后，WebSearch 命名卷冷归档：`migration-20261026-123722\docker-volume-cold.tar.gz`。归档 18,138,692 字节，解包 55,685,471 字节、180 个文件；SHA-256：`e1873ef9e3d37d4f640d75e8925e51d506b1391ef762b0c393326d0fe49bee8`。逐文件读回哈希匹配，两个 SQLite 数据库完整性检查均为 `ok`。
3. 原生运行时备份：`native-20261026-131047\websearch-runtime.zip`，1,142 个条目、682,731,719 字节未压缩、421,061,631 字节归档；SHA-256：`836b44faaaa3c44c8c9a1dc4e835fe77369ee1a9fed0984adf2ca20df7fceb69`。ZIP 每项读回并逐项 SHA-256 校验通过，归档及 manifest ACL 已收紧。

从冷归档恢复到项目 `runtime/data` 的 180 个文件均逐一匹配归档哈希。Docker 文件副本的权限曾被归档工具弱化；正式启用前逐文件重设了当前用户/SYSTEM ACL 并重新核验。迁移后 Dashboard 调用记录从基线 12,375 增至 12,426，40 条真实调用带 `project=websearch-mcpserver`；历史记录与调用归属连续。

## 隔离验证

v3.10.2 在临时端口 `8348` 使用独立配置和独立数据库副本运行；未与 Docker 同时打开同一 SQLite 文件。MCP initialize、工具清单、health、Dashboard 和 metrics 均通过；服务报告协议版本 `2025-11-25` 和 v3.10.2，发现五项公开工具。隔离测试结束后服务已优雅停止，8348 已释放。

- `smartsearch`：实际网页查询返回结果。
- `academicsearch`：DOI `10.1038/nature14539` 经 Crossref 返回题名和 DOI。
- `cleanfetch`：读取 Go 语言规范，结果 253,672 个 Unicode 字符；按 `result_ref` 分 31 段续读至 `eof=true`。最终 UTF-8 SHA-256 为 `a71af1f0c8026c3f9e9b563ca79a9783e6255c4f9eaa46ba24d1d35187947a38`，隔离与生产正文哈希一致。
- `file_search`：从配置的本机 Everything 服务检索到本项目 `HANDOFF.md`。
- `pdf_parser`：本机 qpdf 裁页/文本回退夹具通过；正式服务对本地生成的单页文本 PDF 返回精确夹具正文。独立 MinerU 任务返回 `task_ref`，但上游结果 ZIP 从 CDN 下载时遇到 EOF，未取得精准解析正文。

## 正式服务切换与生产验证

切换前确认 8338 由旧 WebSearch 容器占用；先备份再停止该容器，并将其 restart policy 从 `unless-stopped` 改为 `no`，原容器和数据卷均保留。没有停止 Docker Desktop 或其他容器。PZXM 中预先存在的旧停用任务未修改。

生产端实际验证：

- `GET /__admin/health`、`GET /dashboard/`、`GET /metrics` 均 HTTP 200。Dashboard 请求携带 `Accept-Language: zh-CN` 时页面为 `lang="zh-CN"`；本轮通过 HTTP 验证服务响应，未作浏览器视觉/交互验收。
- 五个 MCP 工具均在生产实际调用：`smartsearch`（网页查询）、`academicsearch`（Crossref DOI）、`cleanfetch`（Go 规范正文及分页续读）、`file_search`（本项目 HANDOFF 文件）、`pdf_parser`（本地 PDF 文本回退）。
- 长正文由生产 MCP 客户端逐段取回至 `eof=true`，31 段共 253,672 个 Unicode 字符；与隔离运行及落盘正文哈希相同。
- PDF 本地文本回退返回合成 W3C 夹具中的精确文本。另一个 MinerU `task_ref` 在重启后可续查，但 CDN 下载仍报 EOF。因此本次验收明确为“PDF 文本回退通过；MinerU 精准解析完成未通过/未证实”。
- 当前正式服务状态复核：版本 v3.10.2、health true、监听地址 `127.0.0.1:8338`，PID 31492；非公网监听。
- Dashboard 数据库通过真实调用后从 12,375 增到 12,426 个 usage events，其中 40 条归属当前项目。调用历史保留。

## 自启动与异常恢复

计划任务 `WebSearchMCPServer-Native-Recovery` 当前 `Running`，使用当前用户 `yitian.li` 的交互登录触发、最低权限，并直接调用项目内 PowerShell 7.6.9。计划任务启动、生产服务优雅停止/启动均已实测。受控终止准确识别的 WebSearch 子进程后，监督器重新启动服务并恢复健康；因此异常进程退出恢复已实测。实际注销/登录或 Windows 重启尚未进行，不能据此声称重启触发场景已验收。

## 回退点与执行

原 Docker 容器名称 `websearch-mcpserver`，容器 ID `b4a88a9da09933a290f588b63155bb8f56ff8e4b4a5206ff748d72e5f74ced71`，镜像标签 `websearch-mcpserver:v3.10.2-official`，镜像 ID `sha256:58a5d4d7f45f8c86ba2bbeb545a76f4d4ef96fa83da56fe90a6fb2eb3cd4813d`，卷 `websearch-mcpserver_websearch-data` 仍连接原容器且容器停止。容器恢复脚本会逐项验证 ID、镜像、挂载、端口和 restart policy；没有演练实际恢复启动。备份中已保存容器检查信息。其他 Docker 容器 `hindsight`、`opencode-go-proxy` 仍在运行。

回退命令与数据边界见 [`maintenance.md`](../maintenance.md)。Docker 回退恢复的是迁移前卷快照，**不会**包含原生切换后新增的 SQLite 事件；需恢复旧 Docker 时，先不要把新原生数据库复制进 Docker 卷或让两端并发读写。

## 未完成或未验证的范围

- MinerU 精准结果 ZIP/CDN 下载在本次实际调用中 EOF；只有 PDF 文本回退有成功结果。
- 未做真正的注销/重新登录或 Windows 重启测试。
- 未执行切回 Docker 的破坏性/写入式演练；仅保护性检查回退脚本的容器身份和数据边界。
- 未下载/切换更高版本；升级脚本的正式新版本流程尚待下一次升级验收。
- 未用真实浏览器验证 Dashboard 控件视觉和交互。
- 当前基线是官方 v3.10.2，之后上游版本、Release 资产与校验和需在升级时重新核验。
