# openclaw-emacs MVP 收口报告

日期：2026-12-10（Asia/Shanghai）
主机：lptos
代码提交：`e66db97195545da59b191ddd02f630be46c9b871`（本报告随后单独提交）

## IL1WGD 导航与输入状态更新（2026-12-10）

本节记录基于 master `8c074db` 的 IL1WGD 实现。旧版收口内容从第 1 节起
保留，适用于本次改动前的 MVP 状态。导航操作原始记录见
`evidence/IL1WGD-navigation-operations.md`。

- 会话列表显示当前会话标记，header line 直接列出进入、返回、刷新、新建与帮助键。普通 Emacs 使用 `RET`、`C-m`、`TAB` 或 `o` 进入，`g`/`r` 刷新，`b`/`q`/`ESC` 返回。Evil normal state 在列表本地 map 中使用同一组入口。
- 聊天区的 header line 显示连接、当前会话、输入状态、run 与 phase。输入提示显示 `idle · ready`、`sending`、`running`、`stopping` 或 `error · retry`，并保留可编辑 compose 区。
- `C-c C-m` 提供会话、刷新、发送、停止、返回和诊断命令的本地前缀 map。菜单栏提供同一组主要命令。包源码没有全局或 Doom leader 绑定。
- 真实 Gateway 2026.12.7 的标记测试会话完成 connect/list/create/send/stream/stop/switch 闭环并删除。普通 Emacs TUI 完成列表进入、刷新、返回路径。Doom 与 Evil 隔离检查完成。

本次功能验证结果如下。

| 检查 | 结果 | 证据 |
| --- | --- | --- |
| `make compile` | exit 0，warnings-as-errors | 本地命令输出 |
| `make test` | 10/10 pass，0 unexpected | 本地命令输出 |
| `make lint` | package-lint 无发现，checkdoc clean | 本地命令输出 |
| vanilla key audit | `GLOBAL C-c o=nil`，chat/session map 入口可见 | evidence 操作记录 |
| Doom/Evil isolated audit | 31.1，normal state 的发送/刷新/进入/返回/ESC 可用 | evidence 操作记录 |
| ordinary Emacs TUI | `NAV result PASS`，标记 session 清理后剩余 0 | evidence 操作记录 |
| real Gateway | `RESULT PASS`，测试 session 已删除 | evidence 操作记录 |

Gateway 删除会话时会归档 transcript。针对测试归档的 memory index 清理
受到 Gateway 持有 state directory 的 offline-only 互斥保护，命令未执行本地
memory mutation。原始 session deletion 与列表缺失验证已完成。


本地 MVP 已收口：代码可字节编译（warnings-as-errors），~~7 个 ERT 全过~~
*2026-12-10 投稿前修正后为 8/8（见 §12）*，
`package-lint` 与 `checkdoc` 无发现，真实 Gateway 2026.12.7 的
connect/list/create/send/stream/stop/switch 闭环 `RESULT PASS`，Doom、TUI、
Xvfb GUI 冒烟均 `PASS`，`make package-test` 在隔离的 `package-user-dir`
中安装并加载 `openclaw-chat 0.1.0` 成功。~~公开仓库和 MELPA 仍未提交，本文
不把任何占位 URL 或 MELPA 状态说成已上线。~~ *2026-12-10 更新：源码仓库已
公开为 `https://github.com/liupeitao/openclaw-chat`，MELPA recipe 投稿正在
进行；PR 未合并前不把 MELPA 状态说成已上线。*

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

*2026-12-10 投稿前修正注：本节“7 个 ERT”是修正前的历史状态；新增
`chat-event-delta-append` 回归测试后为 8/8，见 §12。*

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

- ~~1,500 条消息渲染本轮实测 13.45–14.56 ms；~~ *2026-12-10 作废：`14.56` 没有保留的原始 PERF 行，且区间排除了原始 `14.73`；准确范围见 §7（早期保留值 13.45–14.73 ms）。* 10,000 次合并 delta 早期保留值 2.52–2.99 ms；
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
| ERT | `make test` | ~~7/7 pass~~ 8/8 pass（2026-12-10 修正后，0 unexpected） | 同上；新增回归见 §12 |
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
PERF render_1500_messages_ms=14.19   # 2026-12-10 独立验收（Hamilton build log）
PERF stream_10000_deltas_ms=2.76     # 2026-12-10 独立验收（Hamilton build log）
```

2026-12-10 投稿前修正后 6 次复跑（同一主机，host load average 最高 15.6）：

```
PERF render_1500_messages_ms=16.59   # 修正后 1
PERF render_1500_messages_ms=15.93   # 修正后 2
PERF render_1500_messages_ms=15.89   # 修正后 3
PERF render_1500_messages_ms=15.30   # 修正后 4
PERF render_1500_messages_ms=14.00   # 修正后 5
PERF render_1500_messages_ms=14.27   # 修正后 6
PERF stream_10000_deltas_ms=2.76     # 修正后 1
PERF stream_10000_deltas_ms=4.89     # 修正后 2（高负载异常值）
PERF stream_10000_deltas_ms=2.80     # 修正后 3
PERF stream_10000_deltas_ms=2.82     # 修正后 4
PERF stream_10000_deltas_ms=2.56     # 修正后 5
PERF stream_10000_deltas_ms=2.68     # 修正后 6
```

~~多次复跑范围：render 13.45–14.56 ms，stream 2.52–2.99 ms。~~
*Deprecated 2026-12-10：`14.56` 没有保留的原始 PERF 行，且该区间排除了原始
`14.73`。准确表述：早期保留运行 render 13.45–14.73 ms、stream 2.52–2.99 ms；
修正后 6 次运行在主机负载最高 15.6 的条件下为 render 14.00–16.59 ms、
stream 2.56–4.89 ms。这是单次 batch 采样，不是受控 benchmark 套件，波动来自
主机调度而非代码改动。*

live 首 delta
受模型/agent 启动影响很大：上轮 1.38 s / 1.47 s；本轮三次 1.99 s / 2.10 s、
4.47 s / 4.54 s、1.21 s / 1.29 s。Emacs 侧渲染为亚毫秒级，不是主导项。

## 8. 已知限制

- 纯文本：无附件/图片渲染、无 markdown/HTML、无 tool-call card 明细。
- 无 approval/question UI；不申请 `operator.approvals`/`operator.questions`。
- 无 TLS 证书 pinning、无多 Gateway profile、无完整离线队列。
- 历史分页每次仍渲染一页；超大 session 的翻页成本未做增量优化。
- 客户端不做 `sessions.delete`（需要 admin scope），测试会话清理走 CLI。
- ~~`openclaw-chat.el` 的 `URL` 是占位 `https://github.com/lpt/openclaw-chat`，
  仓库尚未公开；不是已上线地址。~~ *Deprecated 2026-12-10：URL 已统一为
  `https://github.com/liupeitao/openclaw-chat`；仓库尚未创建/公开，MELPA
  尚未投稿，所以它仍不是可访问的已上线地址。*
- `make package-test` 使用本地 `.test-packages/websocket` 作为依赖夹具，
  验证的是包安装/加载，不是从公网 MELPA 全新下载安装。
- Emacs 29.1 是声明的下限，但本机只有 31.1，未在 29.1 实跑。
- Doom 冒烟走 `load-path` 加载，未单独验证 `package! :recipe` 的 straight
  构建产物；README 的 recipe 仍是待公开仓库后的推荐写法。
- `make test-live` 默认 agent `ken`、model
  `sub2api-xiaoxi/qwen3.8-flash-next`，可通过环境变量覆盖；依赖本机
  Gateway 配置。

## 9. 公开仓库与 MELPA 外部动作

~~以下均未完成，也不在本单授权内：~~ *2026-12-10 更新：本单已授权公开仓库与
MELPA 投稿。第 1、2 项已完成；第 3 项进行中；第 4-6 项仍待外部评审或后续
动作。*

1. ~~创建公开源码仓库 `liupeitao/openclaw-chat`，把本地 `master` 历史推上去。~~
   *已完成（2026-12-10）：公开仓库已创建并推送 `master`。*
2. ~~把 `URL` 占位替换成真实 HTTPS 地址（`lisp/openclaw-chat.el`、
   `openclaw-chat-pkg.el`、`docs/MELPA.md`）。~~ *已完成（2026-12-10）：
   `lisp/openclaw-chat.el`、`README.md`、`docs/MELPA.md` 均为
   `https://github.com/liupeitao/openclaw-chat`；`openclaw-chat-pkg.el` 已按
   MELPA 规则移出版本库，由构建时生成。*
3. ~~在 `melpa/melpa` 提交 recipe（`docs/MELPA.md` 有草稿）。~~ *已完成
   （2026-12-10）：<https://github.com/melpa/melpa/pull/10360>，base `main`，
   head `liupeitao:add-openclaw-chat`，diff 只新增 `recipes/openclaw-chat`
   一行；创建时 CI `build` 为 pending。PR 创建不等于评审通过或已上架。*
4. 等 MELPA review/build，修 CI 报错。
5. 合并后从干净 Emacs 验证 `M-x package-install openclaw-chat`。
6. 可选：打签名 tag `v0.1.0` 并写 release note。

~~当前 `git remote -v` 为空；没有推送、PR、评论或发布动作。~~
*Deprecated 2026-12-10：`origin` 已指向 `liupeitao/openclaw-chat`，已推送；
MELPA PR 正在创建。*

## 10. Git、产物与工作树（投稿前修正前的历史快照）

*2026-12-10 注：本节 HEAD 和 tarball 哈希是独立验收对象 `58026a4` 的旧快照；
投稿前修正后的新 HEAD、测试汇总和新 SHA-256 见 §12。*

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

## 12. 独立验收与投稿前修正记录（2026-12-10）

### 12.1 独立验收结论

Hamilton 对固定 HEAD `58026a4acbdaa6e0873bbfa49b319eaf4a986a43` 的本地
MVP 独立验收总评为 **PASS**，报告：
`/home/liupeitao/.openclaw/workspace-hamilton/reports/2026-12-10-openclaw-emacs-mvp-acceptance.md`，
证据目录同目录下 `openclaw-emacs-20261210-evidence/`。阻断本地 MVP 的问题为
无；投稿前应修正的非阻断问题为 abort 文档不一致、性能区间证据不足、live
长文本 delta 覆盖偏弱，另有 tarball 文档链接、Doom identity 默认路径、维护者
元数据、`openclaw-chat-open` 交互驱动等次要项。

### 12.2 已修正项

1. **abort 文档**：README 原称 `chat.abort` / `sessions.abort` fallback，代码
   实际只调用 `chat.abort`（`lisp/openclaw-chat-ui.el` 的
   `openclaw-chat-stop`）。已保留旧句并标 2026-12-10 作废，改为“只调用
   `chat.abort`，未实现 fallback”；未扩大 MVP 去实现 fallback。
2. **性能证据**：撤下无原始日志支撑的 `14.56` 上界，保留原始 `14.73`，补齐
   独立验收日志中的 `14.19` / `2.76`，并记录修正后 6 次复跑（host load
   average 最高 15.6）的 render 14.00–16.59 ms、stream 2.56–4.89 ms。准确
   口径见 §7；不再把 `13.45–14.56` 写成完整区间。
3. **delta 回归测试**：新增 ERT `openclaw-chat-test-chat-event-delta-append`，
   直接覆盖“两个无 `message` 的 delta 追加 → `replace:true` 权威替换 →
   `final` message 快照”的事件路径，吸收 Hamilton 的独立 `delta-check`。
   ERT 由 7 个增至 8 个；没有把 `delta_bytes=1` 的 live 结果写成“长文本实时
   逐段流式已验证”。
4. **tarball README 链接**：README 中 `docs/MELPA.md`、
   `docs/ARCHITECTURE.md` 改为指向 `https://github.com/liupeitao/openclaw-chat`
   的绝对 URL；`make package` 新增检查，tarball 内 README 若含 `](docs/`
   相对链接则失败。`docs/` 仍不进入 tarball。
5. **Doom identity 默认路径**：README 表格和 `openclaw-chat.el` Commentary
   不再写死 `~/.emacs.d`；注明默认值由 `locate-user-emacs-file` 计算，vanilla
   为 `~/.emacs.d/openclaw-chat/identity.pem`，Doom 实测为
   `~/.config/emacs/.local/cache/openclaw-chat/identity.pem`。
6. **维护者元数据**：`lisp/openclaw-chat.el` 和 `openclaw-chat-pkg.el` 使用已验证
   的公开 GitHub 身份 `PTliu <56099361+liupeitao@users.noreply.github.com>`；
   未使用其他私人邮箱。
7. **URL 统一**：`lisp/openclaw-chat.el`、`openclaw-chat-pkg.el`、`README.md`、
   `docs/MELPA.md` 的目标 URL 均改为 `https://github.com/liupeitao/openclaw-chat`；
   所有材料仍明确“仓库尚未公开、MELPA 尚未投稿”。

### 12.3 修正后验证

全部在本机实跑（GNU Emacs 31.1、`websocket` 20260301.157、
`package-lint` 20260903.2119）：

| 检查 | 命令 | 结果 |
| --- | --- | --- |
| 字节编译 | `make compile` | exit 0，无 warning |
| ERT | `make test` | 8/8 pass，0 unexpected |
| package-lint + checkdoc | `make lint` | `nil` findings，`checkdoc clean` |
| 性能 | `make perf` | exit 0；值见 §7 |
| 打包 | `make package` | `dist/openclaw-chat-0.1.0.tar`，README 相对 docs 链接检查通过 |
| 隔离安装并加载 | `make package-test` | `PACKAGE-LOADED ... version=0.1.0` |

本轮日志：`/tmp/openclaw-emacs-postfix-20261210/build.log`（compile/test/lint）、
`/tmp/openclaw-emacs-postfix-20261210/package-final2.log`（package/package-test）。

### 12.4 仍保留的限制

- **live 长文本增量流未验证**：live 运行只收到短回复（`delta_bytes` 1–5），
  首帧带 `message` 快照；不能外推为长文本 token 级 append 已实连验证。
- **Emacs 29.1 未实跑**：本机只有 31.1，29.1 仍是声明下限。
- **Doom straight recipe 未验证**：只验证了 `load-path` 加载，未验证
  `package! :recipe` 的 straight 构建产物。
- **`M-x openclaw-chat-open` 未做端到端交互驱动**：TUI/GUI 冒烟直接调用
  connect + `_open-session`，未驱动会话选择交互。
- **`chat.history` 旧页分页未对真实 Gateway 复核**：代码实现
  `offset`/`nextOffset`，但本轮未做旧页实读。
- **MELPA CI 未通过前不得宣称通过**：~~未创建公开仓库、未提交 recipe、未产生
  MELPA CI 结果；不得宣称 MELPA CI 已通过。~~ *Deprecated 2026-12-10：公开
  仓库与 recipe PR 已创建（PR #10360），CI `build` 在创建时为 pending；只能
  按 PR 上的真实结果更新，未出结果前仍不得宣称通过。*

### 12.5 Git 与发布包

修正后的本地提交和最终 HEAD 以提交后的 `git rev-parse HEAD` 为准；本报告提交后
工作树应为 clean。发布包为 `dist/openclaw-chat-0.1.0.tar`，内容为包根四个
`.el`、`README.md`、`LICENSE` 和构建时生成的 `openclaw-chat-pkg.el`（7 个
文件）。

~~新 tarball SHA-256：`f60f57ce37c57ad3654072f445a16861aa27e1ea801035dc201ef4e8c65e27a9`。~~
*Deprecated 2026-12-10：该哈希属旧 tarball；按 MELPA 规则移除 tracked
`openclaw-chat-pkg.el`、改为构建时生成，并在 README 加入公开仓库/PR 状态后，
最新 `make package` 产物的 SHA-256 为
`3c04eda6abc17cd02e121812d0fb5a1ff66008dcdbfedc6fc12155ef0c5102b1`（README
加入 CI 说明后重建；REPORT 不进入 tarball，故本行不影响该哈希）。*

### 12.6 可执行的后续外部动作

1. ~~在 GitHub 创建 `liupeitao/openclaw-chat` 公开仓库，推送本地 `master`。~~
   *已完成（2026-12-10）。*
2. ~~确认默认分支与 README 绝对链接使用的 `master` 一致，或同步更新链接分支。~~
   *已完成（2026-12-10）：默认分支为 `master`。*
3. ~~在 `melpa/melpa` 提交 recipe：`:fetcher github`, `:repo "liupeitao/openclaw-chat"`,
   `:files ("lisp/*.el" "README.md" "LICENSE")`。~~ *2026-12-10 已完成：按
   MELPA 当前默认 files spec，recipe 仅为
   `(openclaw-chat :fetcher github :repo "liupeitao/openclaw-chat")`；PR
   <https://github.com/melpa/melpa/pull/10360>。*
4. 等 MELPA review/build；只按实际 CI 结果更新状态，不预写通过。
5. 合并后从干净 Emacs 验证 `M-x package-install openclaw-chat`。
6. 可选：打签名 tag `v0.1.0` 并写 release note。

### 12.7 公开发布与 MELPA 投稿记录（2026-12-10）

- 公开仓库：<https://github.com/liupeitao/openclaw-chat>，public，默认分支
  `master`，远端 HEAD `4696425e9215a4d6856fa9f6d2ded9d3d0e69870`（本记录提交
  前；以 `git rev-parse HEAD` 为准）。
- 公开前审计：tracked 文件 17 个（随后按 MELPA 规则移除
  `openclaw-chat-pkg.el`，公开树为 16 个），无 token/私钥/真实会话内容；提交
  作者均为 `liupeitao <56099361+liupeitao@users.noreply.github.com>`；
  `.test-identity/`、`.test-packages/`、`dist/` 均未入 Git。
- MELPA recipe 文件：`recipes/openclaw-chat`，内容
  `(openclaw-chat :fetcher github :repo "liupeitao/openclaw-chat")`。
- 本地 MELPA 构建（MELPA 仓库 `make` 目标，source commit `4696425`）：
  `make CONFIG='"(setq package-build-badge-data nil)"' recipes/openclaw-chat`
  exit 0；产物 `openclaw-chat-20261210.637.tar`，5 个文件（四个 `.el` +
  生成的 `openclaw-chat-pkg.el`），SHA-256
  `f84f4343ae2549ad46504402acfdc8dd25513390a01218c0cd21e7e22dc521a6`；
  `package-install-file` 后 `MELPA-PACKAGE-LOADED ... version=20261210.637`。
  首次不加 `CONFIG` 时因本机 ImageMagick 字体度量失败在 badge 生成阶段报错，
  包 tar 已生成但命令 exit 255；按 MELPA 自身提示关闭 badge 后 exit 0。
- MELPA PR：<https://github.com/melpa/melpa/pull/10360>，base `main`，head
  `liupeitao:add-openclaw-chat`，head SHA
  `23f605e99d28983e7921d9924d75982f9a76ca18`，diff 仅新增 recipe 一行；正文
  attribution footer 恰好 1 次。初始 CI 运行（2026-12-10T06:41:34Z 创建，
  06:41:49Z 结束）在 `Install dependencies` 步骤失败：Ubuntu archive 对
  `gsasl-common` / `libgsasl18` 返回 404，recipe build 步骤未执行；属 CI
  基础设施失败，不是 recipe/包构建错误。本账号无 `melpa/melpa` 写权限，
  无法重跑 workflow；PR 上显示 `build: fail`。
- 本地 `make package` 产物：`dist/openclaw-chat-0.1.0.tar`，内容为包根四个
  `.el`、`README.md`、`LICENSE`、构建时生成的 `openclaw-chat-pkg.el`；SHA-256
  见 §12.5（README 更新后需重新构建，以最新一次 `make package` 输出为准）。
- 未完成/需人工：MELPA review 与 CI 最终结论、合并后从干净 Emacs 验证
  `package-install`、可选的签名 tag `v0.1.0`。
