# AmiNFS — NFSv3 client filesystem handler for AmigaOS 3.2

The goal: mount a Linux NFS export as an Amiga volume. Icon in
DEVS:DOSDrivers for automount, or keep it in Storage and `Mount NFS0:`
from the CLI; dismount via a small C: tool. Written in C (Bebbo gcc,
the wasabid recipe), speaking NFSv3 over TCP through bsdsocket.library.

Why v3/TCP and not the existing clients: every known Amiga NFS client
is ch_nfsc (1994) or its descendant anfs (dormant since 2015) — NFSv2
over UDP — and modern Linux removed NFSv2 serving entirely (no
CONFIG_NFSD_V2 in this kernel; rpc.nfsd dropped v2 too). v3 is the
floor now, and TCP sidesteps nfs-utils's disabled-by-default UDP.

Decision 14.8.26: write our own (not port anfs), in C - v3/TCP
is the only protocol modern servers still speak, and C has the
proven bsdsocket recipe.

## Milestones

- M1: Linux side. nfsd export of a scratch share + Python wire prototype
  (tests/nfswire.py) = reference implementation + permanent protocol
  harness. CLOSED 14.8.26 — selftest ALL GREEN against live nfsd
  (`nfswire.py selftest <the PC's LAN address> <the scratch share>`):
  READDIRPLUS tree walk, 2MB pattern read verified byte-for-byte,
  CREATE/WRITE/readback/RENAME/REMOVE/RMDIR cycle clean.
  NOTE: always test via the LAN address, never localhost — the export
  is scoped to the LAN (192.168.1.0/24 here as an example) and 127.0.0.1 gets NFS3ERR_ACCES.
  Same source-address view the Amiga has.
- M2: read-only handler. LOOKUP/GETATTR/READDIRPLUS/READ mapped to
  ACTION_LOCATE_OBJECT/EXAMINE/EXAMINE_NEXT/FINDINPUT/READ/SEEK +
  IS_FILESYSTEM/DISK_INFO. Browsable from cfile = the day-one payoff.
- M3: write path. CREATE/WRITE/SETATTR/REMOVE/RMDIR/MKDIR/RENAME →
  FINDOUTPUT/FINDUPDATE/ACTION_WRITE/DELETE/CREATE_DIR/RENAME_OBJECT,
  SET_PROTECT/SET_DATE mapping (Amiga protection bits vs mode).
- M4: perf. CLOSED 14.8.26, b10-b12, measured not guessed:
  baseline b9 = READ 5.3 MB/s, WRITE 0.17 MB/s (FILE_SYNC 16K chunks),
  LIST 100 files 0.07s (=> attr cache NOT justified, dropped).
  b10 UNSTABLE+COMMIT alone made writes SLOWER (15s) - the fsync was
  never the cost; the cost = stop-and-wait upstream, ~90ms per 16KB
  RPC (delayed-ACK stall; wasabi speedtest: raw upstream 3 MB/s).
  b11 SO_SNDBUF/SO_RCVBUF: 8.4s. b12 the real lever = CHUNK SIZE:
  WRCHUNK 64K + RDCHUNK 32K -> WRITE 0.91s = 2.4 MB/s, READ 9.7.
  THEN A CORRECTION ("speedtest gave ~28MB/s previously") BROKE THE STORY:
  re-measured, down = 17-47 MB/s across runs - the 3 MB/s "wire
  ceiling" was ONE anomalous sample. Method lesson relearned: on a
  Wi-Fi path, single-run benches are weather reports; use min-of-N
  and control-probe the old build in the same window (b12 re-run in
  the bad window: 0.47-2.96s for the SAME binary).
  b13 final = WR 64K + RD 128K: READ 15.0 MB/s (stable), WRITE best
  3.1 MB/s / high variance (upstream rides the Linux box's Wi-Fi RX).
  128K WRITES ARE POISON: ~485ms/chunk - blocked send beyond lwIP's
  real sndbuf wakes on a coarse timer, not ACKs. 64K = the cliff edge.
  Remaining known lever (future chapter): pipelined WRITEs (2-3 XIDs
  in flight) to overlap the per-RPC stall; needs nonblocking send +
  reply draining. Not started - writes feel fine in daily use.
  Write correctness: UNSTABLE + COMMIT on ACTION_END/FLUSH, write
  verifier tracked per file - server restart mid-file fails the Close
  instead of losing data silently. TZ= option landed in b10
  (display +offset, SET_DATE -offset; verified 06:09->08:09).
  Also: this libgcc lacks __mulsi3 too - provided in-file (joins
  udivmod; '*' with big constants emits the call at -O2).
- M5: polish. DOSDrivers entry + icon, C:nfsctl dismount (ACTION_DIE
  teardown per ccon discipline), reconnect after server restart
  (fh's survive — that's the point of NFS statelessness).

## Wire facts (from the prototype; verify each against C later)

- TCP record marking: 4-byte big-endian length, high bit = last frag.
- AUTH_UNIX cred: stamp, machinename string, uid, gid, gids<>.
  Server squashes anyway (all_squash,anonuid=1000) so uid mapping is
  a non-problem for a single-user Amiga.
- mountd port is dynamic → portmap GETPORT (prog 100000 v2 proc 3,
  port 111) at mount time; nfsd itself is fixed 2049.
- MOUNT3 MNT gives the root fh (opaque, up to 64 bytes — treat as
  blob, never parse).
- Live-server numbers (14.8.26): mountd tcp 20048 (dynamic, via
  portmap), nfsd 2049 fixed; FSINFO rtpref/wtpref = 1MB (server's
  preference — the handler will use ~32KB per READ/WRITE, its call),
  maxfilesize = 2^63-1.

## The b1-b6 bring-up (14.8.26) — and the outbound-TCP mystery

First boot chapter, all RAM:-staged (zero persistence, reboot cleans):
- b1 built -nostartfiles/-nostdlib; TRAP: string literals land at .text
  offset 0 ahead of functions — an Amiga would execute "dos.library"
  as opcodes. Fix = entry.c with nothing but a jmp, linked first.
  Verify with objdump: offset 0 must be `jmp _handler_main`.
- libgcc has __udivsi3 but NOT __umodsi3 → own shift-subtract udivmod,
  no / or % anywhere.
- `Mount NFS0: FROM file` needs the CLASSIC stanza format (name + #);
  the bare DOSDriver format only works from DEVS:DOSDrivers.
- Mount hands Startup over WITH ITS QUOTES in the BSTR — strip them.
- Handler mechanics ALL GREEN on the real A1200: mount handshake,
  packet loop (1027/8/25/7/27 seen), volume node, error replies,
  lazy bsdsocket open. KPrintF telemetry via wasabi debug = the eyes.
- THEN THE WALL: connect() to the Linux box fails errno 53
  (ECONNABORTED), and nstat TcpPassiveOpens proves NO SYN EVER
  ARRIVES. Evidence matrix (tcptest CLI probe, rc=errno):
    loopback 127.0.0.1:1234      CONNECTED
    self-LAN .114:1234           CONNECTED
    router .1:80                 ECONNREFUSED = real SYN+RST round trip
    linux .117: 111/2049/5099    errno 53, zero packets arrive
  So outbound TCP WORKS to wired peers; only NEW flows toward the
  Wi-Fi-attached Linux box vanish — while ESTABLISHED wasabi flows to
  the same host run constantly (conntrack lets replies through).
  Prime suspect: a host firewall on wlan0 dropping NEW inbound SYNs.
  (Not the handler, not lwIP sockaddr, not ARP: same failure from a
  plain CLI process; bsdsocket.library 4.103 = Emu68 lwIP.)
- SOLVED: ufw. INPUT policy drop, ufw-user-input EMPTY, established
  flows pass via conntrack (why wasabi always worked). His rule:
  `ufw allow from 192.168.1.0/24 to any port 111,2049,20048 proto tcp`.
  (`command -v ufw` had lied earlier - /usr/sbin not in sandbox PATH.)

## FIRST LIGHT 14.8.26 - b6 GREEN ON REAL A1200

`List NFS7:` walks the share, `List NFS7:Docs` resolves subdirs,
`Type NFS7:README.txt` prints a file living on the Linux disk, and
`Copy NFS7:pattern.bin RAM:` moved 2MB that cmp-verified BYTE-FOR-BYTE
back on Linux. Copy wall time ~0.5s = multi-MB/s effective read.
Full chain in telemetry: GETPORT -> mountd:20048 -> MNT (fh 28 bytes)
-> nfsd:2049 -> LOCATE/EXAMINE/EXNEXT/FINDINPUT/READ/END all clean.
Protection bits show ----rwed, dates land (UTC - see below).

Known rough edges for b7+:
- EXAMINE on a file lock: name '?', size 0 (needs real GETATTR + the
  leaf name stored in the lock at LOCATE time).
- ~~Timestamps UTC~~ DONE b10: TZ=+2 in both real DOSDrivers.
- probe_net() diagnostic + per-packet DBG spam: strip for b7.
- Blocking connect/recv with no timeout: a dead server wedges the
  handler (and any shell touching it). SO_RCVTIMEO or WaitSelect
  timeout before recv - do this BEFORE the write path.
- wasabi run output sometimes swallowed (List's went missing twice,
  then streamed fine) - wasabi-side quirk, not cnfs; watch it.

## 14.8.26 afternoon: b8+b9 = the rest of the day-one ask, DELIVERED

- b8: probe/spam stripped; REAL TIMEOUTS (non-blocking connect +
  WaitSelect 5s, WaitSelect 10s before every recv - a dead server can
  no longer wedge the handler); GETATTR-backed EXAMINE with leaf names
  stored in locks (List NFS9:pattern.bin shows real size now);
  Startup options VOLUME= UID= GID=. All green on real iron.
- b9: THE WRITE PATH, all server-side-verified on the real A1200:
  Makedir/Echo>/Copy(2MB NFS->NFS byte-identical)/Rename/Protect
  (rd -> mode 444)/Delete/rmdir. FILE_SYNC writes for now; UNSTABLE+
  COMMIT clustering is the M4 perf campaign.
- NFSDismount (C: tool): ACTION_DIE by device name; refuses while in
  use; UnLockDosList BEFORE DoPkt (handler DIE takes the write lock -
  holding read = mutual deadlock). Dismount -> "no handler running" ->
  next access remounts from the kept seglist. Full mortal cycle green.
- Mount mechanics NAILED (stock AUX file proves it, not just ours):
  `Mount X: FROM file` parses ONLY MountList stanzas; bare DOSDriver
  files mount by DIRECT PATH (`Mount SYS:Storage/DOSDrivers/NFS0`) or
  from DEVS:DOSDrivers at boot. Volume name routes only after first
  DEVICE access (handler must run to add the volume node).
- INSTALLED on his A1200 (additive, boot untouched): L:nfs-handler,
  C:NFSDismount, SYS:Storage/DOSDrivers/NFS0 (Work = a folder on
  the PC) + NFS1 (NAS = the Synology's home share,
  UID=1026 GID=100) + PC0-copied icons.
  He drags to DEVS:DOSDrivers when he wants boot automount.
- NAS: GREEN end to end - Synology accepted the Amiga's MNT directly
  (mountd port 892 via portmap, no DSM changes), NAS: volume lists his
  real home share on the A1200. The PC's share awaits his exports line.

## b15 (14.8.26): RSIZE=/WSIZE= + the 68000 question answered

- Transfer sizes are mount options now (4K..128K, clamped; buffers
  runtime-sized after Startup parse; socket bufs follow the larger).
  8K/8K config: 2MB round trip verified on real iron.
- Binary confirmed 68000-CLEAN by disassembly scan (the five suspect
  hits were string bytes in .text, not instructions). Bebbo default
  target = 68000; A600-with-PCMCIA-NIC class machines are in scope.
- FIRST REBOOT-FREE UPGRADE: NFSDismount both shares, put new L:
  binary, access device -> b15 running. b14's dn_SegList drop, proven.
- Pipelining verdict for the doc: depth is a knob; DEPTH=1 = today's
  synchronous path, so slow machines are never locked out. CPU-bound
  real machines gain ~nothing (no idle wire); high-LATENCY links
  (PCMCIA wifi, routed mounts) would gain even on slow CPUs. Parked.
- Doc TODO for release: best-values table (Emu68/lwIP: 128K/64K;
  Roadshow+Zorro NIC: try 128K/128K; PCMCIA or 8MB machines: 32K/16K;
  A600-class: 8K/8K) - to be MEASURED per setup where possible, not
  guessed.

## b16 (14.8.26): THE PIPELINE CHAPTER - bench-decided

DEPTH= write pipelining (1..4, default 1 = the sync path untouched, so
real/slow machines never pay). RPC layer split into rpc_send/rpc_recv
(replies matched by xid); contiguous-watermark accounting; short
writes re-issue their tail in place; NFS error drains outstanding then
truncates append-writes to the watermark; dead transport falls back to
the sync path from the watermark (idempotent replay). Fault hooks
TESTSHORT=n (every nth reply treated half-accepted) and TESTDROP=n
(simulated transport death) - all three scenarios produced
BYTE-IDENTICAL 2MB files through the real state machine on real iron.

The bench story had a twist: at WSIZE=64K, depth HURTS monotonically
(depth4 = 10x worse - queued chunks reconstitute the >sndbuf blocked-
send poison). First theory (total in-flight <= 64K) REFUTED by test:
32K x depth4 = 128K in flight ran FINE. The real find, interleaved
same-window rounds: 64K x1 is boom-or-bust (0.38..5.2s); 32K x2 is
0.70-0.97s EVERY round - the second in-flight chunk absorbs the stall
whenever it lands. Consistency beat peak: shipped config for Emu68 =
WSIZE=32768 DEPTH=2 (+RSIZE=131072). Both his DOSDrivers carry it;
NOTE: a dismount/relaunch keeps the DEVICE NODE's cached dn_Startup -
new options need a fresh Mount (= reboot if the device node exists).

## b17 (14.8.26): pipelined READS + the streaming plateau - 13 MB/s both ways

Green light given (constraint: must not hurt real hardware) + wasabid
comparison (41/52 MB/s raw both directions - which also KILLED the
"weak Wi-Fi direction" theory for good). Server exonerated by harness:
UNSTABLE 32K write = 0.02ms server-side; ALL per-RPC cost is
turnaround. b17 = nfs_read_pipe (mirror of the write pipe: xid slots,
watermark, short-read tail re-issue, eof-mid-span handling, sync
fallback; TESTSHORT works on reads too), PIPE_MAX 8, DEPTH= up to 8.
All fault modes byte-identical on real iron, reads and writes.

Bench matrix verdict (interleaved, min+median of 3): the winner is
SMALL chunks + DEEP pipeline = streaming: W16K x D8 ~13 MB/s writes
(vs 3.5 for W32K x D2!) and rock consistent; 8K same plateau (noise
apart); W32K x D8 mid; W64K + depth = the known lwIP poison. Reads
plateau ~12-14 regardless (read requests are tiny; RSIZE 32-128K all
fine). SHIPPED both DOSDrivers: RSIZE=65536 WSIZE=16384 DEPTH=8.
Real-file finale: 22MB PC-share READ 14.2 / WRITE 13.1 MB/s (runs
within 0.08s of each other); PC-share->NAS cross-copy through the
Amiga 6.6 MB/s combined, cmp-verified on the Synology.
Day's write path: 0.17 -> 13.1 MB/s = 77x. Remaining gap to raw
wasabid (41+) = per-RPC turnaround at 16K granularity; good enough,
chapter closed.

## b18+b19 (14.8.26): the regimes question -> two fixes and a 65 MB/s receipt

The regimes question (small files? 2.5GB?) measured all three
and found two real defects:
- b18 FIX: Copy ALL left Linux-untraversable directories - SET_PROTECT
  mapped dir modes without x. Dirs now mirror r into x (files stay
  x-less by design). Caught because the server-side diff FAILED, not
  because anything looked wrong from the Amiga. dir 755/file 644 now.
- b19 FIX: the read pipe only engaged when want > RSIZE, so any app
  reading in <=64K calls (wasabid GET, most buffered I/O) got one
  synchronous RPC per call - a 2.5GB wasabi get TIMED OUT at 600s.
  Now the pipe engages at want >= 32K and SUBDIVIDES the client's
  request across the depth. Same get: 224s = 11.4 MB/s (~3x).
The numbers (final b19, RSIZE=64K WSIZE=16K DEPTH=8):
- 22.8MB file (Gant1-3.lha): READ 14.2 / WRITE 13.1 MB/s via c:Copy.
- 100 x 10KB files: READ 143 files/s, WRITE 45 files/s (round-trip
  diff-verified) - per-file round trips dominate, as expected.
- 2.5GB sparse file: readbench (512K buffer) = 65.6 MB/s SUSTAINED,
  byte-count receipt exact (0:2684354560) - the >2GB boundary is
  clean in our unsigned math, and List 3.2 even displays the size
  right. Caveats recorded: fib_Size is LONG so SOME apps will see
  negative sizes >2GB; Seek is 32-bit-signed by DOS design; 4GB hard
  cap per file. Big-buffer readers now BEAT raw wasabid (41-52).

## Open questions

- Handler main loop: WaitSelect on socket + packet-port signal bit in
  one call (proven primitive, see AmigaReferences
  network-daemon-and-patching.md). Confirm no starvation pattern.
- ~~Filename charset~~ — settled in 0.2b2: convert Latin-1 <-> UTF-8
  at the wire (CHARSET=UTF8 default, RAW = old pass-through).
- Amiga-side stack on the A1200 is lwIP bsdsocket (Emu68). Check
  lwIP's WaitSelect fidelity early — it's the one primitive we can't
  do without.
- Volume name / device name: NFS0: device, volume from export string
  or a NAME= tooltype/mount option.

## 0.2b1 (14.10.2026): drawers above the last read "?" - fixed

Reported by him from Ahiru on the PC's share and NAS:: a few drawers deep,
"cannot read" under a path `Work:?/BBS Style`. Cause, proven with a
probe (Lock, NameFromLock, ParentDir+Examine on each level):
- ACTION_PARENT made its lock from LOOKUP "..", which gives a handle and
  no name; EXAMINE then said "?". NameFromLock builds every path from
  ParentDir+Examine, so every drawer above the last read "?" in every
  program (Ahiru, csh's pwd, ASL...). 0.1's oldest bug, unseen until a
  program re-opened a path NameFromLock had built.
- the parent of a FILE lock punted to the root (so NameFromLock of a
  file 3 deep read "Work:file").
- LOCATE named a lock from the typed text's leaf: "a/b/" or "/" named
  it "" ("?") too.
Fix: a lock keeps the drawer it was found in (pfh); resolve() names a
lock by what it resolved (server case); a drawer reached by "..", with
no name, is named on EXAMINE by its file id in its parent's listing
(LOOKUP ".." + READDIRPLUS, only when asked). Verified on the A1200 as
NFS9: (RAM:-staged, VOLUME=nfstest): names right at every depth, file
parents right, 22.8 MB read+write md5-identical, rename into a deep
drawer, Delete ALL; read speed unchanged (11-12 MB/s both builds).
TOOLCHAIN TRAP: the first build never copied the found name - only when
name_dir was inlined into the packet loop; -fbbb=- (Bebbo's own pass
off) fixed it, as for the terminal family. Now in CFLAGS. 68000-clean
re-checked (no 020 opcodes in the disassembly).
INSTALLED on the A1200 the same day (he allowed it): Ahiru quit,
NFSDismount NFS9:/NFS0:/NFS1:, L:nfs-handler replaced (0.1b20 kept as
L:nfs-handler-0.1b20.bak), devices touched (List NFS0:/NFS1:) -> volumes
back. Then in his CTerm: Ahiru walked Work:BBS/BBS Style/artcore!/
amiga and opened 001..TXT; NAS:Pictures/Wallpapers/Tech named right.
Released 0.2b1: GitHub pre-release v0.2b1 and Aminet (AmiNFSv3.lha + .readme uploaded to new/, 14.10.2026).

## 0.2b2 (14.10.2026): accented filenames (contributed)

Renaud Schweingruber (github.com/TuKo1982) forked the repo on
10.10.2026 and wrote the Latin-1 <-> UTF-8 conversion on branch
charset-latin1-utf8 (03acf73); his Aminet nfs-handler
(comm/net/nfs-handler_rs, filesysbox-based) uses our NFS client layer.
Cherry-picked with his authorship. Changed on the way in: $VER 0.2b2;
Makefile CC search only when CC is make's default (`CC ?=` never fired,
make predefines CC=cc); his French BUILD-FR.txt left out (the .doc
covers it); `make check` runs his native converter test.
Verified on the A1200 against this PC's export: å ä ö names list,
Type, create (Echo >), MakeDir, Rename into a new drawer, Delete via a
lower-case name (ärlig -> Ärlig), RÄKSMÖRGÅS.TXT finds Räksmörgås.txt;
the € in a server name lists as '?'. NFS1: (Synology) still lists.
Server side shows proper UTF-8. Installed as L:nfs-handler
(L:nfs-handler-0.2b1.bak kept).
Released 0.2b2: GitHub pre-release v0.2b2 (AmiNFSv3.lha packed with LhA 2.15 on the A1200, staging + notes in the release staging folder), 14.10.2026. Uploaded to Aminet the same day (AmiNFSv3.lha + .readme, Version 0.2b2, to new/, both 226).

## 0.2b3 (27.11.2026): assigns into NFS drawers, hostnames, FH packets

GitHub issue #1 + PRs #3/#4 (hkueller). resolve() jumped to the root
for every "NAME:" prefix, but DOS sends an assign's path whole WITH the
assign's drawer lock (LIBS:x with LIBS: -> nfs:a/Libs). Now: prefix +
lock + NAME not our volume name -> start at the lock; ":x", no lock or
our own volume -> root. PR #4 (hostname via gethostbyname) cherry-picked
with his authorship. PR #3's path-string machinery not taken (0.2b1's
pfh/name_dir already names parents); its three packets redone on pfh:
CFile keeps the drawer it was opened in -> COPY_DIR_FH, PARENT_FH,
FH_FROM_LOCK. His ADF/DAControl problem does not reproduce on 0.2b2
(read-only and writable ADF from NFS both mount; 0.2b1 fixed it).
Note: Type/Open through a multi-assign whose FIRST entry lacks the file
fails on stock FFS too (DOS's Open does not walk multi-assigns) - not ours.
Verified in FS-UAE, Workbench 3.2.1 and 3.1, against the PC's export:
before/after on 0.2b2 vs 0.2b3 - library via LIBS: ADD (fail -> ok),
XL:Catalogs/c.txt through an assign (fail -> ok), CD through assign,
":x", "/x" relative paths; fhtest (NameFromFH/DupLockFromFH/ParentOfFH/
OpenFromLock: 209 -> all ok); hostname 192.168.68.114.nip.io mounts,
a bad name fails cleanly; 2 MB copy both ways md5-identical, accents,
rename, delete. Not yet on the real A1200.

## 0.2b4 (2.1.2027): JUKEBOX retries (contributed), documents rewritten

PR #5 by Björn Hutmacher (zyonee), merged as is: nfs_call() repeats a
request answered with NFS3ERR_JUKEBOX after 5, 10, 20 and 40 ticks.
Delay() on the packet port checked on dos 37.45, 40.3 and 47.30: queued
packets stay put. tests/check_jukebox.sh fails on 0.2b3, passes now.
nfs_read_pipe/nfs_write_pipe (DEPTH > 1) did not retry: see 0.2b5.
README, .doc, .readme and NFS0 rewritten from the source. NFS0 had the
wrong RSIZE/WSIZE defaults and DEPTH limit.
Verified in FS-UAE (3.2.1) with the handler from the archive, against
this PC's export: list, type, > and >>, 2 MB both ways identical,
MakeDir, Rename, Delete, assign into a drawer, NFSDismount and remount.
The JUKEBOX answer itself was not provoked. The same tests passed on the
real A1200 as NFS7: from RAM: (20 MB both ways identical, 20 redirected
files in a row), then INSTALLED there without a reboot
(L:nfs-handler-0.2b3.bak kept); both daily shares list as before.
Released 0.2b4: GitHub pre-release v0.2b4 and Aminet (AmiNFSv3.lha +
.readme to new/), 2.1.2027.

## 0.2b5 (2.1.2027): silent damage with DEPTH > 1 - fixed

Found while adding JUKEBOX retries to the pipes: a slot whose reply was
an error was freed, so the watermark jumped past its block and the
whole Read/Write was reported as done. In every version since b16.
- a failed slot stays busy: the watermark stops at its block
- JUKEBOX: drain, then finish from the watermark with the sync path,
  which waits and retries
- a failed send of a short transfer's tail lost the tail: same cause
- end of file inside a span returned the span's end, not the file's
- an error after partial data gave a short count, which reads as end of
  file to Copy; Read/Write now return -1 and keep the position
- trimming after a failed write: to the reported end or the old size
tests/faultproxy.py = a faulty server in front of a real one. FS-UAE
3.2.1, DEPTH=8, 1 MB Copy, 14 cases (busy, always busy, disk full, I/O
error, cut connection, mixed): 0.2b4 passes 4 and damages the file
without an error in 10; 0.2b5 passes 14.
Released 0.2b5: GitHub pre-release v0.2b5 and Aminet (to new/), and
installed on the A1200 (L:nfs-handler-0.2b4.bak kept), 2.1.2027.
