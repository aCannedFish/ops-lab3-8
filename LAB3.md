# 实验 3 记录：第八组

评分时依据本文件和 `runs/` 中的原始数据核对。本文件中的每一个数值，都须能在某个 `runs/<名字>/` 的文件中找到：表格用 `scripts/table.sh` 生成或从 `summary.md` 中复制后粘贴，其他数值注明出处（例如“`runs/b2-cpu/summary.md` 缺口表第 1 行”）。不要只贴截图。将 `<填写>` 替换为本组的内容。

标有“预测”的小节须在对应的测量之前写好，写好后不要修改。预测错误不扣分，与实测不一致之处在分析中讨论。

## 1. 基本信息

| 项 | 内容 |
|---|---|
| 小组 | 第 8 组（`runs/task0-environment/summary.md`） |
| 仓库地址 | <https://github.com/aCannedFish/ops-lab3-8> |
| 主机 | 华为云 ECS `x1e.2u.4g`（`runs/task0-environment/summary.md`） |
| CPU | `General Purpose Processor`；2 vCPU（`runs/task0-environment/summary.md`） |
| 内存与 swap | `free -m` total：3531 MiB；无 swap（`runs/task0-environment/summary.md`） |
| 操作系统、内核、systemd | Ubuntu 24.04.5 LTS；`6.8.0-146-generic`；systemd 255（255.4-1ubuntu8.17）（`runs/task0-environment/summary.md`） |
| cgroup | `cgroup2fs`；`cpuset cpu io memory hugetlb pids rdma misc`（`runs/task0-environment/summary.md`） |
| Go、Prometheus、node_exporter | Go 1.26.9；Prometheus 3.13.4；node_exporter 1.12.1（`runs/task0-environment/summary.md`） |
| 分核 | 后续实例：CPU 1；loadgen、lbd、scaler、Prometheus、node_exporter：CPU 0（`runs/task0-environment/summary.md`） |

**任务 0：环境与复跑约定。** 在实验主机的仓库根目录执行以下命令（需 Go、systemd、cgroup v2 和实验 2 的监控工具）。本组只有 2 个 vCPU：终端 A 的监控、B 的 lbd、C 的 scaler 和 D 的 loadgen 都绑 CPU 0；B～D 的实例绑 CPU 1，A 的单实例可用两个核。下文直接运行二进制和系统命令，不调用复跑脚本。

```bash
make build test
stat -fc %T /sys/fs/cgroup; cat /sys/fs/cgroup/cgroup.controllers
systemctl --version | head -1; lscpu; free -m; swapon --show; uname -r
# 如果本仓库尚无 tools/，从实验 2 的安装目录复制
cp -rn ~/lab2/tools .
```

在**终端 D** 先执行一次 `OUT=$(mktemp -d "$PWD/runs/repro-XXXXXX"); echo "$OUT"`。每轮的 `r` 指向其独立子目录，保留阶段和逐秒 CSV，不覆盖原测记录。若单独重做一轮，先新建 OUT。以下命令不会自动归档日志；需要核对 B～D 的伸缩事件时，每轮结束后、停止服务前，将该轮生成的 `data/instances.csv`、`data/decisions.csv` 和 `data/lbd-events.csv` 复制到 `"$r/"`，再执行 `bin/lab3sum -dir "$r" -slo 0.2`。

终端 A 启动监控，保持运行：

```bash
mkdir -p data
taskset -c 0 tools/node_exporter --web.listen-address=127.0.0.1:9100 > data/node_exporter.log 2>&1 &
taskset -c 0 tools/prometheus --config.file=deploy/prometheus.yml \
  --storage.tsdb.path=/dev/shm/lab3-prom --web.listen-address=127.0.0.1:9090
```

## 2. 任务 A：配额，节流与 OOM

### 2.1 A1 配额算术

预测（测量之前写）：配额 0.5 核、周期 100 ms 时，1 个和 2 个线程跑满，每个线程每个周期运行多久、被停多久？本机上 enrolld 的 GOMAXPROCS 会是几，为什么？配额预算为每 100 ms 共 50 ms CPU 时间。1 个忙线程预计运行 50 ms、被停 50 ms；2 个线程分别在两个核上同时忙时，每个预计运行 25 ms、被停 75 ms。本机有 2 个 vCPU，未设置 GOMAXPROCS，预计 Go 1.26.9 的 GOMAXPROCS 为 2。 预测原文见 `runs/a-preparation/predictions.md`。

```bash
sudo systemd-run --quiet --scope -p CPUQuota=50% bin/enrolld -burn 1 -for 10s
sudo systemd-run --quiet --scope -p CPUQuota=50% bin/enrolld -burn 2 -for 10s
```

两次 `-burn` 的输出（`runs/a1-burn/burn-1.txt`、`burn-2.txt`）：

```text
cgroup：/sys/fs/cgroup/system.slice/run-r260b04c6c7ad4b16a9a05c4f106e07c1.scope
cpu.max：配额 0.50 核，周期 100ms（每个周期最多 50 ms CPU 时间）
GOMAXPROCS=2，忙线程 1 个，计数 10.0 秒
实际用核 0.50；周期 100 个，被节流 100 个（100%）；被停共 5.05 秒（按 CPU 累计）
每个线程每个周期被停：实测 50.5 ms，算术 50.0 ms
cgroup：/sys/fs/cgroup/system.slice/run-rbcbdf7b9955c42508481df1fec762389.scope
cpu.max：配额 0.50 核，周期 100ms（每个周期最多 50 ms CPU 时间）
GOMAXPROCS=2，忙线程 2 个，计数 10.0 秒
实际用核 0.50；周期 100 个，被节流 100 个（100%）；被停共 14.89 秒（按 CPU 累计）
每个线程每个周期被停：实测 74.4 ms，算术 75.0 ms
```

| 线程数 | 周期数 | 被节流的周期 | 实际用核 | 每线程每周期被停（实测） | 算术 |
|---|---|---|---|---|---|
| 1 | 100 | 100 | 0.50 核 | 50.5 ms | 运行 50 ms、被停 50 ms |
| 2 | 100 | 100 | 0.50 核 | 74.4 ms | 每线程运行 25 ms、被停 75 ms |

两次 GOMAXPROCS 均为 2。本机有两个可用逻辑核，Go 1.26.9 在这个条件下默认至少使用 2 个 P，因此 0.5 核配额下仍能同时运行两个 Go 线程。CPU 配额约束的是每个周期累计消耗的 CPU 时间。

### 2.2 A2 节流与 p99

本组写的节流比例查询（与 `deploy/queries-red.txt` 一致）：

```text
throttle_ratio      rate(cgroup_cpu_throttled_periods_total{job="enrolld"}[${window}]) / rate(cgroup_cpu_periods_total{job="enrolld"}[${window}])
```

配额 100% 时测得的每请求 CPU：4.26579 ms（`runs/a2-base/red.csv` 第 2 阶段的 `cpu_ms_per_req`）；据此选定到达率 94 请求/秒，预计平均约 0.400984 核。计算记录见 `runs/a-preparation/prediction-a2.md`。

预测（配额改为 50% 之前写）：平均用量低于配额，p99 会不会变？节流比例大约多少？100% 配额基线的 60 请求/秒阶段测得每请求 CPU 为 4.26579 ms，据此 R=round(400/4.26579)=94 请求/秒，预计平均用量 94×4.26579/1000=0.400984 核。50% 配额下，Poisson 突发和两个线程并行可能提前耗尽周期预算，预计 p99 从约十毫秒增加到数十毫秒，节流周期比例约 30%（估计范围 20%～40%）。 原文见 `runs/a-preparation/prediction-a2.md`。

**本组参数与复跑命令。** 用实测 `4.26579 ms/请求` 代入 `R = round(400 / 4.26579) = 94`。100% 基线的 `30,60` 不含 94，因此另跑一次 100% 配额、`94,94`，作为同负载对照。改法一用该对照较高的阶段平均用量 `0.417873` 核估计峰值，`ceil(100 × 0.417873 / 0.7) = 60`，取 `CPUQuota=60%`；改法二重新启动，取 `CPUQuota=50%`、`GOMAXPROCS=1`。用量见 `runs/a2-q100/red.csv`，选参记录见 `runs/a-preparation/a2-fixes.md`。

以下各次启动后，先用 `curl -fsS 127.0.0.1:8081/readyz` 确认就绪。每轮压测后可查询该轮 RED 指标（含每请求 CPU、平均用核和节流比例）：

```bash
bin/promsteps -steps "$r/steps.csv" -queries deploy/queries-red.txt -var 'route=/api/courses/{id}' -var slo=0.05 > "$r/red.csv"
```

```bash
# 100%：先测每请求 CPU，再跑同到达率对照。
sudo systemd-run --unit=lab3-a --uid="$(id -un)" -p CPUQuota=100% -p MemoryMax=256M \
  "$PWD/bin/enrolld" -addr 127.0.0.1:8081 -data "$PWD/data/a" -work 2000000
r="$OUT/a2-base"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8081/api/courses/1 -rates 30,60 -step 20s -slo 50ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/a2-q100"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8081/api/courses/1 -rates 94,94 -step 20s -slo 50ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"

# 50% 对照：不重启，直接修改配额。
sudo systemctl set-property --runtime lab3-a CPUQuota=50%
r="$OUT/a2-q50"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8081/api/courses/1 -rates 94,94 -step 20s -slo 50ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"

# 改法一：不重启，把配额提高到 60%。
sudo systemctl set-property --runtime lab3-a CPUQuota=60%
r="$OUT/a2-q60"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8081/api/courses/1 -rates 94,94 -step 20s -slo 50ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"

# 改法二：重启，保留 50% 配额并设 GOMAXPROCS=1。
sudo systemctl stop lab3-a
sudo systemd-run --unit=lab3-a --uid="$(id -un)" --setenv=GOMAXPROCS=1 \
  -p CPUQuota=50% -p MemoryMax=256M \
  "$PWD/bin/enrolld" -addr 127.0.0.1:8081 -data "$PWD/data/a" -work 2000000
r="$OUT/a2-gmp1"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8081/api/courses/1 -rates 94,94 -step 20s -slo 50ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
```

各次实验的数据（每次一张表）：

100% 配额对照，来源：`runs/a2-q100/table.md`。

| step | target_rps | ok_rps | p50_ms | p99_ms | server_p99_ms | gomaxprocs | cg_limit_cores | cg_cpu_cores | throttle_ratio | throttled_s_per_s |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 94 | 96.7 | 6.95 | 16.57 | 16.0143 | 2 | 1 | 0.417873 | 0 | 0 |
| 2 | 94 | 91.2 | 6.94 | 11.28 | 9.98979 | 2 | 1 | 0.376712 | 0 | 0 |
| all | - | 93.9 | 6.95 | 13.50 | - | - | - | - | - | - |

50% 配额，来源：`runs/a2-q50/table.md`。

| step | target_rps | ok_rps | p50_ms | p99_ms | server_p99_ms | gomaxprocs | cg_limit_cores | cg_cpu_cores | throttle_ratio | throttled_s_per_s |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 94 | 96.7 | 6.98 | 41.75 | 40.3838 | 2 | 0.5 | 0.413295 | 0.335714 | 0.078296 |
| 2 | 94 | 91.2 | 6.98 | 46.20 | 42.4333 | 2 | 0.5 | 0.376231 | 0.192857 | 0.0575274 |
| all | - | 93.9 | 6.98 | 43.78 | - | - | - | - | - | - |

改法一，60% 配额，来源：`runs/a2-q60/table.md`。

| step | target_rps | ok_rps | p50_ms | p99_ms | server_p99_ms | gomaxprocs | cg_limit_cores | cg_cpu_cores | throttle_ratio | throttled_s_per_s |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 94 | 96.7 | 6.91 | 18.38 | 16.7533 | 2 | 0.6 | 0.413301 | 0.0642857 | 0.0106204 |
| 2 | 94 | 91.2 | 6.99 | 19.90 | 13.9842 | 2 | 0.6 | 0.372814 | 0.05 | 0.00401286 |
| all | - | 93.9 | 6.94 | 19.36 | - | - | - | - | - | - |

改法二，50% 配额、GOMAXPROCS=1，来源：`runs/a2-gmp1/table.md`。

| step | target_rps | ok_rps | p50_ms | p99_ms | server_p99_ms | gomaxprocs | cg_limit_cores | cg_cpu_cores | throttle_ratio | throttled_s_per_s |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 94 | 96.7 | 8.35 | 52.40 | 39.6826 | 1 | 0.5 | 0.408236 | 0.242857 | 0.042528 |
| 2 | 94 | 91.2 | 8.45 | 46.16 | 23.9 | 1 | 0.5 | 0.372851 | 0.142857 | 0.0202004 |
| all | - | 93.9 | 8.39 | 51.40 | - | - | - | - | - | - |

GOMAXPROCS=1 的总体 p99 为 51.40 ms，高于原 50% 配额的 43.78 ms，本次没有改善尾延迟；该设置减少计算并行度，一个忙线程仍可用满一个核并耗尽 0.5 核预算。所有组请求均成功，loadgen CPU 约 2%，发送滞后 p99 约 1 ms。A2 按指导书允许服务使用 CPU 0、1，与绑定 CPU 0 的压测器和监控共享核。

### 2.3 A3 OOM

本节使用 2026-11-17 新测的系统级 `lab3-a.service`。已有 O1 默认 GC 基线保留在 `runs/a3-default-10`、`a3-default-20`、`a3-default-30`。本轮每次新建服务，以 10、20、30 请求/秒连续加压，各 20 秒，固定 seed=1、Poisson 到达、MemorySwapMax=0，不设置 GOMEMLIMIT。服务使用 CPU 0、1，loadgen 绑定 CPU 0。

预测（测量之前写）：`/api/report?mb=8&ms=500` 在到达率 10、20、30 时平均和最多各有几个在途请求？RSS 大约多少？在 `MemoryMax=200M` 下会在哪一个阶段被杀？本轮测前预测参考了 11 月 13 日已有的 O1 默认 GC 基线。按 λ×0.5 s，10、20、30 请求/秒的平均在途数为 5、10、15，活跃缓冲为 40、80、120 MiB；有限测量窗口中的峰值暂估 12、20、27，实际以采样为准。暂估基线 16 MiB，按 GOGC=100 的约两倍堆余量估算，平均内存规模约 96、176、256 MiB，突发时更高。预计 10 请求/秒存活，20 请求/秒首先发生 OOM，30 请求/秒也会超过 200 MiB。 预测原文见 `runs/a-preparation/predictions.md`。

200 MiB、不限报表并发，来源：`runs/a3-oom/table.md`。

| step | target_rps | ok_rps | error_rate | p99_ms | inflight_avg | report_inflight_max | rss_max_mb | heap_max_mb | mem_current_max_mb | mem_limit_mb |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 10 | 9.1 | 0.0000 | 506.85 | 4.2 | 7 | 137.312 | 105.37 | 132.355 | 200 |
| 2 | 20 | 1.9 | 0.9066 | 506.69 | - | - | - | - | - | - |
| 3 | 30 | 0.0 | 1.0000 | - | - | - | - | - | - | - |
| all | - | 3.6 | 0.8177 | 506.81 | - | - | - | - | - | - |

改法一，320 MiB、不限报表并发，来源：`runs/a3-limit320/table.md`。

| step | target_rps | ok_rps | error_rate | p99_ms | inflight_avg | report_inflight_max | rss_max_mb | heap_max_mb | mem_current_max_mb | mem_limit_mb |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 10 | 9.1 | 0.0000 | 507.51 | 4.8 | 8 | 137.68 | 121.388 | 132.984 | 320 |
| 2 | 20 | 19.8 | 0.0000 | 507.34 | 11.1333 | 18 | 314.191 | 185.497 | 309.57 | 320 |
| 3 | 30 | 0.3 | 0.9888 | 502.33 | - | - | - | - | - | - |
| all | - | 9.8 | 0.5129 | 507.34 | - | - | - | - | - | - |

改法二，200 MiB、报表并发上限 11，来源：`runs/a3-cap11/table.md`。

| step | target_rps | ok_rps | error_rate | p99_ms | inflight_avg | report_inflight_max | rss_max_mb | heap_max_mb | mem_current_max_mb | mem_limit_mb |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 10 | 9.1 | 0.0000 | 506.91 | 4.13333 | 7 | 136.668 | 105.361 | 131.676 | 200 |
| 2 | 20 | 16.4 | 0.1742 | 506.69 | 7.93333 | 11 | 185.996 | 169.411 | 181.113 | 200 |
| 3 | 30 | 19.5 | 0.3740 | 506.14 | 9.6 | 11 | 186.156 | 153.429 | 181.242 | 200 |
| all | - | 15.0 | 0.2515 | 506.69 | - | - | - | - | - | - |

被杀的证据（`systemctl show -p ActiveState,Result,ExecMainStatus lab3-a` 和 `journalctl -u lab3-a` 的相关行，`dmesg` 或 `/var/log/kern.log` 中的 oom-kill 行）：

```text
Result=oom-kill
ExecMainStatus=9
ActiveState=failed

Nov 17 19:01:43 ecs-249f systemd[1]: lab3-a.service: A process of this unit has been killed by the OOM killer.
Nov 17 19:01:43 ecs-249f systemd[1]: lab3-a.service: Main process exited, code=killed, status=9/KILL
Nov 17 19:01:43 ecs-249f systemd[1]: lab3-a.service: Failed with result 'oom-kill'.

Nov 17 19:01:43 ecs-249f kernel: oom-kill:constraint=CONSTRAINT_MEMCG,nodemask=(null),cpuset=lab3-a.service,mems_allowed=0,oom_memcg=/system.slice/lab3-a.service,task_memcg=/system.slice/lab3-a.service,task=enrolld,pid=2398392,uid=1000
Nov 17 19:01:43 ecs-249f kernel: Memory cgroup out of memory: Killed process 2398392 (enrolld) total-vm:1528500kB, anon-rss:203812kB, file-rss:5888kB, shmem-rss:0kB, UID:1000 pgtables:508kB oom_score_adj:0
```

来源：`runs/a3-oom/unit-end.txt`、`journal.txt`、`kernel.txt`。20 请求/秒阶段发生 OOM，30 请求/秒阶段延续服务已停止的状态，全部请求失败。`-stop-below 0` 用于保留完整三个阶段。标准查询去掉阶段开头 5 秒，死亡阶段无样本的项保留为 `-`；完整窗口的残存样本另存于 `red-full.csv`。

**两种改法的计算与复跑命令。** 校准组 `runs/a3-size/red.csv` 第 2 阶段（20 请求/秒）测得 `report_inflight_max=17`；空载 RSS 为 8.48046875 MiB，计算按 16 MiB 计。改法一在 `16 + 17 × 8 × 2` MiB（缓冲占用乘 2 估计 GC 余量）的基础上加 10%，得到 316.8 MiB，向上取 `MemoryMax=320M`，不限并发。改法二保持 `MemoryMax=200M`，满足 `16 + N × 8 × 2 < 200` 的最大整数是 11（192 MiB；12 个为 208 MiB），取 `-report-max 11`。测前参数见 `runs/a-preparation/a3-calibration.md`、`runs/a-preparation/a3-fixes.md`。

每轮都先停止旧服务并清除失败状态（单元已回收时可能提示找不到），等新服务的 `/readyz` 成功再加压。校准只测 10、20 两档，与 `runs/a3-size/meta.txt` 一致；其他三轮都保留 30 请求/秒阶段，即使已经 OOM 也不提前停止。

```bash
# OOM 基线
sudo systemctl stop lab3-a; sudo systemctl reset-failed lab3-a
sudo systemd-run --unit=lab3-a --uid="$(id -un)" -p MemoryMax=200M -p MemorySwapMax=0 \
  "$PWD/bin/enrolld" -addr 127.0.0.1:8081 -data "$PWD/data/a"
r="$OUT/a3-oom"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -rates 10,20,30 -step 20s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"

# 校准：目标为 20 请求/秒，只测两档
sudo systemctl stop lab3-a; sudo systemctl reset-failed lab3-a
sudo systemd-run --unit=lab3-a --uid="$(id -un)" -p MemoryMax=512M -p MemorySwapMax=0 \
  "$PWD/bin/enrolld" -addr 127.0.0.1:8081 -data "$PWD/data/a"
r="$OUT/a3-size"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -rates 10,20 -step 20s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
bin/promsteps -steps "$r/steps.csv" -queries deploy/queries-red.txt -var route=/api/report -var slo=1 > "$r/red.csv"

# 改法一：提高内存上限
sudo systemctl stop lab3-a; sudo systemctl reset-failed lab3-a
sudo systemd-run --unit=lab3-a --uid="$(id -un)" -p MemoryMax=320M -p MemorySwapMax=0 \
  "$PWD/bin/enrolld" -addr 127.0.0.1:8081 -data "$PWD/data/a"
r="$OUT/a3-limit320"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -rates 10,20,30 -step 20s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"

# 改法二：保留原上限，限制并发
sudo systemctl stop lab3-a; sudo systemctl reset-failed lab3-a
sudo systemd-run --unit=lab3-a --uid="$(id -un)" -p MemoryMax=200M -p MemorySwapMax=0 \
  "$PWD/bin/enrolld" -addr 127.0.0.1:8081 -data "$PWD/data/a" -report-max 11
r="$OUT/a3-cap11"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -rates 10,20,30 -step 20s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
```

每轮结束后先核对退出原因，再开始下一轮；最后停止 A 的单实例，才开始 B0。

```bash
systemctl show lab3-a -p ActiveState -p Result -p ExecMainStatus
journalctl -u lab3-a --no-pager -n 5
sudo dmesg | grep -i oom-kill | tail -n 2
# 仅在 A3 最后一轮结束后
sudo systemctl stop lab3-a
```

320 MiB 在目标 20 请求/秒时 396 个请求全部成功，30 请求/秒时再次 OOM。并发上限 11 的服务全程存活，20、30 请求/秒时分别成功 327/396、390/623，错误全部为主动 503（`runs/a3-cap11/steps.csv` 的 `codes`），错误率为 17.42%、37.40%。提高 limit 以更多内存承受负载；限制并发以拒绝超限请求保护进程。

本轮内核 OOM 证据已取得。50 ms 的 cgroup 采样在基线中记录到 197.2578125 MiB 峰值，尚未采到 oom_kill 增长时 cgroup 已被销毁，因此以 systemd 和内核日志确认被杀。基线采样与计算见 `runs/a-preparation/summary.md`。实验结束后已停止并清理 `lab3-a`，记录见 `runs/a-preparation/cleanup.txt`。

## 3. 任务 B：伸缩控制环

### 3.1 B0 单个实例的能力

两轮测量：`runs/b0-one/`（20～100 请求/秒）与 `runs/b0-ext/`（110～140 请求/秒），实例配额 25%（0.25 核）、`-work 1000000`、绑核 1；loadgen、lbd、scaler 绑核 0，压测机 CPU 占用 ≤ 2%。两轮之间没有重启实例。

| 目标到达率 | ok_rps | error_rate | timeout | p50（ms） | p99（ms） |
|---|---|---|---|---|---|
| 20 | 18.6 | 0.0000 | 0 | 5.01 | 6.53 |
| 40 | 41.5 | 0.0000 | 0 | 5.09 | 8.94 |
| 60 | 63.3 | 0.0000 | 0 | 5.11 | 8.98 |
| 80 | 76.3 | 0.0000 | 0 | 5.15 | 21.95 |
| 100 | 99.8 | 0.0000 | 0 | 5.33 | 71.85 |
| 110 | 113.7 | 0.0000 | 0 | 6.38 | 145.16 |
| 120 | 113.5 | 0.0000 | 0 | 6.09 | 152.37 |
| 130 | 124.5 | 0.0829 | 9 | 181.32 | 1628.70 |
| 140 | 115.5 | 0.1547 | 14 | 174.61 | 1520.24 |

单个实例（CPU 配额 25%）的上限约 114 请求/秒：130 请求/秒阶段开始出现超时（9 个，`runs/b0-ext/steps.csv` 第 3 行），此前最大 ok_rps 为 113.7。按 0.7 的容量线可承担 C = 0.7 × 114 ≈ 80 请求/秒。依据：在这两轮的中段用 Prometheus 查 `rate(cgroup_cpu_usage_seconds_total{job="instances"}[30s])` 与节流比例，120 请求/秒阶段实例用满 0.2387 核（配额 0.25），throttle_ratio 0.73；该阶段每请求约 2.10 ms CPU，理论上限 0.25 ÷ 0.00210 ≈ 119 请求/秒，实测 114 是它的 0.96 倍。100 请求/秒时 p99 已从 8.98 ms 升到 71.85 ms、节流比例 0.22，说明此时已在配额边缘。

本组的到达曲线：`0.7 × 113.7 = 79.59`，取 `C=80` 请求/秒；峰值 `P = 4C = 320` 请求/秒（取整到 10），平时 `P/10 = 32` 请求/秒。按指导书的五段时长展开，得到 `32@120s,32~320@30s,320@300s,320~32@60s,32@120s`。

B0 复跑时，终端 B 启动 `taskset -c 0 bin/lbd`，终端 C 启动 `sudo taskset -c 0 bin/scaler -mode fixed -replicas 1 -cpus 1`。等单实例就绪后，从终端 D 依次运行，两个负载之间不重启实例：

```bash
r="$OUT/b0-one"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -rates 20,40,60,80,100 -step 20s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/b0-ext"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -rates 110,120,130,140 -step 20s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
```

预测（B1～B3 之前写，原文另存 `runs/b-preparation/prediction.md`）：峰值需要 4 个实例。按硬上限 320 ÷ 114 = 2.8 个，按 0.7 的容量线 320 ÷ 80 = 4 个；2 个实例在峰值只能承担 160（容量线）到 228（硬上限）请求/秒，会持续过载。反应式的账：Prometheus 每 5 秒采集一次、信号用 15 秒窗口算速率，爬升开始后约 20 秒信号才明显越过目标；决策周期 15 秒，第一次扩容决策预计落在第 120+20 至 120+35 秒，即第 140～155 秒。新实例要 拉镜像 20 秒 + 启动预热 60 秒 + 健康检查连续成功 2 次，约 85 秒（B0 这一轮实测 23:42:42 创建、23:44:07 就绪，正好 85 秒），就绪落在第 225～240 秒。峰值从第 150 秒开始，因此预测缺口约 75～90 秒，期间的错误主要是客户端 2 秒超时。定时预热最晚要在第 65 秒把最少实例数调到 4，才能赶在第 150 秒峰值前就绪；本组取 `-schedule +20s=4,+480s=2`，第 20 秒起建、第 105 秒就绪，留 45 秒余量；第 450 秒峰值结束，第 480 秒把最少实例数降回 2，实际缩容还受 300 秒稳定窗口限制。

### 3.2 三种方案的对照

| 方案 | `runs/` 目录 | 参数 | 缺口（秒） | 错误数 | 峰值阶段的 p99（ms） | 实例·分钟 |
|---|---|---|---|---|---|---|
| B1 常驻 | `runs/b1-fixed/` | `-mode fixed -replicas 4` | 0 | 0 | 30.30 | 42.0 |
| B2 反应式（信号一） | `runs/b2-cpu/` | `-mode reactive -min 2 -max 4 -target 0.7 -signal <CPU>` | 111（第 143～254 秒） | 18684（超时 9275、502 1404、503 8005） | 1701.71 | 36.6 |
| B2 反应式（信号二） | `runs/b2-qps/` | `-min 2 -max 4 -target 80 -signal <QPS>` | 97（第 143～240 秒） | 18453（超时 9099、502 1265、503 8089） | 1685.17 | 36.8 |
| B3 定时加反应式 | `runs/b3-sched/` | `-min 2 -max 4 -target 0.7 -schedule '+20s=4,+480s=2' -signal <CPU>` | 0 | 0 | 30.91 | 40.8 |

**本组参数与复跑命令。** 终端 C 先定义两个信号；CPU 目标为配额的 `0.7`（scaler 会将 `${quota}` 替换为 `0.25` 核），QPS 目标为 B0 算出的 `80` 请求/秒/实例。B3 按第 3.1 节的预热预算，最迟第 `150 − 85 = 65` 秒需要开始建实例，故将定时表设为 `+20s=4,+480s=2`：从第 20 秒起允许提高下限，第 450 秒峰值结束后再将下限降回 2。实际生效时间取决于决策周期，见第 3.3 节。

```bash
CPU='avg(rate(cgroup_cpu_usage_seconds_total{job="instances"}[15s])) / ${quota}'
QPS='sum(rate(lb_requests_total{backend!="none"}[15s])) / count(up{job="instances"} == 1)'
```

终端 D 先执行 `PLAN='32@120s,32~320@30s,320@300s,320~32@60s,32@120s'`。B3 启动 scaler **之前**先清除旧的定时起点（`rm -f data/run-start`）；开始加压时重新写入当前 Unix 秒，否则预热定时表可能不生效或提前生效。每轮在终端 C 停止旧 scaler，再启用下表对应命令；等初始实例就绪后才运行该行的压测。直接从终端传递 `-signal`，保留 PromQL 的空格和 `${quota}` 原文。各轮参数可用对应的 `meta.txt` 核对。

| 方案 | 终端 C：启动 scaler | 终端 D：开始压测 |
|---|---|---|
| B1 常驻 | `sudo taskset -c 0 bin/scaler -mode fixed -replicas 4 -cpus 1` | `r="$OUT/b1-fixed"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan "$PLAN" -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` |
| B2 CPU | `sudo taskset -c 0 bin/scaler -mode reactive -min 2 -max 4 -target 0.7 -signal "$CPU" -cpus 1` | `r="$OUT/b2-cpu"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan "$PLAN" -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` |
| B2 QPS | `sudo taskset -c 0 bin/scaler -mode reactive -min 2 -max 4 -target 80 -signal "$QPS" -cpus 1` | `r="$OUT/b2-qps"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan "$PLAN" -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` |
| B3 定时 + CPU | `sudo taskset -c 0 bin/scaler -mode reactive -min 2 -max 4 -target 0.7 -schedule '+20s=4,+480s=2' -signal "$CPU" -cpus 1` | `date +%s > data/run-start; r="$OUT/b3-sched"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan "$PLAN" -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` |

条件：同一台主机、同一条曲线 `32@120s,32~320@30s,320@300s,320~32@60s,32@120s`，四轮在 00:02～00:41 之间连续进行；实例 25% 配额（0.25 核）、`-work 1000000`、绑核 1，loadgen、lbd、scaler 绑核 0。「峰值阶段」指目标 320 请求/秒那一段（负载第 150～450 秒）。数值分别取自各目录的 `steps.csv`（错误、p99）与 `summary.md`（缺口、实例·分钟）。

两处数据说明。第一，`runs/b2-cpu/decisions.csv`、`runs/b2-qps/decisions.csv` 开头各有几条本次负载开始之前的记录：第一次用 CPU 信号时把 `-signal` 直接写在 systemd-run 的参数里，systemd 会按空格重新切分 ExecStart，并把 `${quota}` 当 systemd 变量展开成空，Prometheus 因此报 parse error；改成包装脚本（`scaler-*.sh`）后重跑，那几条失败记录的时间早于本次负载，`summary.md` 的决策表已按时间窗口过滤，不影响上表。第二，B2 的两轮里 lbd 都把过载实例判成不健康，所以错误中 502 与 503 占多数（超时反而不是全部）：这是过载导致健康检查失败，而不是实例真的退出。

### 3.3 控制环各段的实测

以 B2（信号一）为例，从 `runs/b2-cpu/summary.md` 的“伸缩决策”和“实例”两张表读出：

| 段 | 起止 | 实测（秒） | L-11 第 10 页的设定 |
|---|---|---|---|
| 指标延迟与等待决策（爬升开始 → 第一次扩容决策） | 第 120 秒 → 第 155 秒（信号 0.994） | 35 | 指标约 20 s + 决策 ≤ 15 s |
| 拉镜像（创建 → 启动） | 第 154.9 秒 → 第 176.0 秒（实例 8103） | 21.0 | 约 20 s |
| 启动、预热与健康检查（启动 → 就绪） | 第 176.0 秒 → 第 238.9 秒 | 63.0 | 约 60 s |
| 合计（爬升开始 → 新实例就绪） | 第 120 秒 → 第 238.9 秒 | 118.9 | 约 2 min |

B2 缺口中的错误：客户端超时 9275 个，lbd 返回 502 共 1404 个、503 共 8005 个（`runs/b2-cpu/steps.csv` 的 `timeout`、`codes`）；缺口那 111 秒里 `lbd-events.csv` 有 20 次 `down`。

两轮的扩容步长不同。CPU 信号分两步：第 155 秒 `ceil(2 × 0.994 ÷ 0.7) = 3` 创建一台，第 170 秒新实例按 0% 计入平均、信号降到 0.889，`ceil(3 × 0.889 ÷ 0.7) = 4` 再创建一台，第二台就绪在 254 秒。到达率信号一步到位：第 155 秒信号 124.6 请求/秒，`ceil(2 × 124.6 ÷ 80) = 4`，直接创建两台，就绪都在 239 秒左右，缺口因此比 CPU 信号短 14 秒。B3 的定时表在第 35 秒生效（`+20s` 落在下一个决策周期），两台实例第 119 秒就绪，比第 150 秒开始的峰值早 31 秒，所以全程没有缺口；但它的实例·分钟 40.8 只比常驻的 42.0 少一点，因为第 480 秒才把最少实例数降回 2，缩容又受 300 秒稳定窗口限制，峰值后的 150 秒仍然挂着 4 个实例。

## 4. 任务 C：故障注入

2026-11-25 连续测量。沿用 B0 的 C=80 请求/秒，固定 3 实例，恒定负载 160 请求/秒；实例默认 25% CPU、128M 内存、绑定 CPU 1，其他实验进程绑定 CPU 0。C1、C3 各 240 秒，C2 各 120 秒，每轮先重启 lbd 并等 3 台全部健康。参数和当时状态见各轮 `meta.txt`，源码基准见 `runs/c-preparation/source-commit.txt`，构建测试见 `runs/c-preparation/build-test.log`。

| 注入 | `runs/` 目录 | lbd 的参数 | 判定用时（秒） | 恢复用时（秒） | 注入到判定之间的错误 | 全程错误 | 其他 |
|---|---|---|---|---|---|---|---|
| C1 停止（kill） | `runs/c1-stop/` | 默认：1s / 500ms / fall=3 / rise=2 | 0.3 | 83.3 | 0 | 161 | `removed`；补建复用 8102，负载第 144.3 秒由 scaler 记录就绪 |
| C1 卡住（pause 一台 20 秒） | 同上 | 同上 | 2.8 | 22.3 | 114 | 同上 | 8103 被判 `down` |
| C2 暂停 2 秒（灵敏） | `runs/c2-sensitive/` | 500ms / 200ms / fall=1 / rise=2 | 0.5 | 2.8 | 158 | 388 | 3 台 down；缺口 3 秒，成功但 >200ms 的请求 69 个 |
| C2 暂停 2 秒（宽松） | `runs/c2-default/` | 默认 | 2.8 | 7.3 | 16 | 28 | 3 台先后 down；缺口 7 秒，成功但 >200ms 的请求 745 个 |
| C3 变慢（不摘除） | `runs/c3-slow/` | 默认 | —（未判定） | — | 0（注入后约 30 秒） | 0 | 全站 p99：37.22ms |
| C3 变慢（离群摘除） | `runs/c3-outlier/` | 默认健康检查 + `-outlier` | 1.7 | 32.7（首次摘除到期） | 0 | 0 | 8101 共 ejected 4 次；全站 p99：14.84ms |

预测（C1 之前写）：本组固定 3 个实例、160 请求/秒（2C）。默认每 1 秒检查、超时 500 ms、fall=3：仅靠健康检查，停止后预计 2～3 秒判 down，约 107～160 个请求失败；但 scaler 每秒检查 systemd，实际预计 0～1 秒先 removed，约 0～53 个请求失败，补建再需约 82～85 秒。卡住 20 秒时进程仍 active，预计健康检查在 2.5～3.5 秒判 down，约 133～187 个请求失败，注入后约 21～22 秒 up。C2 预计宽松参数不会因 2 秒暂停判 down；灵敏参数预计 0.2～0.7 秒判 down，约 2.5～3 秒恢复，并产生更多 503。预测原文及计数口径见 `runs/c-preparation/prediction.md`。

C1 中停止与卡住的判定用时分别为 0.3 秒、2.8 秒（`runs/c1-stop/summary.md`）。停止先由 scaler 的每秒 reconcile 读取 systemd 状态发现，再调用 lbd 管理接口移除，比健康检查的 `1s×3=3s` 快。卡住时 systemd 仍为 active，只能靠 `/readyz` 超时发现；第 3 次失败在注入后 2.8 秒完成，落在测前 2.5～3.5 秒范围内。恢复须连续成功两次，故暂停 20 秒后还要约 2.3 秒才重新接流量。补建的 8102 在第 60.4 秒创建、第 81.3 秒启动、第 144.3 秒记录就绪，创建到就绪 84.0 秒；lbd 的 up 比 scaler 记录就绪约早 1 秒，不能混用这两个时刻。

表中判定、恢复和“注入到判定之间的错误”沿用原始 `summary.md`；恢复用时均从注入算起。该错误列按整秒桶估计，C1 停止时因桶边界记成 0，并不代表没有失败：`timeline.csv` 的 `[59,60)` 秒有 13 个错误，暂停附近 `[159,163)` 秒有 148 个错误，共 161 个。暂停的汇总列也仅计到 114 个。它们是请求的计划发送秒，不是错误响应实际返回的秒；不改写原始数据来补齐这些差异。

C2 两轮各发送 19326 个请求（各轮 `steps.csv`）。宽松组 28 个错误（22 次超时、6 次 502），有错误的桶为 `[39,44)`，共 5 秒；灵敏组 388 个错误（19 次超时、1 次 502、368 次 503），有错误的桶为 `[39,42)`，共 3 秒（各轮 `timeline.csv`）。灵敏组更快停止向暂停实例分流，但全部摘除时没有可用后端，新增请求直接 503。宽松组接受更多等待中的请求，因此成功但超过 200ms 的请求更多、缺口更长；3 台是先后 down，并非同时无可用实例，所以没有 503。宽松组全程成功请求 p99=1410.05ms，灵敏组为 15.43ms，后者必须与更高错误数一起解释，不能仅凭成功请求 p99 宣称全面改善。

宽松组也判 down，与预测不一致。日志显示 resume 后仍发生健康检查超时，说明暂停后果没有在 SIGCONT 时立即消失；同一时段大量成功请求仍需 1～2 秒，支持积压请求在 CPU 配额下延迟消退的解释。检测速度不仅取决于 `间隔×阈值`，还受探测相位、超时及恢复后的负载影响。本组短抖动中宽松参数保住更多请求，灵敏参数缩短了延迟缺口；选择须结合错误率与延迟目标。以上是单次、单机测量，不能把恢复用时当成所有网络抖动场景的固定值。

**本组参数与复跑命令。** C1～C3 的恒定负载均为 `2C = 2 × 80 = 160` 请求/秒，替换指导书示例中的 100。C3 在 C1 第 55 秒（首次注入前）查询 `rate(cgroup_cpu_usage_seconds_total{job="instances"}[30s])`，选仍存活的 8101；`U=0.113844320` 核，`100 × U / 0.85 = 13.393449%`，取整为 `13%`，第 180 秒恢复到 `25%`。另外两台分别为 0.114155480、0.114212560 核。原始查询见 `runs/c-preparation/c1-cpu-baseline.json`，实际注入见各轮 `marks.csv`。

终端 C 用 `sudo taskset -c 0 bin/scaler -mode fixed -replicas 3 -cpus 1`。每轮在终端 B 停掉旧 lbd，再使用表中的参数启动，等三台后端都健康，再在终端 D 发起压测；注入命令从另一终端按负载开始后的时间执行。复跑前执行 `curl -fsS 127.0.0.1:8090/backends`，核对三台都已就绪且端口与表中一致。

| 场景 | 终端 B：lbd | 终端 D：压测 | 另一终端：注入 |
|---|---|---|---|
| C1 停止、卡住 | `taskset -c 0 bin/lbd` | `r="$OUT/c1-stop"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan 160@240s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` | 第 60 秒 `sudo systemctl kill --kill-whom=main -s KILL lab3-inst-8102`；第 160 秒 `sudo systemctl kill -s STOP lab3-inst-8103; sleep 20; sudo systemctl kill -s CONT lab3-inst-8103` |
| C2 宽松 | `taskset -c 0 bin/lbd` | `r="$OUT/c2-default"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan 160@120s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` | 第 40 秒 `sudo systemctl kill -s STOP lab3-inst-{8101,8102,8103}; sleep 2; sudo systemctl kill -s CONT lab3-inst-{8101,8102,8103}` |
| C2 灵敏 | `taskset -c 0 bin/lbd -check-interval 500ms -check-timeout 200ms -fall 1` | `r="$OUT/c2-sensitive"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan 160@120s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` | 第 40 秒 `sudo systemctl kill -s STOP lab3-inst-{8101,8102,8103}; sleep 2; sudo systemctl kill -s CONT lab3-inst-{8101,8102,8103}` |
| C3 不摘除 | `taskset -c 0 bin/lbd` | `r="$OUT/c3-slow"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan 160@240s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` | 第 60 秒 `sudo systemctl set-property --runtime lab3-inst-8101 CPUQuota=13%`；第 180 秒 `sudo systemctl set-property --runtime lab3-inst-8101 CPUQuota=25%` |
| C3 离群摘除 | `taskset -c 0 bin/lbd -outlier` | `r="$OUT/c3-outlier"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan 160@240s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` | 第 60 秒 `sudo systemctl set-property --runtime lab3-inst-8101 CPUQuota=13%`；第 180 秒 `sudo systemctl set-property --runtime lab3-inst-8101 CPUQuota=25%` |

C1 第 55 秒在注入终端执行下列查询，读取每台实例的用核数，再按上式确定 C3 的配额。手动执行 systemctl 不会自动写入 marks.csv；若要核对注入到摘除的用时，在操作当时记录 `date +%s%3N`，与 `lbd-events.csv` 的毫秒时间戳对齐。

```bash
curl -fsSG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=rate(cgroup_cpu_usage_seconds_total{job="instances"}[30s])'
```

预测（C3 之前写）：8101 从 25% 降至 13% 后，突发请求更容易耗尽周期预算，业务 p99 将上升；`/readyz` 不做业务计算和连接池等待，预计默认健康检查仍通过。开启默认离群摘除后，预计在几秒内因真实请求 p99 超过其他实例中位数 3 倍且大于 50 ms 而摘除 8101，持续 30 秒，再次加入后可能重复摘除；全站 p99 预计降低，但剩余两台接到更多流量。完整测前记录见 `runs/c-preparation/c3-prediction.md`。

C3 中变慢的是 8101。未摘除组第 90～175 秒的 30 秒滚动指标（每 5 秒一个采样点）显示：其 CPU 用量中位数为 0.114915 核，低于 0.13 核配额，但节流比例中位数达 0.3660；8102、8103 的用量约为 0.114564、0.114659 核，配额均 0.25 核，节流比例中位数均为 0。该窗口内 8101 的滚动 p99 最大 94.05ms，另两台仅为 18.23、18.33ms。来源为 `runs/c3-slow/prometheus-range.json`，汇总方法见 `runs/c-preparation/summarize.py`，不是把分位数平均成全站 p99。

`/readyz` 只判断预热和排空标志，不执行读接口的 `-work 1000000` 计算，也不等待业务连接池。降额使突发业务请求耗尽周期预算并等待下个周期，平均用量低于配额仍可能有尾延迟；但健康检查在 500ms 超时内仍能完成。`lbd-events.csv` 在该轮负载期间没有 down，说明“就绪检查通过”不足以保证业务延迟正常。

开启离群摘除后，8101 在注入后 1.7 秒首次 ejected，事件记录的 p99 为 52.2ms；该轮共摘除 4 次，所有实例仍无 down。默认规则每秒检查最近 10 秒真实请求，至少 50 个样本；p99 大于 50ms 且超过其他实例中位数的 3 倍，或错误率超过 20%，会摘除约 30 秒。两轮各发送 38626 个请求，均无错误，全站成功请求 p99 从 37.22ms 降至 14.84ms（各轮 `steps.csv`）。这次改进来自减少向慢实例分流；8101 的 30 秒滚动 p99 最大仍达到 153.00ms，摘除并未修好它。

`summary.md` 的恢复用时 32.7 秒是第一次摘除到期，不是故障已消除：配额直到负载第 180.1 秒才恢复，最后一次 restored 在第 195.8 秒（`runs/c3-outlier/marks.csv`、`lbd-events.csv`）。恢复接流量后反复被摘除，与测前预测一致。摘除期间，另外两台第 90～175 秒 CPU 用量中位数上升到 0.162465、0.163710 核，节流比例中位数都变为 0.0240，说明代价是剩余实例承担更多负载（`runs/c-preparation/comparison.md`）。默认同时摘除比例为 0.34，3 台最多摘除 1 台，剩余 2 台按 B0 容量线恰能承担 160 请求/秒；若同时摘除过多实例，或出现共同故障、样本波动造成误判，就可能把流量集中到不足的容量上，引发进一步过载。结论限于本组单机、轮询、该负载与该配额条件。

五轮完整对照见 `runs/c-preparation/comparison.md`；压测机 CPU 均为 3%，发送滞后 p99 均为 1.07ms。执行说明、C1 的 systemctl 辅助进程报错及对应单行修复见 `runs/c-preparation/summary.md`。实验结束已恢复 25% 配额，停止本轮 lbd、scaler 及其全部实例，保留程序与数据，并恢复原监控目标，见 `runs/c-preparation/cleanup.txt`。

## 5. 任务 D：发布与自愈

### 5.1 D1 滚动发布

**测前预测。** 两轮均按 C 阶段的条件固定 3 个实例，负载取本组的 2C，即 160 请求/秒。计划在负载第 30 秒触发发布，直接替换 v1 → v2 的负载持续 180 秒，排空加就绪 v2 → v3 的负载持续 420 秒。

- **排空加就绪。** C1 中补建实例从创建到就绪用时 84.0 秒，已包含拉镜像、60 秒预热和健康检查（`runs/c1-stop/summary.md`）。旧实例收到 SIGTERM 后默认再等 2 秒。按并行度 1 估算，发布时间约为 `3 × (84 + 2) = 258 秒`，在途请求排空和控制器轮询还可能略微延长。每轮都是新实例先就绪、旧实例再退出，预计发布引起的错误接近 0，代价是交接时需要同时容纳 4 个实例。
- **直接替换。** scaler 复用旧端口，跳过拉镜像，每台启动后只等 5 秒。预计发布命令对应的后台流程约 15 秒走完，第 3 台真正就绪则要等到触发后约 72～75 秒。`assumed-up` 表示仍在分流，不能作就绪时刻。预计主要错误出现在第 3 台旧实例被杀（触发后约 10 秒）到第 1 台新实例通过健康检查（约 62 秒）之间，仅这段就约有 `(62 − 10) × 160 = 8320` 个请求失败。加上前两次切换发往预热实例的请求，以及仅有 1 台恢复时的过载，预计全程约 8500～9000 个错误。依据为 `cmd/scaler/main.go` 的 `rollout`、`cmd/enrolld/main.go` 的预热和退出逻辑，以及 B0 的单实例吞吐（`runs/b0-ext/steps.csv`）。

| 做法 | `runs/` 目录 | 发布总时长（秒） | 错误数 | 出错的时段 | 说明 |
|---|---|---|---|---|---|
| 直接替换（naive，v1 → v2） | `runs/d1-naive/` | 15.2；scaler 确认三台全部就绪用时 72.7 | 8,857 / 29,050 | [30,33)、[35,38)、[39,92)、[93,97) 秒 | 三台旧实例在第 30.5、35.5、40.6 秒被杀。[40,91) 秒内发出的 8,132 个请求全部失败。 |
| 排空加就绪（graceful，v2 → v3） | `runs/d1-graceful/` | 257.6 | 0 / 67,316 | 无 | 三台 v3 分别在第 114.2、200.1、286.2 秒就绪，对应旧实例在第 116.6、202.2、288.5 秒退出。 |

**本组参数与复跑命令。** D1 沿用 C 的三实例配置和 `2C=160` 请求/秒。终端 B 停止 C3 的离群摘除配置，用 `taskset -c 0 bin/lbd` 启动默认 lbd；等 `sudo taskset -c 0 bin/scaler -mode fixed -replicas 3 -cpus 1` 启动的三台 v1 都就绪后，按表先跑直接替换，再等三台 v2 都就绪后跑排空发布（不重启 scaler）。压测参数见 `runs/d1-naive/meta.txt`、`runs/d1-graceful/meta.txt`。

| 做法 | 终端 D：压测 | 另一终端：负载第 30 秒触发 |
|---|---|---|
| 直接替换 | `r="$OUT/d1-naive"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan 160@180s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` | `curl -fsS -X POST 'http://127.0.0.1:8091/rollout?version=v2&mode=naive'` |
| 排空加就绪 | `r="$OUT/d1-graceful"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan 160@420s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` | `curl -fsS -X POST 'http://127.0.0.1:8091/rollout?version=v3&mode=graceful'` |

发布时间取各轮 `rollout-journal.txt` 中 scaler 开始发布到记录完成的时间差。表中出错时段按 `timeline.csv` 的计划发送秒统计，区间含左端、不含右端。另按指南统计缺口：当秒有错误，或成功请求的 p99 超过 200 ms，即计为一秒缺口。

直接替换的 8,857 个错误落在预测的 8,500～9,000 范围内。`runs/d1-naive/steps.csv` 中有 8,657 个 HTTP 503、130 个 HTTP 502 和 70 个客户端超时。8,657 个 503 中，8,200 个由 lbd 在无可用后端时直接返回，457 个来自已分流的后端（`lbd-metrics-end.txt`）。第 92.1 秒 lbd 将第一台 v2 判为 up，随后它在第 96.6 秒再次 down；到第 102.2 秒三台才全部 up，scaler 在第 103.1 秒记录最后一台 ready（`lbd-events.csv`、`instances.csv`）。错误和高延迟合计形成 [30,33)、[35,99) 两段缺口，共 67 秒（`summary.md`）。

排空加就绪的实测时长与预测的 258 秒相差约 0.4 秒。三次交接都是新实例先通过检查，lbd 再停止向旧实例分流，旧实例最后收到 SIGTERM 并退出。交接时峰值为 4 台，420 秒内无缺口，成功请求 p99 为 15.10 ms。来源为 `runs/d1-graceful/` 下的 `instances.csv`、`lbd-events.csv`、`summary.md` 和 `steps.csv`。两轮连续使用同一 lbd，单轮错误数取客户端的 `steps.csv`。

### 5.2 D2 自愈

**测前预测。** 本轮采用指南 D2 明列的 `100@480s`。三台健康且轮询均分时，每台每秒收到约 33.3 个读请求。每个请求保留 16 KiB，故每台的泄漏速度约为 `100 ÷ 3 × 16 ÷ 1024 = 0.521 MiB/s`。`enrolld` 会写入每一页，并一直保留切片引用，GC 只能回收其他临时对象。以 A3 空载 RSS 8.48 MiB 为参考，按 8.48～16 MiB 估计非泄漏内存，首次 OOM 的量级约为 `(64 − 16) ÷ 0.521` 至 `(64 − 8.48) ÷ 0.521`，即持续接流量约 92～107 秒。实际限额按 cgroup 内存计费，GC 周期、瞬时堆占用和流量重新分配都会改变触顶时刻。基线见 `runs/a-preparation/a3-calibration.md`，泄漏实现见 `cmd/enrolld/main.go` 的 `leak`。

若只有一台重启，剩余两台平均各承担 50 请求/秒，低于 B0 的单实例容量线 80 请求/秒。预计错误主要集中在 lbd 摘除故障实例前。三台相近时间开始服务、均分请求且内存上限相同，预计首次 OOM 会聚集；若重启和 10 秒预热窗口重叠，可能短时间没有就绪实例。后续间隔还包含 systemd 默认实验配置的 2 秒重启等待及恢复接流量所需的时间。

| 项 | 数值与出处 |
|---|---|
| 实测配置 | `-mode fixed -replicas 3 -restart on-failure -memory 64M -args "-warmup 10s -work 1000000 -leak-kb 16"`，100 请求/秒 × 480 秒。配置与负载命令见 `runs/d2-heal/meta.txt`。 |
| 每个实例的泄漏速度、预计多久 OOM 一次 | 均分时约 0.521 MiB/s，首次约在开始接流量后 92～107 秒，推导见上。 |
| 实测重启次数 | 8101、8102、8103 各 4 次，合计 12 次。`runs/d2-heal/systemd-restarts.txt` 的 `NRestarts` 与 `summary.md` 的“实例”表逐台一致。 |
| 全程成功率、错误数 | 43,851 / 48,213 = **90.95%**。共 4,362 个错误，其中 HTTP 502 有 1,070 个，HTTP 503 有 3,292 个。成功请求均在 200 ms 内完成（`steps.csv`、`summary.md`）。 |

**复跑命令。** D2 使用指南指定的 `100@480s`，不套用 D1 的 `2C=160`。停掉 D1 的 scaler，保留默认 lbd 和终端 A 已启动的 Prometheus。等三台就绪后再在终端 D 开始压测。

```bash
# 终端 C
sudo taskset -c 0 bin/scaler -mode fixed -replicas 3 -cpus 1 \
  -restart on-failure -memory 64M -args '-warmup 10s -work 1000000 -leak-kb 16'
# 终端 D（等三台就绪）
r="$OUT/d2-heal"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan 100@480s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
```

下表将 `runs/d2-heal/instances.csv` 的 `restarted` 事件与同目录 `timeline.csv`、`summary.md` 的缺口对齐。时间均为负载开始后的秒数，重启时刻取一位小数。

| 重启轮次 | 8101 | 8102 | 8103 | 客户端缺口（秒） | 缺口内错误数 |
|---|---:|---:|---:|---|---:|
| 1 | 109.3 | 109.3 | 109.3 | [106,120) | 1,311 |
| 2 | 228.3 | 227.3 | 226.3 | [223,237) | 1,222 |
| 3 | 346.3 | 345.3 | 342.3 | [339,353) | 1,056 |
| 4 | 463.3 | 463.3 | 456.3 | [452,455)、[460,467) | 64 + 709 |

四轮重启对应五段缺口，共 **52 秒**。前三轮三台相继退出，恢复接流量前各形成一段连续缺口。第四轮 8103 先退出，期间另外两台一度仍能承接流量，直到它们也退出才出现第二段缺口。全程有 3,085 个 503 由 lbd 因无可用后端直接返回（`lbd-events.csv`、`lbd-metrics-end.txt`）。自动重启能恢复进程，但泄漏仍在，三台实例的恢复窗口重叠时仍会中断服务。

首次 OOM 发生在负载第 107 秒左右，接近预测上界。第 105 秒，8101、8102、8103 的 cgroup 内存采样分别已达 61.76、62.91、62.11 MiB；到第 115 秒，三台均低于 3 MiB（`runs/d2-heal/first-oom-memory.json`）。systemd 在 16:30:50.036～16:30:50.140 记录三台均被 OOM killer 杀死，约 2 秒后安排重启。相同的内存上限和近似均分的读流量使三台几乎同时耗尽内存，接下来的 10 秒预热也相互重叠。OOM 原因以 `systemd-oom.log` 的退出记录为据，`instances.csv` 中的 `restarted` 是 scaler 在下一次轮询时发现重启的时刻。

本轮用独立的 Prometheus（`127.0.0.1:9092`）按实验配置每 5 秒抓取一次实例指标。压测结束后执行以下告警表达式，返回 **12**，逐实例查询各返回 **4**，与 systemd 计数一致。表达式先统计每条实例时间序列在最近 10 分钟内观测到的启动时间变化次数，再求和；总数大于零即触发。查询及原始响应见 `runs/d2-heal/prometheus-restarts.json`。

```promql
sum(changes(process_start_time_seconds{job="instances",group="lab3"}[10m])) > 0
```

复跑结束后，在本次监控的 9090 端口查询同一表达式，并与三个单元的重启计数对照：

```bash
curl -fsSG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=sum(changes(process_start_time_seconds{job="instances",group="lab3"}[10m])) > 0'
systemctl show lab3-inst-{8101,8102,8103} -p Id -p NRestarts
```

## 6. 分析问题

任务 E 使用 A～D 已采集的数据做分析，不另起服务或压测。

每题先列出所用数据（引用上面的表或 `runs/` 中的文件），再写结论，并说明结论的成立条件。每题 300～600 字。

**问题 1：配额。** A1 实测的每线程每周期被停时间与 L-09 第 12 页的算术相差多少，差异来自何处？A2 中平均用量低于配额时，p99 为什么变大？两种改法各改变了什么，各有什么代价？A3 中 RSS 的推算与实测是否一致？Go 的垃圾回收对“基线 + 在途数 × 每请求内存”这个估计有什么影响？`MemoryMax` 为什么要和 `MemorySwapMax=0` 一起设？按最坏情况定 limit 与限制并发，各适合什么条件？

据第 2.1～2.3 节实测表，单线程每周期被停 50.5 ms，比算术值多 0.5 ms；双线程各停 74.4 ms，比算术值少 0.6 ms。算术假定线程从周期起点跑满。实测取 100 个周期的平均，线程调度和采样边界都可能造成小幅偏差。

A2 在 94 请求/秒下平均只用 0.38～0.41 核，突发时两个线程仍可提前用完每周期 50 ms 的预算，后续请求须等下一周期。配额从一核降至半核，全程 p99 从 13.50 升至 43.78 ms。提高到 0.6 核后，p99 降至 19.36 ms，代价是高峰时要给实例更多 CPU。保持半核、改用一个 P，节流周期占比下降，但计算并行度也下降，更多请求可能在进程内排队，p99 反升至 51.40 ms。

A3 在 10 请求/秒时，按空载 8.48 MiB 和采样峰值 7 个在途报表估算，RSS 约为 64.48 MiB（每个报表 8 MiB），实测峰值为 137.31 MiB。临时对象要等 GC 回收，空闲堆页也未必立即归还。MemoryMax 限制驻留内存等 cgroup 用量；MemorySwapMax=0 禁止匿名页换出，避免以换页延迟推迟 OOM。本机原本无 swap。峰值可估且内存充足时可为峰值留余量，320 MiB 扛住了 20 请求/秒，30 时仍 OOM。预算固定且允许拒绝请求时，限并发 11 可保住进程，这两档分别有 17.42%、37.40% 的请求收到 503。

**问题 2：控制环。** 各段延迟的实测值是多少，哪一段最长，能压缩多少？三种方案的缺口与实例·分钟各是多少？两种信号的差别在哪里，为什么？B2 的缺口中除了超时，还有 lbd 返回的 503：过载为什么会让健康检查也失败，这使缺口变得更严重还是更轻？你们会为“开放日”选哪个方案，结论在什么条件下成立？（可选：思考题 3 第四幕中你们的判断，与这里测到的现象是否一致？）

第 3.2 节按“缺口秒数／实例·分钟”比较同一负载曲线。常驻 4 台为 0／42.0，反应式 CPU 为 111／36.6、QPS 为 97／36.8，定时加反应式为 0／40.8。第 3.3 节记录了 CPU 组自第 120 秒爬升起，到首次扩容决策约 35 秒（含指标窗口和等待决策），拉镜像 21 秒，启动到就绪 63 秒，首台新增实例共等 118.9 秒。最长段含固定预热 60 秒；若能提前完成等量预热，关键路径理论上可少约 60 秒，仍需通过就绪检查。这一缩短量是估算。

CPU 利用率在配额附近趋于饱和，难以反映排队需求。第 155 秒信号为 0.994，按目标 0.7 从两台算出三台，第 170 秒才追加第四台。QPS 衡量平均每台已转发完成的请求速率。该组在第 155 秒测得每台 124.6 请求/秒，按 2×124.6÷80 向上取整，一次由两台扩到四台，缺口短了 14 秒。过载还会让共享 CPU 的就绪探针超时。lbd 摘除后，剩余实例承担更多流量；全部摘除时直接返回 503。CPU 组仅 503 就有 8,005 个，使缺口更重（`runs/b2-cpu/steps.csv`）。

开放日若能预报峰时、预留四个空位，且峰值约为本组的 320 请求/秒，我会选定时加反应式。新增两台第 119 秒已就绪，比峰值早约 31 秒，零缺口且比常驻少用 1.2 实例·分钟。若峰时难以预判而业务要求零缺口，本次数据支持保留常驻容量。

**问题 3：健康检查。** 停止、卡住、暂停、变慢四次注入中，各是谁、用多久发现的，健康检查看到了什么？检出快与误判少之间怎样取舍？离群摘除解决了什么问题，又带来什么风险？为什么要限制同时摘除的比例？

第 4 节的注入对照表记录了检出时刻，错误数与成功请求 p99 见 `runs/c-preparation/comparison.md`。停止 8102 后，scaler 轮询 systemd，在 0.3 秒内发现进程退出并通知 lbd 移除。卡住 8103 时进程仍为 active，lbd 连续三次探测 `/readyz` 超时，2.8 秒才判 down；暂停持续 20 秒，直到注入后 22.3 秒才恢复分流。

三台同时暂停 2 秒时，灵敏探针一次失败即摘除，0.5 秒首次判 down；宽松组容忍两次失败，首次判 down 用了 2.8 秒，此时暂停已解除，探针仍有超时，与恢复后积压请求继续争用 CPU 相符。灵敏组将缺口从 7 秒缩至 3 秒，却因三台同时被摘除，使错误从 28 个增至 388 个。短抖动频繁、业务能等时，连续多次失败再摘除更合适；若有备用容量且等待代价高，快速摘除更有价值。

将 8101 配额降至 13% 后，轻量就绪检查仍通过，业务请求却受节流。按真实请求比较后端 p99，lbd 在 1.7 秒后首次摘除慢实例，全站 p99 从 37.22 降至 14.84 ms。降额未解除时它共被摘除四次。负载波动也可能使健康实例显得异常。本组 160 请求/秒恰需两台各承担 80，因此三台最多同时摘一台；再摘就会把过载传给剩余实例。

**问题 4：发布与自愈。** 直接替换时，失败的请求来自哪几步？排空加就绪消除了哪几类失败，代价是什么？D2 中三个实例的重启时刻有什么关系，为什么？这对“有冗余，一台重启不影响服务”的假设意味着什么？自愈解决了什么、掩盖了什么？应当在哪一层、用什么指标告警？

第 5.1 节的发布对照及第 5.2 节的重启与缺口表记录了两种结果。同为 160 请求/秒，直接替换有 8,857 个错误；排空加就绪时 67,316 个请求全部成功。直接替换先强杀旧进程，在途连接可能中断，原端口重启期间仍有转发，预热中的新实例也会返回 503。三台陆续被摘除后，lbd 单因无后端就返回 8,200 个 503，另有 457 个 503 来自后端。客户端另有 130 个 502 和 70 次超时，这两类无法逐请求归因。排空方案等新实例就绪才切流，让旧实例处理完在途请求再退出，代价是峰值占四个实例，发布流程从 15.2 秒增至 257.6 秒；直接替换也要到触发后 72.7 秒才确认全部就绪。

D2 中三台均分读请求，每次泄漏 16 KiB，内存上限同为 64 MiB，因而几乎同时触顶。首次重启均记录在第 109.3 秒。单台退出时其余两台足以承担 100 请求/秒，但重启与预热重叠时冗余失效。480 秒内每台重启四次，留下 52 秒缺口。systemd 能恢复进程并释放这次占用的内存，泄漏仍会随流量重新积累。实例层应关注近十分钟的启动时间变化次数，用 OOM 日志和 cgroup 内存曲线定位原因；第 5.2 节的告警实测返回 12。服务层应同时告警客户端错误率和延迟。本轮成功请求均在 200 ms 内，成功率却只有 90.95%，仅盯成功请求的 p99 会漏报中断。

## 7. 选做记录

| 选做 | 完成情况与证据 |
|---|---|
| O1 GOMEMLIMIT | 已完成本轮对照与分析：测量前预测 `runs/o1-preparation/prediction.md`；证据及交接 `runs/o1-preparation/summary.md`；总表 `runs/o1-preparation/comparison.csv`。默认 GC 的 10/20/30 请求/秒基线在 `runs/a3-default-*`，GOMEMLIMIT=160MiB 的对应组及 60 请求/秒边界在 `runs/o1-limit160-*`。200MiB cgroup 下，20 请求/秒由默认组 OOM 改善为 795/795 成功，30 与 60 请求/秒仍 OOM，验证软上限无法约束过大的活跃集。使用已验证限额生效的用户级 systemd；内核日志权限限制见汇总。按指导书用 170 MiB 补测，20 请求/秒同样从 OOM 改善至 795/795 成功，30 请求/秒仍 OOM；GC 成本及原始数据见 `runs/o1-guide-preparation/summary.md`。 |
| O2 两层伸缩 | 同一负载下模拟节点有空位与等 240 秒再加节点。爬升到首台新增实例就绪从 119.2 秒延至 359.4 秒，缺口从 100 秒增至 336 秒。见 `runs/o2-preparation/summary.md`。 |
| O3 扩错层 | 同一块 ext4 云盘上，对每笔写入都执行 `fsync`，比较固定 1 台、固定 4 台与反应式伸缩。无 OOM 的补测中，峰值成功吞吐分别为 680.5、2,197.2、1,590.3 TPS；各实例写不同文件，增加并行提交有收益，但未测到共享磁盘的最终上限。见 `runs/o3-preparation/summary.md`。 |
| O4 Kubernetes 的 HPA | 在单节点 kind 用 CPU HPA 重跑 B2。HPA 先后请求 3 和 4 个副本，但第 4 个因节点 CPU 不足一直 Pending；客户端缺口为 227 秒。配置、事件及与 B2 的对照见 `runs/o4-preparation/summary.md`。 |
| O5 换负载均衡器 | 已对比 HAProxy 与 lbd 的主动探针并重做 C1、C3。两者都能在数秒内发现停止和卡住，都未主动摘除仍就绪的降配实例；lbd 的被动探针能摘除该离群实例，但本轮全程 p99 未降低。见 `runs/o5-preparation/summary.md`。 |
| O6 两台主机 | 已在 `se-devops`、`se-devops2` 上完成两轮同机、两轮同 VPC 跨机对照。后端留在第一台，跨机组将 loadgen 和 lbd 移到第二台。跨机 p50 高 0.59–0.77 ms，与内网 RTT 同量级；每轮 3,190 个请求均成功，未观察到吞吐下降。预测、原始数据索引和局限见 `runs/o6-preparation/summary.md`。 |

### O1：默认 GC 与软内存上限

每个速率单独起一个新实例，不让上一档的堆或 OOM 状态进入下一档。先停止 A3；以下三条启动命令每次只选一条（需已委派内存和 CPU 控制器的用户级 systemd）。每次压测后执行 `systemctl --user stop lab3-o1`；`--collect` 使退出的单元可重新创建。

```bash
# 默认 GC（不设置 GOMEMLIMIT）
systemd-run --user --collect --unit=lab3-o1 -p CPUQuota=100% -p MemoryMax=200M -p MemorySwapMax=0 --setenv=GOGC=100 \
  /usr/bin/taskset -c 1 "$PWD/bin/enrolld" -addr 127.0.0.1:8081 -data "$PWD/data/o1"

# 160MiB
systemd-run --user --collect --unit=lab3-o1 -p CPUQuota=100% -p MemoryMax=200M -p MemorySwapMax=0 --setenv=GOGC=100 --setenv=GOMEMLIMIT=160MiB \
  /usr/bin/taskset -c 1 "$PWD/bin/enrolld" -addr 127.0.0.1:8081 -data "$PWD/data/o1"

# 170MiB
systemd-run --user --collect --unit=lab3-o1 -p CPUQuota=100% -p MemoryMax=200M -p MemorySwapMax=0 --setenv=GOGC=100 --setenv=GOMEMLIMIT=170MiB \
  /usr/bin/taskset -c 1 "$PWD/bin/enrolld" -addr 127.0.0.1:8081 -data "$PWD/data/o1"
```

终端 D 在所选组执行相应的一行，每行之前按上文重启并确认就绪。170 MiB 是指导书指定的值，160 MiB 是本组先前的对照，不是由 200 MiB 换算得出。

```bash
r="$OUT/o1-default-10"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -plan 0@10s,10@40s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/o1-default-20"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -plan 0@10s,20@40s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/o1-default-30"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -plan 0@10s,30@40s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"

r="$OUT/o1-limit160-10"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -plan 0@10s,10@40s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/o1-limit160-20"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -plan 0@10s,20@40s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/o1-limit160-30"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -plan 0@10s,30@40s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/o1-limit160-60"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -plan 0@10s,60@40s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"

r="$OUT/o1-limit170-10"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -plan 0@10s,10@40s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/o1-limit170-20"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -plan 0@10s,20@40s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/o1-limit170-30"; mkdir "$r" && taskset -c 0 bin/loadgen -url 'http://127.0.0.1:8081/api/report?mb=8&ms=500' -plan 0@10s,30@40s -slo 1s -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
```

### O2：节点有空位／无空位

沿用 B 的监控、默认 lbd、CPU 信号 `$CPU` 和五段负载。以下选做 O2、O3 统一使用指导书的默认端口；每轮先停止旧 scaler，启动所列配置，等初始实例就绪再压测。

```bash
# 终端 C：4 个空位
sudo taskset -c 0 bin/scaler -mode reactive -min 2 -max 4 -cpus 1 -signal "$CPU" -target 0.7 -node-slots 4 -node-delay 240s
# 终端 D
r="$OUT/o2-room"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan '32@120s,32~320@30s,320@300s,320~32@60s,32@120s' -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"

# 终端 C：2 个空位
sudo taskset -c 0 bin/scaler -mode reactive -min 2 -max 4 -cpus 1 -signal "$CPU" -target 0.7 -node-slots 2 -node-delay 240s
# 终端 D
r="$OUT/o2-no-room"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/courses/1 -plan '32@120s,32~320@30s,320@300s,320~32@60s,32@120s' -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
```

### O3：同盘写入，固定 1 台／4 台／反应式

每一行是一轮；C 和 D 分别执行对应列。`$QPS` 取第 3.2 节的定义。原测在 128 MiB 下遇到 OOM，因此另用 448 MiB、最多 1,200 个在途请求复测；400 是写接口的伸缩目标，不沿用读接口的 80。业务数据须留在同一块磁盘。

| 轮次 | 终端 C | 终端 D |
|---|---|---|
| 原测 · one | `sudo taskset -c 0 bin/scaler -mode fixed -replicas 1 -cpus 1 -quota 80 -memory 128M -pull 2s -args '-warmup 3s -sync each'` | `r="$OUT/o3-one"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/enroll -body '{"student":"s{{seq}}","course":"c1"}' -plan '250@40s,250~2200@20s,2200@120s,250@30s' -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` |
| 原测 · four | `sudo taskset -c 0 bin/scaler -mode fixed -replicas 4 -cpus 1 -quota 80 -memory 128M -pull 2s -args '-warmup 3s -sync each'` | `r="$OUT/o3-four"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/enroll -body '{"student":"s{{seq}}","course":"c1"}' -plan '250@40s,250~2200@20s,2200@120s,250@30s' -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` |
| 原测 · reactive | `sudo taskset -c 0 bin/scaler -mode reactive -min 1 -max 4 -signal "$QPS" -target 400 -cpus 1 -quota 80 -memory 128M -pull 2s -args '-warmup 3s -sync each'` | `r="$OUT/o3-reactive"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/enroll -body '{"student":"s{{seq}}","course":"c1"}' -plan '250@40s,250~2200@20s,2200@120s,250@30s' -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` |
| 补测 · one | `sudo taskset -c 0 bin/scaler -mode fixed -replicas 1 -cpus 1 -quota 80 -memory 448M -pull 2s -args '-warmup 3s -sync each'` | `r="$OUT/o3-one-bounded"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/enroll -body '{"student":"s{{seq}}","course":"c1"}' -plan '250@20s,250~2200@15s,2200@60s,250@10s' -max-inflight 1200 -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` |
| 补测 · four | `sudo taskset -c 0 bin/scaler -mode fixed -replicas 4 -cpus 1 -quota 80 -memory 448M -pull 2s -args '-warmup 3s -sync each'` | `r="$OUT/o3-four-bounded"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/enroll -body '{"student":"s{{seq}}","course":"c1"}' -plan '250@20s,250~2200@15s,2200@60s,250@10s' -max-inflight 1200 -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` |
| 补测 · reactive | `sudo taskset -c 0 bin/scaler -mode reactive -min 1 -max 4 -signal "$QPS" -target 400 -cpus 1 -quota 80 -memory 448M -pull 2s -args '-warmup 3s -sync each'` | `r="$OUT/o3-reactive-bounded"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:8080/api/enroll -body '{"student":"s{{seq}}","course":"c1"}' -plan '250@20s,250~2200@15s,2200@60s,250@10s' -max-inflight 1200 -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"` |

### O4：用 HPA 重跑 B2

在专用的单节点 kind 实验集群上运行；以下命令假定 Docker、kind、kubectl 在 PATH 中。HPA 清单将 CPU request 设为 250m、目标设为 70%，即平均 **175m/Pod**，副本范围 2～4。集群仅供本实验使用。

```bash
kind create cluster --name lab3-o4 --image kindest/node:v1.34.0
kubectl config use-context kind-lab3-o4
docker build -t lab3-enrolld:o4 -f deploy/o4.Dockerfile .
kind load docker-image lab3-enrolld:o4 --name lab3-o4
kubectl apply -f runs/o4-hpa/metrics-config.yml
kubectl -n kube-system rollout status deployment/metrics-server
kubectl create namespace lab3-o4
kubectl -n lab3-o4 apply -f deploy/o4-kubernetes.yml
kubectl -n lab3-o4 rollout status deployment/enrolld
kubectl -n lab3-o4 get hpa enrolld   # 等 CPU 利用率不再是 <unknown>
ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' lab3-o4-control-plane)
r="$OUT/o4-hpa"; mkdir "$r" && taskset -c 0 bin/loadgen -url "http://$ip:30080/api/courses/1" -plan '32@120s,32~320@30s,320@300s,320~32@60s,32@120s' -no-keepalive -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
kubectl -n lab3-o4 describe hpa enrolld
kubectl -n lab3-o4 get pods,events
kind delete cluster --name lab3-o4
```

### O5：lbd 与 HAProxy

每轮在 18401～18403 启动三个实例。下面三行分别启动，不使用 scaler；每轮结束后停止三个单元和前台代理，下一轮从 25% 配额重新开始。

```bash
systemd-run --user --collect --unit=o5-18401 -p CPUQuota=25% -p MemoryMax=128M /usr/bin/taskset -c 1 "$PWD/bin/enrolld" -addr 127.0.0.1:18401 -data "$PWD/data/o5/18401" -work 1000000 -drain-delay 0s
systemd-run --user --collect --unit=o5-18402 -p CPUQuota=25% -p MemoryMax=128M /usr/bin/taskset -c 1 "$PWD/bin/enrolld" -addr 127.0.0.1:18402 -data "$PWD/data/o5/18402" -work 1000000 -drain-delay 0s
systemd-run --user --collect --unit=o5-18403 -p CPUQuota=25% -p MemoryMax=128M /usr/bin/taskset -c 1 "$PWD/bin/enrolld" -addr 127.0.0.1:18403 -data "$PWD/data/o5/18403" -work 1000000 -drain-delay 0s
```

每轮在终端 B 选对应代理，等三个后端健康。两种主动探针均为 1s 间隔、500ms 超时、fall=3、rise=2。

```bash
taskset -c 0 bin/lbd -addr 127.0.0.1:18480 -admin 127.0.0.1:18490 -backends 127.0.0.1:18401,127.0.0.1:18402,127.0.0.1:18403
taskset -c 0 haproxy -db -f runs/o5-haproxy-c1/haproxy.cfg
taskset -c 0 bin/lbd -addr 127.0.0.1:18480 -admin 127.0.0.1:18490 -backends 127.0.0.1:18401,127.0.0.1:18402,127.0.0.1:18403 -outlier
```

终端 D 每轮执行一行。负载是 C 的 **2 × 80 = 160 请求/秒**，窗口缩短至 90 秒。

```bash
r="$OUT/o5-lbd-c1"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:18480/api/courses/1 -plan 160@90s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/o5-haproxy-c1"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:18480/api/courses/1 -plan 160@90s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/o5-lbd-c3"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:18480/api/courses/1 -plan 160@90s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/o5-haproxy-c3"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:18480/api/courses/1 -plan 160@90s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
r="$OUT/o5-outlier-c3"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:18480/api/courses/1 -plan 160@90s -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
```

注入终端按本轮负载的相对时刻执行：

```bash
# C1：第 15 秒杀掉第一台；第 27 秒重新执行上面的 18401 启动命令
systemctl --user kill --kill-whom=main -s KILL o5-18401
# C1：第 41 秒暂停第二台 20 秒
systemctl --user kill -s STOP o5-18402; sleep 20; systemctl --user kill -s CONT o5-18402
# C3：第 15 秒降额；第 65 秒恢复
systemctl --user set-property --runtime o5-18401 CPUQuota=13%
systemctl --user set-property --runtime o5-18401 CPUQuota=25%
# 每轮结束
systemctl --user stop o5-{18401,18402,18403}
```

### O6：同机与同 VPC 跨机

原测后端使用带 `-allow-peers` 的 O6 实验版，不是任务 0 编出的标准版。第一台从原实验目录取该二进制（目录名见 `runs/o6-preparation/remote-run-directory.txt`，校验值见同目录的 `binary-sha256.txt`），两台均使用任务 0 编译的 lbd 和 loadgen。地址只适用于本组原私网；换主机时先核对内网地址和访问控制，不绑定公网。先停止占用 8080 的 lbd。

```bash
# se-devops：后端只启动一次，贯穿四轮
O6_BIN="$HOME/lab3-o6-20261201-210200/bin/enrolld"
sha256sum "$O6_BIN"
systemd-run --user --collect --unit=o6-enrolld -p CPUQuota=25% -p MemoryMax=128M /usr/bin/taskset -c 1 "$O6_BIN" -addr 192.168.0.134:8080 -allow-peers 192.168.0.134,192.168.0.142 -data "$PWD/data/o6" -work 1000000
# 每轮在本轮客户端所在主机重启 lbd，保持前台运行
taskset -c 0 bin/lbd -addr 127.0.0.1:18080 -admin 127.0.0.1:18090 -backends 192.168.0.134:8080
```

两台客户端终端各按第 1 节创建自己的 `$OUT`。等本机代理的读接口成功后，按同机、跨机、跨机、同机的顺序各执行一行；后端不动。

```bash
# se-devops
r="$OUT/o6-local-1"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:18080/api/courses/1 -plan 32@15s,80@15s,100@15s -arrival poisson -seed 1 -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
# se-devops2
r="$OUT/o6-remote-1"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:18080/api/courses/1 -plan 32@15s,80@15s,100@15s -arrival poisson -seed 1 -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
# se-devops2
r="$OUT/o6-remote-2"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:18080/api/courses/1 -plan 32@15s,80@15s,100@15s -arrival poisson -seed 1 -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
# se-devops
r="$OUT/o6-local-2"; mkdir "$r" && taskset -c 0 bin/loadgen -url http://127.0.0.1:18080/api/courses/1 -plan 32@15s,80@15s,100@15s -arrival poisson -seed 1 -slo 200ms -stop-below 0 -out "$r/steps.csv" -timeline "$r/timeline.csv"
# 全部结束后在 se-devops 停止后端
systemctl --user stop o6-enrolld
```

## 8. 成员分工

每位成员一行，只填写 GitHub 用户名，无需填写姓名；行数应与小组人数一致。

| GitHub 用户名 | 负责的部分 |
|---|---|
| aCannedFish | 任务 0：配置 ECS 实验环境和监控。任务 A：测量 CPU 配额、节流与 p99，复现 OOM，比较提高内存上限和限制并发两种改法。 |
| CharonRyui | 选做 O1：采集 A3 默认 GC 的基线数据，与设置 GOMEMLIMIT 后的结果对照，分析内存占用、GC 和 OOM。 |
| Mikujoker | 任务 B：测量单实例容量，对比常驻、按 CPU 或 QPS 伸缩、定时预热方案，分析扩容延迟和容量缺口。 |
| 1JI0O | 任务 C：注入停止、暂停和变慢故障，比较健康检查阈值及离群摘除对故障检出、恢复和请求错误的影响。 |
| VigilLover | 任务 D：对比直接替换与排空后滚动发布，测量实例 OOM 后的自动重启。任务 E：依据实验数据完成四道分析题。 |
