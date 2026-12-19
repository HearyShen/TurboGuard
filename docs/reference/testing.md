# 测试体系与验证方法

## 一键测试

```bash
./scripts/test.sh
```

五步，CI 与本地完全一致：

1. **shell 脚本语法**：所有 `*.sh` 与 daemon 脚本跑 `zsh -n`
2. **绝对路径存在性**：`check-paths.sh` 扫描脚本里的系统工具路径，验证都存在（拦截 `/bin/printf` 这类错误）
3. **内嵌资源一致性**：base64 解码 `CLI/Embedded.swift`，与 `VERSION`、daemon 脚本、plist 逐字节比对
4. **单元测试**：`tests/main.swift`，32 项，不依赖 XCTest，直接编译运行
5. **集成测试**：mock kmutil + 缩短延时的 daemon，验证命令往返、KEXT 状态、state/config 持久化、旧配置迁移、非法 id / 符号链接防护

> 改了 VERSION 后必须先 `build.sh` 再 `test.sh`——第 3 步会拦住没重新生成的内嵌资源。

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

CI 只能验证编译和纯逻辑，**以下必须真机做**：

### 首次安装
- [ ] bootstrap 一句话命令能跑完（弹一次密码）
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
- [ ] `turboguard upgrade`：提示发现新版本 → 密码 → 完成
- [ ] 再跑一次 upgrade：显示"已是最新，无需升级"
- [ ] `turboguard uninstall`：删 daemon/plist/App/config/CLI 自身，系统无残留
- [ ] uninstall 后重装：首次 status 直接显示正确状态（不是"未知"）

### 睿频效果（可选，需 sudo）
- [ ] `sudo powermetrics --samplers cpu_power -i 1000` + 满载负载
- [ ] 对比 disable/enable 状态下的频率（约 2.6GHz vs 4GHz+）
- 注意：`machdep.xcpm` 参数不能用来判断，见 [troubleshooting.md](troubleshooting.md)

## 沙箱限制

开发环境的沙箱**禁止 sudo**、无真实 TTY。因此：
- 提权链路（install/upgrade/uninstall 的 sudo 部分）无法亲自端到端验证，只能靠代码推理 + 用户真机测
- 能用最小复现验证纯逻辑 bug（如 `/bin/echo` 验证 run() 阻塞）
- 涉及提权的结论一律标注"需用户真机验证"，不假装通过
