# TurboGuard 项目档案

本目录沉淀项目的**协作与开发上下文**——不只是"怎么用"，而是"为什么这么设计、怎么演进、踩过什么坑、怎么验证"。面向后续维护者（包括未来的我）。

仓库根目录的 [README.md](../README.md) 是**产品文档**（给使用者）；[CHANGELOG.md](../CHANGELOG.md) 是**版本变更清单**（给升级者）；[CONTRIBUTING.md](../CONTRIBUTING.md) 是**贡献流程**（给贡献者）。本目录是**项目记忆**，补足这三者之外的决策过程与经验。

## 文档索引

| 文档 | 内容 | 适合什么时候读 |
|---|---|---|
| [architecture.md](architecture.md) | 架构分层、权限边界、设计决策与权衡 | 想改架构、理解"为什么这么设计" |
| [evolution.md](evolution.md) | 从 shell 脚本到开源项目的演进脉络、关键转折 | 接手项目、了解来龙去脉 |
| [troubleshooting.md](troubleshooting.md) | 踩过的坑、根因分析、环境特性 | 遇到诡异问题、避免重复踩坑 |
| [testing.md](testing.md) | 测试体系、验证方法、真机核验清单 | 改代码后验证、发布前检查 |
| [collaboration.md](collaboration.md) | 协作方式、分支策略、发版流程 | 准备提交 PR、发版 |

## 一句话背景

用户的 Intel MacBook 睿频导致发烫、续航下降、GPU 性能不稳；已有 `tbs-boot-wake-update.sh` 能禁用睿频但每次开机/唤醒要手动重关。TurboGuard 在此基础上加了一层菜单栏交互 + 自动化，后来演进成 CLI 统一控制 + 开源项目。

## 快速理解三层

```
菜单栏 App (显示) ─┐
                  ├─ 文件信箱 ipc/ ──> root daemon (执行) ──> KEXT (内核态)
turboguard CLI(控制)┘
```

App 与 CLI 全程不提权；只有 root daemon 碰 KEXT。详见 [architecture.md](architecture.md)。
