# TurboGuard

macOS 菜单栏小工具：实时显示 Intel Mac 的睿频（Turbo Boost）介入状态，提供一键开关与自动禁用策略。

## 背景

Intel 睿频以功耗和发热换取有限的性能提升。在 MacBook 轻薄机身里，它会导致机身发烫、续航下降，并让 GPU 性能无法稳定释放，产生卡顿。

Turbo Boost Switcher 可以免费禁用睿频，但无法自动介入，每次重启/唤醒后都要手动操作。TurboGuard 在它安装的内核扩展（KEXT）之上加了一层自动化与菜单栏交互。

## 工作原理

三个角色：

```
菜单栏 App（用户态，无 root）
  ├─ 读状态：读 ipc/state（daemon 写出的权威状态）+ 读 config 文件
  ├─ 写命令：往 ipc/command 写一封信（带编号）
  └─ 收通知：监听 ipc/state 的写事件，状态变了才刷新
  （App 运行时不跑 kmutil；仅首次启动、state 为空时兜底查一次）
                    │ 命令文件
                    ▼
Root 守护进程（LaunchDaemon，常驻）
  ├─ 每 5 秒轮询 ipc/command，取走并执行命令，回信到 ipc/result
  ├─ 开机 120s 后、唤醒 20s 后重载 KEXT（受自动禁用开关控制）
  ├─ 每次改变 KEXT 状态后写 ipc/state，通知 App 刷新
  └─ 执行 kmutil load/unload com.rugarciap.DisableTurboBoost
                    │
                    ▼
DisableTurboBoost.kext（内核态）
  加载 = 睿频禁用；卸载 = 睿频恢复
```

要点：

- **App 不提权**，只写命令文件；真正的 KEXT 操作由 root daemon 执行。
- **命令通道**是文件信箱：App 写信、daemon 每 5 秒取信、执行后按编号回信，App 按编号确认。取信间隔从最初的 1 秒调到 5 秒，空闲 CPU 占用从约 0.55% 降到约 0.15% 单核，代价是操作后平均 2.5 秒、最长约 6 秒（含 KEXT 操作本身）生效——对低频操作足够。
- **状态由 daemon 提供，事件驱动刷新**：daemon 每次操作 KEXT 后都用 `kmutil` 校验是否生效，再把结果（`kext=on/off`）写进 `ipc/state`。App 监听该文件的写事件、直接读内容更新图标，运行时不跑任何 `kmutil`。仅在 App 首次启动且 state 为空时兜底查一次。（早期版本 App 每 2 秒跑一次 `kmutil`，实测约占 40% 单核，已废弃。）
- 开机/唤醒的重载时机由 daemon 掌管，写 state 后 App 图标自动同步，不会显示过期状态。

支持的命令：`status`、`disable`、`reload`、`enable`、`set-auto on|off`。

## 前置要求

- Intel Mac（Apple Silicon 不适用）
- 已安装 Turbo Boost Switcher，并成功关闭过一次睿频，使其 KEXT `com.rugarciap.DisableTurboBoost` 处于 staged/loaded 状态
- macOS 13+（MenuBarExtra 要求）

## 安装

一句话安装（会请求管理员权限）：

```bash
curl -fsSL https://raw.githubusercontent.com/HearyShen/TurboGuard/main/scripts/bootstrap.sh | zsh
```

bootstrap 只做一件事：从 GitHub Release 下载 `turboguard` CLI 到临时目录，交给它完成安装。**不需要 git、不需要 Xcode 命令行工具，本机也不会留下任何源码目录**。CLI 的 `install` 会：安装内嵌的 root daemon 与 plist → 按需下载 App 装进 `/Applications` → 把 CLI 自身装到 `/usr/local/bin` → 加载 daemon。之后从 **Launchpad** 点 TurboGuard 图标即可打开菜单栏。

手动分步安装（已克隆源码、想自己编译时）：

```bash
./scripts/check-paths.sh    # 静态检查：确认脚本里调用的系统工具路径都存在
./scripts/build.sh          # 编译并 ad-hoc 签名，产出 build/TurboGuard.app 与 build/turboguard
./build/turboguard install  # CLI 自行安装整套（需 sudo 一次）
```

安装会自动接管旧的 `tbs-boot-wake-update.sh` 方案：把它的 plist 与 daemon 脚本改名为 `.disabled`（不删除，可随时还原），避免两套机制冲突。安装后请在 Turbo Boost Switcher 里关闭 “Open at Login”。

## turboguard CLI

CLI 是控制中心，菜单栏 App 只是显示层。控制命令完全离线（读写命令信箱，不联网、不依赖源码目录）：

```bash
turboguard status           # 睿频状态 + 自动禁用开关 + daemon 安装状态
turboguard disable          # 禁用睿频
turboguard enable           # 恢复睿频
turboguard auto-disable on|off  # 开关自动禁用（开机与唤醒）
turboguard logs             # 查看最近 40 行日志
turboguard upgrade          # 从 Release 升级 CLI、daemon 与 App
turboguard uninstall        # 彻底卸载（含 CLI 自身）
turboguard help             # 帮助
```

卸载（`uninstall` 会删除 daemon、plist、App、配置、日志和 CLI 自身，系统无残留；不删 KEXT 与 Turbo Boost Switcher）：

```bash
turboguard uninstall
# 以后重装：重新跑一次上面的 bootstrap 一句话命令
```

如需立即恢复睿频：

```bash
sudo kmutil unload -b com.rugarciap.DisableTurboBoost
```

## 菜单栏功能

- 菜单栏图标：闪电 = 睿频开启；闪电带斜杠 = 睿频已禁用（单色模板，跟随系统明暗外观）
- Launchpad / 应用程序图标：深墨色圆角底 + 黄色闪电带斜杠（由 `scripts/make-icon.swift` 生成，可复现）
- 点击展开：
  - 当前状态 + CPU 型号
  - 禁用睿频
  - 恢复睿频
  - 自动禁用睿频（开关，同时控制开机与唤醒两个时刻）
  - 查看日志…
  - 从菜单栏退出（只关闭显示，daemon 与睿频禁用不受影响）

「自动禁用」关闭后 daemon 依旧运行、依旧响应手动命令，只是开机与唤醒时不再主动重载 KEXT；睿频状态完全由手动控制。

## 文件布局

仓库源码：

| 路径 | 说明 |
|---|---|
| `App/` | SwiftUI 菜单栏程序 |
| `CLI/` | turboguard 命令行工具（运维 + 控制命令） |
| `Daemon/` | root daemon 脚本与 LaunchDaemon plist（编译时内嵌进 CLI） |
| `scripts/` | check-paths / build / release / bootstrap / make-icon 脚本 |

GitHub Release 资产：

| 资产 | 说明 |
|---|---|
| `turboguard` | CLI 二进制，bootstrap 首次下载、upgrade 自更新 |
| `TurboGuard.app.tar.gz` | 菜单栏 App，CLI install/upgrade 按需下载 |

安装后的机器（**无源码目录残留**）：

| 路径 | 说明 |
|---|---|
| `/usr/local/bin/turboguard` | CLI（控制中心） |
| `/Applications/TurboGuard.app` | 菜单栏 App（显示层） |
| `/usr/local/sbin/turboguard-daemon` | root daemon |
| `/Library/LaunchDaemons/com.local.turboguard.plist` | 开机自启配置 |
| `~/Library/Application Support/TurboGuard/config` | 自动禁用开关（`AUTO_DISABLE=1|0`，兼容旧格式） |
| `~/Library/Application Support/TurboGuard/ipc/` | 命令、结果、状态三个文件 |
| `/var/log/turboguard.log` | 运行日志 |
| `/var/log/turboguard-error.log` | 错误日志 |

## 说明

- 项目采用 ad-hoc 签名，仅适合本机自用，未做分发签名与公证。
- 依赖 Turbo Boost Switcher 安装的 KEXT；App 升级可能改 KEXT ID，届时 `Constants.swift` 里的 `kextID` 需同步更新。
