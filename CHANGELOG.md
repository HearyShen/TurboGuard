# Changelog

本项目遵循[语义化版本](https://semver.org/lang/zh-CN/)。完整提交历史见 [Git log](https://github.com/HearyShen/TurboGuard/commits/main)。

## [1.1.15] - 2026-12-30

### Fixed
- 手动禁用重载在剩余有效期不足时保留已加载扩展；卸载后状态查询失败只补查一次，确认已卸载后首次恢复加载可跨过原期限；卸载报错但确认已卸载时仍尝试恢复一次，避免扩展停留在卸载状态（#68）
- 停服成功后立即登记回滚；等待旧服务回执后再次核对注册状态，旧服务在等待期间完成注销时也能重新加载并验证应答，恢复失败保留未完成标记（#69）
- 唤醒检测按 sysctl 与 pmset 分别保留基线；仅在主来源不可用时解析 pmset 中真实 `Wake`/`DarkWake` 的时区时间（排除 `Wake Requests`），切换或恢复来源不漏报、不重复处理同一次唤醒（#71）
- 统一解析 `status` 回执，区分 `kext=unknown` 与菜单状态同步失败；CLI 输出诊断，安装健康检查把持续同步失败报告为明确错误，避免误判进程退出（#72）
- 日志裁剪冲突时把最近一份完整副本保留为 `.recover.previous` 并继续裁剪活动日志（保持行数/字节上限与 inode）；卸载时清理相关副本（#78）
- 发布准出门禁把 PR CI 运行与 macOS 作业归属到当次发布 PR：核对 PR 编号（空关联时核对来源仓库/分支）与创建至合入时间窗口，作业完成时间不得早于 PR 创建（#75）
- 统一贡献指南、仓库入口、Agent 指南、概念与协作文档的合入说明：仓库所有者自审自己的 PR，外部贡献者 PR 由所有者评审（#77）

## [1.1.14] - 2026-12-29

### Fixed
- CLI 在动作前校验参数：`--help`/`-h` 只显示用法，未知选项与多余参数返回非零；`uninstall --help`、`disable --dry-run` 不再触发实际操作（#35）
- 安装前校验 Intel 机型、App 的 x86_64 架构与代码签名；同版本重试比对实际 daemon/plist 内容，繁忙时探测两次并复用本地合格 App；跨账户安装给出明确提示（#36 #39）
- 维护操作以文件身份快照为起点，取锁后复核；过期的安装/升级/卸载请求中止，不再覆盖已完成的操作（#38）
- 卸载先清理运行目录、最后删除 CLI，失败后保留重试入口；安装/卸载停服后立即承担恢复责任，回滚校验旧服务应答；以 UUID 标记未完成安装并在下次维护收敛备份与首次安装配置；保留既有 `.disabled` 副本；按安装路径精确关闭菜单 App 并确认退出（#37 #40 #41 #42 #43）
- 旧配置兼容缺少结尾换行、CRLF 与单个旧键，迁移失败时继续使用有效旧配置；命令按文件修改时间 45 秒过期，编号含完整 PID 并避开已有回执；状态写入失败会重试并在回执提示；按实际经过时间调度开机/唤醒并合并重叠任务；日志裁剪回写失败保留 `.recover` 并尝试恢复；精确匹配 KEXT 标识（#44 #45 #46 #48 #49）
- 菜单状态文件被删除或替换后重新订阅并补读快照，命令目录丢失时重建，拦截并发发送；升级脚本区分安装成功与重开 App 失败；手动检查更新失败会清除失效缓存（#47 #53）
- 一句话安装先完整下载 bootstrap 且内容非空再交给 zsh，保留真实退出码（#50）
- 图标生成报告目录与写入错误；路径检查覆盖 Swift 源文件与 tests，语法检查覆盖 scripts/tests/Daemon，并同步开发文档（#56 #57）
- 更新检查仅解析 curl 标准输出，发布版本统一规范三段十进制并拒绝前导零与溢出（#54 #55）

### Changed
- 本地演练在干净工作区从目标提交的独立归档构建、打包与测试，成功后写入 `build/candidate/verified-commit`；每次演练先清理旧候选（#51）
- 发布准出门禁核对验收记录与正文编辑时间、macOS 作业实际完成时间、main push CI 与文件树；个人项目由仓库所有者自审，不再要求 GitHub `APPROVED` 审批记录（#52 按单人维护策略适配）
- 卸载同时清理日志 `.recover` 副本

## [1.1.13] - 2026-12-28

### Fixed
- 安装/升级在替换 App 与系统 CLI 前确认新 daemon 能响应状态请求，无响应时回滚并保留旧版本；系统 CLI 同版本重试核对 App、daemon、plist 与服务响应，缺失或无响应则重装同版本组件（#22）
- 本地构建与候选包每次从空的 `TurboGuard.app` 目录组装，不再混入上次构建遗留的资源（#23）
- daemon 每轮等待结束后先处理已排队的命令再判断定时重载，开机/唤醒等待期最后一轮收到的开关命令在自动重载前生效（#24）
- 自动禁用配置先写同目录临时文件再原子替换，保存失败时保留旧配置并回执错误；旧配置迁移仅在写入成功后记录成功（#25）
- 卸载先确认服务已停止再删除文件，停服或删除失败返回非零并保留可重试所需组件；卸载与安装共用目录锁，CLI 最后删除（#26）
- 检查更新：手动检查重新请求远端并取消、忽略迟到的启动检查；升级通过 `upgrade --expect-version X.Y.Z` 核对用户确认的目标版本，版本变化时提示重新检查；终端脚本仅在 CLI 成功且实际版本一致时重开 App（#27）
- `latest-version` 为空、格式错误或请求失败时 `upgrade` 报错退出（旧 Release 缺少该文件且未指定目标时仍兼容）；App 与 CLI 共用三段发布版本校验，下载的 CLI 版本同样校验（#28）
- 日志按字节裁剪时跳过开头不完整的 UTF-8 续字节；`turboguard logs` 对不完整内容按替换字符解码显示，并区分空文件与读取失败（#29）
- CI 作业超时从 15 分钟调整为 25 分钟。该版本的两次取消均发生在等待分配 macOS runner 时。[PR 作业](https://github.com/HearyShen/TurboGuard/actions/runs/52330464811/job/161847922769) · [main 作业](https://github.com/HearyShen/TurboGuard/actions/runs/52337174469/job/161870904733)

## [1.1.12] - 2026-12-26

### Added
- 菜单栏新增「关于 TurboGuard <版本>…」，打开 macOS 原生 About 面板（名称、版本、版权）；版本号读取 `Info.plist`（仍由 `VERSION` 注入），不在代码中重复硬编码
- 菜单栏新增「检查更新…」：App 启动时静默检查一次（每天最多一次，失败不打扰），也可手动触发；发现新版本时菜单项显示「发现新版本 vX.Y.Z…」，弹窗提供「立即升级 / 稍后 / 前往下载」
- 一键升级：App 生成一次性 `.command` 脚本交给终端执行 `turboguard upgrade`（只需输入一次管理员密码），成功后自动打开新版 App；脚本退出时自删，App 启动时清理过期残留
- 菜单栏底部将「从菜单栏退出」单独分组

### Fixed
- 日志不再无限增长：daemon 写入前、启动时及每 30 分钟检查，超过阈值即原地裁剪；`turboguard.log` 保留最近约 500 行 / 256 KiB，`turboguard-error.log` 保留约 200 行 / 128 KiB
- 裁剪用 `cat >` 原地回写保留 inode（launchd stdio fd 不失效），不产生归档文件，异常中断残留的临时文件会在下次启动清理

## [1.1.11] - 2026-12-26

### Fixed
- 发布构建按 `Info.plist` 的 `LSMinimumSystemVersion`（13.0）显式指定 Intel `x86_64` 目标；`build.sh --release` 独立输出到 `build/release/` 并用 `lipo`/`vtool` 校验架构与最低系统版本（#14）
- KEXT 查询/重载失败时的状态回执失实：区分 `on`/`off`/`unknown`，`change_kext` 同时校验退出码与查询结果，失败也把最后一次检查结果原地写回 `state`（#8）
- 开机 120 秒等待结束时重新读取自动禁用开关，等待期内双向切换都按到期时配置执行（#9）
- `status` 主动向 daemon 查询当前状态并同步菜单栏；菜单栏监听注册成功后补读快照，不再停在初始化旧值（#10）
- 升级/安装先以临时目录备齐并校验同版本 CLI / App / daemon / plist，下载失败不动现有服务；切换过程加锁、失败逆序回滚，最后才替换系统 CLI；修复中断后重试误报“已是最新版”（#11）
- 全新安装按需创建缺失的 `/usr/local/bin`、`/usr/local/sbin`；`bootstrap.sh` 在无旧源码目录时不再错误返回 1（#12）
- 源码安装支持 `install --app <TurboGuard.app>`，使用本次构建的 App 并校验版本（#13）

### Added
- 发布流程：`release.sh --dry-run` 离线构建并验签/版本/架构校验候选包（`build/candidate/`）；`release.sh --publish vX.Y.Z` 在核对验收记录、PR CI、main CI 与目标提交后才创建 tag/Release；补充 PR 模板与发布拦截回归测试（#18）

## [1.1.10] - 2026-12-18

### Fixed
- 菜单栏不再重复显示操作成功文案（如「睿频已禁用」「睿频已恢复」）：成功结果已由头部状态与开关体现，仅在失败 / 超时 / 写命令失败时显示一条带警告图标的提示，且新操作开始时自动清除旧提示

## [1.1.9] - 2026-12-18

### Security
- 重构 IPC 安全边界：`state` / `result-<id>` / `config` 迁到 root 拥有（0755）的 `/Library/Application Support/TurboGuard/`，daemon 不再向用户可写目录写任何文件；修复 `write_state` / `write_config` 跟随符号链接 + `chown` 导致的本地提权链
- 命令改为独立文件 `cmd-<id>`：`id` 必须为纯数字且与文件名一致，只接受属主为安装用户、非符号链接的普通文件；修复 `respond` 因 `id` 未校验导致的路径穿越写入
- 回执按 `id` 隔离为 `result-<id>`（root 目录、用户只读），daemon 定期清理过期回执

### Fixed
- 修复 App 重启后命令 `id` 从 1 重新计数、被 daemon `LAST_CMD_ID` 去重吞掉或命中旧回执的问题：App 与 CLI 统一用毫秒时间戳 + pid 生成全局唯一 id
- 统一旧格式配置 `AUTO_BOOT` / `AUTO_WAKE` 语义（daemon 与 CLI / App 一致：两者都为 1 才算开）
- daemon 启动时自动把旧版用户目录 `config` 迁移到 root 目录（校验属主、非符号链接、体积很小）
- App 直接复用 `CLI/Core.swift`（同步 `parseKV` 空值修复），删除重复解析实现
- App 菜单展示 `lastMessage`：操作失败 / 超时不再静默不可见
- `upgrade` 改用数字逐段版本比较，本地较新时不会被“降级”；安装前先退出运行中的 App；关键 sudo 步骤检查返回码；`launchctl print` 增加重试
- KEXT 重载最坏耗时压到约 20s（最多 6 次尝试），CLI / App 回执超时提高到 45s，避免失败路径误报「守护进程未响应」；`set-auto` 非法参数返回 `ok=false`
- `wake_marker` 从 `kern.waketime` 提取 `sec` 整数，解析更稳
- 构建时从 `VERSION` 注入 App `Info.plist` 版本号（此前硬编码 0.1）
- 移除与 CLI 行为不一致的遗留脚本 `scripts/install.sh`、`scripts/uninstall.sh`

### Added
- 测试补充：旧配置迁移与 AND 语义、非法 id 路径穿越、符号链接命令拒绝、`isRemoteNewer` 版本比较单测

## [1.1.8] - 2026-12-12

### Fixed
- 修复 CLI `parseKV` 丢失空值的问题（`message=` 为空时无法解析）

### Changed
- CLI 纯逻辑抽到 `CLI/Core.swift`，与单元测试共用同一份实现，便于回归验证

### Added（项目基建，不影响软件行为）
- GitHub Actions CI：编译 + 单元测试 + 集成测试 + 签名验证
- `scripts/test.sh` 一键本地测试；MIT License、CONTRIBUTING、README 徽章与架构图
- 分支策略：main 受保护，feature 分支经 PR + CI + 审批合并

## [1.1.7] - 2026-12-12

### Fixed
- 修复卸载重装后首次 `status` 显示「未知」：daemon 启动时立即写一次 state，CLI status 在 state 为空时用 kmutil 兜底

## [1.1.6] - 2026-12-12

### Added
- `upgrade` 先比对版本，已是最新则直接跳过，不做无谓重装

## [1.1.5] - 2026-12-12

### Fixed
- 彻底修复提权卡死：改用 termios 自己读密码（隐藏回显），所有 sudo 命令统一 `sudo -S` 从 stdin 喂密码，不依赖 TTY 凭证缓存

## [1.1.4] - 2026-12-12

### Fixed
- 尝试用 `readpassphrase` 读密码（在 macOS 上传 nil buffer 失败，已由 1.1.5 取代）

## [1.1.3] - 2026-12-12

### Fixed
- 修复 CLI 内 sudo 拿不到 TTY 导致密码明文、回车无效
- 修复 `auto-disable` 只改 CLI 显示、菜单栏不同步：daemon 处理后写 state 触发 App 刷新

## [1.1.2] - 2026-12-12

### Fixed
- 修复 `run()` 在非捕获模式下 `readDataToEndOfFile()` 永久阻塞，导致 install 卡在提权
- bootstrap 先预热 sudo 凭证

## [1.1.1] - 2026-12-12

### Changed
- CLI 命令 `auto` 改名为 `auto-disable`，语义更明确

## [1.1.0] - 2026-12-12

### Added
- 新增 `turboguard` CLI：统一管理（install/upgrade/uninstall）与控制（status/disable/enable/auto/logs）
- daemon 模板与 plist 编译时内嵌进 CLI，安装后不再留下 `~/.local/share` 源码目录
- bootstrap 改为只下载 CLI，一句话完成安装

## [1.0.0] - 2026-12-12

### Added
- 首个 Release：SwiftUI 菜单栏 App + root daemon + 预编译分发
- 状态栏图标显示睿频状态，下拉菜单支持开关与自动禁用
- 开机 120s / 唤醒 20s 自动重载 KEXT
- 事件驱动状态刷新（废弃 App 的 2 秒 kmutil 轮询）
- squircle 圆角 App 图标
