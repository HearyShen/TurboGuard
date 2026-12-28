# 演进历史

从一份 shell 脚本到开源项目的脉络。日期为 2026 年 12 月。

## 起点：解读现有脚本

用户已有 `~/Downloads/tbs-boot-wake-update.sh`：root LaunchDaemon，开机等 120 秒、唤醒等 20 秒后重载 `com.rugarciap.DisableTurboBoost` KEXT 来禁用睿频，但每次要手动操作。

用户诉求：做一个 macOS 菜单栏小工具，能看状态、能开关、轻量。

## 第一阶段：菜单栏 App（v1.0.0，12-12）

- **架构**：SwiftUI MenuBarExtra + 命令文件 + root daemon
- **环境约束**：Intel i7-9750H / macOS 15.8.3 / 只有 Command Line Tools（无 Xcode）/ 0 签名身份
- **设计对齐**：命名 TurboGuard、单色图标、菜单项不厌其简、不要全局快捷键
- **迭代**：
  - 废弃 App 的 2 秒 kmutil 轮询 → 事件驱动（省 40% 单核）
  - 两个自动开关合并成一个 `AUTO_DISABLE`
  - 图标从直角 → squircle → 修复翻转（三次返工）
  - 分发从源码 clone → Release 预编译包
- **真机验证**：开机前 2 分钟闪电开启、120 秒后带斜杠，图标自动切换

## 第二阶段：CLI 化（v1.1.0，12-12 晚）

用户洞察："缺一个 turboguard CLI 承载装/卸/升级和睿频控制，用户就不用留源码目录了。" 用户拍板：**CLI 轻量 + 按需下载**、**uninstall 彻底删 CLI 自身**。

- daemon 脚本与 plist 编译时内嵌进 CLI，运行时零源码依赖
- bootstrap 极简化：下载 CLI → 调 install → 临时目录删除
- 版本号单一来源 `VERSION`
- 命令 `auto` → `auto-disable`（用户指出语义不清）

## 第三阶段：提权调试五连（v1.1.2 ~ v1.1.5，12-12 晚）

install/upgrade/uninstall 卡在提权，连续四轮修复：

| 版本 | 尝试 | 结果 |
|---|---|---|
| v1.1.2 | 修 `run()` 里 `readDataToEndOfFile()` 永久阻塞 | 修了卡死，但 sudo 交互仍失败 |
| v1.1.3 | 显式 stdio 继承 + `-n` 预检测 | 密码明文、回车无效 |
| v1.1.4 | `readpassphrase` | macOS 传 nil buffer 返回 nil，失败 |
| v1.1.5 | **termios 自读密码 + sudo -S 喂入** | ✅ 成功 |

**教训**：Swift Process 启动的交互式 sudo 拿不到 TTY；密码自己读、sudo 用 -S。

## 第四阶段：细节打磨（v1.1.6 ~ v1.1.8，12-12 深夜）

- **v1.1.6**：upgrade 先比对版本（Release 加 `latest-version` 资产），已是最新直接跳过
- **v1.1.7**：修卸载重装后首次 status 显示"未知"——daemon 启动即写 state + CLI kmutil 兜底
- **v1.1.8**：Core.swift 重构 + parseKV 空值 bug 修复，让源码与二进制对齐

## 第五阶段：开源基建（12-12 晚）

用户要求按正规开源项目标准整理：

- README 重写（徽章/logo/架构图/FAQ）、LICENSE(MIT)、CONTRIBUTING、CHANGELOG
- CI（GitHub Actions）、32 项单测、一键测试脚本 `scripts/test.sh`
- 分支策略：一度建 develop，用户质疑"单人项目没必要" → 改为单分支 feature → PR → main
- 图片返工：手绘菜单栏截图被用户否决 → 直接删掉整个截图小节
- 最终仓库只剩 main 一个分支，受保护（PR + CI + 1 审批）

## 第六阶段：安全加固（v1.1.9 ~ v1.1.10，12-18）

这一阶段由另一条工作线合入（PR #5/#6）：

- **v1.1.9**：IPC 安全加固——root 产出的文件迁到 root 拥有目录，堵住 symlink + chown 提权链；命令改 `cmd-<id>` 并严格校验；回执按 id 隔离
- **v1.1.10**：菜单栏文案去重——成功状态由头部和开关体现，只在失败时显示警告提示

## 第七阶段：可靠性与发布工程（v1.1.11，12-26）

- **状态可信**：daemon 区分 on/off/unknown，查询与重载失败不再写出错误状态；开机等待结束时重读开关
- **菜单与查询新鲜度**：`status` 主动查询并同步菜单栏；监听注册后补读快照
- **安装事务化**：先在临时目录备齐并校验同版本组件，失败不碰现有服务；切换失败逆序回滚，最后替换 CLI
- **发布门禁**：`--dry-run` 离线候选包 + 验签/架构/版本检查；`--publish` 核对验收记录、PR CI、main CI 后创建 tag/Release
- **目标对齐**：发布产物显式 `x86_64` + `minos 13.0`，与 README 声明一致

## 第八阶段：菜单体验与日志自管理（v1.1.12，12-26）

- 菜单栏补全身份与更新入口：原生 About 面板（名称/版本/版权）、启动静默检查（每天最多一次）、发现新版后一键经终端 `turboguard upgrade` 升级并自动重开
- 日志自维护：daemon 写入前原地裁剪到约 500 行 / 256 KiB（错误日志 200 行 / 128 KiB），保留 inode、无归档、无系统轮转配置
- 坚持轻量：更新由 CLI 完成（App 不碰 sudo），日志由 daemon 自管

## 第九阶段：收敛边界与状态一致性（v1.1.13，12-28）

- **安装可信**：替换前确认新 daemon 能应答状态请求，否则回滚；同版本重试核对组件与服务响应；卸载确认停服后清理并与安装共用目录锁
- **配置可信**：自动禁用配置原子替换，写入失败保留旧值并报错；开机/唤醒等待末轮的命令先于定时重载生效
- **更新可信**：手动检查不再复用缓存，确认升级时核对 `--expect-version`，版本格式统一校验
- **日志与构建**：字节裁剪保留有效 UTF-8 后缀、读取破损日志仍可显示；每次构建从干净 App 目录组装

## 版本一览

| 版本 | 关键内容 |
|---|---|
| v1.0.0 | 菜单栏 App + daemon + 事件驱动 |
| v1.1.0 | CLI 化，取消源码目录 |
| v1.1.1 | `auto` → `auto-disable` |
| v1.1.2 | 修 run() 阻塞 |
| v1.1.3 | 显式 stdio + state 同步 |
| v1.1.4 | readpassphrase（失败） |
| v1.1.5 | termios + sudo -S（提权终于成功）|
| v1.1.6 | upgrade 版本检查 |
| v1.1.7 | 重装后状态未知修复 |
| v1.1.8 | Core 重构 + parseKV 修复 |
| v1.1.9 | IPC 安全加固 |
| v1.1.10 | 菜单文案去重 |
| v1.1.11 | 状态可信、安装事务化、发布门禁与 Intel/min-OS 对齐 |
| v1.1.12 | About/检查更新/一键升级 + 日志自维护上限 |
| v1.1.13 | 安装/卸载/配置/更新/日志边界收敛 |

完整细节见 [CHANGELOG.md](../../CHANGELOG.md)。
