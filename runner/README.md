# ST-Go Cloud Runner S1 PoC

这是 [ADR-0001](../docs/adr/0001-cloud-first-v2.md) 的 **S1 主机侧 Cloud Runner 最小实现**：用受控浏览器打开真实的原版 SillyTavern，等待其初始化完成，按持久化请求找角色与聊天、填写并复核输入栏后点击原版 Send，等待原版 Generate 与 ST 自身保存完成。它不调用模型 API、不组装提示词、不改写 ST 源码，也不保存聊天正文快照。

> 这是开发 PoC，不是正式云端服务，也不是 Android/真机端到端功能。当前只支持**本机回环 HTTP**、**单浏览器单页串行**、**单预置账号**、**无登录流程**、**OpenAI 兼容主 API** 和 **`send` 一个动作**。

## 运行条件

- Node.js ≥ 22。
- 可用的真实 SillyTavern 1.19.0（或已核对的兼容版本），已经配置好账号、主 API、模型与聊天目录；测试必须使用隔离服务器、合成账号和合成聊天，不得把真实账号 Cookie 或私人聊天放进测试数据。
- 本机安装 Google Chrome；PoC 使用 Playwright `channel: 'chrome'`，不要求执行 `playwright install` 下载浏览器缓存。安装 npm 依赖时可加 `--ignore-scripts`。
- 服务端配置（例如模型密钥、世界书、预设、扩展）仍由 SillyTavern 自己持有；Runner 进程只保存任务 journal 和临时浏览器会话。

## 启动

```bash
cd runner
npm ci --ignore-scripts --registry=https://registry.npmjs.org
RUNNER_TOKEN='replace-with-a-random-32-byte-token' \
ST_BASE_URL='http://127.0.0.1:8000/' \
node src/main.mjs
```

环境变量：

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `RUNNER_TOKEN` | 必填 | ≥16 字符、无空白；Bearer 客户端令牌。不得提交到仓库或日志。 |
| `RUNNER_HOST` | `127.0.0.1` | **仅允许回环地址**（`127.0.0.1`/`localhost`/`::1`），当前网关为明文 HTTP。 |
| `RUNNER_PORT` | `18400` | 回环监听端口。 |
| `ST_BASE_URL` | 必填 | 指向已登录/已准备好主 API 的 ST HTTP(S) 地址；不得带用户名密码。 |
| `RUNNER_JOURNAL_DIR` | `./.runtime/journal` | 仅保存请求、状态与最小结果；应放在权限受控目录。 |
| `STGO_BROWSER_CHANNEL` | `chrome` | Playwright 浏览器 channel。 |
| `ST_BROWSER_HEADLESS` | `true` | 是否无头运行。 |
| `ST_CONNECT_TIMEOUT_MS` | `60000` | 打开页面、连接与目标切换超时。 |
| `ST_GENERATION_TIMEOUT_MS` | `120000` | 点击 Send 后等待原生生成完成超时。 |
| `ST_PERSIST_TIMEOUT_MS` | `20000` | 核对 ST 持久的消息条数超时。 |

进程输出 JSONL 事件，只包含事件、任务 ID、状态与受控短 reason，不记录聊天正文、凭据或 ST 页面内容。

## 本机回环 API（v1，S1 PoC）

除 `GET /healthz`（返回 `{ "ok": true }`）外，所有路径需要 `Authorization: Bearer <RUNNER_TOKEN>`，并设置 `Content-Type: application/json`。

- `POST /v1/jobs`：提交任务。请求体必须恰好包含：
  ```json
  {
    "requestId": "32 位小写十六进制",
    "executionRoute": "cloud",
    "action": "send",
    "target": { "avatar": "角色卡文件.png", "chat": "聊天文件名" },
    "payload": { "text": "要交给原版输入栏的文本" }
  }
  ```
  首次接收返回 `202 { "job": ... }`；相同 `requestId` 且内容指纹相同返回 `200 { "job": ... }`（不重复执行）；相同 ID 不同内容返回 `409 request_conflict`。
- `GET /v1/jobs/:id`：读取任务状态。支持 `queued`、`claimed`、`done`、`blocked`、`unknown`；`done` 带 `result.chatCount` 与 `result.assistantIndex`，失败带受控 `reason`。
- `GET /v1/jobs?limit=N`：列出最近任务（默认 50，最多 100）。S1 不提供取消/等待/删除端点。

任务先写 JSON 文件再派发；每次状态变化通过同目录临时文件写入、`fsync`、原子重命名持久化。服务重启时，仍处于 `claimed` 的任务会变为 `unknown`（`runner_restarted_during_execution`），**不会自动重发**。任何点击 Send 后的异常/超时也都标为 `unknown`，只提示客户端按原 `requestId` 核对，不自动再执行。

## 测试

单元/服务/网关与 Worker 就绪测试（CI 运行此命令；本地 fake ST 就绪回归使用本机 Chrome，不连接真实 SillyTavern）：

```bash
npm test --prefix runner
```

命令运行 17 项：服务/网关/journal 15 项，以及 `st-worker-readiness.test.mjs` 2 项（等待 `#loader` 移除后再返回；输入被一次性清空时在 Send 前重试并复核）。真实 ST 1.19.0 集成三轮 2 项通过见 [S1 记录](../docs/performance/S1-v2.0.md)。

真实 SillyTavern 隔离集成（Windows/Linux 主机，需要本机 Chrome 与 ST 源码 checkout；默认跳过）：

```bash
cd runner
STGO_RUN_REAL_ST=1 \
STGO_ST_SOURCE='/path/to/SillyTavern' \
STGO_BROWSER_CHANNEL=chrome \
node --test test/real-st.integration.test.mjs
```

集成夹具会复制临时 ST 配置与数据目录、在随机端口启动隔离 ST 与本地合成 OpenAI 兼容 mock，创建合成角色/问候聊天，通过 ST 原生 UI 执行三次发送（验证顺序、持久化、重放与冲突），并验证不存在的目标写成 `blocked` 而不会调用模型。测试结束会清理临时目录和进程。它不连接任何生产账号或个人聊天。v1.121 修复了真实 ST 初始化期间过早填输入导致的偶发 `blocked: st_input_failed`，旧失败证据与三轮复验见 S1 记录。

## 已知边界与后续

- **S1 仅部分闭环**：已证明主机上隔离真实 ST 的原生发送链可由 Runner 自动执行；尚未实现 Flutter 侧任务对接、独立云聊天 UI、单同源 ST WebView 前台兼容、Android 真机 G-A 3/3、登录/账号隔离、流式/停止/重生成/切聊天 API、云部署鉴权与 TLS。
- **不是持久协调器 S2**：本 journal 是单写者本地文件实现（PoC），没有多 runner fencing/租约、能力协商、取消、队列上限/垃圾回收或真实 SQLite/WAL 进程恢复矩阵。不能把它描述为已完成 S2。
- **不是写入闸门 S3**：无法阻止原版 ST 页面或其他未受协调写者并发保存聊天；ST-Go 托管写者目前仅单任务串行。不能宣称全局强一致或 exactly-once。
- `done` 只说明 Worker 观察到用户楼+助手楼在 ST 持久化且条数等于预期；它不提供事务性结果证明，也不负责后续文字/迟到图片同步。

回滚：删除本目录、`.gitignore` 下 `runner/` 忽略项、CI runner 单测接入与对应文档即可；不影响 Flutter App、协议或数据库。
