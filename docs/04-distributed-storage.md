# 04 — IBM Storage Scale, ESS, InfiniBand and Ceph

[Home](../README.md) · [Previous](03-performance.md) · [Next](05-exercises.md)

For a distributed filesystem, local block telemetry does not reveal the full storage path. Collect evidence on the application host, network and storage servers in the same UTC interval.

## IBM Storage Scale (GPFS) and ESS

```mermaid
flowchart TD
    subgraph Client[Compute or client node]
      A[Scientific application or Slurm job] --> B[Linux VFS and GPFS kernel interface]
      B --> C[GPFS cache, tokens and daemon]
    end
    C -->|Remote NSD I/O| D[InfiniBand RDMA or TCP]
    subgraph ESS[ESS storage server]
      E[NSD server] --> F[Storage Scale RAID and vdisks]
      F --> G[Physical disk group and pdisks]
    end
    D --> E
    G -. completion .-> E
    E -. response .-> C
    C -. cache hit or completed operation .-> A
```

Conceptual remote NSD path for environments such as Storage Scale 5.2.3 and ESS 3500. Cache hits, token traffic, local NSDs, failure groups, replication, RAID coding and metadata can alter the path. GPFS pagepool is distinct from the generic Linux page cache; do not use Linux cache counters as a GPFS-specific hit ratio.

### Client: locate the file and filesystem

```bash
findmnt -T /path/to/scratch
mmlsfs FSNAME -B
mmlsdisk FSNAME -L
mmlsnsd -m
mmlsnsd -X
```

Replace `FSNAME` and paths with the actual authorised test target. Some commands require administrative privileges and cluster membership.

### Client and storage server: read-only diagnostics

```bash
mmdiag --iohist
mmdiag --waiters
mmdiag --pagepool
mmdiag --network
mmdiag --verbs
mmdiag --threads
```

Take snapshots before and after the test. I/O history is a finite recent history, not a complete log. Investigate waiter reasons and duration; a single waiter snapshot is not proof of a problem. Check `mmdiag --help` or IBM docs for your release. Do not run undocumented `mmfsadm` tuning or state-changing commands as part of this lab.

On ESS (with appropriate admin privileges):

```bash
iostat -xz -y -t 1
mmvdisk recoverygroup list
mmvdisk vdisk list
mmvdisk pdisk list --recovery-group RGNAME
```

Replace RGNAME with an existing recovery group. Use the installed version's `mmvdisk ... --help` if options differ. Health and topology queries are not per-file trace data.

### InfiniBand monitoring

```bash
ibstat
ibdev2netdev
rdma link show
mmdiag --verbs
perfquery -x
```

Choose the actual active port from `mmdiag --verbs`/`ibstat`. Capture counters twice, not just once:

```bash
PORT=/sys/class/infiniband/mlx5_1/ports/1/counters
for c in port_xmit_data port_rcv_data port_xmit_wait symbol_error link_downed port_rcv_errors; do
  [ ! -r "$PORT/$c" ] || printf '%s %s\n' "$c" "$(cat "$PORT/$c")"
done
```

Standard IB `port_xmit_data`/`port_rcv_data` counters report 4-octet units; check the specific counter definition and wrap/reset behaviour. Approximate bytes/s = 4 × counter delta / elapsed seconds. Rising `port_xmit_wait` can signal credit starvation or contention but is not a root-cause diagnosis by itself. TCP interface counters may not capture RDMA traffic. No counters are reset by this lab.

### Coordinated GPFS lab

On the storage server start the observer first, with enough time for the workload plus startup. On the client use a short test initially:

```bash
# Storage server
bash scripts/linux-io-lab.sh --observe-only --seconds 120 --cluster-metrics
# Client (separate host/shell)
bash scripts/linux-io-lab.sh /path/to/authorised/scratch --size-mib 256 --seconds 10 --cluster-metrics
```

The observer duration begins after its initial cluster snapshots, which may take time. Wait for its monitoring message before starting the client. Snapshots are taken sequentially; align `timeline.log` with device and network sampling timestamps. If the workload runs longer than the capture, repeat with a suitably shorter test or multiple coordinated captures. Confirm clock synchronisation (`timedatectl`, `chronyc tracking` where installed). Do not assume one client syscall maps to one disk operation.

## CephFS

```mermaid
flowchart TD
    A[Application] --> B[CephFS client: kernel or FUSE]
    B <-->|Metadata and capabilities| M[MDS]
    B -->|RADOS data via network| P[Primary OSD]
    P --> O[Local BlueStore and device]
    P --> R1[Replica OSD and device]
    P --> R2[Replica OSD and device]
    O -. completion .-> P
    R1 -. acknowledgement .-> P
    R2 -. acknowledgement .-> P
    P -. response .-> B
```

Illustrative replicated write (three copies). CRUSH, pool type, replication size, availability and client caching determine the actual path. MDS manages metadata; normal file data travels between client and OSDs, not through MDS. Erasure-coded pools follow different paths.

```bash
ceph -s
ceph health detail
ceph fs status
ceph osd perf
ceph osd df tree
ceph -w
```

Run on an authorised Ceph admin host with a working keyring; stop `ceph -w` with Ctrl-C. On OSD hosts run `iostat -xz -y -t 1`, `sar -n DEV 1` and `pidstat -d 1`. If Ceph is containerised, cluster CLI commands may require `cephadm shell` or the appropriate admin environment; do not export keys in logs.

Client example:

```bash
bash scripts/linux-io-lab.sh /mnt/ceph/benchmarks --size-mib 256 --seconds 10 --cluster-metrics
```

If the directory does not exist, create an approved scratch directory first. Compare client throughput to OSD activity: replication, metadata, caching, BlueStore and network protocol overhead can produce different byte counts.
