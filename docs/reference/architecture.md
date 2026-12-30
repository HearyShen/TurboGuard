# 架构与设计决策

本文记录**为什么这么设计**，而不是"代码是什么"。代码结构见根 README。

## 三层分离

| 层 | 角色 | 生命周期 | 权限 |
|---|---|---|---|
| 菜单栏 App | 显示层 | 可插拔，用户从 Launchpad 打开 | 用户态，无 root |
| `turboguard` CLI | 控制层 + 运维 | 短命进程，跑完即退 | 用户态；运维命令用 sudo -S 提权 |
| root daemon | 执行层 | LaunchDaemon 常驻，开机自启 | root，唯一碰 KEXT 的进程 |

三层通过 `~/Library/Application Support/TurboGuard/ipc/`（用户投递箱）和 `/Library/Application Support/TurboGuard/`（root 产出）下的文件通信。

## 关键决策与权衡

### 1. 为什么用"文件信箱"而不是 XPC

**约束**：本机 0 个代码签名身份。XPC / privileged helper（smjobbless）需要签名校验，走不通。

**方案**：App / CLI 写一个命令文件，daemon 每 5 秒取走、执行、写回回执；按编号（毫秒时间戳和 PID）核对回执。待处理命令按文件修改时间计算 45 秒有效期，已经开始的系统操作超时后需要重新查询结果。

**禁用时的重载**：剩余时间不足时保留已加载的扩展。卸载后若状态查询失败，只补查一次，不重复卸载。即使卸载命令报错，确认扩展已卸载后仍尝试恢复加载一次，后续重试受原期限约束。若仍无法确认，发布 `unknown` 并报告失败。

**权衡**：
- 好处：无需签名、无需 NOPASSWD sudo、跨进程解耦
- 代价：命令有最多 ~5 秒延迟。对"禁用睿频"这种低频操作完全可接受

### 2. 为什么状态是"事件驱动"而非轮询

**踩过的坑**（[troubleshooting.md](troubleshooting.md) 详述）：早期 App 每 2 秒跑一次 `kmutil showloaded` 查状态，实测**约占 40% 单核**——`kmutil` 是枚举全部 KEXT 的重命令，不是轻量调用。

**方案**：
- daemon 是操作 KEXT 的人，它最清楚状态。每次操作后用 `kmutil` 校验，把结果（`kext=on/off/unknown`，查询失败时为 `unknown`）写进 `state` 文件
- App 用 `DispatchSource` 监听 `state` 的写事件，收到才刷新图标；运行时零系统调用
- 只有 App 首次启动、state 为空时才兜底查一次 kmutil

**要点**：state 文件写入必须**原地覆盖**（`>`），不能用 `mv` 替换——否则 inode 变了，DispatchSource 监听失效。

### 3. 为什么轮询间隔是 5 秒

daemon 身兼两职：消费命令 + 检测唤醒。间隔从最初的 1 秒调到 5 秒：

| 间隔 | 空闲 CPU | 命令平均等待 |
|---|---|---|
| 1 秒 | ~0.55% 单核 | 0.5 秒 |
| 5 秒 | ~0.15% 单核 | 2.5 秒 |

daemon 按实际经过秒数安排开机 120 秒和最近一次唤醒检测后 20 秒的检查。每 10 秒及到期时采样，等待中的唤醒检查覆盖同时到期的开机检查。考虑过 launchd `WatchPaths` 做事件驱动，但 Apple 官方明确劝退（可能丢失事件、捕获到不一致状态），`QueueDirectories` 虽可靠但唤醒检测仍无法事件化——收益不抵复杂度。

优先比较 `sysctl` 的唤醒时间。仅在它不可用时读取 `pmset`，按日志时区解析 `Wake` / `DarkWake` 的时间，不把 `Wake Requests` 计划当作唤醒。只接受监听启动、最近一次成功主采样或已处理事件之后的新记录。若备用来源已触发，主来源恢复时重新取基线，避免同一次唤醒重复重载。

### 4. 安全边界（v1.1.9 加固）

最初 daemon 把 `state`/`result`/`config` 写在**用户可写目录**并 chown 给用户——这构成 symlink + chown 的本地提权链。

**加固后**：
- 用户目录的 `ipc/` 只是"命令投递箱"：root 只读，校验属主/类型/文件名后删除，**绝不向用户可写目录写任何文件**
- root 产出的 `state`/`result-<id>`/`config` 一律写在 root 拥有、0755 的 `/Library/Application Support/TurboGuard/`，用户只读
- 命令文件名 `cmd-<id>` 必须与内容 id 一致且为纯数字；拒绝符号链接、非普通文件、属主不符者
- 回执按 id 隔离为 `result-<id>`，定期清理

### 5. 提权：为什么用 sudo -S + termios

Swift `Process` 启动的**交互式 sudo** 拿不到 TTY 控制——密码明文显示、回车无效（详见 [troubleshooting.md](troubleshooting.md)）。

**最终方案**：
- CLI 自己用 `termios`（`tcgetattr` / 清 `ECHO` / `tcsetattr`）读密码，正确隐藏回显
- 读一次存全局，所有 sudo 命令统一用 `sudo -S -p ""` 从 stdin 管道喂密码
- 不依赖 TTY 凭证缓存，彻底绕开问题

### 6. 分发：为什么是"下载 CLI → CLI 自安装"

从"clone 源码 + 本地编译"演进到预编译分发，最终形态：

- bootstrap 只做一件事：从 Release 下载 `turboguard` CLI 到临时目录，交给它完成安装
- CLI 内嵌 daemon 模板与 plist（编译时 base64 注入 `Embedded.swift`），按需下载 App
- 本机**不留源码目录**；卸载彻底删 CLI 自身

版本号单一来源 `VERSION` 文件：build.sh 注入 `Embedded.version` 和 App Info.plist，release.sh 从它读 tag。

### 7. 图标：squircle + 超采样

- 用超椭圆公式（n=4.2）生成 squircle 路径，四角透明、连续圆角，贴合 macOS 原生图标
- 1024 基准画布绘制后高质量降采样，边缘锐利
- SF Symbol 着色必须用 `NSImage.SymbolConfiguration(paletteColors:)`；画到 CGContext 要用 `cgImage(forProposedRect:)` 而非 NSImage.draw（后者会触发 y 翻转）

### 8. 日志：daemon 自维护上限

不引入 newsyslog 配置或归档服务：daemon 在 `log()` / `err()` 写入前、启动时及每 30 分钟检查，超过阈值就原地裁剪到最近 N 行（主 500 行 / 256 KiB，错误 200 行 / 128 KiB）。原地回写保留 launchd 使用的 inode。回写前在同目录保留 `.recover`，遇到空文件时自动恢复。若活动日志已有不同内容，保留该日志并将最近一次冲突的完整副本移至 `.recover.previous`。之后仍会裁剪活动日志。下一次回写冲突会更新该副本，卸载时随日志清理。

## 单一事实来源

| 事项 | 来源 |
|---|---|
| 版本号 | `VERSION` 文件 |
| KEXT ID（三处同值，改一处要全改）| `App/Constants.swift` 的 `kextID`（App 状态匹配）、`CLI/main.swift` 的 `kextID`（status 兜底 / uninstall 提示）、`Daemon/turboguard-daemon.sh` 的 `KEXT_ID`（kmutil load/unload）|
| 自动禁用语义 | `CLI/Core.swift` 的 `autoDisable(fromConfig:)` + daemon 的 `read_config` |
| 命令协议 | `CLI/Core.swift` 的 `makeCommand` / `parseResult` |
