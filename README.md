# AmiNFSv3

An NFSv3 client filesystem for AmigaOS. It mounts a directory shared by a
Linux machine or a NAS as an ordinary Amiga volume, which Workbench, the
Shell and every program use like any other disk.

Downloads: [Releases](https://github.com/creep-ltx/AmiNFSv3/releases) and
[Aminet](https://aminet.net/package/comm/net/AmiNFSv3) (`comm/net/AmiNFSv3.lha`)

## Features

- Reads and writes files up to 4 GB
- Mounts at boot from `DEVS:DOSDrivers`, or by hand with `Mount`
- Several shares at once, each with its own device and volume name
- Converts filenames between the Amiga's Latin-1 and the server's UTF-8
- Finds files regardless of upper and lower case, as on other Amiga disks
- Assigns can point into drawers on the server, such as `LIBS:` or `LOCALE:`
- Server given by address or hostname
- Reports an error when a file is closed if the server restarted and lost data
- Reconnects by itself when the server comes back
- Retries when the server answers that a file is temporarily busy
- Unmounts with `NFSDismount`; a new version can be installed without a reboot

## Requirements

- AmigaOS 2.04 or newer, any 68000 or better
- A TCP/IP stack with `bsdsocket.library` 4 or newer
- An NFSv3 server that accepts TCP, such as Linux or a Synology NAS
- About 135 KB of memory per mounted share with the default settings

Developed and tested on an A1200 with PiStorm, Emu68 and its built-in TCP/IP
stack. Other stacks, such as Roadshow, should work but have not been tested.

## Quick start

On the Linux server, add one line to `/etc/exports` and run `exportfs -ra`:

    /srv/amiga 192.168.1.0/24(rw,insecure,no_subtree_check,all_squash,anonuid=1000,anongid=1000)

If the server has a firewall, open TCP ports 111 and 2049 and the mountd port
(often 20048).

On the Amiga:

1. Copy `nfs-handler` to `L:` and `NFSDismount` to `C:`.
2. Edit the `Startup` line in `NFS0`:

       Startup = "192.168.1.10:/srv/amiga VOLUME=Linux"

3. Copy `NFS0` to `SYS:Storage/DOSDrivers` and mount it:

       Mount SYS:Storage/DOSDrivers/NFS0
       List NFS0:

To mount at every boot, move `NFS0` to `DEVS:DOSDrivers`. To unmount, use
`NFSDismount NFS0:`.

## Options

Options go after the path in the `Startup` line.

| Option | Meaning | Default |
|---|---|---|
| `VOLUME=name` | Volume name | last part of the path |
| `UID=n` `GID=n` | User and group sent to the server | 1000, 1000 |
| `TZ=[+\|-]H[:MM]` | Hours east of UTC, for file dates | 0 |
| `CHARSET=UTF8\|RAW` | Filename encoding on the server | `UTF8` |
| `RSIZE=n` `WSIZE=n` | Bytes per read and write request, 4096 to 131072 | 65536, 32768 |
| `DEPTH=1..8` | Requests in flight during large transfers | 1 |

The manual, [AmiNFSv3.doc](AmiNFSv3.doc), covers the options, server setup,
tuning, limits and troubleshooting.

## Speed

| Test | Read | Write |
|---|---|---|
| 22.8 MB file with `C:Copy` | 14.2 MB/s | 13.1 MB/s |
| 2.5 GB file, program with a 512 KB buffer | 65.6 MB/s | - |
| 100 files of 10 KB | 143 files/s | 45 files/s |

Measured with version 0.1 on an A1200 with PiStorm, against a Linux server on
Wi-Fi, with `RSIZE=65536 WSIZE=16384 DEPTH=8`.

## Building

`make` builds both programs with Bebbo's `m68k-amigaos-gcc`. Three tests run
on the PC, and a fourth needs an Amiga or an emulator:

- `make check`: filename conversion
- `sh tests/check_jukebox.sh`: retries
- `make test NFS_SERVER=<address> NFS_EXPORT=<path>`: the protocol, against a
  real server. It creates and deletes files, so use a scratch directory.
- `tests/faultproxy.py`: sits between the handler and a real server, and
  answers some requests with errors or cuts the connection

## Credits

By Tobias Karlsson, with contributions from Harald Kueller
([hkueller](https://github.com/hkueller)), Renaud Schweingruber
([TuKo1982](https://github.com/TuKo1982)) and Björn Hutmacher
([zyonee](https://github.com/zyonee)).

MIT licence, see [LICENSE](LICENSE).
