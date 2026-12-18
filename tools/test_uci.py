"""ipaddr on an Ultimate: the program itself, run on a small 6502 simulator
with a model of the Ultimate's command interface (VICE has none). The model
follows 1541ultimate's command_protocol.vhd, command_intf.cc and
network_target.cc. Needs build/ (make); skipped without it."""
import os
import re
import subprocess
import tempfile
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OBJ = os.path.join(ROOT, "build", "p", "ipaddr.o")
UOBJ = os.path.join(ROOT, "build", "p-u64", "ipaddr.o")     # the U64 disk's (UCI)
LIB = None
for d, _, names in os.walk(os.path.join(ROOT, "build")):
    for n in names:
        if n.endswith((".a", ".lib")):
            LIB = os.path.join(d, n)
ORG = 0x4000
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

# mnemonic, mode by opcode (the legal 6502)
OPS = {}
for line in """
ADC 69imm 65zp 75zpx 6dabs 7dabx 79aby 61inx 71iny
AND 29imm 25zp 35zpx 2dabs 3dabx 39aby 21inx 31iny
ASL 0aacc 06zp 16zpx 0eabs 1eabx
BCC 90rel
BCS b0rel
BEQ f0rel
BIT 24zp 2cabs
BMI 30rel
BNE d0rel
BPL 10rel
BVC 50rel
BVS 70rel
CLC 18imp
CLV b8imp
CMP c9imm c5zp d5zpx cdabs ddabx d9aby c1inx d1iny
CPX e0imm e4zp ecabs
CPY c0imm c4zp ccabs
DEC c6zp d6zpx ceabs deabx
DEX caimp
DEY 88imp
EOR 49imm 45zp 55zpx 4dabs 5dabx 59aby 41inx 51iny
INC e6zp f6zpx eeabs feabx
INX e8imp
INY c8imp
JMP 4cabs 6cind
JSR 20abs
LDA a9imm a5zp b5zpx adabs bdabx b9aby a1inx b1iny
LDX a2imm a6zp b6zpy aeabs beaby
LDY a0imm a4zp b4zpx acabs bcabx
LSR 4aacc 46zp 56zpx 4eabs 5eabx
NOP eaimp
ORA 09imm 05zp 15zpx 0dabs 1dabx 19aby 01inx 11iny
PHA 48imp
PLA 68imp
PHP 08imp
PLP 28imp
SEI 78imp
CLI 58imp
ROL 2aacc 26zp 36zpx 2eabs 3eabx
ROR 6aacc 66zp 76zpx 6eabs 7eabx
RTS 60imp
SBC e9imm e5zp f5zpx edabs fdabx f9aby e1inx f1iny
SEC 38imp
STA 85zp 95zpx 8dabs 9dabx 99aby 81inx 91iny
STX 86zp 96zpy 8eabs
STY 84zp 94zpx 8cabs
TAX aaimp
TAY a8imp
TXA 8aimp
TYA 98imp
TSX baimp
TXS 9aimp
""".strip().splitlines():
    name, *codes = line.split()
    for c in codes:
        OPS[int(c[:2], 16)] = (name, c[2:])


class CPU:
    def __init__(self, io, traps):
        self.m = bytearray(65536)
        self.io, self.traps = io, traps
        self.a = self.x = self.y = 0
        self.s = 0xff
        self.c = self.z = self.n = self.v = self.i = 0

    def rd(self, a):
        return self.io.read(a) if a in self.io.PORTS else self.m[a]

    def wr(self, a, b):
        if a in self.io.PORTS:
            self.io.write(a, b)
        else:
            self.m[a] = b

    def word(self, a):
        return self.m[a] | self.m[(a + 1) & 0xffff] << 8

    def nz(self, b):
        b &= 255
        self.z, self.n = b == 0, b >> 7
        return b

    def push(self, b):
        self.m[0x100 + self.s] = b
        self.s = (self.s - 1) & 255

    def pull(self):
        self.s = (self.s + 1) & 255
        return self.m[0x100 + self.s]

    def run(self, pc, limit=2000000):
        for _ in range(limit):
            if pc in self.traps:
                if self.traps[pc](self):
                    return
                pc = self.pull() | self.pull() << 8
                pc += 1
                continue
            assert self.m[pc] in OPS, "at $%04x, called from $%04x" % (pc, self.pull() + self.pull() * 256)
            name, mode = OPS[self.m[pc]]
            arg, pc = pc + 1, pc + {"imp": 1, "acc": 1, "abs": 3, "abx": 3, "aby": 3, "ind": 3}.get(mode, 2)
            ea = {"imm": lambda: arg, "zp": lambda: self.m[arg],
                  "zpx": lambda: (self.m[arg] + self.x) & 255, "zpy": lambda: (self.m[arg] + self.y) & 255,
                  "abs": lambda: self.word(arg), "abx": lambda: self.word(arg) + self.x & 0xffff,
                  "aby": lambda: self.word(arg) + self.y & 0xffff, "ind": lambda: self.word(self.word(arg)),
                  "inx": lambda: self.word((self.m[arg] + self.x) & 255),
                  "iny": lambda: self.word(self.m[arg]) + self.y & 0xffff,
                  "rel": lambda: pc + (self.m[arg] ^ 128) - 128}.get(mode, lambda: None)()
            if mode == "rel":
                flag, want = {"BCC": (self.c, 0), "BCS": (self.c, 1), "BEQ": (self.z, 1), "BNE": (self.z, 0),
                              "BMI": (self.n, 1), "BPL": (self.n, 0), "BVS": (self.v, 1), "BVC": (self.v, 0)}[name]
                if bool(flag) == bool(want):
                    pc = ea
            elif name == "JMP":
                pc = ea
            elif name == "JSR":
                self.push((pc - 1) >> 8)
                self.push((pc - 1) & 255)
                pc = ea
            elif name == "RTS":
                pc = (self.pull() | self.pull() << 8) + 1
            elif name in ("LDA", "LDX", "LDY"):
                setattr(self, name[2].lower(), self.nz(self.rd(ea)))
            elif name in ("STA", "STX", "STY"):
                self.wr(ea, getattr(self, name[2].lower()))
            elif name in ("AND", "ORA", "EOR"):
                b = self.rd(ea)
                self.a = self.nz({"AND": self.a & b, "ORA": self.a | b, "EOR": self.a ^ b}[name])
            elif name in ("ADC", "SBC"):
                b = self.rd(ea) ^ (255 if name == "SBC" else 0)
                t = self.a + b + int(self.c)
                self.v = (self.a ^ t) & (b ^ t) & 128
                self.c, self.a = t > 255, self.nz(t)
            elif name in ("CMP", "CPX", "CPY"):
                t = {"M": self.a, "X": self.x, "Y": self.y}[name[2] if name != "CMP" else "M"] - self.rd(ea)
                self.c = t >= 0
                self.nz(t)
            elif name in ("INC", "DEC"):
                self.wr(ea, self.nz(self.rd(ea) + (1 if name == "INC" else -1)))
            elif name in ("INX", "INY", "DEX", "DEY"):
                r = name[2].lower()
                setattr(self, r, self.nz(getattr(self, r) + (1 if name[0] == "I" else -1)))
            elif name in ("ASL", "LSR", "ROL", "ROR"):
                b = self.a if ea is None else self.rd(ea)
                top, c = b >> 7, int(self.c)
                if name in ("ASL", "ROL"):
                    self.c, b = top, b << 1 | (c if name == "ROL" else 0)
                else:
                    self.c, b = b & 1, b >> 1 | (c << 7 if name == "ROR" else 0)
                b = self.nz(b)
                if ea is None:
                    self.a = b
                else:
                    self.wr(ea, b)
            elif name == "BIT":
                b = self.rd(ea)
                self.z, self.n, self.v = not self.a & b, b & 128, b & 64
            elif name in ("TAX", "TAY", "TXA", "TYA"):
                setattr(self, name[2].lower(), self.nz(getattr(self, name[1].lower())))
            elif name == "TSX":
                self.x = self.nz(self.s)
            elif name == "TXS":
                self.s = self.x
            elif name == "PHA":
                self.push(self.a)
            elif name == "PLA":
                self.a = self.nz(self.pull())
            elif name == "PHP":
                self.push(bool(self.n) << 7 | bool(self.v) << 6 | 0x30 | self.i << 2
                          | bool(self.z) << 1 | bool(self.c))
            elif name == "PLP":
                p = self.pull()
                self.n, self.v, self.i, self.z, self.c = p & 128, p & 64, p >> 2 & 1, p >> 1 & 1, p & 1
            elif name in ("SEI", "CLI"):
                self.i = int(name == "SEI")
            elif name in ("CLC", "SEC"):
                self.c = name == "SEC"
            elif name == "CLV":
                self.v = 0
        raise AssertionError("the program does not end")


class Ultimate:
    """$DF1C-$DF1F. Busy for `delay` sleeps of the program (None: for ever)."""
    PORTS = range(0xdf1c, 0xdf20)

    def __init__(self, interfaces, delay=1, ident=0xc9, state=0):
        self.interfaces, self.delay, self.ident = interfaces, delay, ident
        self.state, self.cmd, self.resp, self.stat = state, b"", b"left over" if state else b"", b""
        self.log, self.left = [], 0

    def read(self, a):
        if a == 0xdf1d:
            return self.ident
        if self.ident not in (0xc9, 0x49):
            return 0xff
        valid = self.state & 2
        if a == 0xdf1c:
            return bool(valid and self.resp) << 7 | bool(valid and self.stat) << 6 | self.state << 4
        name = "resp" if a == 0xdf1e else "stat"
        data = getattr(self, name) if valid else b""
        setattr(self, name, data[1:] if valid else getattr(self, name))
        return data[0] if data else 0

    def write(self, a, b):
        if a == 0xdf1d:
            self.cmd += bytes([b])
        elif a == 0xdf1c:
            if b & 1:
                assert self.state == 0, "a command while not idle"
                self.state, self.left = 1, self.delay
            if b & 2 and self.state & 2:
                self.state &= 1
            if b & 4:
                self.state, self.cmd = 0, b""

    def tick(self):
        if self.state != 1 or self.left is None:
            return
        self.left -= 1
        if self.left > 0:
            return
        self.log.append(self.cmd)
        self.resp, self.stat = b"", b"81,INVALID PARAMS"
        if self.cmd[:2] != b"\x03\x05":
            self.stat = b"21,UNKNOWN COMMAND"
        elif len(self.cmd) == 3:
            self.stat = b"82,PARAMETER(S) OUT OF RANGE"
            if self.cmd[2] < len(self.interfaces):
                self.resp, self.stat = bytes(self.interfaces[self.cmd[2]]), b"00,OK"
        self.state, self.cmd = 2, b""


def net(*ip):
    return list(ip) + [255, 255, 255, 0, 192, 168, 1, 1]


@unittest.skipUnless(LIB and os.path.exists(OBJ), "needs a build (make)")
class IpaddrOnAnUltimate(unittest.TestCase):
    def run_it(self, ult, tty_on=0xc8, obj=OBJ, alive=(), lock=(0, 0)):
        sys = {}
        base = None
        for l in open(os.path.join(ROOT, "include", "breadbin.inc"), encoding="utf-8"):
            m = re.match(r"SYS_BASE\s*=\s*\$(\w+)", l)
            if m:
                base = int(m.group(1), 16)
            m = re.match(r"(SYS_\w+)\s*=\s*SYS_BASE\s*(?:\+\s*3\*(\d+))?", l)
            if m:
                sys[m.group(1)] = base + 3 * int(m.group(2) or 0)
        out = {1: b"", 2: b""}
        res = {}

        def to(fd):
            def text(c):
                p = c.a | c.x << 8
                out[fd] += bytes(c.m[p:c.m.index(0, p)])
            return text

        def sleep(c):
            self.naps += 1
            ult.tick()
            c.a = c.x = c.y = 0xee              # (what a call may change)

        def decstr(c):
            s = b"%d" % (c.a | c.x << 8)
            c.m[0x3a:0x3a + len(s)] = s
            c.a, c.x, c.y = 0x3a, 0, len(s)

        def leave(c):
            res["code"] = c.a
            return True

        self.naps = 0
        def getpid(c):
            c.a = 5

        def kill(c):
            if c.a in alive:
                c.c = 0
            else:
                c.a, c.c = 3, 1                 # ESRCH

        traps = {sys["SYS_PRINT"]: to(1), sys["SYS_EPRINT"]: to(2),
                 sys["SYS_SLEEP"]: sleep, sys["SYS_DECSTR"]: decstr, sys["SYS_EXIT"]: leave,
                 sys["SYS_GETPID"]: getpid, sys["SYS_KILL"]: kill}
        cpu = CPU(ult, traps)
        with tempfile.TemporaryDirectory() as d:
            prg = os.path.join(d, "ipaddr")
            subprocess.run(["ld65", "-C", os.path.join(ROOT, "src", "prog.cfg"), "-S", str(ORG), "-o", prg, obj, LIB],
                           check=True)
            code = open(prg, "rb").read()
        cpu.m[ORG:ORG + len(code)] = code
        cpu.m[0x02a7] = tty_on
        cpu.m[0x02ad], cpu.m[0x02ae] = lock
        cpu.run(ORG)
        self.lock = (cpu.m[0x02ad], cpu.m[0x02ae])
        return res["code"], out[1].decode(), out[2].decode()

    def test_the_address(self):
        ult = Ultimate([net(192, 168, 1, 64)])
        self.assertEqual(self.run_it(ult), (0, "192.168.1.64\n", ""))
        self.assertEqual(ult.log, [b"\x03\x05\x00"])
        self.assertEqual(ult.state, 0)                       # left idle for the next program
        self.assertEqual(self.run_it(Ultimate([net(10, 0, 0, 7)], ident=0x49)), (0, "10.0.0.7\n", ""))
        self.assertEqual(self.run_it(Ultimate([net(255, 255, 255, 255)])), (0, "255.255.255.255\n", ""))

    def test_the_second_interface(self):
        ult = Ultimate([net(0, 0, 0, 0), net(192, 168, 1, 65)])
        self.assertEqual(self.run_it(ult), (0, "192.168.1.65\n", ""))
        self.assertEqual(ult.log, [b"\x03\x05\x00", b"\x03\x05\x01"])

    def test_no_network(self):
        for n in (1, 2, 4, 6):
            ult = Ultimate([net(0, 0, 0, 0)] * n)
            self.assertEqual(self.run_it(ult), (1, "", "ipaddr: network is down\n"))
            self.assertEqual(ult.state, 0)

    def test_no_answer(self):
        for ult in (Ultimate([]), Ultimate([net(1, 2, 3, 4)], delay=None),
                    Ultimate([net(1, 2, 3, 4)], delay=None, state=1)):
            self.assertEqual(self.run_it(ult), (1, "", "ipaddr: no answer from the Ultimate\n"))
            self.assertLess(self.naps, 70)

    def test_slow_and_not_idle(self):
        self.assertEqual(self.run_it(Ultimate([net(1, 2, 3, 4)], delay=40)), (0, "1.2.3.4\n", ""))
        # an answer another program didn't take
        self.assertEqual(self.run_it(Ultimate([net(1, 2, 3, 4)], state=2)), (0, "1.2.3.4\n", ""))

    def test_the_command_interface_is_off(self):
        self.assertEqual(self.run_it(Ultimate([], ident=0xff)),
                         (1, "", "ipaddr: command interface is off\n"))

    def test_without_a_modem(self):
        for tty_on in (0, 0x80, 0xa0):
            self.assertEqual(self.run_it(Ultimate([net(1, 2, 3, 4)]), tty_on), (0, "1.2.3.4\n", ""))
            self.assertEqual(self.run_it(Ultimate([], ident=0xff), tty_on),
                             (1, "", "ipaddr: no modem on /dev/ttyS0\n"))


@unittest.skipUnless(LIB and os.path.exists(UOBJ), "needs a build (make u64)")
class IpaddrOnTheU64Disk(IpaddrOnAnUltimate):
    """The U64 disk's ipaddr: the Ultimate only, when boot found UCI
    (tty_on bit 2), and with UCI taken for itself meanwhile."""
    run_it = None

    def ask(self, ult, tty_on=0x84, **kw):
        return IpaddrOnAnUltimate.run_it(self, ult, tty_on, obj=UOBJ, **kw)

    # the tests of the ACIA disk's ipaddr don't apply here
    test_the_address = test_the_second_interface = test_no_network = test_no_answer = None
    test_slow_and_not_idle = test_the_command_interface_is_off = test_without_a_modem = None

    def test_u64_the_address(self):
        for tty_on in (0x84, 0x04, 0xcc):           # with or without a modem line
            ult = Ultimate([net(0, 0, 0, 0), net(192, 168, 1, 64)])
            self.assertEqual(self.ask(ult, tty_on), (0, "192.168.1.64\n", ""))
            self.assertEqual(ult.log, [b"\x03\x05\x00", b"\x03\x05\x01"])
            self.assertEqual((self.lock, ult.state), ((0, 0), 0))   # UCI given back

    def test_u64_uci_disabled(self):
        for tty_on in (0x80, 0xc8, 0):
            ult = Ultimate([net(1, 2, 3, 4)])
            self.assertEqual(self.ask(ult, tty_on),
                             (1, "", "ipaddr: UCI disabled: turn on the Ultimate's command interface\n"))
            self.assertEqual(ult.log, [])

    def test_u64_no_network_or_no_answer(self):
        self.assertEqual(self.ask(Ultimate([net(0, 0, 0, 0)])), (1, "", "ipaddr: network is down\n"))
        ult = Ultimate([net(1, 2, 3, 4)], delay=None)
        self.assertEqual(self.ask(ult), (1, "", "ipaddr: no answer from the Ultimate\n"))
        self.assertEqual((self.lock, ult.state), ((0, 0), 0))

    def test_u64_uci_busy(self):
        ult = Ultimate([net(1, 2, 3, 4)])
        self.assertEqual(self.ask(ult, alive=[9], lock=(9, 4)), (1, "", "ipaddr: UCI busy\n"))
        self.assertEqual((ult.log, self.lock), ([], (9, 4)))       # telnet's call untouched
        # the holder was killed: its socket is closed first
        self.assertEqual(self.ask(ult, lock=(9, 4)), (0, "1.2.3.4\n", ""))
        self.assertEqual(ult.log, [b"\x03\x09\x03", b"\x03\x05\x00"])
        self.assertEqual(self.lock, (0, 0))


def sys_calls():
    base, calls = None, {}
    for l in open(os.path.join(ROOT, "include", "breadbin.inc"), encoding="utf-8"):
        m = re.match(r"SYS_BASE\s*=\s*\$(\w+)", l)
        if m:
            base = int(m.group(1), 16)
        m = re.match(r"(SYS_\w+)\s*=\s*SYS_BASE\s*(?:\+\s*3\*(\d+))?", l)
        if m:
            calls[m.group(1)] = base + 3 * int(m.group(2) or 0)
    return calls


class Program:
    """A whole program of the U64 disk on the simulator: its arguments,
    stdout and stderr, keys (GETIN, one every few yields once `keys_from`
    yields have passed), and the Ultimate `ult` for UCI."""
    ARGV = 0x7000

    def __init__(self, test, name, args, ult, tty_on=0x84, keys=b"", keys_from=0, tty=True, files=None):
        self.ult, self.out, self.err, self.code = ult, b"", b"", None
        self.files, self.fds = dict(files or {}), {}
        self.keys, self.keys_from, self.yields = list(keys), keys_from, 0
        sys = sys_calls()
        obj = os.path.join(ROOT, "build", "p-u64", name + ".o")
        if not (LIB and os.path.exists(obj)):
            test.skipTest("needs a build (make u64)")
        with tempfile.TemporaryDirectory() as d:
            subprocess.run(["ld65", "-C", os.path.join(ROOT, "src", "prog.cfg"), "-S", str(ORG),
                            "-o", "p", obj, LIB], cwd=d, check=True)
            code = open(os.path.join(d, "p"), "rb").read()
        argv, at = [], self.ARGV
        for a in [name] + args:
            argv.append(at)
            b = a.encode() + b"\0"
            self.mem_args = getattr(self, "mem_args", []) + [(at, b)]
            at += len(b)

        def text(c):
            p = c.a | c.x << 8
            return bytes(c.m[p:c.m.index(0, p)])

        def out(c):
            self.out += text(c)

        def err(c):
            self.err += text(c)

        def argn(c):
            if c.a < len(argv):
                c.a, c.x, c.c = argv[c.a] & 255, argv[c.a] >> 8, 0
            else:
                c.c = 1

        def ok(c):
            c.c = 0

        def tick(c):
            self.yields += 1
            ult.tick()
            if self.keys and c.m[0xc6] == 0 and self.yields > self.keys_from and self.yields % 4 == 0:
                c.m[0xc6] = 1

        def getin(c):
            c.a = self.keys.pop(0) if c.m[0xc6] and self.keys else 0
            c.m[0xc6] = 0
            c.c = 0

        def getpid(c):
            c.a = 5

        def kill(c):
            c.a, c.c = 3, 1

        def leave(c):
            self.code = c.a
            return True

        def isatty(c):
            if c.a == 0 or tty:
                c.x, c.c = 0, 0
            else:
                c.c = 1

        def r(c, n):
            return c.m[n] | c.m[n + 1] << 8

        def fopen(c):
            name = text(c if False else c) if False else bytes(c.m[r(c, 2):c.m.index(0, r(c, 2))]).decode()
            if name not in self.files and not c.a & 0x10:     # O_CREAT
                c.a, c.c = 2, 1                               # ENOENT
                return
            if c.a & 0x20 or name not in self.files:          # O_TRUNC
                self.files[name] = bytearray()
            fd = 3
            while fd in self.fds:
                fd += 1
            self.fds[fd] = [name, 0]
            c.a, c.c = fd, 0

        def fread(c):
            n = r(c, 4)
            if c.a not in self.fds:
                c.a, c.c = 9, 1
                return
            f = self.fds[c.a]
            data = self.files[f[0]][f[1]:f[1] + n]
            f[1] += len(data)
            c.m[r(c, 2):r(c, 2) + len(data)] = data
            c.m[4], c.m[5], c.c = len(data) & 255, len(data) >> 8, 0

        def fwrite(c):
            data = bytes(c.m[r(c, 2):r(c, 2) + r(c, 4)])
            if c.a == 1:
                self.out += data
            elif c.a == 2:
                self.err += data
            else:
                f = self.fds[c.a]
                buf = self.files[f[0]]
                buf[f[1]:f[1] + len(data)] = data
                f[1] += len(data)
            c.c = 0

        def fseek(c):
            f = self.fds[c.a]
            off = r(c, 2) | c.m[4] << 16
            f[1] = off if c.y == 0 else len(self.files[f[0]]) - off
            c.m[2], c.m[3], c.m[4] = f[1] & 255, f[1] >> 8 & 255, f[1] >> 16
            c.c = 0

        def fclose(c):
            self.fds.pop(c.a, None)
            c.c = 0

        def unlink(c):
            self.files.pop(bytes(c.m[r(c, 2):c.m.index(0, r(c, 2))]).decode(), None)
            c.c = 0

        def decstr(c):
            d = b"%d" % (c.a | c.x << 8)
            c.m[0x3a:0x3a + len(d) + 1] = d + b"\0"
            c.a, c.x, c.y = 0x3a, 0, len(d)

        def strlen(c):
            p = c.a | c.x << 8
            c.a = c.y = c.m.index(0, p) - p

        def putc(c):
            self.out += bytes([c.a])

        def eputc(c):
            self.err += bytes([c.a])

        def newline(c):
            self.out += b"\n"

        traps = {sys["SYS_PRINT"]: out, sys["SYS_EPRINT"]: err, sys["SYS_ARGN"]: argn,
                 sys["SYS_CONMODE"]: ok, sys["SYS_SLEEP"]: tick, sys["SYS_YIELD"]: tick,
                 sys["SYS_GETPID"]: getpid, sys["SYS_KILL"]: kill, sys["SYS_EXIT"]: leave,
                 sys["SYS_ISATTY"]: isatty, sys["SYS_OPEN"]: fopen, sys["SYS_READ"]: fread,
                 sys["SYS_WRITE"]: fwrite, sys["SYS_SEEK"]: fseek, sys["SYS_CLOSE"]: fclose,
                 sys["SYS_UNLINK"]: unlink, sys["SYS_DECSTR"]: decstr, sys["SYS_STRLEN"]: strlen,
                 sys["SYS_PUTC"]: putc, sys["SYS_EPUTC"]: eputc, sys["SYS_NEWLINE"]: newline,
                 0xffe4: getin, 0xfff0: ok, 0xffd2: ok}
        self.cpu = CPU(ult, traps)
        self.cpu.m[ORG:ORG + len(code)] = code
        for at, b in self.mem_args:
            self.cpu.m[at:at + len(b)] = b
        self.cpu.m[0x22] = len(argv)
        self.cpu.m[0x02a7] = tty_on
        self.cpu.m[0xd018] = 0x14
        self.cpu.run(ORG, 30000000)

    def screen(self):
        from vicetest import screen_to_text
        return screen_to_text(self.cpu.m[0x0400:0x07e8])

    def lock(self):
        return self.cpu.m[0x02ad], self.cpu.m[0x02ae]


class TelnetOverUci(unittest.TestCase):
    """The U64 disk's telnet, the whole program, over the model of the
    network target (Net)."""

    def test_a_bbs_that_hangs_up(self):
        ult = Net({("bbs.test", 6400): b"Welcome to the board\r\n"})
        p = Program(self, "telnet", ["bbs.test", "6400"], ult)
        self.assertEqual(ult.log[0], b"\x03\x07\x00\x19bbs.test\x00")
        self.assertIn(b"Trying bbs.test...\n", p.out)
        self.assertIn(b"Connected to bbs.test.\n", p.out)
        self.assertTrue(p.out.endswith(b"Connection closed by foreign host.\n"))
        self.assertEqual((p.code, p.err, p.lock()), (0, b"", (0, 0)))
        self.assertIn("welcome to the board", p.screen().lower())

    def test_keys_and_echo(self):
        ult = Net({("echo.test", 7): "echo"})
        # "hi", RETURN, then CTRL-A k
        p = Program(self, "telnet", ["echo.test:7"], ult, keys=b"HI\r\x01K", keys_from=10)
        self.assertEqual(ult.log[0], b"\x03\x07\x07\x00echo.test\x00")
        sent = b"".join(c[3:] for c in ult.log if c[:2] == b"\x03\x11")
        self.assertEqual(sent, b"hi\r")
        self.assertEqual(ult.log[-1], b"\x03\x09\x03")               # closed
        self.assertTrue(p.out.endswith(b"Connection closed.\n"))
        self.assertEqual((p.code, p.lock(), ult.socks), (0, (0, 0), {}))

    def test_the_default_port(self):
        ult = Net({("towel.test", 23): b"x"})
        Program(self, "telnet", ["towel.test"], ult)
        self.assertEqual(ult.log[0], b"\x03\x07\x17\x00towel.test\x00")

    def test_unable_to_connect(self):
        for host, why in (("nowhere.test", b"unknown host"), ("shut.test", b"connection refused")):
            ult = Net({("shut.test", 23): "refuse"})
            p = Program(self, "telnet", [host], ult)
            self.assertEqual((p.code, p.err), (1, b"telnet: Unable to connect: " + why + b"\n"))
            self.assertEqual(p.lock(), (0, 0))

    def test_uci_disabled(self):
        ult = Net({})
        p = Program(self, "telnet", ["bbs.test"], ult, tty_on=0xc8)
        self.assertEqual((p.code, p.err, ult.log),
                         (1, b"telnet: UCI disabled: turn on the Ultimate's command interface\n", []))

    def test_bad_arguments(self):
        for args in (["a.test:23", "24"], ["a.test", "2x"], ["a.test", "70000"], ["a.test:"], [":23"],
                     ["a.test", ""], []):
            ult = Net({})
            p = Program(self, "telnet", args, ult)
            self.assertEqual((p.code, p.err, ult.log), (1, b"usage: telnet [-p] host [port]\n", []), args)


def web(pages):
    """a web server: path -> (status line and headers, body)"""
    def answer(req):
        path = req.split(b" ")[1].decode()
        head, body = pages.get(path, ("HTTP/1.0 404 Not Found\r\n", "not here"))
        return (head + "\r\n" + body).encode()
    return answer


class FetchOverUci(unittest.TestCase):
    """The U64 disk's fetch over the model of the network target."""

    def test_a_page(self):
        ult = Net({("web.test", 80): web({"/hi.html": ("HTTP/1.0 200 OK\r\n", "Hello.")})})
        p = Program(self, "fetch", ["web.test/hi.html"], ult)
        self.assertEqual(ult.log[0], b"\x03\x07\x50\x00web.test\x00")
        req = b"".join(c[3:] for c in ult.log if c[:2] == b"\x03\x11")
        self.assertEqual(req, b"GET /hi.html HTTP/1.0\r\nHost: web.test\r\nUser-Agent: breadbin\r\n"
                              b"Connection: close\r\n\r\n")
        self.assertEqual((p.code, p.out, p.err), (0, b"HTTP/1.0 200 OK\r\n\r\nHello.\n", b""))
        self.assertEqual((p.lock(), ult.socks), ((0, 0), {}))

    def test_a_big_page(self):
        body = "".join("line %d\n" % i for i in range(400))
        ult = Net({("web.test", 80): web({"/": ("HTTP/1.0 200 OK\r\n", body)})})
        p = Program(self, "fetch", ["http://web.test"], ult)
        self.assertEqual(p.out, ("HTTP/1.0 200 OK\r\n\r\n" + body + "\n").encode())
        self.assertEqual(p.code, 0)

    def test_errors(self):
        for args, ult, err in (
                (["https://web.test/"], Net({}), b"fetch: no https over UCI\n"),
                (["nowhere.test"], Net({}), b"fetch: unknown host\n"),
                (["web.test"], Net({("web.test", 80): "refuse"}), b"fetch: connection refused\n")):
            p = Program(self, "fetch", args, ult)
            self.assertEqual((p.code, p.err, p.lock()), (1, err, (0, 0)), args)
        p = Program(self, "fetch", ["web.test"], Net({}), tty_on=0xc8)
        self.assertEqual((p.code, p.err),
                         (1, b"fetch: UCI disabled: turn on the Ultimate's command interface\n"))


class LmbOverUci(unittest.TestCase):
    """The U64 disk's lmb (into a pipe: the whole page, then its links)."""
    PAGE = ("HTTP/1.0 200 OK\r\nContent-Type: text/html\r\n",
            "<html><head><title>Test</title></head><body><p>Hello from "
            "<a href=\"/next.html\">the web</a>.</p></body></html>")

    def lmb(self, args, ult, files=None):
        return Program(self, "lmb", args, ult, tty=False, files=files)

    def test_a_page(self):
        ult = Net({("web.test", 80): web({"/": self.PAGE})})
        p = self.lmb(["web.test"], ult)
        self.assertEqual((p.code, p.err), (0, b""), p.out)
        self.assertIn(b"Hello from the web[1].", p.out)
        self.assertIn(b"[1] http://web.test/next.html", p.out)
        self.assertEqual(ult.log[0], b"\x03\x07\x50\x00web.test\x00")
        self.assertEqual((p.lock(), ult.socks, p.files), ((0, 0), {}, {}))   # its /tmp files gone

    def test_a_port_and_a_redirect(self):
        ult = Net({("web.test", 8080): web({
            "/old": ("HTTP/1.0 301 Moved\r\nLocation: http://web.test:8080/\r\n", "moved"),
            "/": self.PAGE})})
        p = self.lmb(["web.test:8080/old"], ult)
        self.assertEqual(p.code, 0, p.err)
        self.assertIn(b"Hello from the web[1].", p.out)
        opens = [c for c in ult.log if c[:2] == b"\x03\x07"]
        self.assertEqual(opens, [b"\x03\x07\x90\x1fweb.test\x00"] * 2)
        self.assertEqual((p.lock(), ult.socks), ((0, 0), {}))

    def test_https_through_the_proxy(self):
        ult = Net({("proxy.test", 3128): web({"https://site.test/": self.PAGE})})
        p = self.lmb(["-p", "https://site.test/"], ult, files={"/etc/proxy": b"proxy.test:3128\n"})
        self.assertEqual(p.code, 0, p.err)
        self.assertIn(b"Hello from the web[1].", p.out)
        req = b"".join(c[3:] for c in ult.log if c[:2] == b"\x03\x11")
        self.assertTrue(req.startswith(b"GET https://site.test/ HTTP/1.0\r\nHost: site.test\r\n"), req)

    def test_errors(self):
        for args, ult, err in (
                (["https://web.test/"], Net({}), b"lmb: no https over UCI (use -p)\n"),
                (["nowhere.test"], Net({}), b"lmb: unknown host\n"),
                (["web.test"], Net({("web.test", 80): "refuse"}), b"lmb: connection refused\n")):
            p = self.lmb(args, ult)
            self.assertEqual((p.code, p.err, p.lock()), (1, err, (0, 0)), args)
        p = self.lmb(["-p", "web.test"], Net({}), files={"/etc/proxy": b"proxy.test:3128\n"})
        self.assertEqual((p.code, p.err), (1, b"lmb: the proxy doesn't answer\n"))
        p = Program(self, "lmb", ["web.test"], Net({}), tty_on=0xc8, tty=False)
        self.assertEqual((p.code, p.err),
                         (1, b"lmb: UCI disabled: turn on the Ultimate's command interface\n"))


PROBE = os.path.join(ROOT, "src", "kernel", "uci_probe.inc")
TICKS = 0xa0


class Identify(Ultimate):
    """The network target's IDENTIFY ($03 $01); with network=False an
    Ultimate whose firmware has no network target."""

    def __init__(self, network=True, **kw):
        super().__init__([], **kw)
        self.network = network

    def tick(self):
        if self.state != 1 or self.left is None:
            return
        self.left -= 1
        if self.left > 0:
            return
        self.log.append(self.cmd)
        if self.network and self.cmd == b"\x03\x01":
            self.resp, self.stat = b"ULTIMATE-II NETWORK INTERFACE V1.0", b"00,OK"
        else:
            self.resp, self.stat = b"", b"21,UNKNOWN COMMAND"
        self.state, self.cmd = 2, b""


class Clocked:
    """The Ultimate, and the kernel's jiffy counter: each read of `ticks`
    is the next jiffy (the IRQ of the real machine)."""

    def __init__(self, ult):
        self.ult, self.jiffies = ult, 0
        self.PORTS = list(ult.PORTS) + [TICKS]

    def read(self, a):
        if a == TICKS:
            self.jiffies += 1
            self.ult.tick()
            return self.jiffies & 255
        return self.ult.read(a)

    def write(self, a, b):
        self.ult.write(a, b)


@unittest.skipUnless(os.path.exists(PROBE), "no uci_probe.inc")
class UciProbe(unittest.TestCase):
    """The U64 kernel's boot check (src/kernel/uci_probe.inc): tty_on bit 2
    when the command interface is on and its network target answers."""

    def probe(self, ult, tty_on=0x80, ram_type=1):
        with tempfile.TemporaryDirectory() as d:
            src, cfg = os.path.join(d, "t.s"), os.path.join(d, "t.cfg")
            with open(src, "w") as f:
                f.write("ticks = $%02x\ntty_on = $02a7\nram_type = $0300\n"
                        ".segment \"CODE\"\n        jsr uci_probe\n        jmp $3ff0\n"
                        ".include \"%s\"\n" % (TICKS, PROBE))
            with open(cfg, "w") as f:
                f.write("MEMORY { RAM: start = $4000, size = $2000, file = %O; }\n"
                        "SEGMENTS { CODE: load = RAM, type = ro; }\n")
            # (in d: ca65 puts a source's directory before an absolute .include)
            subprocess.run(["ca65", "t.s", "-o", "t.o"], cwd=d, check=True)
            subprocess.run(["ld65", "-C", "t.cfg", "-o", "t.bin", "t.o"], cwd=d, check=True)
            code = open(os.path.join(d, "t.bin"), "rb").read()
        io = Clocked(ult)
        cpu = CPU(io, {0x3ff0: lambda c: True})
        cpu.m[0x4000:0x4000 + len(code)] = code
        cpu.m[0x02a7], cpu.m[0x0300] = tty_on, ram_type
        cpu.run(0x4000)
        self.jiffies = io.jiffies
        return cpu.m[0x02a7]

    def test_enabled(self):
        for ident in (0xc9, 0x49):
            ult = Identify(ident=ident)
            self.assertEqual(self.probe(ult), 0x84)
            self.assertEqual(ult.log, [b"\x03\x01"])
            self.assertEqual(ult.state, 0)                   # accepted: idle for ipaddr & co
        self.assertEqual(self.probe(Identify(), tty_on=0), 0x04)          # no serial card
        self.assertEqual(self.probe(Identify(), tty_on=0xc8), 0xcc)       # the Ultimate's modem too

    def test_slow_or_an_answer_left_over(self):
        self.assertEqual(self.probe(Identify(delay=40)), 0x84)
        self.assertEqual(self.probe(Identify(state=2)), 0x84)

    def test_off_or_no_ultimate(self):
        for ident in (0xff, 0x00):
            ult = Identify(ident=ident)
            self.assertEqual(self.probe(ult), 0x80)
            self.assertEqual((ult.log, self.jiffies), ([], 0))   # no wait at all

    def test_georam_is_left_alone(self):
        ult = Identify()
        self.assertEqual(self.probe(ult, ram_type=2), 0x80)
        self.assertEqual(ult.log, [])

    def test_no_network_target(self):
        ult = Identify(network=False)
        self.assertEqual(self.probe(ult), 0x80)
        self.assertEqual(ult.state, 0)

    def test_no_answer(self):
        for ult in (Identify(delay=None), Identify(delay=None, state=1)):
            self.assertEqual(self.probe(ult), 0x80)
            self.assertEqual(ult.state, 0)                   # the command taken back
            self.assertLess(self.jiffies, 2 * 125)           # (2 reads a jiffy here) about a second each


class Net(Ultimate):
    """The network target's sockets, with made-up hosts: `peers` maps
    (host, port) to "echo" (sends back what it gets), bytes (sent at once,
    then closed by the far end) or "refuse". OPEN takes `open_delay` sleeps
    (None: DNS never answers)."""

    def __init__(self, peers, open_delay=1, **kw):
        super().__init__([], **kw)
        self.peers, self.open_delay, self.socks, self.next = peers, open_delay, {}, 3

    def write(self, a, b):
        super().write(a, b)
        if a == 0xdf1c and b & 1 and self.cmd[1:2] == b"\x07":
            self.left = self.open_delay

    def done(self, k):
        """the far end has closed (once all it sent is read)"""
        return k["peer"] != "echo" and (not callable(k["peer"]) or k.get("answered"))

    def tick(self):
        if self.state != 1 or self.left is None:
            return
        self.left -= 1
        if self.left > 0:
            return
        c = self.cmd
        self.log.append(c)
        resp, stat = b"", b"21,UNKNOWN COMMAND"
        if c[:2] == b"\x03\x07":
            host = c[4:].split(b"\0")[0].decode()
            peer = self.peers.get((host, c[2] | c[3] << 8))
            if peer is None:
                stat = b"84,UNRESOLVED HOST"
            elif peer == "refuse":
                stat = b"11,ERROR ON CONNECT: 111"
            else:
                s, self.next = self.next, self.next + 1
                self.socks[s] = {"peer": peer, "req": b"",
                                 "rx": bytearray(peer if isinstance(peer, bytes) else b"")}
                resp, stat = bytes([s]), b"00,OK"
        elif c[:2] == b"\x03\x10" and len(c) == 5:
            k = self.socks.get(c[2])
            n = c[3] | c[4] << 8
            if k is None:
                stat = b"12,NOT OPEN"
            elif k["rx"]:
                data, k["rx"] = bytes(k["rx"][:n]), k["rx"][n:]
                resp, stat = bytes([len(data) & 255, len(data) >> 8]) + data, b"00,OK"
            elif self.done(k):
                del self.socks[c[2]]
                resp, stat = b"\0\0", b"01,CONNECTION CLOSED BY HOST"
            else:
                resp, stat = b"\xff\xff", b"02,NO DATA: 11"
        elif c[:2] == b"\x03\x11":
            k = self.socks.get(c[2])
            if k is None:
                resp, stat = b"\xff\xff", b"12,SEND ERROR: 9"
            else:
                if k["peer"] == "echo":
                    k["rx"] += c[3:]
                elif callable(k["peer"]) and not k.get("answered"):
                    k["req"] += c[3:]
                    if b"\r\n\r\n" in k["req"]:
                        k["rx"] += k["peer"](k["req"])
                        k["answered"] = True
                resp, stat = bytes([(len(c) - 3) & 255, (len(c) - 3) >> 8]), b"00,OK"
        elif c[:2] == b"\x03\x09":
            stat = b"00,OK" if self.socks.pop(c[2], None) is not None else b"12,ERROR ON CLOSE: 9"
        self.resp, self.stat, self.state, self.cmd = resp, stat, 2, b""


@unittest.skipUnless(LIB and os.path.exists(LIB), "needs a build (make)")
class UciNet(unittest.TestCase):
    """lib/ucinet.s, the U64 disk's TCP, against a model of the network
    target. Each routine is called from a jump table at ORG."""
    PID, OTHER = 5, 9
    OPEN, READ, WRITE, CLOSE, ERR = (ORG + 3 * i for i in range(5))
    BUF, HOST = 0x6000, 0x5f00

    @classmethod
    def setUpClass(cls):
        base, cls.sys = None, {}
        for l in open(os.path.join(ROOT, "include", "breadbin.inc"), encoding="utf-8"):
            m = re.match(r"SYS_BASE\s*=\s*\$(\w+)", l)
            if m:
                base = int(m.group(1), 16)
            m = re.match(r"(SYS_\w+)\s*=\s*SYS_BASE\s*(?:\+\s*3\*(\d+))?", l)
            if m:
                cls.sys[m.group(1)] = base + 3 * int(m.group(2) or 0)
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "t.s"), "w") as f:
                f.write(".import uci_open, uci_read, uci_write, uci_close, uci_err\n.segment \"CODE\"\n"
                        + "".join("        jmp %s\n" % n for n in
                                  ("uci_open", "uci_read", "uci_write", "uci_close", "uci_err")))
            subprocess.run(["ca65", "t.s", "-o", "t.o"], cwd=d, check=True)
            subprocess.run(["ld65", "-C", os.path.join(ROOT, "src", "prog.cfg"), "-S", str(ORG),
                            "-o", "t.prg", "t.o", LIB], cwd=d, check=True)
            cls.code = open(os.path.join(d, "t.prg"), "rb").read()
        assert cls.code[0] == 0x4c, "the jump table is not first"

    def machine(self, ult, tty_on=0x84, alive=()):
        self.ult, self.naps, self.alive = ult, 0, set(alive)

        def sleep(c):
            self.naps += 1
            ult.tick()
            c.a = c.x = c.y = 0xee

        def getpid(c):
            c.a = self.PID

        def kill(c):
            if c.a in self.alive:
                c.c = 0
            else:
                c.a, c.c = 3, 1         # ESRCH

        self.cpu = CPU(ult, {self.sys["SYS_SLEEP"]: sleep, self.sys["SYS_GETPID"]: getpid,
                             self.sys["SYS_KILL"]: kill, 0x3ff0: lambda c: True})
        self.cpu.m[ORG:ORG + len(self.code)] = self.code
        self.cpu.m[0x02a7] = tty_on

    def call(self, at, a=0, x=0, r0=0, r1=0):
        c = self.cpu
        c.a, c.x = a, x
        c.m[2], c.m[3], c.m[4], c.m[5] = r0 & 255, r0 >> 8, r1 & 255, r1 >> 8
        c.push(0x3f)                    # return to $3ff0
        c.push(0xef)
        c.run(at)
        return bool(c.c), c.a if c.c else c.a | c.x << 8     # (an error: A only)

    def open(self, host, port):
        self.cpu.m[self.HOST:self.HOST + len(host) + 1] = host.encode() + b"\0"
        return self.call(self.OPEN, port & 255, port >> 8, r0=self.HOST)

    def read(self, room=256):
        fail, n = self.call(self.READ, r0=self.BUF, r1=room)
        return fail, bytes(self.cpu.m[self.BUF:self.BUF + n]) if not fail else n

    def write(self, data):
        self.cpu.m[self.BUF:self.BUF + len(data)] = data
        return self.call(self.WRITE, r0=self.BUF, r1=len(data))

    def lock(self):
        return self.cpu.m[0x02ad], self.cpu.m[0x02ae]

    def test_a_connection(self):
        self.machine(Net({("echo.test", 23): "echo"}))
        self.assertFalse(self.open("echo.test", 23)[0])
        self.assertEqual(self.ult.log[0], b"\x03\x07\x17\x00echo.test\x00")
        self.assertEqual(self.lock(), (self.PID, 4))          # socket 3, + 1
        self.assertEqual(self.write(b"hello"), (False, 5))
        self.assertEqual(self.read(), (False, b"hello"))
        self.assertEqual(self.read(), (False, b""))            # nothing more yet
        self.assertEqual(self.write(b"abc"), (False, 3))
        self.assertEqual(self.read(2), (False, b"ab"))         # no more than the room
        self.assertEqual(self.read(), (False, b"c"))
        self.call(self.CLOSE)
        self.assertEqual(self.ult.log[-1], b"\x03\x09\x03")
        self.assertEqual((self.lock(), self.ult.socks, self.ult.state), ((0, 0), {}, 0))
        self.assertTrue(self.read()[0])                        # closed
        self.assertEqual(self.write(b"x"), (True, 32))         # EPIPE

    def test_the_far_end_closes(self):
        self.machine(Net({("bbs.test", 6400): b"WELCOME\r"}))
        self.assertFalse(self.open("bbs.test", 6400)[0])
        self.assertEqual(self.read(), (False, b"WELCOME\r"))
        self.assertTrue(self.read()[0])
        self.assertEqual(self.lock(), (self.PID, 0))
        self.call(self.CLOSE)
        self.assertEqual(self.lock(), (0, 0))
        self.assertEqual(self.ult.log[-1][:2], b"\x03\x10")    # nothing to close

    def test_big_reads_and_writes(self):
        self.machine(Net({("echo.test", 7): "echo"}))
        self.open("echo.test", 7)
        self.assertEqual(self.write(bytes(range(256)) * 4), (False, 892))
        fail, got = self.read(2000)
        self.assertEqual((fail, got), (False, (bytes(range(256)) * 4)[:892]))
        self.assertEqual(self.ult.log[-1], b"\x03\x10\x03" + bytes([893 & 255, 893 >> 8]))

    def test_errors(self):
        for host, port, err in (("nowhere.test", 23, 1), ("echo.test", 24, 1), ("closed.test", 23, 2)):
            self.machine(Net({("echo.test", 23): "echo", ("closed.test", 23): "refuse"}))
            self.assertEqual(self.open(host, port), (True, err))
            self.assertEqual((self.lock(), self.ult.state), ((0, 0), 0))

    def test_uci_disabled(self):
        self.machine(Net({("echo.test", 23): "echo"}), tty_on=0x80)
        self.assertEqual(self.open("echo.test", 23), (True, 5))
        self.assertEqual(self.ult.log, [])

    def test_dns_never_answers(self):
        self.machine(Net({}, open_delay=None))
        self.assertEqual(self.open("slow.test", 23), (True, 3))
        self.assertEqual((self.lock(), self.ult.state), ((0, 0), 0))   # taken back
        self.assertGreater(self.naps, 1700)
        self.assertLess(self.naps, 1900)                               # 30 s

    def test_one_process_at_a_time(self):
        ult = Net({("echo.test", 23): "echo"})
        self.machine(ult, alive=[self.OTHER])
        self.cpu.m[0x02ad], self.cpu.m[0x02ae] = self.OTHER, 8
        self.assertEqual(self.open("echo.test", 23), (True, 4))        # UE_BUSY
        self.assertEqual((self.lock(), ult.log), ((self.OTHER, 8), []))
        # it has gone (killed), its socket left open and a command running
        ult.socks[7] = {"peer": "echo", "rx": bytearray()}
        ult.state, ult.left = 1, None
        self.alive.clear()
        self.assertFalse(self.open("echo.test", 23)[0])
        self.assertEqual(ult.log[0], b"\x03\x09\x07")                  # its socket closed
        self.assertNotIn(7, ult.socks)
        self.assertEqual(self.lock()[0], self.PID)

    def test_open_again_closes_the_first(self):
        self.machine(Net({("echo.test", 23): "echo"}))
        self.open("echo.test", 23)
        self.assertFalse(self.open("echo.test", 23)[0])
        self.assertEqual(self.ult.log[1], b"\x03\x09\x03")
        self.assertEqual((list(self.ult.socks), self.lock()), ([4], (self.PID, 5)))

    def test_close_leaves_another_process_alone(self):
        self.machine(Net({}))
        self.cpu.m[0x02ad], self.cpu.m[0x02ae] = self.OTHER, 4
        self.call(self.CLOSE)
        self.assertEqual((self.lock(), self.ult.log), ((self.OTHER, 4), []))

    def test_error_texts(self):
        self.machine(Net({}))
        for code, text in ((1, "unknown host"), (2, "connection refused"), (3, "timed out"),
                           (4, "UCI busy"), (5, "UCI disabled"), (6, "UCI error"), (0, "UCI error")):
            p = self.call(self.ERR, code)[1]
            self.assertEqual(bytes(self.cpu.m[p:self.cpu.m.index(0, p)]).decode(), text)


if __name__ == "__main__":
    unittest.main()
