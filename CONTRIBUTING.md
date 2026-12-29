# 贡献指南

感谢你愿意改进 TurboGuard。这份文档说明分支策略、PR 流程与开发规范。

## 分支策略

仓库只有一个长期分支 `main`，**受保护**，只接受 PR，不直接 push。

`main` 的分支保护规则：

- 禁止直接 push，必须通过 Pull Request
- PR 合并前必须通过 CI
- 仓库所有者负责复核验收记录并合入。所有者自己的 PR 采用自审，通过管理员合并完成。外部贡献者提交 PR 和验证结果，由所有者评审并按分支保护规则合入。

开发分支直接提 PR 到 `main`，在合入前完成下列验证。

## PR 流程

1. **建分支**：从 `main` 切出 feature 分支，命名用前缀区分类型：

   ```bash
   git switch main
   git pull origin main
   git switch -c feature/简短描述     # 新功能
   # 或 fix/简短描述、docs/简短描述、chore/简短描述
   ```

2. **开发**：小步提交，commit message 用祈使句、说清动机，例如：

   ```
   Fix daemon state write on startup
   Add version check before upgrade
   ```

3. **在开发分支验证**。修改 `VERSION` 或 daemon 后，构建会重新生成 `CLI/Embedded.swift`，请一并提交。用最终提交再跑一次

   ```bash
   ./scripts/release.sh --dry-run
   ```

4. **开 PR 到 main**。按[测试清单](docs/reference/testing.md)用本地候选包复现原问题、验证修复和相关回归。在 PR 正文记录环境、操作和结果。涉及安装、升级、KEXT、开机或唤醒时，由测试者在 Intel Mac 上验证受影响的场景。还有待测项时保持 Draft。

5. **记录验收**。测试者确认通过后，在 PR 正文单独写一行 `验收通过 <SHA>`，将 `<SHA>` 替换为演练输出的 40 位候选提交号。更新代码或同步 main 后，重新验证并更新记录。纯文档等改动可说明真机测试不适用的原因。

6. **合入**。最终提交的 PR CI 成功后，由仓库所有者复核并合并。CI 排队、取消或失败时，等待或修复后重跑。正文中的验收记录必须早于合入。发布前保留合入时的正文，后续补充说明写在评论中。

## 开发规范

- **语言**：App 与 CLI 用 Swift，daemon 与脚本用 zsh。
- **系统工具一律用绝对路径**（如 `/usr/bin/printf`、`/bin/sleep`）——macOS 没有 `/bin/printf`，这类错误曾导致 daemon 失效。`check-paths.sh` 会自动拦截。
- **不要引入新的常驻轮询**：状态变化用文件写事件（`DispatchSource`）通知；调整 `Daemon/turboguard-daemon.sh` 的轮询间隔时，同步验证开机和唤醒时序。
- **权限最小化**：日常控制通过文件信箱交给 daemon 操作 KEXT。CLI 运维命令按需通过 `sudo -S` 授权。
- **IPC 安全模型**：用户目录只放 `cmd-<id>` 命令文件（daemon 只读、校验属主/非符号链接/纯数字 id 后删除）；`state` / `result-<id>` / `config` 只能写在 root 拥有的 `/Library/Application Support/TurboGuard/`，daemon 绝不向用户可写目录写文件。
- **纯逻辑单一实现**：命令解析、配置语义、版本比较放 `CLI/Core.swift`，CLI、App 与测试共用。
- **KEXT ID 单一事实**：改动时同步 `App/Constants.swift` 的 `kextID` 与 daemon 脚本的 `KEXT_ID`。

## 测试

`./scripts/test.sh` 覆盖：

- `scripts/`、`Daemon/`、`tests/` 下 shell 脚本的 `zsh -n` 语法检查
- Swift 和 shell 源文件中系统工具绝对路径的存在性检查
- 临时 Git 仓库和模拟 GitHub API 下的发布准出检查
- 内嵌资源（daemon 模板 + plist + 版本号）与源文件的一致性
- CLI 纯逻辑单元测试（KV 解析、配置读取、状态判断）
- mock kmutil 的 daemon 命令通道端到端测试

CI 在 macOS runner 上跑同样的检查，外加 App 与 CLI 的完整编译。

## 发布

维护者在发布 PR 中更新 `VERSION` 和 `CHANGELOG.md`，版本号遵循语义化版本（MAJOR.MINOR.PATCH）。验收范围包括自上次发布以来的变更。合入后等该提交的 main CI 成功，再从干净的 main 执行。将 `vX.Y.Z` 换成 `VERSION` 对应的 tag。

```bash
git switch main
git pull --ff-only origin main
./scripts/release.sh --publish vX.Y.Z
```

发布需要已登录的 GitHub CLI。脚本从该提交重新构建、测试并核验 Intel 产物。它核对合入前的验收记录与正文编辑时间、macOS 作业完成时间、同一 main 提交的 push CI，以及验收提交和 main 的文件树（个人项目不要求 GitHub 审批记录）。检查全部通过后才创建远端 tag，并上传本次核验的三个资产。

如果中断时只有指向同一提交的 tag，可以重跑。发现已有 Release 或草稿时脚本会停止，请先检查上传状态。正式版需要修复时走新版本 PR。发布后做[公开分发回归](docs/reference/testing.md#发布后回归)。
