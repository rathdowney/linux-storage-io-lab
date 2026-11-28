# 03 — Storage performance and troubleshooting

[Home](../README.md) · [Previous](02-local-lab.md) · [Next](04-distributed-storage.md)

## Metrics and equations

| Metric | Meaning | Example |
| --- | --- | --- |
| IOPS | Completed I/O operations per second | 10,000 reads/s |
| Throughput | Amount transferred per unit time | 39.06 MiB/s at 10,000 × 4 KiB |
| Latency | Time for an operation at a stated measurement layer | 2 ms mean, 15 ms p99 |
| Queue depth | Average outstanding requests at a stated layer | 32 requests |

For fixed block size, `MiB/s = IOPS × block_size_KiB / 1024`. In steady state, Little's Law gives `outstanding I/O ≈ IOPS × mean latency in seconds`. For 32 outstanding I/Os and 2 ms mean latency, the estimate is 16,000 IOPS, or 62.5 MiB/s at 4 KiB. Real hardware and workload limits still apply. Compare values at the same layer and during the same interval.

## Read iostat

```bash
iostat -xz -y -m -t 1
```

Synthetic example (not measured):

| Device | r/s | w/s | rMB/s | wMB/s | r_await ms | w_await ms | aqu-sz | %util |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| sda | 120 | 450 | 1.8 | 56.2 | 8.2 | 42.0 | 19.9 | 99 |
| nvme0n1 | 8000 | 2000 | 125 | 125 | 0.2 | 0.4 | 2.4 | 55 |

`await` includes block-layer queueing and service time; `aqu-sz` is average outstanding I/O. `%util` is busy time, not a universal saturation metric for parallel devices. High latency with a growing queue warrants investigation, not automatic blame on hardware.

## Process-level evidence

```bash
PID=1234  # replace with real application PID
cat /proc/$PID/io
ls -l /proc/$PID/fd/
pidstat -d -p "$PID" 1
strace -ttt -T -yy -e trace=openat,read,write,pread64,pwrite64,fsync,fdatasync -p "$PID"
```

`rchar`/`wchar` count bytes passed through relevant system calls; `read_bytes`/`write_bytes` are storage-I/O accounting, not exact media traffic or persistence. Filesystem support varies. `/proc/PID/io` snapshots are cumulative; compare deltas. strace may expose paths or content and affect latency. Stop promptly.

## Optional tracing and latency distributions

```bash
sudo biolatency 1
sudo biosnoop
sudo biotop
sudo fileslower 10
sudo filetop
sudo offcputime 10
```

BCC options vary; check each tool's `-h`. `biolatency` measures a block I/O latency distribution; queue-time inclusion depends on options. `fileslower` observes slow synchronous file operations supported by the tool, not every metadata operation. p95 and p99 show slow tails hidden by averages. CPU I/O wait is CPU idle time while I/O is outstanding, not a per-process latency metric.

## Diagnostic workflow

```mermaid
flowchart TD
    A[Slow application] --> B[Identify file and syscall latency]
    B --> C[Identify mount and filesystem]
    C --> D{Remote filesystem?}
    D -->|Yes| E[Client filesystem and network diagnostics]
    E --> F[Storage server I/O and health]
    D -->|No| G[Cache, filesystem and local block metrics]
    F --> H[Correlate same time interval]
    G --> H
    H --> I[Form hypothesis, reproduce and retest]
```

| Symptom | First commands | Candidate explanation / next check |
| --- | --- | --- |
| Application reads, little local disk traffic | `findmnt`, `cachestat`, `/proc/PID/io` | Cache or remote filesystem |
| Writes start fast then slow | `vmstat`, dirty/writeback samples | Writeback pressure or throttling |
| Slow fsync | `strace -T`, `iostat` | Flush, journal, remote acknowledgement |
| Growing queue and await | `iostat`, `biolatency`, `biosnoop` | Device path contention; inspect workload |
| Tasks in D state | `ps -eo pid,stat,wchan:32,comm` | Uninterruptible kernel wait; inspect stack if authorised |
| Errors and resets | `journalctl -k`, `smartctl`, `nvme error-log` | Driver, link or device issue |
| GPFS client slow but local disk quiet | `mmdiag --waiters`, `--iohist`, `--verbs` | Remote NSD or token/network/resource wait |
| Ceph slow operations | `ceph health detail`, `ceph osd perf` | OSD, network or cluster issue |

Document symptoms, baseline, time, scope, evidence, competing hypotheses and validation. Do not change production configuration solely because one counter looks unusual.
