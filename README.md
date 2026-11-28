# Linux Storage I/O Lab

A practical, end-to-end guide to understanding, measuring and troubleshooting Linux file I/O, from an application system call to storage completion. Built for Linux administrators, HPC engineers and home-lab users.

## Learning path

| Chapter | What you will learn |
| --- | --- |
| [01 — Architecture and data flow](docs/01-architecture.md) | VFS, cache hits, writeback, filesystems, blk-mq, controllers and persistence |
| [02 — Hands-on local disk tutorial](docs/02-local-lab.md) | Buffered and direct reads/writes, fsync, fio, tracing and repeatable experiments |
| [03 — Performance and troubleshooting](docs/03-performance.md) | IOPS, throughput, latency, queue depth and evidence-driven diagnosis |
| [04 — GPFS, ESS, InfiniBand and Ceph](docs/04-distributed-storage.md) | Client/server data paths, monitoring and cross-node correlation |
| [05 — Exercises and answer key](docs/05-exercises.md) | Five practical investigations and a reusable evidence template |
| [06 — Script reference](docs/06-script-reference.md) | Options, reports, interpretation, safety and limitations |

## Quick start

Debian / Ubuntu / Raspberry Pi OS:

```bash
sudo apt update
sudo apt install fio sysstat strace lsof blktrace smartmontools nvme-cli e2fsprogs xfsprogs
# Optional eBPF tooling (availability varies by distribution):
sudo apt install bpfcc-tools
```

Rocky Linux / RHEL-compatible systems (package availability varies by repositories):

```bash
sudo dnf install fio sysstat strace lsof blktrace smartmontools nvme-cli e2fsprogs xfsprogs
```

Choose a mounted, writable scratch directory you are authorised to use. Check that it is on the intended filesystem before starting:

```bash
findmnt -T /mnt/scratch
df -hT /mnt/scratch
bash scripts/linux-io-lab.sh /mnt/scratch --size-mib 256 --seconds 10
```

The script writes only a newly created test file in a private directory and removes it by default. Reports remain under `/tmp/linux-io-lab.*`. Missing optional tools are skipped or recorded; inspect `status.tsv` and the logs.

For observation without a generated workload:

```bash
bash scripts/linux-io-lab.sh --observe-only --seconds 60 --cluster-metrics
```

## Safety first

Do not run benchmarks on busy production storage without permission. Never use a raw device as a write target. This lab does not globally drop caches, tune the kernel or change cluster configuration. Root is not needed for ordinary tests; privileged block/eBPF tracing is opt-in and can capture other users' I/O. Do not publish diagnostic reports: they can contain internal paths, hostnames and storage details. The supplied examples use generic names and synthetic results.

## Validation

Run `bash -n scripts/linux-io-lab.sh` and `bash tests/smoke.sh`. GitHub Actions runs the same checks on Linux; no physical storage benchmarks or enterprise-cluster validation are performed by CI. Direct I/O support and tracing availability depend on the environment. See the [validation notes](docs/06-script-reference.md#validation-and-limitations).

## References

- [Linux kernel VFS](https://docs.kernel.org/filesystems/vfs.html)
- [Linux multiqueue block I/O](https://docs.kernel.org/block/blk-mq.html)
- [Linux VM sysctl](https://docs.kernel.org/admin-guide/sysctl/vm.html)
- [Linux fsync(2)](https://man7.org/linux/man-pages/man2/fsync.2.html)
- [fio documentation](https://fio.readthedocs.io/en/latest/fio_doc.html)
- [BCC tools](https://github.com/iovisor/bcc/tree/master/tools)
- [IBM Storage Scale 5.2.3 documentation](https://www.ibm.com/docs/en/storage-scale/5.2.3)
- [CephFS architecture](https://docs.ceph.com/en/latest/cephfs/)
