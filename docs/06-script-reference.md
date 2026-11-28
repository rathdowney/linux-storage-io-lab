# 06 — Automated Bash lab reference

[Home](../README.md) · [Previous](05-exercises.md)

The original scripts/linux-io-lab.sh performs six core file tests and two optional fio tests. It uses a new private directory, never a raw block device as a write target, and leaves diagnostic reports behind. It does not flush system-wide caches or change settings.

## Command line

```bash
bash scripts/linux-io-lab.sh --help
bash scripts/linux-io-lab.sh /mnt/scratch --size-mib 512 --seconds 30
```

| Option | Meaning |
| --- | --- |
| `--size-mib N` | 8–4096 MiB, default 256 |
| `--seconds N` | 1–120 s per fio test, default 10; observer duration in observe mode |
| `--report-dir DIR` | Existing report parent directory, default /tmp |
| `--keep-file` | Retain generated test file |
| `--no-strace` | Disable syscall tracing |
| `--no-fio` | Skip fio |
| `--cluster-metrics` | Collect GPFS/Ceph snapshots if tools are available |
| `--device /dev/XXX` | Existing block device for read-only health/queue diagnostics |
| `--block-trace` | Opt-in 8-second block capture, requires root, explicit device and workload |
| `--ebpf` | Opt-in short BCC captures, requires root |
| `--observe-only` | Must be first argument; no generated workload |
| `--allow-root-fs` | Override root filesystem refusal; only for controlled testing |

Example privileged local lab (substitute verified device and mount):

```bash
sudo bash scripts/linux-io-lab.sh /mnt/scratch --device /dev/sda \
  --size-mib 256 --seconds 10 --block-trace --ebpf
```

## Test phases

| Phase | Operation |
| --- | --- |
| buffered-write | Write random input to the test file |
| fsync-existing | Synchronise file without truncation |
| buffered-read-1, buffered-read-2 | Read sequentially twice |
| direct-read | Sequential read with direct I/O |
| direct-write-fsync | Overwrite only the generated file, direct I/O and fsync |
| fio-qd1, fio-qd32 | Read-only 4 KiB random I/O with psync and libaio respectively |

Unsupported direct I/O may fail; this is recorded, not hidden. The script returns nonzero for failed workload tests. Optional diagnostics can fail or be skipped separately; inspect individual logs.

## Reports

| File | Interpretation |
| --- | --- |
| README.txt | Report interpretation guide |
| timeline.log, status.tsv | UTC phase boundaries and status |
| iostat.log, vmstat.log, pidstat.log, network.log | Host/device activity samples |
| kernel-samples.log, before-kernel.log, after-kernel.log | Dirty memory, writeback, raw diskstats |
| *.strace, *.proc-io.log | Syscall and process I/O evidence |
| file-extents.log, xfs-extents.log | Mapping if supported |
| fio-qd1.log, fio-qd32.log | IOPS, throughput and latency |
| block-events.log, biosnoop.log, cachestat.log | Optional privileged traces |
| before-infiniband.log, after-infiniband.log | IB counter snapshots |
| before-gpfs-*.log, after-gpfs-*.log | Optional GPFS diagnostics |
| before-ceph-*.log, after-ceph-*.log | Optional Ceph diagnostics |
| smartctl.log, nvme-health.log, device-queue.log | Device telemetry if requested and available |

Start with timeline and status. Match strace epoch timestamps to UTC and then compare samples on client and storage server. Very short workloads may evade one-second sampling. PASS indicates command exit success, not verified physical media persistence. Missing commands, privilege restrictions and unsupported filesystem functionality are possible.

To archive privately, use the exact report path printed by the script:

```bash
REPORT=/tmp/linux-io-lab.REPLACE_WITH_ACTUAL_NAME
(umask 077; tar -czf linux-io-results.tar.gz -C "$REPORT" .)
```

Review/redact sensitive details before sharing. The repository excludes report archives and raw traces by default, but .gitignore is not a security boundary.

## Validation and limitations

The repository includes a Bash syntax check and a smoke test covering help, invalid argument handling, root filesystem protection and observation without workloads. CI does not validate actual disks, direct I/O, fio, privileged tracing, GPFS, Ceph or InfiniBand. These need authorised environment-specific tests. No root privileges or cluster credentials are required for CI. Random input generation and monitoring affect benchmark numbers; the script is a learning lab, not a peak-performance benchmark. Tracing cannot map a file to physical NAND cells or guarantee one-to-one correspondence between syscall and block requests.
