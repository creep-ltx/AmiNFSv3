#!/usr/bin/env python3
"""A faulty NFS server for testing the handler: passes NFSv3 through to a real
server, and answers some requests itself.

  faultproxy.py SERVER PLANFILE [LISTEN_ADDRESS]

Listens on 20111 (portmapper, passed through) and 22049 (NFS). The handler
needs those ports: build it with
  make EXTRA='-DPMAP_PORT=20111 -DNFS_PORT=22049' nfs-handler

The plan file is read again for every request. One rule per line:
  PROC STATUS EVERY COUNT   every EVERYth request of PROC gets STATUS, COUNT
                            times in all (0 = no limit)
PROC is a number, or * for all. STATUS "drop" cuts the connection, before or
after the request has reached the server, in turn.
"""
import os, socket, struct, sys, threading

server, planfile = sys.argv[1], sys.argv[2]
listen = sys.argv[3] if len(sys.argv) > 3 else '0.0.0.0'
lock, seen, used, stamp, drops = threading.Lock(), {}, {}, None, 0


def readn(s, n):
    b = b''
    while len(b) < n:
        d = s.recv(n - len(b))
        if not d:
            raise EOFError
        b += d
    return b


def record(s):
    b, last = b'', False
    while not last:
        m = struct.unpack('>I', readn(s, 4))[0]
        last = bool(m >> 31)
        b += readn(s, m & 0x7fffffff)
    return b


def put(s, b):
    s.sendall(struct.pack('>I', 0x80000000 | len(b)) + b)


def fault(proc):
    global stamp
    with lock:
        try:
            st = os.stat(planfile).st_mtime_ns
            rules = [l.split() for l in open(planfile) if l.strip()]
        except OSError:
            return None
        if st != stamp:
            stamp = st; seen.clear(); used.clear()
        for i, (p, status, every, count) in enumerate(rules):
            if p != '*' and int(p) != proc:
                continue
            seen[i] = seen.get(i, 0) + 1
            if seen[i] % int(every) == 0 and (count == '0' or used.get(i, 0) < int(count)):
                used[i] = used.get(i, 0) + 1
                return status
    return None


def failure(xid, proc, status):
    # accepted reply, then the status and "no attributes" (wcc_data has two)
    none = 0 if proc == 1 else 4 if proc in (3, 4, 5, 6, 16, 17, 18, 19, 20) else 8
    none = 16 if proc == 14 else none
    return struct.pack('>7I', xid, 1, 0, 0, 0, 0, status) + b'\0' * none


def nfs(c):
    global drops
    u = socket.create_connection((server, 2049))
    wl = threading.Lock()

    def back():
        try:
            while True:
                b = record(u)
                with wl:
                    put(c, b)
        except (EOFError, OSError):
            pass
        for s in (c, u):
            try: s.shutdown(socket.SHUT_RDWR)
            except OSError: pass
    threading.Thread(target=back, daemon=True).start()
    try:
        while True:
            b = record(c)
            xid, proc = struct.unpack('>I16xI', b[:24])
            f = fault(proc)
            if f == 'drop':
                drops += 1
                print('drop', proc, flush=True)
                if drops % 2:
                    put(u, b)
                break
            if f:
                print('status', f, 'proc', proc, flush=True)
                with wl:
                    put(c, failure(xid, proc, int(f)))
            else:
                put(u, b)
    except (EOFError, OSError):
        pass
    for s in (c, u):
        try: s.shutdown(socket.SHUT_RDWR)
        except OSError: pass


def portmap(c):
    try:
        u = socket.create_connection((server, 111))
        while True:
            put(u, record(c)); put(c, record(u))
    except (EOFError, OSError):
        c.close()


def serve(port, f):
    l = socket.socket(); l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    l.bind((listen, port)); l.listen(16)
    while True:
        c, _ = l.accept()
        c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        threading.Thread(target=f, args=(c,), daemon=True).start()


threading.Thread(target=serve, args=(20111, portmap), daemon=True).start()
serve(22049, nfs)
