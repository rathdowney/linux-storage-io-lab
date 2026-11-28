# 01 — Linux file I/O architecture

[Home](../README.md) · [Next: local lab](02-local-lab.md)

A file read or write passes through several software and hardware layers. File-data caching and storage acknowledgements make the path conditional: a successful `write()` is not necessarily a durable write, and a successful `read()` need not touch a disk.

## End-to-end map

```mermaid
flowchart TD
    A[Application: Python, fio, database] --> B[System calls: openat, read, write, fsync]
    B --> C[VFS: path, permissions, file descriptor]
    C --> D[Filesystem: XFS or ext4]
    D --> E{Buffered file I/O?}
    E -->|Yes| F[Page cache in RAM]
    F -->|Read hit| Z[Return to application]
    F -->|Read miss or writeback| G[Filesystem extent mapping and allocation]
    F -->|Buffered write accepted| Z
    E -->|Direct I/O| G
    G --> H[Block layer: BIO and blk-mq requests]
    H --> I[Device driver: NVMe, SCSI or SATA]
    I --> J[Controller and device cache]
    J --> K[Persistent media: SSD or HDD]
    K -. completion .-> J
    J -. completion .-> I
    I -. completion .-> H
    H -. completion .-> D
    D -. read data or synchronous completion .-> Z
```

Conceptual local filesystem only. File-data cache and filesystem operations interleave; metadata I/O, journal writes, read-ahead, RAID, encryption, device mapper and other layers can add paths. Controller completion is not proof that a particular NAND cell has been programmed; durability relies on correct flush/FUA semantics and hardware behaviour.

| Layer | What happens | How to observe |
| --- | --- | --- |
| Application | Calls read/write, receives results | `strace -ttt -T -yy -p PID`, `pidstat -d -p PID 1`, `lsof -p PID` |
| VFS and metadata | Resolve names, permissions, inode | `namei -l FILE`, `stat FILE`, `findmnt -T FILE` |
| Page cache | Cached reads, dirty pages, writeback | `vmstat 1`, `grep -E 'Cached:|Dirty:|Writeback:' /proc/meminfo`, `cachestat` |
| Filesystem | Extents, allocation, metadata, journal | `filefrag -v FILE`, `xfs_bmap -v FILE`, filesystem tracepoints |
| Block layer | Merge, schedule, dispatch, complete | `iostat -xz -y 1`, `biosnoop`, `blktrace`, `trace-cmd` |
| Driver | Submit commands, receive completions | `journalctl -kf`, kernel tracepoints, `lsblk` |
| Controller/media | Device commands, cache, flash/HDD | `smartctl -a /dev/sda`, `nvme smart-log /dev/nvme0` |

## Read path

```mermaid
flowchart TD
    A[read 4096 bytes] --> B[VFS and filesystem]
    B --> C{Data cached?}
    C -->|Yes| D[Copy from memory]
    C -->|No| E[Map file offset to extents]
    E --> F[Submit block requests]
    F --> G[Device returns data]
    G --> H[Fill page cache]
    H --> D
    D --> I[Return bytes to process]
```

A cache hit can avoid file-data disk reads. A cache miss may trigger read-ahead or multiple I/O requests. Direct I/O generally bypasses the file-data page cache if supported, but not necessarily filesystem metadata caches or controller cache.

## Buffered write path and durability

```mermaid
flowchart TD
    A[write system call] --> B[Copy data into page cache]
    B --> C[Mark pages dirty]
    C --> D[write may return success]
    C --> E[Background writeback or fsync]
    E --> F[Allocate blocks, write data and metadata]
    F --> G[Block queue and driver]
    G --> H[Controller and media]
    H --> I[Storage completion and required flushes]
    I --> J[Successful fsync acknowledgement]
```

`write()` may also block under memory pressure or filesystem contention. `fsync()` synchronises data and relevant metadata; `fdatasync()` omits metadata not required for data retrieval. To make a newly created file name crash-durable, synchronise its parent directory as well. `close()` alone is not a durability guarantee. `O_DIRECT` is not equivalent to `O_SYNC`.

Inspect dirty-memory configuration without changing it:

```bash
sysctl -a 2>/dev/null | grep vm.dirty
watch -n 1 'grep -E "^(Cached|Dirty|Writeback):" /proc/meminfo'
```

`dirty_background_ratio`/`dirty_background_bytes` govern background writeback thresholds; `dirty_ratio`/`dirty_bytes` influence writer throttling. `dirty_expire_centisecs` and `dirty_writeback_centisecs` influence periodic writeback. Values are system-wide; do not change them during a production exercise.

## Example block request timing

```mermaid
sequenceDiagram
    participant A as Application
    participant F as Filesystem
    participant B as Block layer
    participant S as Device
    A->>F: read at 0 ms
    F->>B: insert at 0.2 ms
    Note over B: Queue delay 5 ms
    B->>S: issue at 5.2 ms
    S-->>B: complete at 8.2 ms
    B-->>F: completion
    F-->>A: return at 8.5 ms
```

Illustrative single synchronous request: end-to-end 8.5 ms, queue delay 5 ms, issue-to-complete 3 ms. Real requests can split, merge, requeue or complete partially, so timestamp correlation must account for this.
