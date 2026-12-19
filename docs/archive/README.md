# 历史档案

本目录存放**项目起点的原始素材**，只读归档，不参与构建、不被代码引用。目的是让演进脉络有据可查——理解 TurboGuard 为什么是现在这个形态，要先看它脱胎于什么。

## 归档清单

| 文件 | 说明 |
|---|---|
| [tbs-boot-wake-update.sh](tbs-boot-wake-update.sh) | 项目起点的原始 shell 脚本（257 行，SHA256 `2d574e0a…d592e9662`），从 `~/Downloads/` 原样归档，未作修改 |
| [tbs-script-analysis.md](tbs-script-analysis.md) | 对该脚本的逐段解读，以及它如何演进出 TurboGuard |

## 为什么归档它

TurboGuard 不是凭空设计的——它脱胎于用户已有的这份脚本。脚本已经把"用 root daemon 在开机/唤醒后重载 KEXT 禁用睿频"跑通了，缺的只是**交互层**。理解这一点，才能理解 TurboGuard 的很多设计决策：

- 为什么保留 120 秒开机延迟、20 秒唤醒延迟、10 秒唤醒检测——都是原脚本定的
- 为什么 daemon 是常驻死循环——继承原脚本的唤醒检测机制
- 为什么用同一个 KEXT `com.rugarciap.DisableTurboBoost`——原脚本就在用它

TurboGuard 对这套机制做的是**改造与加固**，不是重写。详见 [tbs-script-analysis.md](tbs-script-analysis.md) 和 [../reference/evolution.md](../reference/evolution.md)。

## 归档原则

- 原件**逐字节保留**，不修改、不"顺手优化"，保证可追溯
- 需要说明的地方写在旁边的解读文档里，不动原件
- 原脚本路径 `~/Downloads/tbs-boot-wake-update.sh` 可能被用户清理，本归档是永久副本
