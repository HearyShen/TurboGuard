# 原始脚本解读：tbs-boot-wake-update.sh

这是 TurboGuard 的起点。用户最初的需求是："这份脚本能用，但交互不友好，想做一个 macOS 菜单栏小工具。" 本文解读脚本本身，并说明它如何演进出 TurboGuard。

原文见 [tbs-boot-wake-update.sh](tbs-boot-wake-update.sh)（逐字节归档）。

---

## 脚本定位

一个 **安装/管理脚本**：本身不提供禁用睿频的核心能力，而是把 Turbo Boost Switcher 装的内核扩展（KEXT）包装成 root 级 LaunchDaemon，在每次开机/睡眠唤醒后重新加载它，省去手动重关。

前置依赖：Intel Mac + 已用 Turbo Boost Switcher 成功关过一次睿频（让 KEXT 处于 staged 状态）。

## 配置（1–17 行）

| 变量 | 含义 |
|---|---|
| `LABEL` / `PLIST` | LaunchDaemon 标识 `com.local.disable-turbo-boost`，装在 `/Library/LaunchDaemons/` |
| `KEXT_ID` | `com.rugarciap.DisableTurboBoost` |
| `DAEMON_SCRIPT` | 真正干活的守护脚本 `/usr/local/sbin/disable-turbo-boost-boot` |
| `BOOT_DELAY=120` / `WAKE_DELAY=20` | 开机后等 120 秒、唤醒后等 20 秒再重载（等电源管理初始化稳定）|
| `POLL_INTERVAL=10` | 每 10 秒轮询是否发生唤醒 |
| `OLD_*` | 旧方案遗留文件（旧 LaunchAgent、NOPASSWD sudoers、root wrapper），迁移时清理 |

## 生成的 daemon（39–119 行）

用 heredoc 生成一个独立 zsh 脚本并安装为 root 可执行：

- **`wake_marker()`**：判断"是否刚唤醒"的指纹。优先 `sysctl kern.waketime`，不可用则退回 `pmset -g log` 最后一条 Wake/DarkWake 记录的 cksum 哈希
- **`reload_kext()`**：若 KEXT 已加载先 `kmutil unload`，然后最多 10 次 `kmutil load`，每次 load 后确认真的 loaded 才算成功
- **主流程**：记录初始 marker → 睡 120 秒 → 重载一次 → 死循环：每 10 秒取一次 marker，和上次不同就判定为唤醒 → 等 20 秒 → 重载 → 重新同步 marker

## LaunchDaemon 配置（121–144 行）

`RunAtLoad`（开机即启动）+ `KeepAlive`（挂了自动拉起）+ `ProcessType=Background` + `ThrottleInterval=10`，日志重定向到 `/var/log/`。

## 子命令（202–258 行）

`install`/`update`（默认）、`test`（立即重载验证）、`status`、`logs`、`uninstall`。调用方式：脚本路径 [命令]。

---

## 它如何演进出 TurboGuard

| 原脚本已有的 | TurboGuard 保留 / 改造 |
|---|---|
| root daemon 常驻 | 保留，仍是 LaunchDaemon + KeepAlive |
| 开机 120s / 唤醒 20s 重载 KEXT | 保留，语义不变 |
| 每 10s 轮询唤醒标记 | 保留（`WAKE_TICKS` 派生）|
| `kmutil load/unload` 同一 KEXT | 保留，一行未碰 |
| 命令行交互 | **改造**：换成菜单栏 App + CLI |
| — | **新增**：命令信箱（App/CLI 指挥 daemon）|
| — | **新增**：事件驱动状态通知（state 文件 + DispatchSource）|
| — | **新增**：单次 `AUTO_DISABLE` 开关（原脚本写死）|
| — | **加固**：IPC 安全边界、sudo 提权、预编译分发 |

一句话：**底层机制完全继承，交互层与工程化是新建的。** 这解释了为什么 TurboGuard 的诸多参数与原脚本一致——不是巧合，是刻意保留。

## 从原脚本继承的关键认知

1. **轮询是必要的**：shell 脚本收不到系统唤醒通知，只能反复检查 `kern.waketime`。这不是设计缺陷，是机制约束。
2. **120 秒不是拍脑袋**：等电源管理初始化稳定再介入，过早重载可能无效。
3. **KEXT 是唯一的禁用手段**：TurboGuard 不自己实现禁用能力，始终依赖 Turbo Boost Switcher 的 KEXT。这个前提从原脚本延续至今。

详见 [../reference/architecture.md](../reference/architecture.md) 与 [../reference/evolution.md](../reference/evolution.md)。
