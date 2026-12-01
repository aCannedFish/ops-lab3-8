# O5：HAProxy 与 lbd

在 `se-devops` 上各用 3 台实例、160 请求/秒 × 90 秒。实例同为 25% CPU、128 MiB，绑 CPU 1。两个代理一样轮询，主动探测 `/readyz`（1 秒间隔、500 ms 超时、3 次失败摘除、2 次成功恢复），代理和压测器绑 CPU 0。这里不使用 scaler 通知移除后端，否则无法单独比较两种探针的检测速度。预测见 `prediction.md`，复现见 `scripts/optional-lb.sh`，HAProxy 的实际配置和版本见 `runs/o5-haproxy-c1/`。

| 代理 | kill → down | pause → down | resume → up | 全程错误 | 客户端缺口 |
|---|---:|---:|---:|---:|---:|
| [lbd](../o5-lbd-c1/summary.md) | 2.72 s | 3.15 s | 2.59 s | 318 | 9 s |
| [HAProxy 2.8.30](../o5-haproxy-c1/summary.md) | 约 2.12 s | 约 4.00 s | 约 2.71 s | 324 | 7 s |

计算口径：将各轮 `marks.csv` 与首次状态变化相减；lbd 用 `lbd-events.csv`，HAProxy 用 `haproxy-state.csv`（约每 0.25 秒读 `/stats;csv`，首次观测不是精确转换时刻）。HAProxy 日志分别报告停机后拒绝连接、暂停后 HTTP 探针超时约 500 ms；即使阈值相同，探针相位及失败后的探测调度也会影响耗时，单轮不能据此判定哪个实现普遍更快。

| C3（单台降至 13% CPU 约 50 秒） | 全程成功响应 p99 | 错误 | 后端状态 |
|---|---:|---:|---|
| [lbd 主动](../o5-lbd-c3/summary.md) | 35.12 ms | 0 | 无 down |
| [HAProxy 主动](../o5-haproxy-c3/summary.md) | 50.03 ms | 0 | CSV 均未见 DOWN |
| [lbd 主动 + 被动](../o5-outlier-c3/summary.md) | 53.24 ms | 0 | 降配后 37.8 s 首次被动摘除，后端 p99 当时为 83.3 ms |

客户端 p99 取各轮的 `steps.csv`。两个主动探针都没判 down，符合预测：能及时响应轻量探针不代表业务请求不受节流。HAProxy 的配置通过 `httpchk`、`http-check expect`、`default-server` 声明，lbd 则用命令行参数。HAProxy 本轮没有配置按业务 p99 摘除的策略，不是对其全部策略的比较。lbd 被动组虽检测出离群，但没有重现任务 C 的全轮 p99 改善；摘除出现得晚、剩余后端多接流量，且 O4 的低负载阶段和后两轮 C3 部分重叠（同主机），各轮不是严格的单变量性能基准，不能按全程 p99 给代理排名。
