<div align="center">

<img src="docs/assets/logo.png" alt="TurboGuard logo" width="120">

# TurboGuard

[![CI](https://github.com/HearyShen/TurboGuard/actions/workflows/ci.yml/badge.svg)](https://github.com/HearyShen/TurboGuard/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/HearyShen/TurboGuard)](https://github.com/HearyShen/TurboGuard/releases/latest)
[![Platform](https://img.shields.io/badge/platform-macOS%2013%2B%20%C2%B7%20Intel-blue)](https://github.com/HearyShen/TurboGuard)
[![License](https://img.shields.io/badge/license-MIT-green)](LICENSE)

**让 Intel Mac 的睿频乖乖闭嘴——一个菜单栏开关 + 一条命令行。**

实时显示睿频介入状态，开机与唤醒后自动禁用，解决轻薄机身的发烫、续航下降与 GPU 性能不稳。

</div>

## 为什么需要它

Intel 睿频用功耗和发热换取有限的性能提升。在 MacBook 的轻薄机身里，这意味着：**烫手、掉电、GPU 无法稳定释放、体感卡顿**。

[Turbo Boost Switcher](https://www.rugarciap.com/Turbo-Boost-Switcher-for-OS-X/) 能免费禁用睿频，但每次**开机和睡眠唤醒后都要手动重关**。TurboGuard 在它安装的 KEXT 之上加了两样东西：

- **自动化**：开机 120 秒后、每次唤醒 20 秒后，自动重新禁用
- **交互层**：菜单栏图标随时显示状态，点一下就能开关；再加一个 `turboguard` 命令做同样的控制和整套的装/卸/升级

## 特性

- **菜单栏状态**：闪电 = 睿频开启，闪电带斜杠 = 已禁用；单色模板图标跟随系统明暗
- **一键控制**：菜单里禁用 / 恢复睿频、开关自动禁用，无需输密码
- **自动介入**：开机与唤醒后自动重载 KEXT，状态变化实时同步到图标
- **CLI 同款能力**：`turboguard status / disable / enable / auto-disable / logs`
- **轻量**：App 空闲零 CPU；daemon 常驻约 0.15% 单核；CLI 是短命进程，无常驻开销
- **日志自管理**：daemon 写入前原地裁剪，主日志约保留最近 500 行 / 256 KiB、错误日志 200 行 / 128 KiB，无归档、无系统轮转配置
- **一句话安装**：不需要 git、不需要 Xcode，本机不留源码目录
- **权限隔离**：App 和 CLI 日常控制由 root daemon 操作 KEXT，CLI 安装、升级与卸载按需请求管理员授权；daemon 只读用户投递的命令、只写 root 独有的运行目录，不跟随符号链接

## 工作原理

<div align="center">

<img src="docs/assets/architecture.svg" alt="架构图" width="760">

</div>

三个角色：

| 层 | 角色 | 生命周期 |
|---|---|---|
| 显示层 | 菜单栏 App | 可插拔，从 Launchpad 手动打开 |
| 控制层 | `turboguard` CLI | 短命进程，每条命令跑完即退出 |
| 执行层 | root daemon | LaunchDaemon 常驻，开机自启 |

三者通过文件通信，目录按属主划分成安全边界：

| 路径 | 属主 | 用途 |
|---|---|---|
| `~/Library/Application Support/TurboGuard/ipc/cmd-<id>` | 用户 | App / CLI 写入的命令；root daemon 只读、校验后即删 |
| `/Library/Application Support/TurboGuard/config` | root | 自动禁用开关（`AUTO_DISABLE=1\|0`，兼容旧格式） |
| `/Library/Application Support/TurboGuard/ipc/state` | root | KEXT 权威状态，用户只读，原地覆盖写 |
| `/Library/Application Support/TurboGuard/ipc/result-<id>` | root | 按命令编号隔离的回执，用户只读，过期自动清理 |

```
App / CLI ──写 cmd-<id>──> daemon 每 5s 扫信箱、执行、写 result-<id> ──> App / CLI 按 id 读回执
                                    │
                                    └── KEXT 状态变化后原地写 state ──> App 监听写事件、刷新图标
```

- **命令通道**：每条命令一个独立文件 `cmd-<id>`（编号由毫秒时间戳和完整 PID 生成）。daemon 只接受属主为安装用户、非符号链接的普通文件，且文件名必须与内容里的纯数字 `id` 一致；取出后立即删除。已等待 45 秒的请求会过期，客户端生成编号时会避开已有的命令和回执。操作开始后若等待超时，请先用 `turboguard status` 确认当前状态。
- **root 不向用户可写目录写任何文件**：`state` / `result-<id>` / `config` 全部落在 root 拥有、`0755` 的运行目录里，用户只读；旧版留在用户目录的 `config` 会在升级后首次安装 / 启动时自动迁移。
- **状态以 daemon 为准**：操作结束后 daemon 把实测结果写进 `state`。查询失败时，菜单栏显示问号，CLI 显示「未知」。`status` 的退出码 0 表示查询流程完成，判断实际状态请查看输出。其他工具改变 KEXT 后，可运行 `turboguard status` 主动查询并刷新菜单栏，通常要等一次命令轮询。
- **事件驱动**：App 用 `DispatchSource` 监听 `state` 的写事件，空闲时零调用、不轮询。（早期版本每 2 秒跑一次 `kmutil`，实测约占 40% 单核，已废弃。）

完整的重载时机：

- **开机**：等 120 秒让电源管理初始化稳定，再重载 KEXT
- **唤醒**：检测到 `kern.waketime` 变化后等 20 秒重载
- 连续唤醒从最后一次有效检测重新计时。开机检查与唤醒等待重叠时，合并为一次唤醒检查。关闭自动禁用时只刷新状态。
- 两个时刻都在等待结束时读取「自动禁用」开关。手动恢复睿频仅影响当前状态。若与定时检查在同一轮发生，后台先处理手动命令，再按开关决定是否重载。

## 前置要求

- **Intel Mac**（Apple Silicon 不适用）
- **macOS 13+**（MenuBarExtra 要求）
- 已安装 [Turbo Boost Switcher](https://www.rugarciap.com/Turbo-Boost-Switcher-for-OS-X/)，并**成功关闭过一次睿频**，使 KEXT `com.rugarciap.DisableTurboBoost` 处于 staged/loaded 状态

## 安装

一句话安装（会请求一次管理员权限）：

```bash
(tg_bootstrap=$(/usr/bin/curl -fsSL --max-time 60 https://raw.githubusercontent.com/HearyShen/TurboGuard/main/scripts/bootstrap.sh) && [[ -n "$tg_bootstrap" ]] && /bin/zsh -c "$tg_bootstrap")
```

bootstrap 只做一件事：下载 `turboguard` CLI 到临时目录，交给它完成安装。**不需要 git、不需要 Xcode 命令行工具，本机不留任何源码目录**。之后从 **Launchpad** 点 TurboGuard 图标即可打开菜单栏。

安装会自动接管旧的 `tbs-boot-wake-update.sh`：把它的 plist 与 daemon 脚本改名为 `.disabled`（不删除，可还原）。安装后请在 Turbo Boost Switcher 里关闭 “Open at Login”，避免两套机制冲突。

<details>
<summary>手动安装（已克隆源码、想自己编译）</summary>

```bash
git clone https://github.com/HearyShen/TurboGuard.git
cd TurboGuard
./scripts/check-paths.sh    # 静态检查 Swift 和 shell 源文件引用的系统工具路径
./scripts/build.sh          # 编译并 ad-hoc 签名，产出 build/TurboGuard.app 与 build/turboguard
./build/turboguard install --app ./build/TurboGuard.app  # 使用本次构建的 App（需 sudo 一次）
```

指定 `--app` 时，安装器检查本地 App 和 CLI 版本是否一致。直接运行 `turboguard install` 会下载与 CLI 版本对应的发布包。

</details>

## 用法

### 命令行

```bash
turboguard status                   # 睿频状态 + 自动禁用开关 + daemon 安装状态
turboguard disable                  # 禁用睿频
turboguard enable                   # 恢复睿频
turboguard auto-disable on|off      # 开关自动禁用（同时管开机与唤醒）
turboguard logs                     # 最近 40 行运行日志
turboguard help                     # 帮助
```

运维命令（需管理员权限）：

```bash
turboguard upgrade                  # 检查并更新整套组件，也可重试上次中断的升级
turboguard uninstall                # 彻底卸载，含 CLI 自身，系统无残留
```

### 菜单栏

点开图标即可看状态、禁用 / 恢复睿频、切换自动禁用、查看日志、检查更新、查看版本（关于 TurboGuard）、从菜单栏退出。

<div align="center">

<img src="docs/assets/menu.png" alt="TurboGuard 菜单栏菜单" width="280">

</div>

- 「关于 TurboGuard <版本>…」弹出 macOS 原生 About 面板（名称、版本、版权）
- 「检查更新…」在启动时静默检查，每天最多一次。点击菜单会重新查询，选择「立即升级」后，终端会核对你确认的版本并在安装完成后重开 App。如果发布版本已变化，请重新检查更新。

> 「从菜单栏退出」只关闭显示层，**不影响**后台 daemon 和睿频禁用状态。

### 自动禁用的语义

| 自动禁用 | 开机 120s | 唤醒 20s | daemon | 手动命令 |
|---|---|---|---|---|
| 开 | 自动重载 KEXT | 自动重载 KEXT | 常驻 | 可用 |
| 关 | 跳过 | 跳过 | 常驻 | 可用 |

关掉自动禁用**不是**回到 macOS 原生状态——daemon 依然在、依然响应手动命令，只是那两个时刻不再主动介入。彻底移除整套机制用 `turboguard uninstall`。

## 卸载

```bash
turboguard uninstall
```

删除 daemon、plist、App、配置、日志和 CLI 自身。不删 KEXT、不删 Turbo Boost Switcher。以后重装重跑安装命令即可。

如需立即手动恢复睿频：

```bash
sudo kmutil unload -b com.rugarciap.DisableTurboBoost
```

## 项目结构

<details>
<summary>展开</summary>

仓库源码：

| 路径 | 说明 |
|---|---|
| `App/` | SwiftUI 菜单栏程序 |
| `CLI/` | `turboguard` 命令行工具（运维 + 控制命令） |
| `Daemon/` | root daemon 脚本与 LaunchDaemon plist（编译时内嵌进 CLI） |
| `scripts/` | check-paths / build / release / bootstrap / make-icon / make-social-preview |
| `docs/assets/` | logo、菜单截图、架构图 |
| `.github/` | CI、Issue 模板、PR 模板、社交预览图 |

GitHub Release 资产：

| 资产 | 说明 |
|---|---|
| `turboguard` | CLI 二进制，bootstrap 首次下载、upgrade 自更新 |
| `TurboGuard.app.tar.gz` | 菜单栏 App，install / upgrade 按需下载 |
| `latest-version` | 版本号，供 upgrade 判断是否需要更新 |

安装后的机器（**无源码目录残留**）：

| 路径 | 说明 |
|---|---|
| `/usr/local/bin/turboguard` | CLI（控制中心） |
| `/Applications/TurboGuard.app` | 菜单栏 App（显示层） |
| `/usr/local/sbin/turboguard-daemon` | root daemon |
| `/Library/LaunchDaemons/com.local.turboguard.plist` | 开机自启配置 |
| `/Library/Application Support/TurboGuard/config` | 自动禁用开关（`AUTO_DISABLE=1\|0`，兼容旧格式） |
| `/Library/Application Support/TurboGuard/ipc/` | `state` 与 `result-<id>`（root 所有，用户只读） |
| `~/Library/Application Support/TurboGuard/ipc/` | 用户投递的 `cmd-<id>`（daemon 取走即删） |
| `/var/log/turboguard.log` | 运行日志（daemon 自维护，约最近 500 行 / 256 KiB 封顶） |
| `/var/log/turboguard-error.log` | 错误日志（约最近 200 行 / 128 KiB 封顶） |

</details>

## 开发

```bash
./scripts/release.sh --dry-run
```

开发分支可离线构建、测试、打包并解包验签。候选 CLI 和 App 在 `build/candidate/`，可在合入前反复验证。[本地与真机验证方法](docs/reference/testing.md)

`CLI/Core.swift` 是 CLI、App 与单元测试共用的纯逻辑（KV 解析、配置语义、版本比较），`build.sh` 会同时编进 App 与 CLI。

向 `main` 提 PR 或推送提交时，GitHub Actions 会运行脚本检查、单元测试、mock 集成测试和发布流程回归，并编译和验证 App 与 CLI。

`main` 为受保护分支。开发分支完成本地验证和相关真机验收、通过 PR CI 后合入（个人项目由所有者自审）。[贡献指南](CONTRIBUTING.md)

常用脚本：

| 脚本 | 用途 |
|---|---|
| `scripts/build.sh` | 默认编译本机架构的 App 和 CLI。加 `--release` 生成 `build/release/` 下的 Intel 版本，校验架构及最低系统版本 |
| `scripts/test.sh` | 本地跑全部检查与测试 |
| `scripts/release.sh` | 默认离线演练。维护者按[发布流程](CONTRIBUTING.md#发布)核对验收提交和 CI 后发布 |
| `scripts/make-icon.swift` | 重新生成 App 图标 |
| `scripts/make-social-preview.swift` | 重新生成仓库社交预览图（`.github/social-preview.png`） |

## 常见问题

<details>
<summary>开机后前两分钟为什么是「睿频开启」？</summary>

故意的。daemon 开机后等 120 秒让电源管理初始化稳定，再重载 KEXT 禁用睿频。这两分钟图标如实显示「开启」，到时自动切换。想缩短可改 `BOOT_DELAY`：已安装机器直接改 `/usr/local/sbin/turboguard-daemon` 后 `sudo launchctl kickstart -k system/com.local.turboguard`（下次 `upgrade` 会覆盖手改）；从源码改 `Daemon/turboguard-daemon.sh` 则需重新编译安装。

</details>

<details>
<summary>为什么 Apple Silicon 不支持？</summary>

M 系列没有这套 Intel Turbo Boost KEXT 机制，也没有对应的 `kmutil load` 禁用方式。本项目明确只支持 Intel Mac。

</details>

<details>
<summary>升级 Turbo Boost Switcher 后失效了？</summary>

它可能改了 KEXT ID。核对 `App/Constants.swift` 里的 `kextID` 与 `Daemon/turboguard-daemon.sh` 里的 `KEXT_ID`，改成新 ID 后重新编译发布。

</details>

<details>
<summary>ad-hoc 签名安全吗？</summary>

本项目采用 ad-hoc 签名，适合自用与从源码构建，**没有做 Developer ID 签名与公证**。从 GitHub Release 下载的资产已去除 quarantine 属性；若你的系统拦截，可在「系统设置 → 隐私与安全性」里手动允许。

</details>

## 项目上下文（开发者 / AI Agent）

面向后续开发者与 AI Agent 的工程上下文见 [docs/](docs/README.md)：上手指南、概念澄清、架构决策、演进历史、排错记录、测试体系与协作方式。AI Agent 请先读 [docs/guides/AGENTS.md](docs/guides/AGENTS.md)。

## 贡献

欢迎 Issue 与 PR。请先读 [CONTRIBUTING.md](CONTRIBUTING.md) 了解分支与发布流程；参与即表示同意 [行为准则](CODE_OF_CONDUCT.md)，安全问题请按 [安全策略](SECURITY.md) 私下报告。

## License

[MIT](LICENSE) © Heary Shen
