# openclaw-emacs MVP 收口报告

日期：2026-12-10（Asia/Shanghai）
主机：lptos
代码提交：`e66db97195545da59b191ddd02f630be46c9b871`（本报告随后单独提交）

## 结论

本地 MVP 已收口：代码可字节编译（warnings-as-errors），7 个 ERT 全过，
`package-lint` 与 `checkdoc` 无发现，真实 Gateway 2026.12.7 的
connect/list/create/send/stream/stop/switch 闭环 `RESULT PASS`，Doom、TUI、
Xvfb GUI 冒烟均 `PASS`，`make package-test` 在隔离的 `package-user-dir`
中安装并加载 `openclaw-chat 0.1.0` 成功。公开仓库和 MELPA 仍未提交，本文
不把任何占位 URL 或 MELPA 状态说成已上线。

## 1. 恢复的上轮状态与中断

上一轮 run `79f13c1d-b2c9-48b6-b8ae-f02c16cd3d8f` 在写完 `Makefile` 后因
Gateway 停止而中断，没有完成通知。本轮开始时实际落盘的是：

- `README.md`、`docs/ARCHITECTURE.md`、`docs/MELPA.md`、`LICENSE`、`Makefile`
- `lisp/openclaw-chat.el`、`openclaw-chat-auth.el`、`openclaw-chat-ws.el`、
  `openclaw-chat-ui.el`
- `test/openclaw-chat-test.el`、`test/live/live-test.el`、
  `test/perf/perf-test.el`、`test/ui/ui-smoke.el`
- `.test-identity/`（测试身份）、`.test-packages/`（本地依赖）、四个
  `lisp/*.elc` 和 `test/live/live-test.elc`

未落盘：`REPORT.md`、`openclaw-chat-pkg.el`、`.elpaignore`、`dist/`、Git
仓库。上轮文档声称的 7 个 ERT、Gateway 2026.12.6 实连、Doom/GUI/TUI/
性能测试，本轮均按“先复核、再作为结论”处理：7 个 ERT、GUI/TUI/Doom 和
性能在本轮重新跑过；`2026.12.6` 的实连是上轮作者记录，本轮 Gateway 已是
`2026.12.7`，所以只把 2026.12.6 标为沿用上轮证据，另以 2026.12.7 重新实连。

## 2. 本轮实际改动

1. **checkdoc 真实清零**：修复 `openclaw-chat-ws.el` 3 处、
   `openclaw-chat-ui.el` 2 处 docstring 参数缺失/未闭合问题；修复后
   `checkdoc-file` 对四个包文件无输出。
2. **Makefile 可复现性**：
   - `make compile` 增加 `byte-compile-error-on-warn`，与 README 的
     “warnings as errors” 一致；
   - `make lint` 在 package-lint 后增加 checkdoc 检查，出现
     `Warning (emacs)` 时失败；
   - 新增 `make deps`（缺依赖时才 refresh/install）、`make package`、
     `make package-test`；
   - `make package` 改为 flat tarball：四个 `.el`、`README.md`、`LICENSE`、
     `openclaw-chat-pkg.el` 都在包根目录；
   - `make clean` 同时清理 `test/live/*.elc`。
3. **发布材料**：新增 `openclaw-chat-pkg.el`（`define-package` 0.1.0）、
   `.elpaignore`、`.gitignore`；`.gitignore` 排除 `*.elc`、`dist/`、
   `.test-packages/`、`.test-identity/`、`test/live/.last-session-key`。
4. **文档与真实结果对齐**：
   - README：OpenClaw 版本改成“2026.12.6 原始验证，2026-12-10 在
     2026.12.7 复验”；补 `make deps/package/package-test`；性能数字保留
     原值并追加本轮复跑范围；
   - ARCHITECTURE：补 2026.12.7 复验、GUI/TUI/Doom 本轮结果、包安装结果；
     性能范围按本轮多次运行更新；
   - MELPA：Live 行改为 2026.12.6（原始）/2026.12.7（复跑）；
     增加 package build/install 两行；把旧的“tarball 含 lisp/*.el”和
     “package-lint 需要 archive 初始化”两处旧口径用删除线保留，标注
     2026-12-10 作废原因，再写新口径。
补充：`make lint` 现在逐个 lint 四个包文件（主文件提供包元数据），由此
发现 `C-c C-h` 是保留键；`openclaw-chat-load-older` 已改为 `C-c C-p`，
README 命令表同步。

5. **清理**：删除探索用 `dev/probe*.mjs`、`test/live/.last-session-key`
   和 `.test-identity/` 测试私钥；测试私钥会在 `make test-live` 时按需重建
   并被 Git 忽略。
6. **Git**：初始化本地仓库（`master`），提交上述源码、测试、文档和打包
   元数据，提交 `e66db97`。
7. **Gateway 侧清理**：删除 13 个明确以 `openclaw-emacs` 开头的测试会话
   （上轮遗留 8 个 + 本轮 live/UI 新建 5 个）；复查剩余测试会话为 0。

未改其他项目、OpenClaw/Gateway 配置、私人 Doom 配置；未推送、未开 PR、
未发布；未重启现有 Emacs daemon 或 Gateway。

## 3. 核心功能

- 按 Gateway v4 WebSocket 协议连接，Ed25519 设备身份（v3 签名 payload）。
- `sessions.list` 发现、`sessions.create` 创建、切换会话；只申请
  `operator.read` / `operator.write`。
- `chat.send` 发送，`chat` 事件增量渲染；`chat.abort` 停止当前 run。
- `chat.history` 首页与 `offset/nextOffset` 向前翻页。
- 原生 Emacs buffer：只读 transcript + 可编辑 compose，header line 显示
  连接/会话/run/phase；自动重连与诊断 buffer。
- 会话列表（tabulated-list）、诊断、断开、重连等命令。

## 4. 架构选型理由

用户允许浏览器、原生 buffer 或外部 UI，由实现者按性能/延迟/交互决定。
最终选择原生 Emacs buffer，理由和测量在 `docs/ARCHITECTURE.md`：

- 1,500 条消息渲染本轮实测 13.45–14.56 ms；10,000 次合并 delta 2.52–2.99 ms；
- 无 Web 引擎启动、无第二事件循环，GUI/TUI/daemon/SSH 同一套代码；
- 键盘优先，transcript 只读、compose 可编辑，不抢当前工作区焦点；
- 主要延迟来自模型/agent 启动（本轮 live first delta 1.21–4.47 s），
  浏览器只会增加启动和内存成本，不会改善主导延迟；
- 代价是纯文本：markdown、图片、附件、tool card 不在 MVP 内。

## 5. 验证矩阵

环境：GNU Emacs 31.1、OpenSSL 4.1.1、`websocket` 20260301.157、
`package-lint` 20260903.2119、OpenClaw Gateway 2026.12.7 (717efdc)。

| 检查 | 命令 | 结果 | 证据 |
| --- | --- | --- | --- |
| 字节编译（warnings-as-errors） | `make compile` | exit 0，无 warning | `/tmp/openclaw-emacs-final-suite2-20261210.log` |
| ERT | `make test` | 7/7 pass，0 unexpected | 同上 |
| package-lint | `make lint` | `nil` findings | 同上 |
| checkdoc | `make lint` | `checkdoc clean` | 同上 |
| 性能 | `make perf` | render 14.01 ms；stream 2.52 ms（范围见 §7） | 同上 |
| 打包 | `make package` | `dist/openclaw-chat-0.1.0.tar` | 同上 |
| 隔离安装并加载 | `make package-test` | `PACKAGE-LOADED ... version=0.1.0` | 同上；最终 README 重建后复跑：`/tmp/openclaw-emacs-package-test-final2-20261210.log` |
| 真实 Gateway 闭环 | `make test-live` | `RESULT PASS`，Gateway 2026.12.7 | `/tmp/openclaw-emacs-live-final-20261210.log` |
| TUI 冒烟 | tmux + `emacs -Q -nw -l test/ui/ui-smoke.el` | `STATUS PASS` | `/tmp/openclaw-chat-tui-20261210.txt` |
| GUI 冒烟 | Xvfb `:98` + `test/ui/ui-smoke.el` | `STATUS PASS`，截图可见 chat buffer/PONG-OK | `/tmp/openclaw-chat-gui-20261210.txt`、`/tmp/openclaw-chat-gui-20261210.png` |
| Doom 加载 | Doom `early-init.el` + `~/.config/doom/init.el` | `DOOM-PACKAGE-OK` | `/tmp/doom-live-20261210.log` |
| Doom 实连 | 同上 + `openclaw-chat-connect` | `DOOM-LIVE state=connected version=2026.12.7`、`DOOM-LIST ok=t` | 同上 |
| 依赖安装 | `make deps` | exit 0（依赖已在 `.test-packages`） | 本轮终端输出 |

说明：

- `make package-test` 的隔离目录只包含 `websocket` 依赖夹具和新安装的
  `openclaw-chat-0.1.0`，`locate-library` 指向临时 `package-user-dir`，
  不是项目 `lisp/`。
- GUI 在独立 Xvfb `:98` 中运行并截图，未触碰当前工作区/现有 daemon。
- Doom 测试用真实 Doom `early-init.el` + `~/.config/doom/init.el` 的 batch
  加载路径，未执行 `doom sync`、未改 Doom 配置。
- `2026.12.6` 的具体实连未在本轮重跑（Gateway 已升级到 2026.12.7），
  仅保留上轮作者记录；本轮所有“PASS”均指 2026.12.7。

## 6. 实连范围与清理

- 地址：`ws://127.0.0.1:18789`（loopback）。
- 身份：`cli`/`cli`，protocol 4，device-auth v3，scopes 只有
  `operator.read`、`operator.write`。
- 测试会话标签：`openclaw-emacs live <timestamp>`、`openclaw-emacs ui smoke <timestamp>`。
- 测试内容：创建会话；发送 `Reply with exactly: PONG-OK`；观察多帧 delta
  与 final；发送一段 lighthouse 故事后 `chat.abort` 并检查 `[stopped]`；
  切换会话再切回；UI 冒烟同样只发 PONG-OK。
- 清理：通过 `openclaw sessions delete ... --agent ken --yes` 删除上述
  测试会话；复查 `openclaw-emacs` 前缀会话数为 0。
- 未触发其他业务任务、未请求 `operator.admin`、未重启 Gateway、未改配置。

## 7. 性能观测

batch microbenchmark（Emacs 31.1，lptos）：

```
PERF render_1500_messages_ms=14.73   # 原始
PERF stream_10000_deltas_ms=2.78     # 原始
PERF render_1500_messages_ms=13.45   # 2026-12-10 复跑 A
PERF stream_10000_deltas_ms=2.99     # 2026-12-10 复跑 A
PERF render_1500_messages_ms=14.01   # 2026-12-10 复跑 B
PERF stream_10000_deltas_ms=2.52     # 2026-12-10 复跑 B
```

多次复跑范围：render 13.45–14.56 ms，stream 2.52–2.99 ms。live 首 delta
受模型/agent 启动影响很大：上轮 1.38 s / 1.47 s；本轮三次 1.99 s / 2.10 s、
4.47 s / 4.54 s、1.21 s / 1.29 s。Emacs 侧渲染为亚毫秒级，不是主导项。

## 8. 已知限制

- 纯文本：无附件/图片渲染、无 markdown/HTML、无 tool-call card 明细。
- 无 approval/question UI；不申请 `operator.approvals`/`operator.questions`。
- 无 TLS 证书 pinning、无多 Gateway profile、无完整离线队列。
- 历史分页每次仍渲染一页；超大 session 的翻页成本未做增量优化。
- 客户端不做 `sessions.delete`（需要 admin scope），测试会话清理走 CLI。
- `openclaw-chat.el` 的 `URL` 是占位 `https://github.com/lpt/openclaw-chat`，
  仓库尚未公开；不是已上线地址。
- `make package-test` 使用本地 `.test-packages/websocket` 作为依赖夹具，
  验证的是包安装/加载，不是从公网 MELPA 全新下载安装。
- Emacs 29.1 是声明的下限，但本机只有 31.1，未在 29.1 实跑。
- Doom 冒烟走 `load-path` 加载，未单独验证 `package! :recipe` 的 straight
  构建产物；README 的 recipe 仍是待公开仓库后的推荐写法。
- `make test-live` 默认 agent `ken`、model
  `sub2api-xiaoxi/qwen3.8-flash-next`，可通过环境变量覆盖；依赖本机
  Gateway 配置。

## 9. 公开仓库与 MELPA 剩余外部动作

以下均未完成，也不在本单授权内：

1. 创建公开源码仓库（GitHub/Gitee），把本地 `master` 历史推上去。
2. 把 `URL` 占位替换成真实 HTTPS 地址（`lisp/openclaw-chat.el`、
   `openclaw-chat-pkg.el`、`docs/MELPA.md`）。
3. 在 `melpa/melpa` 提交 recipe（`docs/MELPA.md` 有草稿）。
4. 等 MELPA review/build，修 CI 报错。
5. 合并后从干净 Emacs 验证 `M-x package-install openclaw-chat`。
6. 可选：打签名 tag `v0.1.0` 并写 release note。

当前 `git remote -v` 为空；没有推送、PR、评论或发布动作。

## 10. Git、产物与工作树

- 分支：`master`
- MVP 主体提交：`e66db97195545da59b191ddd02f630be46c9b871`
- lint/keybinding 修复提交：`c1b48a2`
- 代码/文档终态提交（本报告父提交）：`c2b01463caee554b10a66885e6405e387a3b438c`
- 本报告单独提交后工作树 clean；最终 HEAD 以 `git rev-parse HEAD` 为准
- 工作树：本报告提交后应为 clean；`git status --short` 无输出。
- 发布包：`dist/openclaw-chat-0.1.0.tar`
  - SHA-256：`91c04c8c2a85e58c8e6c11686282aa8132f80b9a58336d3f093fd9327ed43b76`
  - 内容：包根四个 `.el`、`README.md`、`LICENSE`、`openclaw-chat-pkg.el`
- 测试身份/依赖缓存：`.test-identity/`、`.test-packages/` 均被忽略；
  本轮结束后 `.test-identity/` 已删除，`make test-live` 会按需重建。

## 11. 阻塞

本地 MVP 无阻塞。剩余事项都是外部动作（公开仓库、MELPA 提交与 CI），
以及“在 Emacs 29.1 上实跑”这一未验证项；没有把未验证项写成通过。
