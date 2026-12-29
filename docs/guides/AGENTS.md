# TurboGuard — 开发者 / AI Agent 上手指南

这份文档给**第一次接触本项目的开发者和 AI Agent**看。目标：读完能正确理解项目、安全地改动代码、用对验证方式，不重蹈历史上踩过的坑。

如果只读一份文档，读这份；细节再按需查其他文档。

---

## 1. 项目是什么

**TurboGuard** 是 macOS 上管理 Intel CPU 睿频（Turbo Boost）的轻量工具。核心诉求：睿频让轻薄机身发烫、掉电、GPU 性能不稳，需要**禁用**它，且要在**开机和睡眠唤醒后自动重新禁用**。

它不自己实现禁用能力——底层依赖 Turbo Boost Switcher 安装的 KEXT `com.rugarciap.DisableTurboBoost`。TurboGuard 加的是**自动化 + 交互层**：

- 菜单栏 App：看状态、点一下开关
- `turboguard` CLI：同样能控制，外加安装/升级/卸载
- root daemon：常驻，真正执行 KEXT 重载

**关键前提**：只支持 Intel Mac + macOS 13+。Apple Silicon 不适用（没有这套 KEXT 机制）。

---

## 2. 三层架构（最重要的心智模型）

```
菜单栏 App (显示) ─┐
                  ├─ 文件信箱 ipc/ ──> root daemon (执行) ──> KEXT (内核态)
turboguard CLI(控制)┘
```

| 层 | 角色 | 生命周期 | 权限 |
|---|---|---|---|
| 菜单栏 App | 显示层 | 可插拔，用户从 Launchpad 打开 | 用户态，无 root |
| CLI | 控制层 + 运维 | 短命进程，跑完即退 | 用户态；运维命令用 `sudo -S` |
| root daemon | 执行层 | LaunchDaemon 常驻，开机自启 | root，唯一碰 KEXT 的进程 |

**三条铁律**：
1. **日常控制由 daemon 操作 KEXT**。CLI 安装、升级和卸载按需请求管理员权限
2. **daemon 是状态的唯一权威**——它操作 KEXT 后用 kmutil 校验，把结果写进 state 文件；其他层读文件，不重复查内核
3. **状态变化靠文件写事件通知**（`DispatchSource`），不是轮询

### 通信协议（v1.1.9 起的安全形态）

- 命令投递：`~/Library/Application Support/TurboGuard/ipc/cmd-<id>`（用户可写，root 只读）
- 回执：`/Library/Application Support/TurboGuard/ipc/result-<id>`（root 拥有，用户只读）
- 权威状态：`/Library/Application Support/TurboGuard/ipc/state` 与 `config`（root 拥有，用户只读）

`id` 是毫秒时间戳 + pid，必须与文件名一致且为纯数字。daemon 拒绝符号链接、非普通文件、属主不符者。详见 [architecture.md](../reference/architecture.md)。

---

## 3. 技术栈与构建

| 项 | 值 |
|---|---|
| App | SwiftUI `MenuBarExtra`（macOS 13+）|
| CLI / daemon | Swift / zsh |
| 编译 | `swiftc`，**无需完整 Xcode**，Command Line Tools 即可 |
| 签名 | ad-hoc（`codesign --sign -`）|
| 分发 | GitHub Release 三个资产 + `bootstrap.sh` 一句话安装 |
| CI | GitHub Actions，`macos-latest` |

开发分支的完整本地验证入口

```bash
./scripts/release.sh --dry-run
```

脚本依次构建、打包、运行 `test.sh`、解包验签并检查版本和 CLI。使用 `build/candidate/` 里的同一批文件做[真机验证](../reference/testing.md)。定位问题时也可以单独运行 `scripts/build.sh` 和 `scripts/test.sh`。

`build.sh` 会做三件事：编译 App、把 daemon 脚本 + plist + 版本号 base64 注入 `CLI/Embedded.swift`、编译 CLI。**改了 VERSION 必须先 build 再 test**，否则一致性检查会拦（正确行为）。

---

## 4. 目录地图

```
App/                 SwiftUI 菜单栏程序（显示层）
CLI/                 turboguard 命令行工具
  main.swift         命令解析、控制命令、sudo 提权
  ops.swift          install / upgrade / uninstall
  Core.swift         纯逻辑（KV 解析、配置语义、版本比较）——单测直接测它
  Embedded.swift     由 build.sh 生成，勿手改
Daemon/              root daemon 脚本 + LaunchDaemon plist
scripts/             build / test / release / bootstrap / make-icon / check-paths
tests/main.swift     核心逻辑单测（直接编译运行，数量见测试输出）
docs/                本档案目录
Resources/           Info.plist + AppIcon.icns
```

---

## 5. 硬约束（违反会出事）

1. **系统工具一律用绝对路径**（`/usr/bin/printf`、`/bin/sleep` …）。macOS 没有 `/bin/printf`，曾导致 daemon 失效。`check-paths.sh` 会拦截。
2. **不要引入新的常驻轮询**。状态变化用文件写事件通知。调整 daemon 的检查间隔后，验证开机 120 秒、唤醒采样 10 秒、检测到唤醒后等待 20 秒的时序。
3. **权限最小化**：App 和 CLI 日常控制使用文件信箱，CLI 运维命令按需通过 `sudo -S` 授权（见 [troubleshooting.md](../reference/troubleshooting.md)）。
4. **KEXT ID 三处同值，改时必须全部同步**：`App/Constants.swift` 的 `kextID`（App 状态匹配）、`CLI/main.swift` 的 `kextID`（status 兜底查询与 uninstall 提示）、`Daemon/turboguard-daemon.sh` 的 `KEXT_ID`（daemon 执行 kmutil load/unload）。漏改任一处都会导致行为不一致。
5. **版本号单一来源**：`VERSION` 文件。不要手改 `Embedded.swift` 或 Info.plist 的版本。
6. **state 文件原地覆盖**（`>`），让菜单监听能够持续复用原有的文件描述符。
7. **改完必须跑 `./scripts/test.sh`**，CI 跑的是同一套。

---

## 6. 工作方式（协作约定）

- **合入前**，在开发分支验证候选包。PR 写明实际测试的提交、环境和结果。真机项待测时保持 Draft，给出操作和预期，收到实测结果后再记录验收。更新提交后复测。最终提交的 PR CI 成功后，由仓库所有者按[贡献指南](../../CONTRIBUTING.md#pr-流程)复核并合入 `main`。所有者自己的 PR 采用自审。
- **正式发布**按[贡献指南](../../CONTRIBUTING.md#发布)执行。维护者等 main CI 通过后使用 `--publish`，由脚本核对验收记录和代码并创建 tag。发布后验证公开下载和升级，结果写在发布 PR 的评论中。
- **设计对齐**：架构级改动先给方案（含权衡），用户拍板再实施。
- **证据导向**：结论要有实测或代码依据；区分"机制证据"和"效果证据"（见 [concepts.md](concepts.md) 关于睿频验证的问答）。

### 沙箱限制（AI Agent 必读）

开发环境**禁止 sudo、无真实 TTY**。因此：

- 提权链路（install/upgrade/uninstall 的 sudo 部分）**无法亲自端到端验证**
- 涉及提权的结论一律标注"需用户真机验证"，**不要假装通过**
- 能做的：编译、单测、mock 集成测试、最小复现、逻辑推理
- 用户是本机操作的执行者（有 sudo、有 TTY）

---

## 7. 常见任务配方

| 要做什么 | 怎么做 |
|---|---|
| 加一个 CLI 命令 | `CLI/main.swift` 的 switch 加 case；控制命令走 `send("...")`，daemon 的 case 分支要同步 |
| 改 daemon 逻辑 | 改 `Daemon/turboguard-daemon.sh`；注意时间参数派生、state 原地写、命令校验 |
| 改菜单文案 | `App/StatusBarView.swift`；成功状态不重复显示（头部已体现）|
| 改图标 | `swift scripts/make-icon.swift <目录.iconset>` → `iconutil -c icns`，注意 squircle 与着色方式 |
| 发版 | 见第 6 节 |
| 验证睿频真的生效 | 见 [concepts.md](concepts.md) — `machdep.xcpm` 参数不能判断，要用 powermetrics |

---

## 8. 继续阅读

| 文档 | 何时读 |
|---|---|
| [concepts.md](concepts.md) | **必读**：澄清常见理解困惑（CLI 与 App 关系、轮询、自动禁用语义、睿频验证等）|
| [architecture.md](../reference/architecture.md) | 要改架构、理解设计权衡 |
| [troubleshooting.md](../reference/troubleshooting.md) | 遇到诡异问题、避免重复踩坑 |
| [testing.md](../reference/testing.md) | 改完代码怎么验证、真机核验清单 |
| [evolution.md](../reference/evolution.md) | 了解来龙去脉、版本脉络 |
| [collaboration.md](../reference/collaboration.md) | 协作节奏、分工边界、发版流程 |
