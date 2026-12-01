# O4：kind 上的 Kubernetes HPA

在 `se-devops` 的单节点 kind v0.30.0 / Kubernetes v1.34.0 上重跑 B2 的 630 秒曲线。HPA 使用 metrics-server v0.8.0 的 CPU 指标，目标为 CPU request 的 70%，2–4 个 Pod；每个 Pod 的 CPU request 和 limit 都是 250m，应用预热 60 秒，`/readyz` 由 kubelet 检查。镜像预先装入 kind 节点，不模拟拉取等待。压测通过仅 Docker 内网可达的 NodePort 访问；关闭 HTTP keep-alive，让按连接分流的 Service 能把连续请求分到不同 Pod。预测见 `prediction.md`；部署清单和测量脚本见 `deploy/o4-kubernetes.yml`、`scripts/optional-k8s.sh`。

| 方案 | 扩容决策（从负载开始算） | 新副本状态 | 客户端缺口 | 错误 | 320 请求/秒峰值 p99 |
|---|---|---|---:|---:|---:|
| [B2 CPU scaler](../b2-cpu/summary.md) | 约第 155、170 秒 | 约第 239、254 秒先后就绪 | 111 s | 18,684 | 1,701.71 ms |
| [O4 Kubernetes HPA](../o4-hpa/summary.md) | 约第 207、342 秒 | 第三台约第 303 秒就绪；第四台因 CPU 不足未调度 | 227 s | 38,841 | 1,887.65 ms |

HPA 决策依据 `events.json` 的 `SuccessfulRescale` 与 `steps.csv` 的开始时间；第三台就绪依据 `pods.json` 中该 Pod 的 Ready 转换时刻，约 304 秒的采样也首次看到三台就绪。第四台最终为 Pending；`FailedScheduling` 明确报告 `Insufficient cpu`。也就是说，HPA 已把期望数调到 4，并不代表单节点还有资源接纳第 4 个 Pod。原有 Pod 在过载期还出现就绪探针超时、指标缺失，`hpa-describe.txt` 有相应警告；因此没有复现“省去拉取即更早获得容量”的预测。负载结束时 CPU 约 11%，HPA 仍保留期望 4，状态为 `ScaleDownStabilized`。这体现了真实 HPA 的指标缺失处理、调度与缩容稳定行为，但不能把全部差异都归因于 HPA 算法：kind 控制面占用同一台两核 VM，Service 分流也不同，压测器在峰值的发送滞后 p99 为 2.10 ms。

证据目录 `runs/o4-hpa/`：客户端指标见 `steps.csv`/`timeline.csv`，副本采样见 `hpa-timeline.tsv`，集群删除记录见 `cleanup.log`。测完已删除临时集群。
