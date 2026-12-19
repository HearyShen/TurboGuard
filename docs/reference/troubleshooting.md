# 踩坑记录与根因

按主题归纳的排错宝典。每条都是真机踩过并修掉的，不是理论推测。

## macOS 环境特性

| 坑 | 根因 | 正确做法 |
|---|---|---|
| daemon 命令永远无结果 | **`/bin/printf` 在 macOS 不存在**（只有 `/usr/bin/printf`）| 脚本里系统工具一律用绝对路径 |
| mock kmutil 不生效 | 脚本里写死 `/usr/bin/kmutil`，PATH 前置无效 | 测试时 sed 替换脚本里的绝对路径 |
| 后台测试进程被回收 | `nohup ... &` 在工具调用结束后被杀 | 用后台任务机制启动 |
| Launchpad 图标不刷新 | Dock 缓存 | `killall Dock`；替换 App 前先 pkill 旧进程 |
| `iconutil` 报 Invalid Iconset | 输入目录名必须 `.iconset` 结尾 | 目录命名带后缀 |
| `readpassphrase(nil)` 返回 nil | macOS 实现不接受 nil buffer | 自己用 termios 读密码 |

## Swift / AppKit

| 坑 | 根因 | 正确做法 |
|---|---|---|
| SF Symbol 不着色 | 模板图不响应 `setFillColor` / `NSColor.setFill()` | 用 `NSImage.SymbolConfiguration(paletteColors:)` |
| 图标上下翻转 | `NSGraphicsContext(flipped:true)` 画 NSImage 自动 y 翻转，又手动改坐标 → 双重翻转 | 转 `cgImage(forProposedRect:)` 用 CGContext 直接画 |
| 图标直角方形 | 先画满画布渐变、后加圆角 clip，四角没被裁 | 先 clip 再画；用超椭圆公式生成 squircle |
| `run()` 永久阻塞 | `capture=false` 时仍调 `readDataToEndOfFile()`，pipe 无写端关闭 | 只在 capture=true 时读 pipe |
| sudo 密码明文、回车无效 | Swift Process 的 sudo 拿不到 TTY 控制 | CLI 自己读密码（termios 关回显）+ `sudo -S` 喂入 |
| 状态显示"未知" | 卸载重装后 state 文件缺失，daemon 要等 120s 才写 | daemon 启动即写 state + 客户端兜底查 kmutil |
| `parseKV` 丢失空值 | `split` 默认省略空子串，`message=` 解析不到 | `omittingEmptySubsequences: false` |

## 性能

| 现象 | 实测 | 处理 |
|---|---|---|
| App 每 2 秒跑 kmutil → 约 40% 单核 | `kmutil showloaded` 枚举全部 KEXT，单次 ~0.8 秒 | 改事件驱动，kmutil 只由 daemon 执行 |
| daemon 每秒轮询 → 0.55% 单核 | 每 tick 一次 `stat` | 间隔调到 5 秒 → 0.15% 单核 |
| WatchPaths 方案 | Apple 官方劝退：可能丢事件、捕获到不一致状态 | 放弃，保留低频轮询 |

## GitHub / CI

| 坑 | 处理 |
|---|---|
| Release 资产覆盖后 CDN 缓存旧内容几分钟 | 加 `?t=时间戳` 绕过；或等缓存过期 |
| `gh api` 分支保护用 `-f` 全部变成字符串 → 422 | 用 `--input` 传 JSON 文件 |
| CI job 名与 required_status_checks.contexts 不一致 → 保护卡住 | 两者必须完全一致 |
| `macos-14` runner 不支持（`macos-14-arm64-us-default is not supported`）| 用 `macos-latest` |
| 改 VERSION 后 test.sh 报"内嵌资源不一致" | 先 `build.sh` 再 `test.sh`（这是正确保护）|

## 验证类

| 问题 | 结论 |
|---|---|
| `machdep.xcpm` 参数能判断睿频开关吗？ | **不能**。对照实验：卸载/加载 KEXT 时 `vectors_loaded_count`、`soft_max` 等纹丝不动——那是 Intel 电源管理固有参数 |
| 怎么真正看频率变化？ | `sudo powermetrics --samplers cpu_power -i 1000` 或 Intel Power Gadget；对比 disable/enable 状态下满载频率（应约 2.6GHz vs 4GHz+）|
| `Boot-out failed: 3: No such process` 有害吗？ | 无害——bootout 一个不存在的服务本来就会报，脚本已忽略 |

## 协作中的认知修正

- 用户指出 `auto on|off` 语义不清 → 改 `auto-disable`
- 用户指出菜单文案冗余（状态行重复） → 成功不重复显示
- 用户质疑 develop 分支必要性 → 认同，单人项目不需要
- 用户否决手绘菜单栏截图 → 删掉，不硬凑
- 我最初把"KEXT 加载"等同于"睿频一定被压住" → 后经用户追问，明确区分：KEXT 加载是机制证据，频率实测才是效果证据
