# 05 — Exercises and answer key

[Home](../README.md) · [Previous](04-distributed-storage.md) · [Next](06-script-reference.md)

Use a disposable test target. All examples below are hypothetical, not measurements from your cluster. Record actual values in a private report.

| Exercise | Task | Questions |
| --- | --- | --- |
| 1: Cached read | Run buffered reads twice, then direct read. Compare application and disk throughput. | Why can read throughput exceed disk throughput? Was the first read actually cold? |
| 2: Writeback | Run buffered write and fsync; capture dirty memory and syscall timing. | When did write return? When did writeback occur? Was fsync slow? |
| 3: Queue depth | Compare fio 4 KiB QD1 and QD32. | Did IOPS rise? Did p99 latency worsen? Was target queue depth achieved? |
| 4: GPFS | Run short client test and ESS observation together. | Which NSD servers were relevant? Was RDMA active? Where is evidence of delay? |
| 5: CephFS | Observe client and OSD hosts during a read test. | Why can OSD activity differ from client bytes? Are slow ops or cluster warnings present? |

## Answer key

1. Cached reads may come from RAM; the file was just written and may already be cached. Remote filesystem activity and read-ahead are competing explanations. Compare device/network counters and cache evidence.
2. A buffered write can return before persistent storage. Background writeback can overlap or finish before fsync. A successful fsync is a durability acknowledgement, not a physical power-loss validation.
3. Concurrency can raise throughput but increase queueing and tail latency. Check fio's achieved depth and compare p95/p99 as well as mean. Higher depth is not always beneficial.
4. Identify filesystem and NSD mappings; compare recent client/server I/O history, waiters, link counters and storage await. An active verbs port does not alone prove that a particular operation used RDMA.
5. Client caching and protocol/metadata overhead can affect network and disk activity. Writes may multiply backend traffic through replication or erasure coding. Use cluster health, per-OSD latency and same-window telemetry; do not infer root cause from a single metric.

## Private evidence worksheet

Copy this template into a local file; do not commit real cluster logs or identities.

| Field | Observation |
| --- | --- |
| Date/time UTC, host role | |
| Filesystem, test directory, device | |
| Kernel, filesystem and tool versions | |
| Workload, file size, block size, jobs, depth | |
| Application throughput / IOPS | |
| Syscall durations and fsync | |
| Dirty/writeback memory | |
| Device IOPS, bandwidth, await, queue depth | |
| fio mean / p95 / p99 and achieved depth | |
| Network/IB counter deltas | |
| GPFS waiters / I/O history or Ceph health | |
| Confirmed findings | |
| Hypotheses and missing evidence | |
| Proposed remediation, approval and rollback | |
| Validation and before/after comparison | |

Prefer a narrowly scoped repeatable test and change only one variable at a time. For incidents, capture evidence before remediation where safe.
