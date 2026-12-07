#!/usr/bin/env python3

import argparse
import ctypes
import errno
import fcntl
import json
import os
import signal
import socket
import struct
import sys
import threading
import time

PAGE_SHIFT = 12


_IOC_NRBITS, _IOC_TYPEBITS, _IOC_SIZEBITS = 8, 8, 14
_IOC_NRSHIFT = 0
_IOC_TYPESHIFT = _IOC_NRSHIFT + _IOC_NRBITS
_IOC_SIZESHIFT = _IOC_TYPESHIFT + _IOC_TYPEBITS
_IOC_DIRSHIFT = _IOC_SIZESHIFT + _IOC_SIZEBITS
_IOC_NONE, _IOC_WRITE, _IOC_READ = 0, 1, 2


def _IOC(d, t, nr, size):
    return (d << _IOC_DIRSHIFT) | (ord(t) << _IOC_TYPESHIFT) | \
           (nr << _IOC_NRSHIFT) | (size << _IOC_SIZESHIFT)


def _IO(t, nr):            return _IOC(_IOC_NONE, t, nr, 0)
def _IOW(t, nr, size):     return _IOC(_IOC_WRITE, t, nr, size)


ARM_FMT   = "<IIQIIIIQQ"
EVENT_FMT = "<QQQQQQII"
PERM_FMT  = "<QII"
BATCH_FMT = "<IIQ"
CMD_FMT   = "<IIIIQIIQ"

ARM_SZ   = struct.calcsize(ARM_FMT)
EVENT_SZ = struct.calcsize(EVENT_FMT)
BATCH_SZ = struct.calcsize(BATCH_FMT)
CMD_SZ   = struct.calcsize(CMD_FMT)

NPFSM_IOC_ARM      = _IOW('N', 1, ARM_SZ)
NPFSM_IOC_DISARM   = _IO('N', 2)
NPFSM_IOC_SET_PERM = _IOW('N', 3, BATCH_SZ)
NPFSM_IOC_CMD      = _IOW('N', 4, CMD_SZ)

PERM_NP = 0x1
ACT_RESUME, ACT_HOLD = 0, 1
PMC_RESET, PMC_START, PMC_STOP = 0x1, 0x2, 0x4
CMD_NP_R_EXCEPT = 0x1
ARM_CAPTURE_RIP = 0x1


class Event:
    __slots__ = ("seq", "gfn", "error_code", "vmsa_gpa", "pmc", "rip", "vcpu")

    def __init__(self, raw):
        (self.seq, self.gfn, self.error_code, self.vmsa_gpa,
         self.pmc, self.rip, self.vcpu, _pad) = struct.unpack(EVENT_FMT, raw)

    @property
    def is_fetch(self):
        return bool(self.error_code & (1 << 4))


class Npfsm:
    """Thin wrapper over /dev/npfsm."""

    def __init__(self, path="/dev/npfsm"):
        self.fd = os.open(path, os.O_RDWR)

    def close(self):
        if self.fd >= 0:
            os.close(self.fd)
            self.fd = -1

    def arm(self, pid, r_base, r_count, *, vcpu_count=1, watchdog_ms=1000,
            pmc=False, capture_rip=False, alpha=0, beta=0):
        flags = ARM_CAPTURE_RIP if capture_rip else 0
        buf = struct.pack(ARM_FMT, pid, vcpu_count, r_base, r_count,
                          watchdog_ms, 1 if pmc else 0, flags, alpha, beta)
        fcntl.ioctl(self.fd, NPFSM_IOC_ARM, buf)

    def disarm(self):
        fcntl.ioctl(self.fd, NPFSM_IOC_DISARM)

    def _perm_array(self, perms):
        """perms: list of (gfn, mask). Returns (ctypes buffer, ptr, n)."""
        n = len(perms)
        if n == 0:
            return None, 0, 0
        blob = b"".join(struct.pack(PERM_FMT, g, m, 0) for g, m in perms)
        buf = ctypes.create_string_buffer(blob, len(blob))
        return buf, ctypes.addressof(buf), n

    def set_perm(self, perms):
        """Apply [(gfn, mask)] NP edits; returns #SPTEs the kernel changed.
        NP-ing a contiguous range is a page-size tell: changed ~= count => 4K
        leaves; changed << count => large (2M/1G) leaves zapped wholesale."""
        buf, ptr, n = self._perm_array(perms)
        body = bytearray(struct.pack(BATCH_FMT, n, 0, ptr))
        return fcntl.ioctl(self.fd, NPFSM_IOC_SET_PERM, body, True)

    def command(self, vcpu, *, action=ACT_RESUME, pmc_op=0,
                np_r_except=None, perms=None):
        """np_r_except: keep_gfn (NP all R except it) or None.
           perms: extra [(gfn,mask)] applied after the R sweep."""
        buf, ptr, n = self._perm_array(perms or [])
        flags = CMD_NP_R_EXCEPT if np_r_except is not None else 0
        keep = np_r_except if np_r_except is not None else 0
        body = struct.pack(CMD_FMT, vcpu, action, pmc_op, flags, keep, n, 0, ptr)
        fcntl.ioctl(self.fd, NPFSM_IOC_CMD, body)

    def read_event(self):
        raw = os.read(self.fd, EVENT_SZ)
        if len(raw) < EVENT_SZ:
            return None
        return Event(raw)


class Qmp:
    """Minimal QMP client: releases a guest launched paused (-S) only AFTER NPFSM
    is armed. Pausing isn't about racing the first instruction — it lets us arm
    while the R pages are still NP (unmapped at boot), so once released every
    R-page touch faults and the ord is captured from the start."""

    def __init__(self, path):
        self.path = path[5:] if path.startswith("unix:") else path
        self.sock = None
        self._buf = b""

    def connect(self, timeout=15.0):
        """Poll-connect (QEMU creates the socket during init), then negotiate.
        A received greeting implies machine init is done, i.e. the VM exists."""
        deadline = time.monotonic() + timeout
        while True:
            try:
                self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                self.sock.connect(self.path)
                break
            except OSError:
                self.sock.close()
                if time.monotonic() > deadline:
                    raise TimeoutError(f"QMP {self.path} not ready in {timeout}s")
                time.sleep(0.05)
        self._recv()
        self._cmd("qmp_capabilities")

    def _recv(self):
        while b"\n" not in self._buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise EOFError("QMP connection closed")
            self._buf += chunk
        line, self._buf = self._buf.split(b"\n", 1)
        return json.loads(line)

    def _cmd(self, execute, **arguments):
        msg = {"execute": execute}
        if arguments:
            msg["arguments"] = arguments
        self.sock.sendall(json.dumps(msg).encode() + b"\n")
        while True:
            m = self._recv()
            if "error" in m:
                raise RuntimeError(f"QMP {execute}: {m['error']}")
            if "return" in m:
                return m["return"]

    def cont(self):
        self._cmd("cont")

    def close(self):
        if self.sock:
            self.sock.close()
            self.sock = None


__START_KERNEL_map = 0xFFFFFFFF80000000
DEFAULT_PHYS_BASE = 0x1000000


def va_to_gfn(va, phys_base=DEFAULT_PHYS_BASE):
    return (va - __START_KERNEL_map + phys_base) >> PAGE_SHIFT


def load_symbol(system_map, name):
    """Return the VA of `name` from a System.map file (its entry address)."""
    with open(system_map) as f:
        for line in f:
            parts = line.split()
            if len(parts) >= 3 and parts[2] == name:
                return int(parts[0], 16)
    raise KeyError(f"symbol {name!r} not in {system_map}")


S0, S1, S2 = "S0", "S1", "S2"


class Locator:
    def __init__(self, dev, alpha, beta, *, mode, expected_ord=None,
                 a_va=0, a_base=0, release=False, pmc=False, log=print):
        self.dev = dev
        self.alpha = alpha
        self.beta = beta
        self.mode = mode
        self.expected_ord = expected_ord
        self.release = release
        self.a_va = a_va
        self.a_base = a_base
        self.pmc = pmc
        self.log = log

        self.state = S0
        self.ord = 0
        self.hop_match = False
        self.hop_open_rip = 0
        self.recorded_ords = []
        self.hops = []
        self.aborted = False
        self._rip_warned = False

    def _match_at_alpha(self, ev):
        """match := (RIP == the return-INTO-A address `a_va`).

        A (dm_integrity_rw_tag) calls helpers (e.g. the HMAC/crypto, is_power_of_2)
        BEFORE it calls B (memcmp), so the tight alpha-beta-alpha hop that contains
        the memcmp is OPENED not by A's entry but by the return back into A from the
        call right before memcmp. So we match the opening alpha fault's RIP against
        that return address (supply it with --a-va), not A's symbol entry.

        RIP is decrypted by the module (NPFSM_ARM_CAPTURE_RIP) at alpha faults and
        delivered in the event; 0 means unavailable (guest not DEBUG=1) and a_va==0
        means "don't label" (just record every hop's RIP for discovery).
        """
        if self.mode != "profile" or not self.a_va:
            return False
        if not ev.rip:
            if not self._rip_warned:
                self.log("[warn] no RIP in event (guest not --debug?); "
                         "match labels disabled")
                self._rip_warned = True
            return False
        return ev.rip == self.a_va

    def _s0_action(self, ev):
        self.hop_open_rip = ev.rip
        self.hop_match = self._match_at_alpha(ev)
        self.dev.command(ev.vcpu, np_r_except=self.alpha, action=ACT_RESUME)
        self.state = S1

    def step(self, ev):
        g = ev.gfn
        if self.state == S0:
            if g == self.alpha:
                self._s0_action(ev)
            else:
                self.dev.command(ev.vcpu, perms=[(self.alpha, PERM_NP)],
                                 action=ACT_RESUME)
            return True

        if self.state == S1:
            if g == self.beta:
                self.dev.command(ev.vcpu, np_r_except=self.beta, action=ACT_RESUME,
                                 pmc_op=(PMC_RESET | PMC_START) if self.pmc else 0)
                self.state = S2
            else:
                self.dev.command(ev.vcpu, action=ACT_RESUME)
            return True

        if g == self.alpha:
            return self._close_hop(ev)
        self.dev.command(ev.vcpu, action=ACT_RESUME)
        return True

    def _close_hop(self, ev):
        """S2 fault on alpha: close the current hop AND re-open the next.

        Both modes evaluate `ord` at the SAME (pre-increment, 0-based) value for
        this hop, so a profile-recorded ordinal feeds verbatim into match's
        --expected-ord and points at the same hop (REQUIREMENT.md sec.6). `ord`
        advances once per tight hop in both modes.
        """
        if self.mode == "profile":
            self.hops.append({"seq": ev.seq, "ord": self.ord,
                              "rip": self.hop_open_rip, "match": self.hop_match,
                              "pmc": ev.pmc})
            if self.hop_match:
                self.recorded_ords.append(self.ord)
        elif self.mode == "match" and self.ord == self.expected_ord:
            act = ACT_RESUME if self.release else ACT_HOLD
            self.log(f"[hit] ord={self.ord} reached at gfn 0x{ev.gfn:x} "
                     f"pmc={ev.pmc} (B->A retired instrs); "
                     f"{'resuming' if self.release else 'holding'} vCPU{ev.vcpu}")
            self.dev.command(ev.vcpu, np_r_except=self.alpha, action=act)
            self.aborted = True
            return False

        self.ord += 1
        self._s0_action(ev)
        return True


def resolve_gfn(args, which):
    direct = getattr(args, which)
    sym = getattr(args, which + "_sym")
    if direct is not None:
        return direct
    if sym is not None:
        if not args.system_map:
            raise SystemExit(f"--{which}-sym needs --system-map")
        return va_to_gfn(load_symbol(args.system_map, sym), args.phys_base)
    raise SystemExit(f"need --{which} <gfn> or --{which}-sym <name>")


def parse_range(args, alpha, beta):
    """R 'arena' GFN range (base, count). Priority:
      --r base:count            explicit
      else --system-map         FULL kernel .text [_text,_etext) — the correct
                                default so the FSM sees every intervening kernel
                                page (a narrow [alpha,beta] falsely reports tight
                                hops since code outside it is invisible).
      else                      [alpha,beta] fallback (warns)."""
    if args.r:
        base, sep, count = args.r.partition(":")
        if not sep or not count:
            raise SystemExit("[npfsm] --r must be base:count (e.g. 0x1800:0x12b1)")
        return int(base, 0), int(count, 0)
    if args.system_map:
        lo = va_to_gfn(load_symbol(args.system_map, "_text"), args.phys_base)
        hi = va_to_gfn(load_symbol(args.system_map, "_etext"), args.phys_base)
        print(f"[npfsm] R = full kernel .text [_text,_etext] "
              f"[0x{lo:x},+0x{hi - lo + 1:x})")
        return lo, hi - lo + 1
    lo, hi = min(alpha, beta), max(alpha, beta)
    print("[npfsm] WARN: no --r/--system-map; R=[alpha,beta] only — too narrow, "
          "intervening pages are invisible (false tight hops)")
    return lo, hi - lo + 1


def _arm(dev, args, r_base, r_count, alpha, beta):
    """Arm, briefly retrying while the VM is still being created (ESRCH) — the
    paused (-S) guest's kvm appears shortly after QEMU's machine init."""
    for attempt in range(40):
        try:
            dev.arm(args.pid, r_base, r_count, watchdog_ms=args.watchdog_ms,
                    pmc=args.pmc, capture_rip=(args.mode == "profile"),
                    alpha=alpha, beta=beta)
            return
        except OSError as e:
            if e.errno == errno.ESRCH and attempt < 39:
                time.sleep(0.05)
                continue
            raise


def main():
    try:
        sys.stdout.reconfigure(line_buffering=True)
    except Exception:
        pass
    ap = argparse.ArgumentParser(description="NPFSM A->B->A locator (lab.py)")
    ap.add_argument("--pid", type=int, required=True, help="QEMU pid")
    ap.add_argument("--mode", choices=("profile", "match"), default="match")
    ap.add_argument("--alpha", type=lambda x: int(x, 0), help="alpha (A) GFN")
    ap.add_argument("--beta", type=lambda x: int(x, 0), help="beta (B) GFN")
    ap.add_argument("--alpha-sym", help="A symbol name (needs --system-map)")
    ap.add_argument("--beta-sym", help="B symbol name (needs --system-map)")
    ap.add_argument("--system-map", help="guest System.map for symbol lookup")
    ap.add_argument("--phys-base", type=lambda x: int(x, 0),
                    default=DEFAULT_PHYS_BASE, help="guest kernel phys base")
    ap.add_argument("--a-va", type=lambda x: int(x, 0), default=0,
                    help="profile: the return-INTO-A address to match (the insn in A "
                         "reached right before the A->B call, e.g. the return addr of "
                         "the call just before memcmp) — NOT A's entry. Omit to just "
                         "record every hop's opening RIP for discovery.")
    ap.add_argument("--r", help="R arena as base:count GFNs (default: full kernel "
                    ".text via --system-map; [alpha,beta] fallback)")
    ap.add_argument("--expected-ord", type=int, help="match: hold at N-th hop")
    ap.add_argument("--watchdog-ms", type=int, default=1000)
    ap.add_argument("--pmc", action="store_true", help="per-segment retired-instr count")
    ap.add_argument("--max-events", type=int, default=0, help="stop after N events (0=inf)")
    ap.add_argument("--release", action="store_true",
                    help="match: resume immediately after the hit (don't hold)")
    ap.add_argument("--quiet", action="store_true",
                    help="suppress the per-event trace line (summary only)")
    ap.add_argument("--verbose", action="store_true",
                    help="print EVERY fault, including same-state churn (default: "
                         "only FSM transitions, with a folded same-state tally)")
    ap.add_argument("--qmp", help="QMP socket of a guest launched paused (-S); "
                    "arm then 'cont' so the trace starts at boot")
    ap.add_argument("--np-r-after", type=float, default=None,
                    help="diag: T seconds after release, NP the WHOLE R range once "
                         "and report #SPTEs changed. SNP pre-maps the guest's private "
                         "RAM (incl. .text) present during boot, BYPASSING the NPF hook "
                         "(4K leaves: guest_memfd is order-0), so R is present by then; "
                         "this forces it non-present so the kernel re-faults it. "
                         "changed~=R => 4K leaves (expected under SNP); changed<<R => "
                         "large 2M/1G leaves.")
    ap.add_argument("--nbd-sock", help="serve the dm-integrity trigger disk over NBD on "
                    "this unix socket (lab.py becomes /dev/vdb's backend)")
    ap.add_argument("--nbd-image", help="backing image for --nbd-sock (build/vm/dmint.raw "
                    "from `tools/build.sh dm-int`)")
    ap.add_argument("--arm-nbd-after", type=float, default=20.0,
                    help="seconds after release before the NBD read trigger arms "
                         "(only needs to outlast the guest's boot-time partition "
                         "probe of the dm-int disk; lower it if boot is fast)")
    ap.add_argument("--dev", default="/dev/npfsm")
    args = ap.parse_args()

    if args.mode == "match" and args.expected_ord is None:
        ap.error("--mode match needs --expected-ord")

    alpha = resolve_gfn(args, "alpha")
    beta = resolve_gfn(args, "beta")
    if alpha == beta:
        ap.error("alpha and beta must be different GFNs")
    r_base, r_count = parse_range(args, alpha, beta)
    if not (r_base <= alpha < r_base + r_count and r_base <= beta < r_base + r_count):
        ap.error("alpha/beta must lie within R")

    a_base = 0
    if args.mode == "profile":
        if args.alpha_sym and args.system_map:
            a_base = load_symbol(args.system_map, args.alpha_sym)
            print(f"[npfsm] A ({args.alpha_sym}) entry VA: 0x{a_base:x}")
        if not args.a_va:
            print("[npfsm] no --a-va: recording every hop's opening RIP unlabeled. "
                  "Find the hop whose RIP is the return addr just before memcmp; its "
                  "ord is the one to use (and that RIP is the --a-va for match runs).")

    print(f"[npfsm] mode={args.mode} pid={args.pid} alpha=0x{alpha:x} "
          f"beta=0x{beta:x} R=[0x{r_base:x},+0x{r_count:x}) pmc={args.pmc}")

    def _on_sigterm(_signum, _frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, _on_sigterm)

    dev = Npfsm(args.dev)
    qmp = Qmp(args.qmp) if args.qmp else None
    loc = None
    n = 0
    nbd_srv = None
    nbd_state = {"armed": False, "npd": False}
    try:
        if args.nbd_sock and args.nbd_image:
            from nbd_server import NbdServer

            def _on_read(offset, length):
                if not nbd_state["armed"] or nbd_state["npd"]:
                    return
                try:
                    changed = dev.set_perm([(alpha, PERM_NP)])
                except OSError as e:
                    print(f"[npfsm] NBD-trigger NP alpha failed: {e}", flush=True)
                    return
                nbd_state["npd"] = True
                print(f"[npfsm] NBD read(off={offset} len={length}) -> NP alpha "
                      f"0x{alpha:x} (changed={changed}); dm_integrity_rw_tag will "
                      f"now fault", flush=True)

            nbd_srv = NbdServer(args.nbd_sock, args.nbd_image, on_read=_on_read)
            nbd_srv.start_thread()
            print(f"[npfsm] NBD trigger disk: serving {args.nbd_image} "
                  f"({nbd_srv.size} B) on {args.nbd_sock}", flush=True)

        if qmp:
            qmp.connect()
            print("[npfsm] QMP connected (guest paused at -S)")

        _arm(dev, args, r_base, r_count, alpha, beta)

        dev.set_perm([(alpha, PERM_NP)])
        if qmp:
            qmp.cont()
            print("[npfsm] QMP cont: guest released, capturing from boot")

        if args.np_r_after is not None:
            print(f"[npfsm] >>> will force-NP the WHOLE R range in "
                  f"{args.np_r_after:.0f}s (letting the guest boot first); "
                  f"DO NOT Ctrl-C before the 'force-NP' line appears <<<",
                  flush=True)
            def _force_np_r():
                time.sleep(args.np_r_after)
                r_all = [(g, PERM_NP) for g in range(r_base, r_base + r_count)]
                try:
                    changed = dev.set_perm(r_all)
                except OSError as e:
                    print(f"[npfsm] force-NP whole R failed: {e}")
                    return
                kind = "~2M leaves" if changed < r_count // 4 else "~4K leaves"
                print(f"[npfsm] force-NP whole R after {args.np_r_after}s: "
                      f"changed={changed} of {r_count} gfns ({kind}) -- R now "
                      f"non-present; expect a burst of in-R faults as code re-runs")
            threading.Thread(target=_force_np_r, daemon=True).start()

        if nbd_srv is not None:
            def _arm_nbd_gate():
                time.sleep(args.arm_nbd_after)
                nbd_state["armed"] = True
                print(f"[npfsm] >>> NBD trigger ARMED (after {args.arm_nbd_after:.0f}s). "
                      f"SSH into the guest and read /dev/vdb via dm-integrity: <<<",
                      flush=True)
                print(f"[npfsm]   printf '123456' > /key && integritysetup open "
                      f"/dev/disk/by-id/virtio-npfsmdmint int0 --integrity hmac-sha256 "
                      f"--integrity-key-file /key --integrity-key-size 6 \\", flush=True)
                print(f"[npfsm]   && dd if=/dev/mapper/int0 of=/dev/null bs=512 count=1",
                      flush=True)
            threading.Thread(target=_arm_nbd_gate, daemon=True).start()

        loc = Locator(dev, alpha, beta, mode=args.mode,
                      expected_ord=args.expected_ord, a_va=args.a_va, a_base=a_base,
                      release=args.release, pmc=args.pmc)
        print("[npfsm] waiting for in-R NPF events (trigger the guest code in R)...")

        suppressed = 0
        while True:
            ev = dev.read_event()
            if ev is None:
                break
            prev = loc.state
            cont = loc.step(ev)
            n += 1
            transition = (prev != loc.state)
            if not args.quiet and (transition or args.verbose):
                tag = "X" if ev.is_fetch else "rw"
                rip = f" rip=0x{ev.rip:x}" if (args.mode == "profile" and ev.rip) else ""
                pmc = f" pmc={ev.pmc}" if ev.pmc else ""
                extra = f"  (+{suppressed} same-state)" if (transition and suppressed) else ""
                print(f"  [ev{n}] gfn=0x{ev.gfn:x} {tag} {prev}->{loc.state} "
                      f"ord={loc.ord}{rip}{pmc}{extra}")
            suppressed = 0 if transition else suppressed + 1
            if not cont:
                break
            if args.max_events and n >= args.max_events:
                print(f"[npfsm] stop: max-events {args.max_events}")
                break

        if loc.aborted and not args.release:
            try:
                input("[npfsm] vCPU held. Press Enter to release and disarm... ")
            except (EOFError, KeyboardInterrupt):
                print()
    except KeyboardInterrupt:
        print("\n[npfsm] interrupted")
    finally:
        if loc is not None:
            if args.mode == "profile":
                print(f"[npfsm] events={n} hops={len(loc.hops)} "
                      f"match-ords={loc.recorded_ords}")
                mpmc = [h["pmc"] for h in loc.hops if h["match"] and h["pmc"]]
                if mpmc:
                    print(f"[npfsm] B->A retired-instr over {len(mpmc)} matching "
                          f"hops: min={min(mpmc)} (clean memcmp len) "
                          f"median={sorted(mpmc)[len(mpmc)//2]} max={max(mpmc)}")
                for h in loc.hops:
                    off = (f" A+0x{h['rip'] - loc.a_base:x}"
                           if loc.a_base and h['rip'] else "")
                    mk = " <== match" if h["match"] else ""
                    pm = f" pmc={h['pmc']}" if h.get("pmc") else ""
                    print(f"    ord={h['ord']:<4} open_rip=0x{h['rip']:x}{off}{pm}{mk}")
            else:
                print(f"[npfsm] events={n} final ord={loc.ord}")
        if nbd_srv is not None:
            nbd_srv.stop()
        dev.disarm()
        dev.close()
        if qmp:
            qmp.close()


if __name__ == "__main__":
    main()
