# 测试体系与验证方法

## 合入前的本地演练

```bash
./scripts/release.sh --dry-run
```

在开发分支执行。脚本本地构建、打包并运行自动化测试，解包检查签名、架构和版本，再运行 CLI 的 `version` 和 `help`。可以离线重复执行，无需管理员权限和 GitHub 登录。

成功后，`build/candidate/` 包含 CLI、App 压缩包、`latest-version` 和从压缩包解出的 App。从干净工作区启动时，脚本使用 HEAD 的独立快照构建并测试。提交与工作区核对通过后，会打印候选提交号并写入 `build/candidate/verified-commit`。开发中的改动可以演练，记录验收前需要提交并重新演练。每次开始演练都会清理旧候选。

## 自动化测试

`./scripts/test.sh` 由本地演练和 CI 共用，可单独运行。

1. **shell 脚本语法**：`scripts/`、`Daemon/`、`tests/` 下的 shell 脚本跑 `zsh -n`
2. **脚本检查**：`check-paths.sh` 检查 Swift 和 shell 源文件中的系统工具路径，`tests/release.sh` 在临时仓库用模拟 GitHub API 验证发布流程
3. **内嵌资源一致性**：base64 解码 `CLI/Embedded.swift`，与 `VERSION`、daemon 脚本、plist 逐字节比对
4. **单元测试**：`tests/main.swift`，不依赖 XCTest，直接编译运行
5. **集成测试**：mock kmutil + 缩短延时的 daemon，验证命令往返、KEXT 状态、state/config 持久化、旧配置迁移、非法 id / 符号链接防护

> 改了 VERSION 后必须先 `build.sh` 再 `test.sh`——第 3 步会拦住没重新生成的内嵌资源。

CI 排队和执行用时看不同的记录。`timeout-minutes` 限制分配到 runner 后的执行时间。作业取消时，先查看 runner、已执行步骤和 GitHub 注释。若 runner 为空、执行 0 步并提示容量不足，等待资源恢复后重跑同一提交。

## 单元测试覆盖

`tests/main.swift` 直接编译 `CLI/Core.swift`，测的是生产代码本身（不是副本）：

| 类别 | 覆盖 |
|---|---|
| `parseKV` | 基本解析、值含等号、无等号行、同名覆盖、空输入、空值 |
| `autoDisable` | 新格式、旧格式兼容、优先级、空/无关配置 |
| `kextLoaded` | on/off、格式错误、空输入 |
| `parseResult` | 成功/失败回信、缺 message、无 id |
| `makeCommand` | 普通命令、带参数命令 |
| `isRemoteNewer` | 大小比较、相等、数字逐段（1.10 > 1.9）、v 前缀、空值、短版本补零 |

## 真机验证清单

在目标 Intel Mac 上选择受影响的场景，记录机型、系统版本、候选提交、操作和结果。交叉编译时，CLI 冒烟使用本机架构。Intel 产物的启动和系统交互需要在目标机器上验证。

安装前先确认候选 CLI 支持 `--app`。以下操作会替换测试机上的安装，需要真实终端与管理员授权。旧 CLI 会忽略多余参数并下载线上 App，缺少 `--app` 时应先准备支持本地安装的候选版本。

```bash
if ./build/candidate/turboguard help | /usr/bin/grep -q -- '--app'; then
  ./build/candidate/turboguard install --app ./build/candidate/TurboGuard.app
else
  echo '当前候选 CLI 缺少本地 App 安装能力，已停止。'
fi
```

### 首次安装

- [ ] 本地候选包完成安装，CLI 和菜单栏 App 版本与 `latest-version` 一致
- [ ] CLI 在 `/usr/local/bin/turboguard`，`command -v` 找得到
- [ ] daemon 进程在跑，plist 属主 root
- [ ] App 在 `/Applications`，Launchpad 有图标
- [ ] 睿频状态、state 文件、config 三者一致

### 控制命令

- [ ] `turboguard disable` → KEXT 加载、state=kext=on、图标带斜杠
- [ ] `turboguard enable` → KEXT 卸载、state=kext=off、图标闪电
- [ ] `turboguard auto-disable off/on` → config 变化、菜单栏开关同步
- [ ] 菜单栏操作后 CLI status 反映一致

### 开机/唤醒（核心链路）

- [ ] 开机后 0~120 秒：闪电（睿频开启），如实反映
- [ ] 120 秒后：自动变带斜杠，CLI status 显示已禁用
- [ ] 睡眠唤醒后约 20 秒：自动重载，图标同步

### 升级/卸载

- [ ] 在已安装旧版的测试机上用同一批本地候选文件覆盖安装，核对配置迁移、服务和菜单状态
- [ ] 对下载、版本判断、失败恢复等分支，用临时目录和模拟下载验证升级、回滚与重试
- [ ] `turboguard uninstall`：删 daemon/plist/App/config/CLI 自身，系统无残留
- [ ] uninstall 后重装：首次 status 直接显示正确状态（不是"未知"）

### 睿频效果（可选，需 sudo）

- [ ] `sudo powermetrics --samplers cpu_power -i 1000` + 满载负载
- [ ] 对比 disable/enable 状态下的频率（约 2.6GHz vs 4GHz+）
- 注意：`machdep.xcpm` 参数不能用来判断，见 [troubleshooting.md](troubleshooting.md)

## 发布后回归

通过公开分发入口复测。将结果写在发布 PR 的评论中，保留合入前的验收正文。

- [ ] 从 Release 下载三个资产，核对 tag、版本和签名
- [ ] 全新安装时，`bootstrap.sh` 完成下载和安装，CLI、菜单栏 App 和服务正常
- [ ] 从上一正式版执行 `turboguard upgrade`，确认升级成功，重试提示已是最新
- [ ] 复测本次变更影响的功能

## 沙箱限制

开发环境的沙箱**禁止 sudo**、无真实 TTY。因此：
- 提权链路（install/upgrade/uninstall 的 sudo 部分）无法亲自端到端验证，只能靠代码推理 + 用户真机测
- 能用最小复现验证纯逻辑 bug（如 `/bin/echo` 验证 run() 阻塞）
- 涉及提权的结论一律标注"需用户真机验证"，不假装通过
