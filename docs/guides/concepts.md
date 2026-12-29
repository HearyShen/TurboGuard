# 概念澄清：常见困惑逐条解答

这份文档回答开发过程中反复出现的理解问题。每条都是真被问过、且容易误解的点。给新开发者和 AI Agent 建立正确心智模型。

---

## 关于 CLI 与 App

### Q1：CLI 的原理和菜单栏 App 一样吗？

**控制命令一样，运维命令不一样。**

- `status` / `disable` / `enable` / `auto-disable`：和 App 走**完全相同**的文件信箱协议——写 `cmd-<id>`、读 `result-<id>`，或读 `state`/`config`
- `logs`：直接读日志文件
- `install` / `upgrade` / `uninstall`：由 CLI 管理安装文件和系统服务，按需使用管理员授权。安装和同版本升级还会通过信箱核对 daemon 回执

所以"CLI 是 App 的命令行版"只对了一半——它还是整套软件的安装器。

### Q2：CLI 会增加额外的轮询开销吗？

**不会增加常驻开销。**

- CLI 是短命进程，每条命令跑完就退出，不常驻后台
- 唯一的轮询发生在**写命令后的等待期**：每 0.2 秒读一次 result，持续几秒，命令结束进程退出
- 这和 App 点一次菜单后的行为一样，不是新增的

常驻轮询只有 daemon 的两个：每 5 秒查命令信箱、每 10 秒查唤醒标记。**加一个 CLI 进程不会给系统增加长期负担。**

### Q3：为什么卸载要从菜单栏退出和 uninstall 分开？

因为语义完全不同：

| 操作 | 效果 |
|---|---|
| 菜单"从菜单栏退出" | 只关掉 App 显示；daemon 照常跑，睿频禁用不受影响 |
| `turboguard uninstall` | 停掉并删除 daemon、plist、App、config、日志、CLI 自身 |

前者是"关显示器"，后者是"拆发动机"。所以菜单项文案强调"从菜单栏退出"，避免误解。

---

## 关于 daemon 与自动禁用

### Q4：daemon 是不是一直运行？自动禁用开关控制什么？

**daemon 始终运行，开关只控制两个特定时刻。**

| 项目 | 开关开 | 开关关 |
|---|---|---|
| daemon 进程 | 常驻 | 常驻（不变）|
| 命令轮询 | 每 5 秒 | 每 5 秒（不变）|
| 手动命令 disable/enable | 可用 | 可用（不变）|
| 开机 120 秒后重载 KEXT | 执行 | **跳过** |
| 唤醒 20 秒后重载 KEXT | 执行 | **跳过** |

daemon 的生死只由安装/卸载决定，不由开关决定。

### Q5：关掉自动禁用，是不是回到 macOS 原生状态？

**不是。** 原生状态是"根本没有这套工具"。关掉开关后，daemon 依然在、依然响应手动命令，只是开机和唤醒时不再主动介入。真正回到原生要 `turboguard uninstall`。

### Q6：原脚本有轮询吗？轮询到底在干什么？

**有，而且那是它的核心机制。**

shell 脚本收不到系统的"唤醒事件通知"（那是 App 才能拿到的 `NSWorkspace.didWakeNotification`）。脚本想知道"系统刚醒过"，只能周期检查一个会随唤醒变化的系统值：

```
每 10 秒读一次 kern.waketime
  ├─ 和上次一样 → 没醒过，继续
  └─ 和上次不同 → 发生过唤醒 → 等 20 秒 → unload/load KEXT
```

TurboGuard 完整继承了这个机制，并**额外**加了命令信箱轮询（每 5 秒查一次有没有新命令）。

### Q7：状态是谁读的？App 自己查 kmutil 吗？

daemon 在操作 KEXT 和处理 `status` 时用 `kmutil showloaded` 校验，把结果（`kext=on/off/unknown`）写进 `state` 文件。App 在 `DispatchSource` 注册成功时读取快照，随后根据写事件刷新图标。

App 启动时若还没有状态文件，会兜底查一次。CLI 主动查询时最多等待 daemon 8 秒，服务尚未安装或超时则直接查询一次。早期版本 App 每 2 秒查一次 kmutil，实测约占 40% 单核，已废弃。

---

## 关于睿频效果验证

### Q8：KEXT 加载了，睿频就一定被压住了吗？

**这是"机制证据"，不是"效果证据"。**

- `kmutil showloaded` 输出中出现完整标识 `com.rugarciap.DisableTurboBoost` 表示 KEXT 已加载。`grep` 匹配成功的退出码为 0，`grep -c` 输出匹配行数
- 但睿频是否真的被压在基础频率，要看**实际 CPU 频率**

历史教训：我最初把两者等同，用户追问后才明确区分。

### Q9：`machdep.xcpm` 的参数能判断睿频开关吗？

**不能。** 对照实验证明：卸载/加载 KEXT 时，`vectors_loaded_count`、`soft_plimit_max_100mhz_ratio` 等参数**纹丝不动**。这些是 Intel 电源管理的固有参数，跟这个 KEXT 无关。别用它们判断。

### Q10：怎么真正看 CPU 频率变化？

用 `powermetrics`（系统自带，需 sudo）或 Intel Power Gadget：

```bash
sudo powermetrics --samplers cpu_power -i 1000
```

制造满载（开多个 `yes > /dev/null &`），对比两种状态：

| 状态 | 满载频率预期 |
|---|---|
| `turboguard disable`（禁用睿频）| 约 2.6GHz（基础频率）|
| `turboguard enable`（恢复睿频）| 4.0~4.5GHz |

测试环境沙箱禁止 sudo，这类验证只能由用户在真机做。

---

## 关于安装与分发

### Q11：为什么不用 XPC / privileged helper？

本机 0 个代码签名身份。XPC 和 smjobbless 需要签名校验，走不通。文件信箱方案无需签名、无需 NOPASSWD sudo，且跨进程解耦——代价是命令有最多几秒延迟，对低频操作完全可接受。

### Q12：为什么最后不留 `~/.local/share` 源码目录？

最初 bootstrap 克隆源码到 `~/.local/share/TurboGuard`，一直留着。后来把它 CLI 化——CLI 内嵌 daemon 模板与 plist，按需下载 App，安装逻辑全在 CLI 二进制里——源码目录就没存在意义了。现在 bootstrap 只下载 CLI 到临时目录，装完即删。

### Q13：为什么不用 `/tmp` 放组件？

`/tmp` 语义是临时，系统可能清理、重启不保证保留。卸载脚本放那儿可能某次清理后就消失了。而且 `/tmp` 全局可写，把随后要 sudo 执行的脚本放那里是安全隐患。

### Q14：为什么提权方案这么绕（termios + sudo -S）？

因为 Swift `Process` 启动的**交互式 sudo** 拿不到 TTY 控制——密码明文显示、回车无效，连续四轮修复才定型（详见 [troubleshooting.md](../reference/troubleshooting.md)）。最终方案：CLI 自己用 termios 关回显读密码，再用 `sudo -S` 从管道喂给 sudo，完全绕开 TTY 依赖。

### Q15：upgrade 为什么要先查版本？

CLI 先读取 Release 中的 `latest-version`。系统 CLI 已是最新时，检查 App、daemon、plist 和本次状态请求的回执。安装不完整或服务无响应时，重试安装同版本组件。升级时，临时目录中的新 CLI 先备齐文件，确认新服务能应答且 App 安装成功后再替换系统 CLI。

---

## 关于工程约定

### Q16：为什么只有 main 一个分支，不要 develop？

本项目用短期分支开发和验收。最终提交通过 PR CI 后，由仓库所有者复核并合入 `main`。所有者自审自己的 PR，外部贡献由所有者评审。发布还要等待 main CI，详细条件见[贡献指南](../../CONTRIBUTING.md#发布)。

### Q17：为什么改了 VERSION 后 test.sh 会报"内嵌资源不一致"？

`build.sh` 把 VERSION 注入 `CLI/Embedded.swift`。改了 VERSION 没重新 build，两者就不一致——这是**正确的保护**，防止"版本号改了但二进制没跟上"。正确顺序：先 `build.sh` 再 `test.sh`。

### Q18：为什么 App 图标是 squircle 而不是普通圆角？

macOS 原生 App 图标是连续圆角（squircle），不是普通圆弧圆角。用超椭圆公式（n=4.2）生成路径、四角透明，才能和原生图标一致。第一版用普通圆角被用户指出"直角方形、格格不入"。

---

## 关于状态显示

### Q19：为什么卸载重装后首次 status 可能显示"未知"？

历史 bug（v1.1.7 修复）：uninstall 删掉整个 Application Support 目录（含 state），重装时只建目录和 config 不建 state，而 daemon 要等开机 120 秒重载 KEXT 才写 state——这段窗口 state 为空。修复：daemon 启动即写一次 state + CLI 在 state 为空时用 kmutil 兜底。

### Q20：`auto-disable off/on` 为什么需要 daemon 额外写 state？

因为 App 监听的是 state 文件的写事件。`set-auto` 只改 config 的话，App 收不到通知、开关显示不同步。所以 daemon 处理完 `set-auto` 后补一次 `write_state`，触发 App 重新读 config。

---

## 还没找到答案？

- 架构设计细节 → [architecture.md](../reference/architecture.md)
- 诡异问题根因 → [troubleshooting.md](../reference/troubleshooting.md)
- 验证方法 → [testing.md](../reference/testing.md)
- 演进脉络 → [evolution.md](../reference/evolution.md)
