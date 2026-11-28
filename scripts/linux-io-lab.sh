#!/usr/bin/env bash
# Linux file I/O lab. No raw-device writes, cache drops, or tuning changes.
set -uo pipefail
export LC_ALL=C
umask 077
usage() { cat <<'HELP'
Usage: bash linux-io-lab.sh MOUNT_OR_DIRECTORY [options]
       bash linux-io-lab.sh --observe-only [options]
Options:
  --size-mib N        Test file size (default 256; range 8..4096)
  --seconds N         Duration of EACH fio random-read test (default 10; 1..120)
                      In observe-only mode, monitoring duration (default 10).
  --report-dir DIR    Existing directory for reports (default /tmp)
  --allow-root-fs     Explicitly permit a target on the root filesystem
  --keep-file         Retain the generated test file and its private directory
  --no-strace         Skip syscall tracing (reduces overhead)
  --no-fio            Skip fio random-read tests
  --cluster-metrics   Take local GPFS/Ceph diagnostics where tools are installed
  --device /dev/XXX   Explicit block device for read-only health queries
  --block-trace       Opt-in 8-second blktrace on --device during a direct read
                      Requires root and blktrace/blkparse; use on a lab host.
  --ebpf              Opt-in short BCC biosnoop/cachestat captures (root)
  --help              Show this help
The script creates one new private directory and one file on the target.
Reports are private (umask 077); may contain device names, paths and cluster data.
Do not use tracing on a busy production host without approval.
HELP
}
die(){ printf 'ERROR: %s\n' "$*" >&2; exit 1; }
has(){ command -v "$1" >/dev/null 2>&1; }
now(){ date -u '+%Y-%m-%dT%H:%M:%S.%NZ'; }
[[ $# -gt 0 ]] || { usage; exit 1; }
case "$1" in --help|-h) usage; exit 0;; esac
observe=0; target=''; size=256; seconds=10; reportbase=/tmp; allowroot=0; keep=0
stracing=1; usefio=1; cluster=0; device=''; blocktrace=0; ebpf=0
if [[ $1 == --observe-only ]]; then observe=1; else target=$1; fi
shift
while (($#)); do
  case "$1" in
    --size-mib|--seconds|--report-dir|--device)
      [[ $# -ge 2 ]] || die "Missing value for $1"
      case "$1" in --size-mib) size=$2;; --seconds) seconds=$2;; --report-dir) reportbase=$2;; --device) device=$2;; esac; shift 2;;
    --allow-root-fs) allowroot=1; shift;; --keep-file) keep=1; shift;;
    --no-strace) stracing=0; shift;; --no-fio) usefio=0; shift;;
    --cluster-metrics) cluster=1; shift;; --block-trace) blocktrace=1; shift;;
    --ebpf) ebpf=1; shift;; --help|-h) usage; exit 0;; *) die "Unknown option: $1";;
  esac
done
[[ $size =~ ^[0-9]{1,4}$ && $seconds =~ ^[0-9]{1,3}$ ]] || die 'Invalid numeric options'
size=$((10#$size)); seconds=$((10#$seconds))
((size>=8 && size<=4096 && seconds>=1 && seconds<=120)) || die 'Size or duration outside allowed range'
for c in findmnt realpath mktemp dd df stat date timeout awk ps; do has "$c" || die "Missing required command: $c"; done
[[ -d $reportbase ]] || die 'Report directory must already exist'
reportbase=$(realpath -e -- "$reportbase") || die 'Cannot resolve report directory'
[[ -z $device || -b $device ]] || die '--device must be an existing block device'
if [[ -n $device ]]; then device=$(realpath -e -- "$device") || die 'Cannot resolve device'; fi
if ((blocktrace)); then
  [[ -n $device && $EUID -eq 0 && $observe -eq 0 ]] || die '--block-trace requires root, --device and a test target'
  has blktrace && has blkparse || die 'Install blktrace and blkparse first'
fi
if ((ebpf && EUID != 0)); then die '--ebpf requires root'; fi
if ((!observe)); then
  [[ -d $target ]] || die 'Target must be an existing directory, not a device or file'
  target=$(realpath -e -- "$target") || die 'Cannot resolve target'
  mountpoint=$(findmnt -n -T "$target" -o TARGET) || die 'Cannot identify target mount'
  fstype=$(findmnt -n -T "$target" -o FSTYPE) || die 'Cannot identify filesystem'
  fsdev=$(stat -c %d -- "$target") || die 'Cannot identify filesystem device'
  rootdev=$(stat -c %d /) || die 'Cannot identify root filesystem'
  if ((!allowroot)) && [[ $mountpoint == / || $fsdev == "$rootdev" ]]; then
    die 'Target is on the root filesystem. Mount a scratch filesystem or explicitly use --allow-root-fs.'
  fi
  avail=$(df -Pk -- "$target" | awk 'END {print $4}')
  [[ $avail =~ ^[0-9]+$ ]] || die 'Cannot determine free space'
  ((avail >= size*1024+65536)) || die 'Insufficient free space (file size plus 64 MiB safety margin)'
fi
report=$(mktemp -d "$reportbase/linux-io-lab.XXXXXXXX") || die 'Cannot create report directory'
testdir=''; file=''; pids=(); active=''; failures=0
cleanup(){
  local rc=$? p
  trap - EXIT INT TERM
  if [[ -n $active ]]; then kill -TERM "$active" 2>/dev/null || :; wait "$active" 2>/dev/null || :; fi
  for p in "${pids[@]}"; do kill -TERM "$p" 2>/dev/null || :; done
  for p in "${pids[@]}"; do wait "$p" 2>/dev/null || :; done
  if [[ -n $testdir ]] && ((!keep)); then
    [[ -z $file ]] || rm -f -- "$file"
    rmdir -- "$testdir" 2>/dev/null || printf 'Could not remove %s (check manually)\n' "$testdir" >&2
  elif [[ -n $testdir ]]; then printf 'Test file retained: %s\n' "$file"; fi
  printf '\nReports: %s\n' "$report"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
log(){ printf '%s %s\n' "$(now)" "$*" | tee -a "$report/timeline.log"; }
status(){ printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$report/status.tsv"; }
printf 'phase\tstatus\tdetail\n' > "$report/status.tsv"
if ((!observe)); then
  testdir=$(mktemp -d "$target/.linux-io-lab.XXXXXXXX") || die 'Cannot create test directory'
  file=$testdir/test.bin
  # Reserve a name safely in a private directory; no existing user file is used.
  (set -o noclobber; : > "$file") || die 'Cannot create test file'
fi
capture(){
  local name=$1; shift
  { printf '%s\n' "$(now)"; printf 'Command:'; printf ' %q' "$@"; printf '\n'; timeout 15 "$@"; rc=$?; printf '\nExit: %s\n' "$rc"; } > "$report/$name.log" 2>&1
}
start_monitor(){
  local name=$1; shift
  if has "$1"; then
    "$@" > "$report/$name.log" 2>&1 & pids+=("$!")
  else printf 'Unavailable: %s\n' "$1" > "$report/$name.log"; fi
}
snapshot(){
  local label=$1
  { printf '%s\n' "$(now)"; cat /proc/meminfo; cat /proc/vmstat; cat /proc/diskstats; } > "$report/$label-kernel.log"
  { printf '%s\n' "$(now)"; for p in /sys/class/infiniband/*/ports/*/counters; do
      [[ -d $p ]] || continue
      for c in port_xmit_data port_rcv_data port_xmit_wait symbol_error link_downed port_rcv_errors; do
        [[ -r $p/$c ]] && printf '%s %s\n' "$p/$c" "$(cat "$p/$c")"
      done
    done; } > "$report/$label-infiniband.log"
}
cluster_snapshot(){
  local label=$1 mm='' opt
  ((cluster)) || return 0
  if has mmdiag; then mm=$(command -v mmdiag); elif [[ -x /usr/lpp/mmfs/bin/mmdiag ]]; then mm=/usr/lpp/mmfs/bin/mmdiag; fi
  if [[ -n $mm ]]; then
    for opt in waiters pagepool network verbs iohist threads; do capture "$label-gpfs-$opt" "$mm" "--$opt"; done
  fi
  if has ceph; then
    capture "$label-ceph-status" ceph -s
    capture "$label-ceph-osd-perf" ceph osd perf
    capture "$label-ceph-fs-status" ceph fs status
    capture "$label-ceph-health" ceph health detail
  fi
}
# Per-process /proc counters: collect live data from the launched command and
# immediate child (strace's tracee). Very short operations can evade sampling.
proc_sample(){
  local parent=$1 out=$2 q kids
  while kill -0 "$parent" 2>/dev/null; do
    { printf '\n%s\n' "$(now)"; kids=$(ps -o pid= --ppid "$parent" 2>/dev/null || :)
      for q in "$parent" $kids; do
        [[ -r /proc/$q/io ]] || continue
        printf 'PID %s ' "$q"; cat "/proc/$q/comm" 2>/dev/null || :
        cat "/proc/$q/io" 2>/dev/null || :
      done; } >> "$out"
    sleep 0.2
  done
}
run_test(){
  local name=$1 rc sampler; shift
  log "START $name"
  { printf 'Command:'; printf ' %q' "$@"; printf '\n'; } > "$report/$name.log"
  if ((stracing)) && has strace && [[ $name != fio-* ]]; then
    strace -f -ttt -T -yy -e trace=openat,read,write,pread64,pwrite64,fsync,fdatasync,close \
      -o "$report/$name.strace" -- "$@" >> "$report/$name.log" 2>&1 &
  else "$@" >> "$report/$name.log" 2>&1 & fi
  active=$!
  proc_sample "$active" "$report/$name.proc-io.log" & sampler=$!
  pids+=("$sampler")
  wait "$active"; rc=$?; active=''
  wait "$sampler" 2>/dev/null || :
  # Remove the now-reaped sampler from the cleanup list.
  unset 'pids[${#pids[@]}-1]'
  if ((rc==0)); then status "$name" PASS 0; else status "$name" FAIL "$rc"; ((failures+=1)); fi
  log "END $name (exit=$rc)"
  tail -n 4 "$report/$name.log"
  return "$rc"
}
log "Host=$(hostname) mode=$([[ $observe == 1 ]] && echo observe || echo test)"
if ((!observe)); then log "Target=$target mount=$mountpoint type=$fstype size=${size}MiB"; fi
capture system uname -a
capture mounts findmnt
capture devices lsblk -o NAME,MAJ:MIN,TYPE,SIZE,FSTYPE,ROTA,TRAN,MOUNTPOINT
if ((!observe)); then capture target findmnt -T "$target"; capture capacity df -hT "$target"; fi
if [[ -n $device ]]; then
  if has smartctl; then capture smartctl smartctl -a "$device"; fi
  if [[ $device == /dev/nvme* ]] && has nvme; then capture nvme-health nvme smart-log "$device"; fi
  devname=${device##*/}
  { for q in scheduler nr_requests rotational logical_block_size physical_block_size; do
      [[ -r /sys/class/block/$devname/queue/$q ]] && printf '%s: %s\n' "$q" "$(cat "/sys/class/block/$devname/queue/$q")"
    done; } > "$report/device-queue.log"
fi
if has ibstat; then capture ibstat ibstat; fi
if has rdma; then capture rdma rdma link show; fi
cluster_snapshot before
snapshot before
start_monitor iostat iostat -xz -y -t 1
start_monitor vmstat vmstat -w -t 1
start_monitor network sar -n DEV 1
start_monitor pidstat pidstat -d -p ALL 1
# Date-stamped kernel counters, independent of optional sysstat tools.
(while :; do
  printf '%s\n' "$(now)"
  grep -E '^(Cached|Dirty|Writeback):' /proc/meminfo
  grep -E '^nr_(dirty|writeback|dirtied|written) ' /proc/vmstat
  cat /proc/diskstats
  sleep 1
done) > "$report/kernel-samples.log" 2>&1 & pids+=("$!")
if ((observe)); then
  log "Monitoring for $seconds seconds (no test-file writes)"
  sleep "$seconds"
else
  sleep 1
  # Nonzero random input avoids trivial all-zero compression/dedup, but its
  # generation can be a CPU bottleneck. dd results include that cost.
  if run_test buffered-write dd if=/dev/urandom of="$file" bs=1M count="$size" status=progress; then
    capture file-stat stat "$file"
    if has filefrag; then capture file-extents filefrag -v "$file"; fi
    if [[ $fstype == xfs ]] && has xfs_bmap; then capture xfs-extents xfs_bmap -v "$file"; fi
    run_test fsync-existing dd if=/dev/null of="$file" bs=1M count=0 conv=notrunc,fsync status=none || :
    run_test buffered-read-1 dd if="$file" of=/dev/null bs=1M status=progress || :
    run_test buffered-read-2 dd if="$file" of=/dev/null bs=1M status=progress || :
    run_test direct-read dd if="$file" of=/dev/null bs=1M iflag=direct status=progress || :
    # Do not truncate the file on direct write; preserve it for subsequent tests.
    run_test direct-write-fsync dd if=/dev/urandom of="$file" bs=1M count="$size" oflag=direct conv=notrunc,fsync status=progress || :
    if ((usefio)) && has fio && [[ $(fio --version 2>/dev/null) == fio-* ]]; then
      common=(--filename="$file" --rw=randread --bs=4k --size="${size}M" --direct=1 --numjobs=1 --runtime="$seconds" --time_based --readonly --allow_file_create=0 --group_reporting --eta=never)
      run_test fio-qd1 fio --name=qd1 --ioengine=psync --iodepth=1 "${common[@]}" || :
      run_test fio-qd32 fio --name=qd32 --ioengine=libaio --iodepth=32 "${common[@]}" || :
    else status fio SKIP 'fio missing, disabled or not Flexible I/O Tester'; fi
    if ((blocktrace)); then
      log "START optional blktrace $device (8 seconds)"
      blktrace -d "$device" -w 8 -o "$report/block" > "$report/blktrace.log" 2>&1 & bp=$!
      pids+=("$bp"); sleep 1
      run_test block-trace-read dd if="$file" of=/dev/null bs=1M iflag=direct status=progress || :
      if wait "$bp"; then
        blkparse -i "$report/block" > "$report/block-events.log" 2>&1
        status blktrace "$([[ $? == 0 ]] && echo PASS || echo FAIL)" 'see block-events.log'
      else status blktrace FAIL 'see blktrace.log'; fi
      unset 'pids[${#pids[@]}-1]'
      log 'END optional blktrace'
    fi
  else status remaining-tests SKIP 'initial file creation failed'; fi
fi
if ((ebpf)); then
  for tool in biosnoop cachestat; do
    bin=''; if has "$tool"; then bin=$(command -v "$tool"); elif has "$tool-bpfcc"; then bin=$(command -v "$tool-bpfcc"); fi
    if [[ -z $bin ]]; then status "$tool" SKIP 'BCC tool unavailable'; continue; fi
    log "START $tool (8-second host-wide capture)"
    if [[ $tool == cachestat ]]; then args=(1); else args=(); fi
    timeout -s INT 8 "$bin" "${args[@]}" > "$report/$tool.log" 2>&1 & bp=$!
    pids+=("$bp"); sleep 2
    if ((!observe)) && [[ -s $file ]]; then
      if [[ $tool == biosnoop ]]; then run_test ebpf-direct-read dd if="$file" of=/dev/null bs=1M iflag=direct status=progress || :
      else run_test ebpf-buffered-read dd if="$file" of=/dev/null bs=1M status=progress || :; fi
    fi
    wait "$bp"; rc=$?; unset 'pids[${#pids[@]}-1]'
    if [[ $rc == 0 || $rc == 124 ]]; then status "$tool" CAPTURED "exit=$rc; inspect output for events"; else status "$tool" FAIL "exit=$rc"; fi
    log "END $tool (exit=$rc)"
  done
fi
sleep 1
snapshot after
cluster_snapshot after
log "Completed; workload failures=$failures"
cat > "$report/README.txt" <<'GUIDE'
Read timeline.log and status.tsv first. All timestamps in the timeline are UTC.
strace uses Unix epoch time and syscall durations; it adds overhead.
*.proc-io.log shows sampled /proc/PID/io; short commands may have no sample.
iostat.log: r/s, w/s, throughput, await, aqu-sz, util. Device-wide, not per file.
vmstat.log and kernel-samples.log: dirty pages, writeback and raw disk counters.
network.log and *-infiniband.log: network activity; compare counter deltas.
file-extents.log: filesystem extent map if supported (not physical media cells).
fsync-existing.log: flush after buffered write; background writeback may already
have completed some or all of the work. No global cache drops are performed.
Buffered reads may be cache hits. Direct I/O bypasses file cache where supported,
not necessarily storage-controller cache. Unsupported direct I/O may fail.
Random input generation, tracing and monitoring add overhead. This is a learning
lab, not a controlled maximum-performance benchmark. fio tests are read-only.
GPFS/Ceph snapshots are node/cluster-wide; remote physical I/O needs monitoring
on storage servers. For --observe-only, coordinate workload and capture times.
Optional traces are device-wide/host-wide and may include other workloads.
Optional diagnostic exit codes are printed in their logs; missing commands and
permission failures are possible. PASS means command success, not persistence
verified by a power-failure test. No automatic root cause is asserted.
GUIDE
printf '\n'; cat "$report/status.tsv"
((failures==0))
