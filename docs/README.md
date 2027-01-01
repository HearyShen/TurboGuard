# TurboGuard 项目上下文（开发者 / AI Agent）

本目录是给**开发者和 AI Agent** 看的工程上下文，目标是让一个从没接触过项目的人（或 Agent）读完就能正确理解、安全改动、用对验证方式——从 0 到 1 上手，不重蹈历史上踩过的坑。

## 与根目录文档的区别

| 文档 | 读者 | 回答什么 |
|---|---|---|
| 根 [README.md](../README.md) | 使用者 | 怎么用、怎么装 |
| [CHANGELOG.md](../CHANGELOG.md) | 升级者 | 每个版本改了什么 |
| [CONTRIBUTING.md](../CONTRIBUTING.md) | 贡献者 | PR 流程、分支策略 |
| **本目录** | **开发者 / AI Agent** | **为什么这么设计、怎么演进、坑在哪、怎么验证、怎么协作** |

## 从 0 到 1 阅读路径

**第一步（必读）**：[AGENTS.md](guides/AGENTS.md) — 项目全景、三层架构、硬约束、沙箱限制、常见任务配方。只读一份就读这份。

**第二步（必读）**：[concepts.md](guides/concepts.md) — 20 个常见困惑逐条解答：CLI 与 App 的关系、轮询开销、自动禁用语义、睿频效果验证、提权方案、工程约定等。

**第三步（按需）**：

| 文档 | 什么时候读 |
|---|---|
| [architecture.md](reference/architecture.md) | 要改架构、理解设计决策与权衡 |
| [troubleshooting.md](reference/troubleshooting.md) | 遇到诡异问题、想避免重复踩坑 |
| [testing.md](reference/testing.md) | 改完代码要验证、发布前检查 |
| [evolution.md](reference/evolution.md) | 了解来龙去脉、版本脉络 |
| [collaboration.md](reference/collaboration.md) | 准备提交 PR、发版 |
| [archive/](archive/README.md) | 想看项目起点的原始脚本与解读 |

## 目录结构与文档索引

按用途分四层，从"怎么上手"到"历史素材"：

### `guides/` — 上手指南（先读）

| 文档 | 内容 |
|---|---|
| [AGENTS.md](guides/AGENTS.md) | AI Agent 上手指南：架构、硬约束、沙箱限制、任务配方 |
| [concepts.md](guides/concepts.md) | 概念澄清 FAQ：20 个常见困惑 |

### `reference/` — 参考文档（按需查）

| 文档 | 内容 |
|---|---|
| [architecture.md](reference/architecture.md) | 架构分层、7 项设计决策、单一事实来源 |
| [evolution.md](reference/evolution.md) | v1.0.0 → v1.1.15 十一阶段演进 |
| [troubleshooting.md](reference/troubleshooting.md) | 环境/Swift/性能/CI/验证类踩坑 |
| [testing.md](reference/testing.md) | 测试体系、真机核验清单、沙箱限制 |
| [collaboration.md](reference/collaboration.md) | 协作节奏、分工边界、发版流程 |

### `archive/` — 历史档案（只读）

| 文档 | 内容 |
|---|---|
| [README.md](archive/README.md) | 归档说明与原则 |
| [tbs-boot-wake-update.sh](archive/tbs-boot-wake-update.sh) | 项目起点的原始脚本（逐字节归档）|
| [tbs-script-analysis.md](archive/tbs-script-analysis.md) | 脚本解读与它如何演进出 TurboGuard |

### `assets/` — 图片资源

logo、菜单截图、架构图（供根 README 与其他文档引用）；仓库社交预览图由 `scripts/make-social-preview.swift` 生成到 `.github/social-preview.png`。

## 一句话背景

Intel MacBook 的睿频导致发烫、续航下降、GPU 性能不稳。用户已有能禁用睿频的 shell 脚本，但每次开机/唤醒要手动重关。TurboGuard 加了菜单栏交互 + 自动化，后来演进成 CLI 统一控制 + 开源项目。

## 三句话心智模型

1. **三层分离**：App 显示、CLI 控制、daemon 执行；App 与 CLI 不提权，只有 daemon 碰 KEXT
2. **文件信箱解耦**：三层通过 ipc 文件通信，状态变化靠写事件通知，不是轮询
3. **daemon 是权威**：它操作 KEXT 后校验并写 state，其他层读文件，不重复查内核

```
菜单栏 App (显示) ─┐
                  ├─ 文件信箱 ipc/ ──> root daemon (执行) ──> KEXT (内核态)
turboguard CLI(控制)┘
```

## 给 AI Agent 的特别提示

- 沙箱禁止 sudo、无真实 TTY：**提权链路无法亲自验证，不要假装通过**，标注"需用户真机测"
- 证据导向：区分"机制证据"（KEXT 加载）与"效果证据"（实际频率），详见 concepts.md Q8-Q10
- 改动前先读 [AGENTS.md](guides/AGENTS.md) 第 5 节的硬约束，违反会出事
