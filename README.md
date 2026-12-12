# TurboGuard

macOS 菜单栏小工具：实时显示 Intel Mac 的睿频（Turbo Boost）介入状态，并提供一键开关与自动化策略。

## 背景

Intel 睿频以功耗和发热换取有限的性能提升。在 MacBook 轻薄机身里，它会导致机身发烫、续航下降，并让 GPU 性能无法稳定释放，产生卡顿。

Turbo Boost Switcher 可以免费禁用睿频，但无法自动介入，需要每次重启/唤醒后手动操作。TurboGuard 在其内核扩展（KEXT）之上加了一层自动化和菜单栏交互。

## 架构

```
菜单栏 App（用户态，无 root）
  ├─ 读状态：kmutil showloaded（免 root）
  └─ 写命令：~/Library/Application Support/TurboGuard/ipc/command
                    │ 命令文件
                    ▼
Root 守护进程（LaunchDaemon，常驻）
  ├─ 轮询命令：disable / enable / reload / status / set-autoboot / set-autowake
  ├─ 开机延迟 120s 后重载 KEXT
  ├─ 唤醒延迟 20s 后重载 KEXT
  └─ 执行 kmutil load/unload com.rugarciap.DisableTurboBoost
```

App 全程不提权，只写命令文件；守护进程以 root 执行实际的 KEXT 操作。两者通过结果文件确认执行结果。

## 前置要求

- Intel Mac（Apple Silicon 不适用）
- 已安装 Turbo Boost Switcher，并成功关闭过一次睿频（使其 KEXT `com.rugarciap.DisableTurboBoost` 处于 staged/loaded 状态）
- macOS 13+（MenuBarExtra 要求）

## 构建与安装

```bash
./scripts/build.sh          # 用 swiftc 编译并 ad-hoc 签名，产出 build/TurboGuard.app
./scripts/install.sh        # 安装 root 守护进程（需要 sudo 一次）
open build/TurboGuard.app   # 启动菜单栏程序
```

卸载：

```bash
./scripts/uninstall.sh
```

安装后请在 Turbo Boost Switcher 里关闭 “Open at Login”，避免两套机制冲突。

## 菜单栏功能

- 图标：闪电 = 睿频开启；闪电带斜杠 = 睿频已禁用
- 点击展开：
  - 当前状态（CPU 型号）
  - 禁用睿频
  - 恢复睿频
  - 开机自动禁用（开关）
  - 唤醒后自动禁用（开关）
  - 查看日志
  - 从菜单栏退出（仅关闭显示，daemon 与睿频禁用不受影响）

手动“恢复睿频”后不会与自动策略冲突：自动策略只控制开机与唤醒这两个时刻。

## 文件布局

| 路径 | 说明 |
|---|---|
| `App/` | SwiftUI 菜单栏程序 |
| `Daemon/` | root 守护进程脚本与 LaunchDaemon plist |
| `scripts/` | 构建、安装、卸载脚本 |
| `~/Library/Application Support/TurboGuard/config` | 自动策略配置 |
| `/var/log/turboguard.log` | 运行日志 |

## 说明

项目采用 ad-hoc 签名，仅适合本机自用，未做分发签名与公证。
