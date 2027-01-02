#!/bin/sh
# Native regression test. Run from the repository root with sh tests/check_jukebox.sh.
set -eu
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
{
cat <<'C'
#include <stdint.h>
#include <string.h>
#include <assert.h>
#include <stdio.h>
typedef uint8_t UBYTE;
typedef uint32_t ULONG;
typedef int32_t LONG;
#define DBG(x) ((void)0)
#define ERROR_DEVICE_NOT_MOUNTED 218
#define c_strlen strlen
static ULONG g_uid, g_gid, g_xid, g_reqlen;
static LONG g_sock;
static UBYTE g_req[1024], saved[1024], reply[8];
static ULONG g_reqbufsz=sizeof g_req, g_repbufsz=8192, saved_len;
static int calls, drops, pauses, outcomes[8];
static LONG net_up(void) { return 0; }
static void drop_conn(void) { drops++; }
static void Delay(ULONG ticks) { assert(ticks==(5u<<pauses)); pauses++; }
C
sed -n '/^#define RPC_CALL /,/^#define NFS3_FSSTAT /p
/^static void pk_u32(/,/^static void pk_str(/p
/^struct UB {/,/^}/p
/^static void rpc_begin(/,/^}/p' nfs-handler.c
cat <<'C'
#define pk_name pk_str
static LONG rpc_finish(LONG sock, struct UB *u)
{
    int st;
    struct UB header = {g_req+4,g_req+g_reqlen,0};
    assert(sock==g_sock && calls<8);
    assert(ub_u32(&header)==(ULONG)calls+1);
    if (!calls) {
        saved_len=g_reqlen;
        memcpy(saved,g_req,g_reqlen);
    } else {
        assert(saved_len==g_reqlen);
        assert(!memcmp(saved+8,g_req+8,g_reqlen-8));
    }
    st=outcomes[calls++];
    if (st==-1) return 0;
    reply[2]=(st>>8)&255; reply[3]=st&255; reply[7]=42;
    u->p=reply; u->end=reply+(st==-2?2:8); u->err=0;
    return 1;
}
C
sed -n '/^struct NfsArgs {/,/^static LONG nfs3_to_dos(/ { /^static LONG nfs3_to_dos(/!p; }' nfs-handler.c
cat <<'C'
static void check(ULONG proc,int a,int b,int c,int expected,int n,int waits,int disconnects)
{
    struct UB u;
    struct NfsArgs na={0};
    na.fh=(const UBYTE *)"file"; na.fhlen=4; na.name="redirect.txt";
    na.set_size=1; na.set_mode=1; na.mode=0644;
    na.data=(const UBYTE *)"abc"; na.dlen=3;
    calls=drops=pauses=g_xid=0;
    outcomes[0]=a; outcomes[1]=b; outcomes[2]=c;
    outcomes[3]=outcomes[4]=10008;
    LONG err=nfs_call(proc,&na,&u,NULL);
    assert(calls==n && pauses==waits && drops==disconnects);
    if (expected==-1) { assert(err==ERROR_DEVICE_NOT_MOUNTED); return; }
    assert(!err && u.p==reply && !u.err);
    if (expected==-2) { assert(u.end==reply+2); return; }
    assert(ub_u32(&u)==(ULONG)expected && ub_u32(&u)==42);
}
int main(void)
{
    check(NFS3_CREATE,0,0,0,0,1,0,0);
    check(NFS3_CREATE,10008,0,0,0,2,1,0);
    check(NFS3_CREATE,10008,10008,10008,10008,5,4,0);
    check(NFS3_CREATE,13,0,0,13,1,0,0);
    check(NFS3_CREATE,10008,13,0,13,2,1,0);
    check(NFS3_CREATE,-2,0,0,-2,1,0,0);
    check(NFS3_WRITE,10008,-1,0,0,3,1,1);
    check(NFS3_READ,-1,10008,-1,-1,3,1,2);
    check(NFS3_LOOKUP,2,0,0,2,1,0,0);
    puts("AmiNFSv3: 9 synchronous RPC retry tests passed");
}
C
} >"$d/test.c"
cc -std=c99 -O2 -Wall -Wextra -Werror "$d/test.c" -o "$d/test"
"$d/test"
