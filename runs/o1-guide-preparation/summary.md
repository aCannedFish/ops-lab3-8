# O1：按指导书 170 MiB 复测

在 `se-devops` 用独立用户级 systemd 服务，`MemoryMax=200M`、`MemorySwapMax=0`、`CPUQuota=100%`，服务绑 CPU 1、压测绑 CPU 0。每档以新实例交替跑默认 GC 和 `GOMEMLIMIT=170MiB`：先空载 10 秒，再按 Poisson、种子 1 压报表接口 40 秒。原 160 MiB 实验保留不变；本轮预测见 `prediction.md`，复现用 `scripts/o1-report.sh --guide-170`。

| 负载（请求/秒） | 配置 | 成功 / 发出 | systemd 结果 | 采样峰值（MiB） | GC 次/秒 | GC CPU（核） |
|---:|---|---:|---|---:|---:|---:|
| 10 | [默认](../o1-guide-default-10/steps.csv) | 373 / 373 | success | 180.93 | 1.71 | 0.000653 |
| 10 | [170 MiB](../o1-guide-limit170-10/steps.csv) | 373 / 373 | success | 164.93 | 1.71 | 0.000707 |
| 20 | [默认](../o1-guide-default-20/steps.csv) | 10 / 795 | oom-kill | 181.03 | — | — |
| 20 | [170 MiB](../o1-guide-limit170-20/steps.csv) | 795 / 795 | success | 180.89 | 4.00 | 0.001946 |
| 30 | [默认](../o1-guide-default-30/steps.csv) | 4 / 1202 | oom-kill | 180.89 | — | — |
| 30 | [170 MiB](../o1-guide-limit170-30/steps.csv) | 214 / 1202 | oom-kill | 196.91 | — | — |

成功数取 `steps.csv` 的负载阶段，OOM 取 `unit-end.txt` 和 `journal.txt`，峰值为 `cgroup-samples.csv` 中 `memory_peak` 的最大采样值。进程被杀前最后约 100 ms 可能漏采，采样峰值不到 200 MiB 不推翻 OOM 日志。GC 指标取 `gc.csv` 的负载阶段。30 档的 170 MiB 组也有短暂采样，但进程未完成阶段，不能和存活组作稳态成本对照。

170 MiB 在 20 档避免了 OOM，GC CPU 约占该进程 CPU 的 7.23%；由于默认组过早退出，不能直接量化改配置多付了多少 GC CPU。10 档两组频率相同，CPU 差值很小。30 档虽有更多请求完成，但仍被内核杀死：`GOMEMLIMIT` 是 Go 运行时的软目标，`MemoryMax` 才是 cgroup 内存硬约束，活跃对象或运行时之外的内存仍可能使进程触顶。
