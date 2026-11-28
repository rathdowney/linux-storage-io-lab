# 02 — Hands-on local storage tutorial

[Home](../README.md) · [Previous](01-architecture.md) · [Next](03-performance.md)

## A. Prepare a disposable file

Run on an authorised scratch mount. Do not run the following against a block device or an existing data file.

```bash
TARGET=/mnt/scratch
findmnt -T "$TARGET"
df -hT "$TARGET"
lsblk -o NAME,MAJ:MIN,TYPE,SIZE,FSTYPE,ROTA,TRAN,MOUNTPOINT
# Confirm the intended mount and available space before continuing.
LAB=$(mktemp -d "$TARGET/.io-tutorial.XXXXXXXX")
FILE="$LAB/test.bin"
```

Run commands in the same shell so `LAB` and `FILE` stay defined. Stop if any preparation command fails. For the automated lab see [script reference](06-script-reference.md).

## B. Open monitoring terminals

| Terminal | Command | Evidence |
| --- | --- | --- |
| 1 | `iostat -xz -y -t 1` | Device IOPS, bandwidth, await, queue depth |
| 2 | `vmstat -w -t 1` | CPU, memory, I/O wait and blocked tasks |
| 3 | `pidstat -d -p ALL 1` | Process I/O rates |
| 4 | `watch -n 1 'grep -E "^(Cached|Dirty|Writeback):" /proc/meminfo'` | Dirty memory and flushing |
| 5 | `sudo biosnoop` | Individual device request latency (optional, host-wide) |

On Debian some BCC tools have a `-bpfcc` suffix. Keep privileged tracing short; terminate with Ctrl-C.

## C. Buffered write followed by fsync

```bash
strace -ttt -T -yy -e trace=openat,write,close \
  -o "$LAB/write.trace" \
  dd if=/dev/urandom of="$FILE" bs=1M count=256 status=progress

strace -ttt -T -yy -e trace=openat,fsync,fdatasync,close \
  -o "$LAB/fsync.trace" \
  dd if=/dev/null of="$FILE" count=0 conv=notrunc,fsync
```

Inspect the end of both traces. Find the write duration and the fsync duration. Dirty pages may grow, then fall during writeback. Background flushing may already have completed by the time the fsync runs. Random generation and strace add overhead, so these are teaching tests, not peak-bandwidth measurements.

## D. Read twice and compare direct I/O

```bash
for n in 1 2; do
  dd if="$FILE" of=/dev/null bs=1M status=progress
done

dd if="$FILE" of=/dev/null bs=1M iflag=direct status=progress
```

The first read is not guaranteed cold (the write may have populated cache). The second may show more cache hits. Direct I/O can fail on unsupported filesystems or unaligned buffers; do not drop global caches to force a cold read.

## E. Direct write plus synchronisation

```bash
dd if=/dev/urandom of="$FILE" bs=1M count=256 \
  oflag=direct conv=notrunc,fsync status=progress
```

This only overwrites the disposable test file. Compare elapsed time and dirty memory against buffered writes.

## F. Compare random-read queue depth

```bash
fio --name=qd1 --filename="$FILE" --rw=randread --bs=4k \
  --size=256M --direct=1 --ioengine=psync --iodepth=1 \
  --runtime=15 --time_based --readonly --allow_file_create=0 --group_reporting

fio --name=qd32 --filename="$FILE" --rw=randread --bs=4k \
  --size=256M --direct=1 --ioengine=libaio --iodepth=32 \
  --runtime=15 --time_based --readonly --allow_file_create=0 --group_reporting
```

Check fio's achieved I/O depth distribution, IOPS, bandwidth, mean and p95/p99 completion latency. Synchronous `psync` cannot maintain queue depth 32 in one job. Direct I/O and libaio support vary.

## G. Inspect metadata and device queues

```bash
namei -l "$FILE"
stat "$FILE"
filefrag -v "$FILE"
# Only for XFS:
# xfs_bmap -v "$FILE"
# Replace sda with the correct whole device:
cat /sys/block/sda/queue/scheduler
cat /sys/block/sda/queue/nr_requests
cat /sys/block/sda/inflight
```

Extent addresses are filesystem/device addresses, not necessarily physical media locations. For LVM, RAID or device mapper, inspect the device stack with `lsblk`.

## H. Trace storage requests (optional, root, lab host only)

In a separate terminal, use the correct device, then run a direct read during the capture window:

```bash
sudo blktrace -d /dev/sda -w 10 -o - | blkparse -i -
```

Look for `Q` (queued), `I` (inserted), `D` (dispatched), `C` (completed). Event availability and sequence depend on the kernel. Alternative:

```bash
sudo trace-cmd list -e | grep -E 'block:|writeback:|filemap:'
sudo trace-cmd record -o /tmp/io-lab-block.dat \
  -e block:block_rq_insert -e block:block_rq_issue \
  -e block:block_rq_complete sleep 10
sudo trace-cmd report -i /tmp/io-lab-block.dat
```

Use a unique trace filename on shared systems. These traces are device- or host-wide and may include unrelated requests; no automatic one-to-one file correlation is implied.

## I. Device health (read-only queries)

```bash
sudo smartctl -a /dev/sda
sudo nvme list
sudo nvme smart-log /dev/nvme0
sudo nvme error-log /dev/nvme0
journalctl -kf
```

Choose only commands relevant to the actual hardware. Look for media errors, resets, timeouts and temperature problems. SMART health alone does not prove a device is performing normally.

## J. Cleanup

Stop monitoring tools. Preserve any trace you need privately, then delete only the files created in this lab:

```bash
rm -- "$FILE" "$LAB/write.trace" "$LAB/fsync.trace"
rmdir -- "$LAB"
```

Do not use recursive deletion on a variable that may refer to an unintended directory.
