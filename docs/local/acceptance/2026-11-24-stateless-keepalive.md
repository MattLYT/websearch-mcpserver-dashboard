# 2026-11-24 无状态保活修复

- 从官方 `v3.10.9` 的提交 `700ab4b454b5c259aaa67b041215bab064b67b12` 独立检出，以 Go 1.26.11、Windows amd64 和 `CGO_ENABLED=0` 构建 `v3.10.9+local.statelesskeepalive.1`。源码改动在 `mcp/server.go`，仅在无状态 HTTP 路由关闭 SDK 的保活探测。构建未调整依赖。已安装二进制 SHA-256 为 `1ce99ab8aeedf495c28e8d44fe9c42f500d5c90cb55339674bd0166ef49d73c1`。PDFium 与许可证从同一上游正式版本的包复制，逐文件校验一致。
- 切换前在正式旧版复现约 50 秒的 `smartsearch` 返回 HTTP 200、响应体为空。隔离实例使用 `127.0.0.1:18429` 与独立 SQLite 副本，副本通过 `PRAGMA quick_check`。验证器用另一个 loopback 端口延迟 DuckDuckGo 连接，让每条查询等到单引擎软超时，其余可直连的供应商继续返回真实结果。修订版成功完成 5 条未缓存查询，耗时 50.042 秒，返回一帧完整 JSON-RPC 响应，响应体 40,180 字节，含 5 个查询分段。遥测记录 20 条结果。Go 的 MCP 路由与批量调用相关测试通过，隔离实例已停止。
- 11:12:36 正式实例在 `127.0.0.1:8348` 由监督任务拉起。两份正式配置切换前后哈希一致。切换前备份为 `D:\CodexBackups\websearch-mcpserver\native-20261124-111117\websearch-runtime.zip`，维护脚本完成读回校验，归档 SHA-256 为 `b5e99b751f7926e5ba589af1f0bd8dec38ee16b1a80a426e1fdfe874a4661466`。
- 正式实例健康、监督任务运行，Dashboard 和 `/metrics` 均为 HTTP 200，MCP 注册 5 项工具。正式端口上 5 条未缓存查询耗时 29.870 秒，完整返回 26 条结果。Codex 实际调用 `smartsearch` 和 `file_search` 均成功，切换前已复现的 Everything 超时在复验时未再出现。本次没有重跑 MinerU 精准解析或长时间并发压测。
