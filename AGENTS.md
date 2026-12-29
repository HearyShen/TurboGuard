# TurboGuard — AI Agent 入口

如果你是 AI Agent，接手本项目前请先读：

1. **[docs/guides/AGENTS.md](docs/guides/AGENTS.md)** — 上手指南：架构、硬约束、沙箱限制、常见任务配方
2. **[docs/guides/concepts.md](docs/guides/concepts.md)** — 概念澄清：20 个容易误解的问题

再按需查 [docs/](docs/README.md) 下的架构、排错、测试、演进、协作文档。

## 最重要的五条

1. 三层分离：App 显示、CLI 控制、root daemon 执行；日常控制由 daemon 操作 KEXT，CLI 运维命令按需请求管理员授权
2. 系统工具一律用绝对路径（macOS 没有 `/bin/printf`）
3. 版本号单一来源 `VERSION`；改 VERSION 后先 build 再 test
4. 不引入新的常驻轮询；状态变化用文件写事件通知
5. 沙箱禁止 sudo、无 TTY：提权链路无法亲自验证，结论标注"需用户真机测"，不要假装通过

在开发分支运行 `./scripts/release.sh --dry-run`，用本地候选包验证受影响场景。待真机验证时保留 Draft PR，列明待测步骤。最终提交通过验收和 PR CI 后，由仓库所有者按[贡献指南](CONTRIBUTING.md#pr-流程)复核并合入。等 main CI 通过后由[发布脚本](CONTRIBUTING.md#发布)核对证据并创建正式 tag。

详细约束与背景见 [docs/guides/AGENTS.md](docs/guides/AGENTS.md)。
