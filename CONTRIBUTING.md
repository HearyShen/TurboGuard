# 贡献指南

感谢你愿意改进 TurboGuard。这份文档说明分支策略、PR 流程与开发规范。

## 分支策略

仓库只有一个长期分支 `main`，**受保护**，只接受 PR，不直接 push。

`main` 的分支保护规则：

- 禁止直接 push，必须通过 Pull Request
- PR 合并前必须通过 CI
- PR 合并前至少需要 1 个审批（审批人：仓库所有者）

单人项目不需要 develop 这类中间分支：main 的 PR + CI + 审批已经是完整的质量门槛，feature 分支直接提 PR 到 main 即可。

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

3. **本地验证**：提交前跑一遍

   ```bash
   ./scripts/check-paths.sh
   ./scripts/test.sh
   ```

4. **推分支、开 PR**：目标分支选 `main`，在 PR 描述里写清「改了什么 / 为什么 / 怎么验证」。

5. **等 CI + 审批**：PR 触发 CI（编译 + 单测 + 脚本检查）。CI 全绿后，由审批人（仓库所有者）Review 并批准。

6. **合并**：审批通过后由审批人合并到 `main`。准备发布时，在 main 上打 tag 触发发布。

> 你即审批人：PR 需要你在 GitHub 上点 Approve 才能合并；CI 是硬门槛，挂了就不能合。

## 开发规范

- **语言**：App 与 CLI 用 Swift，daemon 与脚本用 zsh。
- **系统工具一律用绝对路径**（如 `/usr/bin/printf`、`/bin/sleep`）——macOS 没有 `/bin/printf`，这类错误曾导致 daemon 失效。`check-paths.sh` 会自动拦截。
- **不要引入新的常驻轮询**：状态变化用文件写事件（`DispatchSource`）通知；daemon 的轮询间隔若要调整，同步更新 `Daemon/turboguard-daemon.sh` 的时间参数及其派生 tick 计算。
- **权限最小化**：App 与 CLI 不提权；只有 daemon 操作 KEXT。CLI 的运维命令用 `sudo -S` 从 stdin 喂密码，不用交互式 sudo。
- **IPC 安全模型**：用户目录只放 `cmd-<id>` 命令文件（daemon 只读、校验属主/非符号链接/纯数字 id 后删除）；`state` / `result-<id>` / `config` 只能写在 root 拥有的 `/Library/Application Support/TurboGuard/`，daemon 绝不向用户可写目录写文件。
- **纯逻辑单一实现**：命令解析、配置语义、版本比较放 `CLI/Core.swift`，CLI、App 与测试共用。
- **KEXT ID 单一事实**：改动时同步 `App/Constants.swift` 的 `kextID` 与 daemon 脚本的 `KEXT_ID`。

## 测试

`./scripts/test.sh` 覆盖：

- 所有 shell 脚本的 `zsh -n` 语法检查
- 所有绝对路径的存在性检查
- 内嵌资源（daemon 模板 + plist + 版本号）与源文件的一致性
- CLI 纯逻辑单元测试（KV 解析、配置读取、状态判断）
- mock kmutil 的 daemon 命令通道端到端测试

CI 在 macOS runner 上跑同样的检查，外加 App 与 CLI 的完整编译。

## 发布

发布由维护者执行，走 `scripts/release.sh`：

```bash
# 1. 更新 VERSION 与 CHANGELOG.md，走 PR 合并到 main
# 2. 打 tag 并运行发布脚本（会编译并上传 Release 资产）
git tag vX.Y.Z && git push origin vX.Y.Z
./scripts/release.sh vX.Y.Z
```

版本号遵循语义化版本（MAJOR.MINOR.PATCH）。
