"""Tests for 0.4 features, run on the test image (tests/progs as /test)."""
import os
import re
import socket
import subprocess
import sys
import threading
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
from vicetest import Vice, free_port, scratch_file  # noqa: E402
import mkimage  # noqa: E402

# BB_SERIAL=up9600 (make test-up9600): the same tests on the UP9600 kernel;
# BB_SERIAL=u64 (make test-u64): on the U64 disk, whose line is the ACIA's
BUILD = os.environ.get("BB_SERIAL", "acia")
SERIAL = "acia" if BUILD == "u64" else BUILD
TTY_MODEM = 0xd0 if SERIAL == "up9600" else 0xc0   # tty_on of a modem line
IMAGE = os.path.join(ROOT, "build", {"up9600": "breadbin-up9600-test.d64",
                                     "u64": "breadbin-u64-test.d64"}.get(BUILD, "breadbin-test.d64"))
KLBL = {"up9600": "kernel-up9600.lbl", "u64": "kernel-u64.lbl"}.get(BUILD, "kernel.lbl")


def serial_args(port):
    """VICE options for the C64's serial line, its far end on TCP `port`: a
    SwiftLink at $DE00 (the ACIA build) or the userport RS-232 with the
    UP9600 wiring (BB_SERIAL=up9600)."""
    if SERIAL == "up9600":
        line = ["-userportdevice", "2", "-rsuserup9600", "-rsuserdev", "0", "-rsuserbaud", "9600"]
    else:
        line = ["-acia1", "-acia1base", "0xde00", "-acia1irq", "1", "-acia1mode", "1", "-myaciadev", "0"]
    return line + ["-rsdev1", "127.0.0.1:%d" % port, "-rsdev1baud", "9600"]


# the U64 disk's telnet, fetch and lmb use the Ultimate's command interface,
# not the modem: their modem tests are for the other disks
MODEM_NET = unittest.skipIf(BUILD == "u64", "the U64 disk's telnet, fetch and lmb use UCI "
                                            "(NetU64, tools/test_uci.py)")

# how fetch and lmb dial: Zimodem's syntax, or a WiFi SIXFOUR's (UP9600)
DIAL = b"ATDTexample.com:80\r" if SERIAL == "up9600" else b'ATDT"example.com:80"\r'


def copy_image(name, image=IMAGE):
    img = scratch_file(os.path.join(ROOT, "build", "%s-%d.d64" % (name, os.getpid())))
    with open(image, "rb") as f, open(img, "wb") as g:
        g.write(f.read())
    return img


def host_cat(img, path):
    return subprocess.run([sys.executable, os.path.join(ROOT, "tools", "mkimage.py"), "cat", img, path],
                          capture_output=True).stdout


class WriteBack(unittest.TestCase):

    def test_small_writes_are_fast_and_reach_the_disk_on_close(self):
        img = copy_image("wb")
        with Vice(img) as v:
            v.wait_shell()
            jiffies = int(v.run("/test/smallw /home/w", timeout=600))
            print("\nsmallw: 200 one-byte writes in %d jiffies" % jiffies)
        # write-through (0.3) took 11262 jiffies; write-back took 664 at
        # first and ~1550 now: most of it is the 2-second flushes while the
        # file is being written, and the fuller the disk, the longer they take
        self.assertLess(jiffies, 2000)
        want = bytes(0x61 | (n & 15) for n in range(200, 0, -1))
        self.assertEqual(host_cat(img, "/home/w"), want)

    def test_open_file_reaches_the_disk_after_a_few_seconds(self):
        img = copy_image("wbt")
        with Vice(img) as v:
            v.wait_shell()
            v.run("/test/writehold /home/h &")
            v.run("sleep 3")
            v.run("echo tick")
            self.assertEqual(v.run("sync"), "")
        self.assertEqual(host_cat(img, "/home/h"), b"held\n")


class Clock(unittest.TestCase):
    """The jiffy clock keeps time while the serial bus has interrupts off."""

    def test_no_ticks_lost_during_disk_io(self):
        lbl = KLBL
        with open(os.path.join(ROOT, "build", lbl)) as f:
            at = next(int(l.split()[1], 16) for l in f if l.split()[2:] == [".ticks"])

        def both(v):            # in one stop of the machine
            out = v._cmd("m %04x %04x" % (at, at + 2)) + v._cmd("sw", wait=0.3)
            v._cmd("x")
            m = re.search(r">C:%04x\s+(\w\w)\s+(\w\w)\s+(\w\w)" % at, out)
            return (int(m[3] + m[2] + m[1], 16),
                    int(re.search(r"Stopwatch:\s*(\d+)", out)[1]))

        with Vice(copy_image("clock")) as v:
            v.wait_shell()
            v.run("cd /bin")
            t0, c0 = both(v)
            v.run("cat as basic sh > /dev/null", timeout=300)
            t1, c1 = both(v)
        # CIA 1 timer A (timer B on UP9600): $4025 cycles per jiffy on PAL, $4295 on NTSC
        expected = (c1 - c0) / (0x4295 if "-ntsc" in os.environ.get("VICEFLAGS", "") else 0x4025)
        self.assertGreater((t1 - t0) / expected, 0.99)


class Shell(unittest.TestCase):
    """$?, && and ||, 2> and 2>&1, history (cursor up/down), completion."""

    @classmethod
    def setUpClass(cls):
        cls.v = Vice(copy_image("shell"))
        cls.v.wait_shell()

    @classmethod
    def tearDownClass(cls):
        cls.v.close()

    def run_(self, cmd):
        return self.v.run(cmd)

    def test_exit_status(self):
        self.assertEqual(self.run_("echo hi; echo $?"), "hi\n0")
        self.assertTrue(self.run_("cat /nope; echo $?").endswith("\n1"))
        self.assertEqual(self.run_("cd /nope; echo $?").splitlines()[-1], "1")

    def test_and_or(self):
        self.assertEqual(self.run_("echo a && echo b"), "a\nb")
        self.assertNotIn("yes", self.run_("cat /nope && echo yes"))
        self.assertTrue(self.run_("cat /nope || echo no").endswith("no"))
        self.assertEqual(self.run_("echo a || echo b"), "a")
        self.assertTrue(self.run_("cat /x && echo y || echo z").endswith("z"))

    def test_stderr_redirect(self):
        self.assertEqual(self.run_("cat /nope 2> /home/err"), "")
        self.assertIn("no such file", self.run_("cat /home/err"))
        self.assertEqual(self.run_("cat /nope 2>&1 | wc").split()[0], "1")
        self.run_("rm /home/err")

    def test_pipe_and_underscore_keys(self):
        # a C64 types | as shift+minus ($dd); VICE's symbolic keyboard mapping
        # sends a PC's | as shift+pound ($a9) and _ as the underscore graphic
        # ($a4): the console must take them all
        self.v.type("clear\n")
        self.v.wait_for("$")
        self.v._cmd("keybuf echo a\\xa4b \\xa9 wc\\x0d")
        self.v._cmd("x")
        s = self.v.wait_for(" 1 ", after="$ echo a_b | wc")
        self.assertIn("1      1      4", s)

    def test_history(self):
        def keys(*ks):
            for k in ks:
                self.v._cmd("keybuf \\x%02x" % k)
                self.v._cmd("x", wait=0.5)
        UP, DOWN, RET = 0x91, 0x11, 0x0d
        self.v.type("clear\n")
        self.v.wait_for("$")
        self.v.type("echo first\n")
        self.v.wait_for("first", after="$ echo first")
        self.v.type("echo second\n")
        self.v.wait_for("second", after="$ echo second")
        keys(UP, UP, RET)                       # newest first: second, first
        self.v.wait_for("first", after="$ echo second\nsecond\n/ $ echo first")
        keys(UP, UP, UP, DOWN, RET)             # first, second, first; down: second
        s = self.v.wait_for("second", after="first\n/ $ echo second")
        self.assertTrue(s.rstrip().endswith("second\n/ $"), s)

    def test_complete(self):
        # CTRL-I (TAB) completes the word before the cursor: a command name
        # from /bin (also after a |), a file name, '/' after a directory;
        # with several matches it types what they share, and a second TAB
        # lists them
        def tab():
            self.v._cmd("keybuf \\x09")
            self.v._cmd("x", wait=0.5)
        self.v.type("clear\n")
        self.v.wait_for("$")
        self.v.type("whoa")
        tab()
        self.v.type("\n")
        self.v.wait_for("root", after="$ whoami")
        self.v.type("echo hi | hexd")
        tab()
        self.v.type("\n")
        self.v.wait_for("68 69", after="$ echo hi | hexdump")
        self.v.type("clear\n")
        self.v.wait_for("$")
        self.v.type("echo /ho")
        tab()
        self.v.type("\n")
        self.v.wait_for("/home/", after="$ echo /home/\n")
        self.v.type("echo /home/user/h")
        tab()                                   # hello.bas, hello.s: "hello."
        tab()                                   # lists them
        s = self.v.wait_for("$ echo /home/user/hello.", after="hello.bas")
        listing = [l for l in s.splitlines() if "hello.bas" in l][-1]
        self.assertEqual(sorted(listing.split()), ["hello.bas", "hello.s"])
        self.v.type("s")
        tab()
        self.v.type("\n")
        self.v.wait_for("$ echo /home/user/hello.s\n/home/user/hello.s")

class Restore(unittest.TestCase):
    """An NMI (RESTORE) kills a foreground program even with interrupts off."""

    def test_nmi_kills_a_hung_program(self):
        with Vice(copy_image("nmi")) as v:
            v.wait_shell()
            self.assertEqual(v.run("/test/hang; echo $?", timeout=60), "137")   # 128 + SIGKILL
            self.assertEqual(v.run("echo alive"), "alive")
            self.assertNotIn("hang", v.run("ps"))


class Fsck(unittest.TestCase):

    def test_clean_disks(self):
        with Vice(copy_image("fsck0"), reu=True) as v:
            v.wait_shell()
            self.assertEqual(v.run("fsck", timeout=300), "clean")
            self.assertEqual(v.run("fsck /tmp", timeout=300), "clean")

    def test_finds_and_repairs_damage(self):
        img = copy_image("fsck1")
        with open(img, "rb") as f:
            im = mkimage.Image(f.read())
        fs = mkimage.FS(im)
        motd = fs.lookup("/etc/motd")
        ino = fs.read_inode(motd)
        ino["nlink"] = 3                                    # wrong link count
        ino["mtime"], ino["ctime"] = 1700000000, 1700000001 # must survive fsck -f
        fs.write_inode(motd, ino)
        orphan = fs.alloc_inode(mkimage.T_FILE)             # in no directory
        fs.write_file(orphan, b"lost data\n")
        leaked = fs.alloc_block()                           # marked used, owned by nothing
        rd = fs.read_inode(fs.lookup("/home/user/readme"))
        fs.set_used(rd["direct"][0], False)                 # in use, marked free
        home = fs.lookup("/home")
        free_ino = fs.alloc_inode(mkimage.T_FILE)
        fs.dir_add(home, b"ghost", free_ino)                # an entry to a free inode
        g = fs.read_inode(free_ino)
        g["type"] = mkimage.T_FREE
        fs.write_inode(free_ino, g)
        with open(img, "wb") as f:
            f.write(im.data)
        with Vice(img) as v:
            v.wait_shell()
            out = v.run("fsck", timeout=300)
            self.assertIn("inode %d: links 3, should be 1" % motd, out)
            self.assertIn("inode %d: in no directory" % orphan, out)
            self.assertIn("block %d: marked used, not in use" % leaked, out)
            self.assertIn("block %d: in use, marked free" % rd["direct"][0], out)
            self.assertIn("entry ghost -> free inode %d" % free_ino, out)
            self.assertTrue(out.endswith("5 problems"), out)
            self.assertIn("fixed", v.run("fsck -f", timeout=300))
            self.assertEqual(v.run("fsck", timeout=300), "clean")
            self.assertIn("welcome", v.run("cat /etc/motd"))
            self.assertNotIn("ghost", v.run("ls /home"))
        with open(img, "rb") as f:
            after = mkimage.FS(mkimage.Image(f.read())).read_inode(motd)
        self.assertEqual((after["nlink"], after["mtime"], after["ctime"]), (1, 1700000000, 1700000001))


class BigRAMDisk(unittest.TestCase):
    """A 2 MB REU: /tmp gets all of it but the 3 banks that keep a copy of
    drive 8 and the 128 pages of the swap area: 7296 blocks (four bitmap
    blocks)."""

    def test_full_size_tmp(self):
        with Vice(copy_image("reu2m"), extra=["-reu", "-reusize", "2048"]) as v:
            v.wait_shell()
            tmp = next(l for l in v.run("df").splitlines() if l.endswith("/tmp"))
            self.assertEqual(tmp.split()[0], "7296", tmp)
            v.run("cd /tmp")
            v.run("cp /bin/as a")                       # 23 blocks
            v.run("cat a a a a a a a a > b")
            v.run("cat b a > c")
            for i in range(16):                         # 16 x 207 blocks: past block 2048
                v.run("cp c c%d" % i, timeout=180)
            used = int(next(l for l in v.run("df").splitlines() if l.endswith("/tmp")).split()[1])
            self.assertGreater(used, 2200)
            self.assertEqual(v.run("wc c15"), v.run("wc c").replace(" c", " c15"))
            self.assertEqual(v.run("fsck /tmp", timeout=300), "clean")
            v.run("rm c0")
            self.assertEqual(v.run("fsck /tmp", timeout=300), "clean")


class DriveCopyInREU(unittest.TestCase):
    """With an REU, drive 8's blocks are read from the drive once."""

    def test_second_read_comes_from_the_reu(self):
        img = copy_image("dc")
        with Vice(img, reu=True) as v:
            v.wait_shell()
            v.run("cd /bin")
            first = int(v.run("/test/readtime as basic edit", timeout=300))
            second = int(v.run("/test/readtime as basic edit", timeout=300))
            print("\nreadtime: first %d, second %d jiffies" % (first, second))
            self.assertLess(second * 4, first)
            v.run("cp as /home/x")                      # writes reach the copy too
            v.run("cat basic edit > /dev/null")
            self.assertEqual(v.run("wc /home/x"), v.run("wc as").replace(" as", " /home/x"))
            v.run("sync")
        self.assertEqual(host_cat(img, "/home/x"), host_cat(img, "/bin/as"))


class FastLoader(unittest.TestCase):
    """Drive 8 sends sectors with Breadbin's drive code, not the KERNAL protocol."""

    def test_reads_are_faster(self):
        img = copy_image("fast")
        with Vice(img, extra=["-drive9type", "1541", "-9", copy_image("fast9")]) as v:
            v.wait_shell()                              # (a second drive on the bus)
            v.run("cd /bin")
            t = int(v.run("/test/readtime as basic edit", timeout=600))
            print("\nreadtime without an REU: %d jiffies (0.3: 3262)" % t)
            # 0.3 (KERNAL-speed transfer): 3262; drive code: ~1750. The rest is
            # disk rotation: a file's blocks sit on consecutive sectors
            self.assertLess(t, 2200)
            v.run("cp as /home/x")
            self.assertEqual(v.run("wc /home/x"), v.run("wc as").replace(" as", " /home/x"))
            v.run("sync")
        self.assertEqual(host_cat(img, "/home/x"), host_cat(img, "/bin/as"))


class Tools(unittest.TestCase):
    """tee, tail and sort."""

    @classmethod
    def setUpClass(cls):
        cls.v = Vice(copy_image("tools"))
        cls.v.wait_shell()
        with open(os.path.join(ROOT, "rootfs", "etc", "help")) as f:
            cls.help = f.read().splitlines()

    @classmethod
    def tearDownClass(cls):
        cls.v.close()

    def test_tee(self):
        counts = self.v.run("wc /etc/help").replace(" /etc/help", "")
        self.assertEqual(self.v.run("cat /etc/help | tee /home/t1 | wc"), counts)
        self.assertEqual(self.v.run("wc /home/t1"), counts + " /home/t1")
        self.assertEqual(self.v.run("echo more | tee -a /home/t1"), "more")
        self.assertEqual(self.v.run("tail -1 /home/t1"), "more")
        self.v.run("rm /home/t1")

    def test_tail(self):
        self.assertEqual(self.v.run("tail -3 /etc/help").splitlines(), self.help[-3:])
        self.assertEqual(self.v.run("tail /etc/help").splitlines(), self.help[-10:])
        self.assertEqual(self.v.run("cat /etc/help | tail -2").splitlines(), self.help[-2:])

    def test_tail_past_the_ring(self):
        # inputs of 2 KB (the ring) and more: the ring wraps, at its exact size too
        for name in ("lines300", "ring2048", "ring2049"):
            with open(os.path.join(ROOT, "tests", "data", name + ".txt")) as f:
                lines = f.read().splitlines()
            for n in (1, 2, 10):
                path = "/test/%s.txt" % name
                self.assertEqual(self.v.run("tail -%d %s" % (n, path)).splitlines(), lines[-n:],
                                 "tail -%d %s" % (n, path))
            self.assertEqual(self.v.run("cat %s | tail -3" % path).splitlines(), lines[-3:])
        self.assertEqual(self.v.run("echo still here"), "still here")

    def test_seek(self):
        self.v.run("echo abcdefghijklmnop > /home/s")     # 17 bytes with the newline
        self.assertEqual(self.v.run("/test/seek /home/s").splitlines(),
                         ["fgh", "13", "nop", "einval", "einval"])
        self.v.run("rm /home/s")

    def test_sort(self):
        want = sorted(self.help)
        self.assertEqual(self.v.run("sort /etc/help").splitlines(), want)
        self.assertEqual(self.v.run("cat /etc/help | sort -r").splitlines(), want[::-1])


class Touch(unittest.TestCase):
    """touch."""

    @classmethod
    def setUpClass(cls):
        cls.v = Vice(copy_image("touch"))
        cls.v.wait_shell()

    @classmethod
    def tearDownClass(cls):
        cls.v.close()

    def test_new_file(self):
        self.assertEqual(self.v.run("touch /home/t1 ; echo $?"), "0")
        self.assertRegex(self.v.run("ls -l /home/t1"), r"^-     0 \d\d-\d\d-\d\d \d\d:\d\d /home/t1$")
        self.v.run("rm /home/t1")

    def test_several_names(self):
        self.v.run("touch /home/t2 /home/t3")
        self.assertEqual(self.v.run("ls /home/t2"), "/home/t2")
        self.assertEqual(self.v.run("ls /home/t3"), "/home/t3")
        self.v.run("rm /home/t2 /home/t3")

    def test_existing_file_gets_the_time(self):
        self.v.run("date 2030-05-06 07:08:09")
        self.v.run("echo hi > /home/t4")
        self.v.run("date 2031-01-02 03:04:05")
        self.assertIn("30-05-06 07:", self.v.run("ls -l /home/t4"))
        self.assertEqual(self.v.run("touch /home/t4 ; echo $?"), "0")
        self.assertIn("31-01-02 03:", self.v.run("ls -l /home/t4"))
        self.assertEqual(self.v.run("cat /home/t4"), "hi")
        self.v.run("rm /home/t4")

    def test_directory_and_device(self):
        self.assertEqual(self.v.run("touch /home ; echo $?"), "0")
        self.assertEqual(self.v.run("touch /dev/null ; echo $?"), "0")

    def test_bad_path_goes_on(self):
        out = self.v.run("touch /x/y /home/t5 ; echo $?")
        self.assertIn("no such file", out.replace("\n", ""))
        self.assertEqual(out.splitlines()[-1], "1")
        self.assertEqual(self.v.run("ls /home/t5"), "/home/t5")
        self.v.run("rm /home/t5")

    def test_usage(self):
        self.assertEqual(self.v.run("touch ; echo $?"), "usage: touch name...\n1")


class Times(unittest.TestCase):
    """The clock, file times (format 2), date, ls -l and stat. VICE runs in
    warp mode, so emulated time runs faster than the test's: the checks
    allow for minutes passing between commands."""

    @classmethod
    def setUpClass(cls):
        cls.img = copy_image("times")
        cls.v = Vice(cls.img)
        cls.v.wait_shell()
        cls.first_date = cls.v.run("date")

    @classmethod
    def tearDownClass(cls):
        cls.v.close()

    def date_after(self, setting, wait):
        self.v.run("date " + setting)
        time.sleep(wait)
        return self.v.run("date")

    def test_clock_starts_from_the_disk(self):
        # mkimage puts the build time in last_time; the clock starts there
        year = time.localtime().tm_year
        self.assertTrue(Times.first_date.startswith(str(year)), Times.first_date)

    def test_host_times_on_the_image(self):
        st = os.stat(os.path.join(ROOT, "build", "troot.all", "etc", "motd"))   # what the test image was built from
        want = time.strftime("%y-%m-%d %H:%M", time.localtime(st.st_mtime))
        self.assertIn(want, self.v.run("ls -l /etc/motd"))

    def test_leap_day_and_new_month(self):
        self.assertTrue(self.v.run("date 2024-02-29 23:59:58").startswith("2024-02-29 23:59:5"))
        self.assertTrue(self.date_after("2024-02-29 23:59:59", 3).startswith("2024-03-01 00:"))

    def test_new_year(self):
        self.assertTrue(self.date_after("2025-12-31 23:59:59", 3).startswith("2026-01-01 00:"))

    def test_2100_is_not_a_leap_year(self):
        self.assertIn("usage", self.v.run("date 2100-02-29"))
        self.assertTrue(self.date_after("2100-02-28 23:59:59", 3).startswith("2100-03-01 00:"))

    def test_1970_and_bad_input(self):
        self.assertTrue(self.v.run("date 1970-01-01 00:00").startswith("1970-01-01 00:00:0"))
        for bad in ("1969-12-31", "2026-13-01", "2026-04-31", "24:00", "12:60", "12:00:60", "2026-1-1x"):
            self.assertIn("usage", self.v.run("date " + bad), bad)

    def test_date_keeps_the_other_half(self):
        self.v.run("date 2027-03-04 05:06:07")
        self.assertTrue(self.v.run("date 08:09").startswith("2027-03-04 08:09:0"))
        self.assertTrue(self.v.run("date 2028-01-02").startswith("2028-01-02 08:"))

    def test_stat_shows_both_times(self):
        self.v.run("date 2029-08-09 10:11:12")
        self.v.run("echo x > /home/st")
        out = self.v.run("stat /home/st")
        self.assertRegex(out, r"modify: 2029-08-09 10:\d\d:\d\d")
        self.assertRegex(out, r"change: 2029-08-09 10:\d\d:\d\d")
        self.v.run("rm /home/st")

    def test_copy_gets_the_current_time_move_keeps_it(self):
        self.v.run("date 2032-02-03 04:05:06")
        self.v.run("echo y > /home/cm")
        self.v.run("date 2033-03-04 05:06:07")
        self.v.run("cp /home/cm /home/cm2")
        self.v.run("mv /home/cm /home/cm3")
        self.assertIn("33-03-04 05:", self.v.run("ls -l /home/cm2"))
        self.assertIn("32-02-03 04:0", self.v.run("ls -l /home/cm3"))
        self.v.run("rm /home/cm2 /home/cm3")

    def test_ls_line_fits_40_columns(self):
        self.v.run("echo z > /home/abcdefghijklmn")
        line = self.v.run("ls -l /home").splitlines()
        self.assertTrue(all(len(l) <= 40 for l in line), line)
        self.v.run("rm /home/abcdefghijklmn")


class TimeAcrossReboot(unittest.TestCase):
    """last_time keeps the clock from going backwards across a reboot."""

    def test_clock_survives_reboot(self):
        img = copy_image("reboot")
        with Vice(img) as v:
            v.wait_shell()
            v.run("date 2040-06-07 08:09:10")
            v.run("echo t > /home/r")         # an inode change: saves the clock
            v.run("sync")
        with open(img, "rb") as f:
            fs = mkimage.FS(mkimage.Image(f.read()))
        self.assertGreaterEqual(fs.last_time(), fs.read_inode(fs.lookup("/home/r"))["mtime"] - 255)
        with Vice(img) as v:
            v.wait_shell()
            out = v.run("date")[:19]
        # moved up to the next 256 s step past last_time (1 to 256 s later),
        # plus the boot (VICE runs in warp mode: emulated time runs fast)
        self.assertGreaterEqual(out, "2040-06-07 08:09:11")
        self.assertLessEqual(out, "2040-06-07 08:20:00")


class Edit(unittest.TestCase):
    """edit: where the text ends, what a key redraws, files too big, ^K."""

    LINE = b"0123456789" * 5 + b"\n"                   # 51 bytes
    FILES = {
        "ends": LINE * 5 + b"zzz",                      # 258 bytes; 255 after 3 DELs
        "lines": b"one\ntwo\nthree\nfour\n",
        "kill": b"one\ntwo\nthree",
        "big": (b"x" * 99 + b"\n") * 84 + b"y" * 47 + b"\n",   # 8,448: 8 KB and a page
    }

    @classmethod
    def setUpClass(cls):
        img = copy_image("edit")
        with open(img, "rb") as f:
            image = mkimage.Image(f.read())
        fs = mkimage.FS(image)
        home = fs.lookup("/home")
        for name, data in cls.FILES.items():
            fs.create(home, name.encode(), data)
        with open(img, "wb") as f:
            f.write(image.data)
        cls.v = Vice(img)
        cls.v.wait_shell()

    @classmethod
    def tearDownClass(cls):
        cls.v.close()

    def until(self, pred, timeout=30):
        end = time.time() + timeout
        while time.time() < end:
            s = self.v.screen_lines()
            if pred(s):
                return s
            time.sleep(0.1)
        self.fail("timed out:\n" + "\n".join(self.v.screen_lines()))

    def setUp(self):
        if "edit:" in self.v.screen_lines()[24]:      # a failed test left edit open
            self.quit()

    def keys(self, *codes):
        self.v._cmd("keybuf " + "".join("\\x%02x" % c for c in codes))
        self.v._cmd("x")

    def open(self, name):
        self.v.type("clear\nedit /home/%s\n" % name)
        return self.until(lambda s: ("/home/" + name) in s[24])

    def quit(self):
        self.keys(0x18)                                 # ^X
        s = self.until(lambda s: Vice.PROMPT.match(s[0]) or "unsaved" in s[24])
        if not Vice.PROMPT.match(s[0]):
            self.keys(0x18)                             # again, to drop the changes
            self.until(lambda s: Vice.PROMPT.match(s[0]))   # edit clears the screen

    def size(self, name):
        return int(self.v.run("ls -l /home/" + name).split()[1])

    def test_nothing_drawn_past_the_end(self):
        # 255 bytes end past a page boundary unless the text starts on one, and
        # the deleted "zzz" stays in memory just past the end.
        self.open("ends")
        self.keys(0x11, 0x11, 0x11, 0x11, 0x11)         # down to "zzz"
        self.keys(0x1D, 0x1D, 0x1D, 0x14, 0x14, 0x14)   # to its end, DEL x3
        s = self.until(lambda s: "*" in s[24] and s[4] and "z" not in s[5])
        self.assertEqual([l for l in s[:24] if l], [self.LINE[:39].decode()] * 5)
        self.quit()

    def test_cursor_keys_redraw_nothing(self):
        self.open("lines")
        self.v._cmd("> 0590 2a")                        # a '*' on row 10, col 0
        self.v._cmd("> 07e6 2a")                        # and at the status line's end
        self.v._cmd("x")
        self.keys(0x1D, 0x11)                           # right, down
        time.sleep(1)
        s = self.v.screen_lines()
        self.assertEqual(s[10], "*")
        self.assertTrue(s[24].endswith("*"), s[24])
        self.keys(ord("A"))                             # typing redraws the text,
        self.until(lambda s: s[10] == "" and "*" in s[24] and not s[24].endswith("*"))
        self.quit()

    def test_ctrl_l_redraws_everything(self):
        # what a background job might print over the screen: gone after ^L
        self.open("lines")
        self.v._cmd("> 0428 2a")                        # over "two" (row 1)
        self.v._cmd("> 0590 2a")                        # an empty row (10)
        self.v._cmd("> 07e6 2a")                        # the status line's end
        self.v._cmd("x")
        self.keys(0x0C)                                 # ^L
        s = self.until(lambda s: s[1] == "two" and s[10] == "" and not s[24].endswith("*"))
        self.assertEqual(s[:4], ["one", "two", "three", "four"])
        self.quit()

    def test_a_file_over_8_kb_is_refused(self):
        self.v.type("clear\nedit /home/big; echo $?\n")
        s = self.until(lambda s: s[2] == "1" or "edit:" in s[24])   # (or it opened)
        self.assertEqual(s[1:3], ["edit: file too big", "1"])
        self.assertEqual(self.size("big"), 8448)

    def test_line_kill(self):
        self.open("kill")
        self.keys(0x11, 0x0B)                           # down, ^K: "two"
        self.until(lambda s: s[1] == "three")
        self.keys(0x0B)                                 # the last line, no newline
        self.until(lambda s: s[1] == "")
        self.keys(0x0B)                                 # an empty last line
        self.keys(0x0F)                                 # ^O
        self.until(lambda s: "saved" in s[24])
        self.quit()
        self.assertEqual(self.v.run("wc /home/kill").split()[:3], ["1", "1", "4"])


class Swap(unittest.TestCase):
    """With an REU, processes that aren't running go to the REU when the
    pool runs out: four 41-page memhogs at once (186 pages with sh and init,
    in a 125-page pool) all keep their memory."""

    def hogs(self, v, n, rounds, out):
        for i in range(1, n + 1):
            v.run("/test/memhog %d > %s/h%d &" % (rounds, out, i))
        self.assertEqual(v.run("ps").count("memhog"), n)     # all alive at once

    def test_more_than_the_pool(self):
        with Vice(copy_image("swap"), reu=True) as v:
            v.wait_shell()
            tmp = next(l for l in v.run("df").splitlines() if l.endswith("/tmp"))
            self.assertEqual(tmp.split()[0], "1152", tmp)    # 5 banks, less 128 blocks
            self.hogs(v, 3, 100, "/tmp")              # (warp: ~1 min)
            self.assertEqual(v.run("/test/memhog", timeout=300).splitlines()[0], "ok")
            end = time.time() + 300
            while time.time() < end:                         # (skip "[n] done" notices)
                out = [w for w in v.run("cat /tmp/h1 /tmp/h2 /tmp/h3").split() if w in ("ok", "bad")]
                if len(out) == 3:
                    break
                time.sleep(2)
            self.assertEqual(out, ["ok"] * 3)
            self.assertEqual(v.run("echo still here"), "still here")
            self.assertEqual(v.run("fsck /tmp", timeout=300), "clean")

    def test_without_an_reu_the_pool_is_the_limit(self):
        with Vice(copy_image("noswap")) as v:
            v.wait_shell()
            self.hogs(v, 2, 100, "/home")
            self.assertIn("out of memory", v.run("/test/memhog 1", timeout=120))


class InodeAlloc(unittest.TestCase):
    """New inodes are looked for after the last one handed out, and the
    search wraps around (#4): a full table still fills to the last inode,
    and one freed behind the search is found again."""

    def test_fill_free_and_wrap(self):
        with Vice(copy_image("inodes"), reu=True) as v:
            v.wait_shell()
            v.run("cd /tmp")
            free = int(next(l for l in v.run("df").splitlines() if l.endswith("/tmp")).split()[3])
            self.assertEqual(v.run("/test/mkfiles a", timeout=600), str(free))
            self.assertEqual(v.run("/test/mkfiles b"), "0")           # full
            v.run("rm a00")                                            # behind the search
            self.assertEqual(v.run("/test/mkfiles c"), "1")
            self.assertEqual(v.run("ls c00"), "c00")
            self.assertEqual(v.run("fsck /tmp", timeout=300), "clean")


class SerialPeer:
    """The far end of the C64's serial line (serial_args: a SwiftLink, or the
    userport with BB_SERIAL=up9600): VICE connects to this TCP server when
    Breadbin turns DTR on.

    `answers` maps bytes the C64 sends to the reply, sent at once (the boot
    probe waits only ~0.4 s of C64 time, a few ms in warp mode): e.g.
    {b"AT\\r": b"OK\\r\\n"} plays a modem, {b"\\x1b[5n": b"\\x1b[0n"} an ANSI terminal."""

    def __init__(self, answers=None):
        self.srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.srv.bind(("127.0.0.1", 0))
        self.srv.listen(1)
        self.port = self.srv.getsockname()[1]
        self.conn = None
        self.buf = b""
        self.lock = threading.Lock()
        self.answers = answers or {}
        self.pending = b""
        self.opened = 0         # times VICE opened the line again

    def vice_args(self):
        return serial_args(self.port)

    def accept(self, timeout=120):
        self.srv.settimeout(timeout)
        self.conn, _ = self.srv.accept()
        threading.Thread(target=self._rx, daemon=True).start()

    def _rx(self):
        while True:
            try:
                d = self.conn.recv(4096)
            except OSError:
                d = b""
            if not d:
                # VICE's userport line opens with the first write to the port
                # and closes at the machine's reset: the one that counts is
                # the last (the ACIA's opens once, with DTR)
                if SERIAL != "up9600" or not self._again():
                    return
                continue
            with self.lock:
                self.buf += d
            self.pending += d
            for ask, reply in self.answers.items():
                if ask in self.pending:
                    self.conn.sendall(reply)
                    self.pending = b""

    def _again(self):
        try:
            self.srv.settimeout(None)
            self.conn, _ = self.srv.accept()
        except OSError:
            return False
        self.opened += 1
        return True

    def text(self):
        with self.lock:
            return self.buf.decode("latin-1")

    def mark(self):
        return len(self.text())

    def wait_for(self, s, since=0, timeout=90):
        """Wait until `s` came over the line after position `since`; return
        the position just after it."""
        deadline = time.time() + timeout
        while time.time() < deadline:
            t = self.text()
            i = t.find(s, since)
            if i >= 0:
                return i + len(s)
            time.sleep(0.3)
        raise TimeoutError("%r not on the serial line:\n%s" % (s, self.text()[since:][-800:]))

    def send(self, s):
        for ch in s:                  # one at a time, as a person types
            self.conn.sendall(ch.encode("latin-1"))
            time.sleep(0.02)

    def close(self):
        for s in (self.conn, self.srv):
            try:
                if s:
                    s.close()
            except OSError:
                pass


# the modem in an Ultimate 64 or Ultimate-II (1541ultimate, modem.cc): its
# answers are CR text CR, and ATI has no OK
ULTIMATE = {b"AT\r": b"AT\r\rOK\r",
            b"ATI\r": b"ATI\r\rULTIMATE-II MODEM EMULATION LAYER\rMADE BY GIDEON\rVERSION V1.1\r"}


@unittest.skipUnless(BUILD == "u64", "the U64 disk")
class UciBoot(unittest.TestCase):
    """The U64 kernel looks for the Ultimate's command interface at boot
    (src/kernel/uci_probe.inc; the enabled case is in tools/test_uci.py).
    VICE has none: the boot says so and tty_on bit 2 stays clear."""

    def test_disabled_in_vice(self):
        with Vice(copy_image("uci"), reu=True) as v:
            v.wait_for("uci: disabled (command interface off)")
            v.wait_shell()
            self.assertEqual(v.mem(0x02a7, 0x02a7)[0] & 0x04, 0)


@unittest.skipIf(SERIAL == "up9600", "the ACIA's modem probe (a UP9600 line is a modem by construction)")
class SerialNoPeer(unittest.TestCase):
    """A SwiftLink whose line goes nowhere (VICE with nothing listening on
    its TCP port): the modem probe must give up, not hang the boot."""

    def test_boots_without_a_listener(self):
        port = free_port()          # nothing listens here
        # VICE then opens "127.0.0.1:<port>" as a file in the current directory
        self.addCleanup(lambda: os.path.exists("127.0.0.1:%d" % port) and os.remove("127.0.0.1:%d" % port))
        args = serial_args(port)
        with Vice(copy_image("nopeer"), reu=True, extra=args) as v:
            v.wait_shell()
            self.assertEqual(v.mem(0x02a7, 0x02a7)[0], 0x80)   # tty_on: a card, no modem
            self.assertEqual(v.run("echo ok"), "ok")


@unittest.skipIf(SERIAL == "up9600", "the ACIA's modem probe (a UP9600 line is a modem by construction)")
class LineProbe(unittest.TestCase):
    """The boot asks what is on the line (modem_probe in tty.s): ESC [ 5 n
    for an ANSI terminal, then AT for a Hayes modem. The peers here answer
    at once; real tcpser answers too slowly for warp mode (it is detected
    at normal speed)."""

    def boot(self, name, answers):
        peer = SerialPeer(answers)
        self.addCleanup(peer.close)
        v = Vice(copy_image(name), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        v.wait_shell()
        time.sleep(3)
        return v, peer

    def test_a_modem_is_found(self):
        # tcpser echoes in command mode: the echo of ESC [ 5 n isn't ESC [ 0 n
        v, peer = self.boot("modem", {b"\x1b[5n": b"\x1b[5n", b"AT\r": b"AT\r\r\nOK\r\n"})
        self.assertEqual(v.mem(0x02a7, 0x02a7)[0], TTY_MODEM)   # card and modem
        self.assertNotIn("login:", peer.text())             # no login on a modem line

    def test_an_ultimates_modem_is_found(self):
        v, peer = self.boot("ultimate", ULTIMATE)
        self.assertEqual(v.mem(0x02a7, 0x02a7)[0], 0xc8)   # card, modem, Ultimate
        self.assertNotIn("login:", peer.text())

    def test_another_modem_is_not_an_ultimate(self):
        # a name that starts like it, and an answer longer than the flush
        v, peer = self.boot("notult", {b"AT\r": b"OK\r\n", b"ATI\r":
                                       b"ULTIMA ONLINE\r\n" + b"sdk=2.2.2 chipid=1\r\n" * 12 + b"OK\r\n"})
        self.assertEqual(v.mem(0x02a7, 0x02a7)[0], 0xc0)
        self.assertNotIn("login:", peer.text())

    def test_an_ansi_terminal_is_found(self):
        v, peer = self.boot("ansiterm", {b"\x1b[5n": b"\x1b[0n"})
        self.assertEqual(v.mem(0x02a7, 0x02a7)[0], 0xa0)   # card and ANSI terminal
        self.assertNotIn("AT", peer.text())                 # AT never reaches its screen
        peer.wait_for("login:")

    def test_a_silent_listener_gets_a_plain_card(self):
        v, peer = self.boot("silent", {})
        self.assertEqual(v.mem(0x02a7, 0x02a7)[0], 0x80)
        self.assertIn("\x1b[5n", peer.text())
        self.assertIn("AT\r", peer.text())
        peer.wait_for("login:")


@unittest.skipUnless(SERIAL == "up9600", "the UP9600 build")
class Up9600Detect(unittest.TestCase):
    """The UP9600 kernel finds the interface with Dallmann's probe (PB7
    pulses reach CNT2 only through the cable's L-6 bridge): with it the line
    is a modem by construction (tty_on $D0: card, modem, UP9600); without
    it there is no /dev/ttyS0."""

    def test_found(self):
        peer = SerialPeer()
        self.addCleanup(peer.close)
        v = Vice(copy_image("up_found"), extra=peer.vice_args())
        self.addCleanup(v.close)
        v.wait_shell()
        self.assertEqual(v.mem(0x02a7, 0x02a7)[0], 0xd0)
        self.assertEqual(v.mem(0x02a8, 0x02a8)[0], 0x00)   # TTY_ST: DCD, DSR "on"
        self.assertEqual(v.run("echo ok"), "ok")

    def test_not_found(self):
        with Vice(copy_image("up_none")) as v:
            v.wait_shell()
            self.assertEqual(v.mem(0x02a7, 0x02a7)[0], 0x00)
            self.assertIn("no such device", v.run("cat /dev/ttyS0").lower())


@unittest.skipUnless(SERIAL == "up9600", "the UP9600 build")
class Up9600Line(unittest.TestCase):
    """The UP9600 driver at full speed: every byte arrives, both ways, also
    while the disk is in use; NO CARRIER hangs up; conmode 3 drops DTR."""

    @staticmethod
    def data(n):
        """n printable bytes, no two neighbours the same."""
        return bytes(32 + (i * 7 + i // 95) % 95 for i in range(n))

    def setUp(self):
        self.peer = SerialPeer()
        self.addCleanup(self.peer.close)
        self.v = Vice(copy_image("up_line_" + self._testMethodName), reu=True,
                      extra=self.peer.vice_args())
        self.addCleanup(self.v.close)
        self.v.wait_shell()
        self.peer.accept()
        time.sleep(1)

    def collect(self, since, n, timeout=120):
        """The n bytes after `since`, or what came once the line is quiet."""
        end, last, quiet = time.time() + timeout, -1, 0
        while time.time() < end and quiet < 10:
            got = len(self.peer.text()) - since
            if got >= n:
                break
            quiet = quiet + 1 if got == last else 0
            last = got
            time.sleep(1)
        time.sleep(1)
        return self.peer.text()[since:].encode("latin-1")

    def same(self, got, want):
        bad = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), None)
        self.assertEqual((len(got), bad), (len(want), None), "(length, first difference)")

    def label(self, name):
        with open(os.path.join(ROOT, "build", "kernel-up9600.lbl")) as f:
            return next(int(l.split()[1], 16) for l in f if l.split()[2:] == ["." + name])

    def ticks(self):
        at = self.label("ticks")
        m = self.v.mem(at, at + 2)
        return m[0] | m[1] << 8 | m[2] << 16

    def test_echo_both_ways(self):
        m = self.peer.mark()
        self.v.type("/test/serecho\n")
        m = self.peer.wait_for("ready", m)
        want = self.data(8192)
        t = self.ticks()
        self.peer.conn.sendall(want)
        while len(self.peer.text()) - m < len(want) and self.ticks() - t < 6000:
            pass
        t = self.ticks() - t
        self.same(self.collect(m, len(want)), want)
        # ~1750 cycles a byte (16 bits each) is 875 jiffies; a send interrupt
        # that gets lost leaves it to the watchdog: 3 jiffies a byte. (In warp
        # mode the clock can only be read every ~1000 jiffies.)
        self.assertLess(t, 4000, "jiffies for 8 KB")

    def test_every_byte_value(self):
        m = self.peer.mark()
        self.v.type("/test/serecho\n")
        m = self.peer.wait_for("ready", m)
        want = b"x" + bytes(range(5, 256)) + bytes(range(4))
        self.peer.conn.sendall(want)
        self.same(self.collect(m, len(want)), want)

    def test_receive_into_a_file(self):
        m = self.peer.mark()
        self.v.type("/test/serecho r > /home/rx\n")
        self.peer.wait_for("ready", m)
        want = self.data(5000)
        self.peer.conn.sendall(want)
        time.sleep(40)
        self.peer.conn.sendall(b"\x04")
        time.sleep(5)
        self.assertIn("5000", self.v.run("wc /home/rx"))
        m = self.peer.mark()
        self.v.type("cat /home/rx > /dev/ttyS0\n")
        self.same(self.collect(m, len(want)), want)

    def test_echo_while_the_disk_works(self):
        # the copy in the background (a background reader of the line would
        # be stopped, as on any Unix)
        names = ["ring2048.txt", "ring2049.txt", "lines300.txt"] * 2
        self.v.run("cat %s > /home/h" % " ".join("/test/" + n for n in names[:3]))
        self.v.run("cat /home/h /home/h > /home/big")
        text = b""
        for n in names:
            with open(os.path.join(ROOT, "tests", "data", n), "rb") as f:
                text += f.read().replace(b"\n", b"\r\n")
        hold = self.label("hold_cnt")
        m = self.peer.mark()
        self.v.type("cp /home/big /home/copy &\n")
        self.v.type("/test/serecho\n")
        m = self.peer.wait_for("ready", m)
        want = self.data(8192)
        self.peer.conn.sendall(want)
        holds = 0
        for _ in range(40):                 # the disk did take turns with it
            holds += self.v.mem(hold, hold)[0] != 0
            if len(self.peer.text()) - m >= len(want):
                break
        self.assertGreater(holds, 0, "no disk hold during the echo")
        self.same(self.collect(m, len(want)), want)
        self.peer.conn.sendall(b"\x04")
        time.sleep(15)
        m = self.peer.mark()
        self.v.run("cat /home/copy > /dev/ttyS0")
        self.same(self.collect(m, len(text)), text)

    def test_no_carrier_hangs_up(self):
        m = self.peer.mark()
        self.v.type("sh < /dev/ttyS0 > /dev/ttyS0\n")
        m = self.peer.wait_for("$ ", m)
        self.peer.send("echo o\"k\"\r")
        m = self.peer.wait_for("ok", m)
        m = self.peer.wait_for("$ ", m)
        self.peer.conn.sendall(b"\r\nNO CARRIER\r\n")
        time.sleep(3)
        self.assertEqual(self.v.run("echo back"), "back")       # the line's shell has gone
        self.assertNotIn("not found", self.peer.text()[m:])     # and never ran "NO"
        m = self.peer.mark()
        self.v.type("sh < /dev/ttyS0 > /dev/ttyS0\n")          # the line works again
        m = self.peer.wait_for("$ ", m)
        self.peer.send("echo a\"gain\"\r")
        self.peer.wait_for("again", m)

    def test_no_carrier_passes_in_binary_mode(self):
        m = self.peer.mark()
        self.v.type("/test/serecho\n")
        m = self.peer.wait_for("ready", m)
        want = b"a\r\nNO CARRIER\r\nstill here"
        self.peer.conn.sendall(want)
        self.same(self.collect(m, len(want)), want)

    def test_conmode_3_drops_dtr(self):
        out = []
        cmd = self.v._cmd
        self.v._cmd = lambda *a, **k: out.append(cmd(*a, **k)) or out[-1]
        self.v._cmd("trace store dd03")
        self.v._cmd("x")
        self.v.type("/test/serecho h\n")
        end = time.time() + 60
        while "".join(out).count("STA $DD03") < 2 and time.time() < end:
            time.sleep(1)
            self.v._cmd("x")
        # every write: A = $06 (PB2 an output, low), later $02; the clock ends each line
        w = [(int(a, 16), int(c)) for a, c in
             re.findall(r"STA \$DD03 +- A:(..) .*? (\d+)\n", "".join(out))]
        self.assertEqual([a for a, _ in w], [0x06, 0x02])
        self.assertAlmostEqual(w[1][1] - w[0][1], 985248 // 2, delta=40000)   # cycles
        self.assertEqual(self.v.mem(0xdd03, 0xdd03)[0], 0x02)


class ModemLogin(unittest.TestCase):
    """login on a modem line: only with a password, three tries."""

    def boot(self, modem=True):
        peer = SerialPeer({b"AT\r": b"OK\r\n"} if modem else None)
        self.addCleanup(peer.close)
        v = Vice(copy_image("modemlogin"), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        if SERIAL == "acia":
            peer.accept()
        v.wait_shell()
        if SERIAL == "up9600":
            peer.accept()
        if modem:
            self.assertEqual(v.mem(0x02a7, 0x02a7)[0], TTY_MODEM)
            peer.answers = {}
        return v, peer

    def call(self, v, peer):
        m = peer.mark()
        v.type("clear\n/test/linelogin\n")
        return peer.wait_for("login: ", m)

    def attempt(self, peer, m, name, password):
        """Answer a login: prompt; -> (what came back, mark after it)."""
        peer.send(name + "\r")
        at = peer.wait_for("password: ", m)
        peer.send(password + "\r")
        end = peer.wait_for("login incorrect", at)
        return peer.text()[m:end], end

    def test_only_accounts_with_a_password(self):
        v, peer = self.boot()
        # no password, no password given, no such user: all the same
        m = self.call(v, peer)
        seen = []
        out, cmd = [], v._cmd
        for name, password in (("user", ""), ("zzzz", ""), ("root", "x")):
            if name == "root" and SERIAL == "up9600":
                send = Up9600Line.label(None, "up_send")
                v._cmd = lambda *a, **k: out.append(cmd(*a, **k)) or out[-1]
                v._cmd("trace store dd03")
                v._cmd("trace exec %04x" % send)
                v._cmd("x")
            got, m = self.attempt(peer, m, name, password)
            seen.append(got.replace(name, "NAME"))
            if name != "root":
                m = peer.wait_for("login: ", m)
        self.assertEqual(seen[0], seen[1])
        v.wait_for("login ended")                    # the third: hung up
        if SERIAL == "up9600":
            time.sleep(2)
            v._cmd("x")
            log = "".join(out)
            dtr = [(int(a, 16), int(c)) for a, c in
                   re.findall(r"STA \$DD03 +- A:(..) .*? (\d+)\n", log)]
            self.assertEqual([a for a, _ in dtr][:2], [0x06, 0x02])   # low, high
            last = max(c for c in map(int, re.findall(r"\.C:%04x .*? (\d+)\r?\n" % send, log))
                       if c < dtr[0][1])
            # the message was all sent, early in the 2 s wait
            self.assertGreater((dtr[0][1] - last) / 985248, 1.9)
            v._cmd = cmd
            v._cmd("delete")
            v._cmd("x")
        time.sleep(3)
        self.assertNotIn("login: ", peer.text()[m:])
        # the console is as before
        v.type("exit\n")
        v.wait_for("login:")
        v.type("user\n")
        time.sleep(3)
        self.assertEqual(v.run("whoami"), "user")

    def test_with_a_password(self):
        v, peer = self.boot()
        v.type("clear\npasswd user\n")
        v.wait_for("new password:")
        v.type("secret\n")
        v.wait_for("again:")
        v.type("secret\n")
        v.wait_for("password changed")
        m = self.call(v, peer)
        got, m = self.attempt(peer, m, "user", "wrong")
        m = peer.wait_for("login: ", m)
        peer.send("user\r")
        m = peer.wait_for("password: ", m)
        peer.send("secret\r")
        m = peer.wait_for("$ ", m)
        peer.send("whoami\r")
        m = peer.wait_for("whoami\r\nuser\r\n", m)
        peer.send("exit\r")
        v.wait_for("login ended")

    @unittest.skipIf(SERIAL == "up9600", "always a modem line")
    def test_a_terminal_on_a_cable_needs_none(self):
        v, peer = self.boot(modem=False)
        m = peer.wait_for("login: ")
        peer.send("user\r")
        peer.wait_for("$ ", m)
        self.assertNotIn("password", peer.text()[m:])


@unittest.skipUnless(SERIAL == "up9600", "mgetty and serial are for a WiFi SIXFOUR card")
class Mgetty(unittest.TestCase):
    """init starts mgetty on the UP9600 line; it sets a WiFi SIXFOUR up,
    answers calls and becomes login. The peer here plays the card. On the
    release disk: the test disk's /etc/ttys says off."""

    CARD = {b"ATV1\r": b"\r\nOK\r\n", b"ATE1\r": b"ATE1\r\nOK\r\n", b"AT&K1\r": b"AT&K1\r\nOK\r\n",
            b"ATNET0\r": b"ATNET0\r\nOK\r\n",
            b"ATS0=0\r": b"\r\nOK\r\n", b"ATA\r": b"\r\nCONNECT 9600\r\n"}
    READY = "ATS0=0\r"          # the last command of the setup

    def boot(self, answers, image="breadbin-up9600.d64"):
        peer = SerialPeer(answers)
        self.addCleanup(peer.close)
        v = Vice(copy_image("mgetty", os.path.join(ROOT, "build", image)), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        v.wait_shell()
        return v, peer

    def ring(self, peer):
        m = peer.mark()
        peer.conn.sendall(b"\r\nRING\r\n")
        m = peer.wait_for("ATA\r", m)
        return peer.wait_for("login: ", m)

    def login(self, peer):
        m = self.ring(peer)
        peer.send("user\r")
        m = peer.wait_for("password: ", m)
        peer.send("secret\r")
        return peer.wait_for("$ ", m)

    def pid(self, v, name):
        return [l.split()[0] for l in v.run("ps").splitlines() if l.endswith(name)]

    def test_calls(self):
        v, peer = self.boot(dict(self.CARD))
        m = peer.wait_for(self.READY)
        self.assertNotIn("login: ", peer.text())
        self.assertNotIn("+++", peer.text())                # it wasn't in a call
        v.type("clear\npasswd user\n")
        v.wait_for("new password:")
        v.type("secret\n")
        v.wait_for("again:")
        v.type("secret\n")
        v.wait_for("password changed")
        # a call; the console can't take the line from the caller
        m = self.login(peer)
        self.assertEqual(self.pid(v, "mgetty"), [])
        self.assertEqual(v.run("serial"), "serial: /dev/ttyS0: device busy")
        self.assertEqual(v.run("ipaddr"), "ipaddr: /dev/ttyS0: device busy")
        self.assertEqual(peer.text()[m:], "")
        # the caller logs out (with mgetty's own code for an unused line)
        peer.send("exit 2\r")
        m = peer.wait_for(self.READY, m)
        # the next one, who just goes: the shell never sees the modem's words
        m = self.login(peer)
        peer.conn.sendall(b"\r\nNO CARRIER (00:00:10)\r\n")
        end = peer.wait_for(self.READY, m)
        self.assertNotIn("not found", peer.text()[m:end])
        self.assertNotIn("CARRIER", peer.text()[m:end])
        # killed: init starts another
        m = peer.mark()
        pid = self.pid(v, "mgetty")
        self.assertEqual(len(pid), 1)
        v.run("kill " + pid[0])
        peer.wait_for(self.READY, m)
        self.ring(peer)

    def test_a_telnet_caller(self):
        """mgetty says who echoes; what telnet answers is never typed."""
        v, peer = self.boot(dict(self.CARD))
        m = peer.wait_for(self.READY)
        peer.answers[b"\xff\xfb\x01\xff\xfb\x03"] = (   # WILL ECHO, WILL SGA
            b"\xff\xfd\x01\xff\xfd\x03\xff\xfb\x18\xff\xfb\x1f")     # DO, DO, and offers
        end = self.ring(peer)
        self.assertIn("ATA\r\xff\xfb\x01\xff\xfb\x03\r\nbreadbin login: ", peer.text()[m:end])
        # RETURN as CR NUL, cursor keys, options in the middle of a word
        peer.conn.sendall(b"us\xff\xfd\x03e\x1b[A\x1bOBr\xff\xf1\r\0")
        m = peer.wait_for("password: ", end)
        self.assertEqual(peer.text()[end:m], "user\r\npassword: ")
        peer.conn.sendall(b"x\xff\xff\r\0")
        end = peer.wait_for("login incorrect", m)
        self.assertEqual(peer.text()[m:end], "*\r\nlogin incorrect")
        # gone in the middle of a command: the next caller types as usual
        peer.conn.sendall(b"\xff\r\nNO CARRIER (00:00:10)\r\n")
        m = peer.wait_for(self.READY, end)
        end = self.ring(peer)
        peer.send("user\r")
        m = peer.wait_for("password: ", end)
        self.assertEqual(peer.text()[end:m], "user\r\npassword: ")

    def test_another_program_has_the_line(self):
        v, peer = self.boot({**self.CARD, b"ATI\r": b"\r\nIP ADDRESS.: 10.0.0.7\r\nOK\r\n"})
        m = peer.wait_for(self.READY)
        self.assertEqual(v.run("ipaddr"), "10.0.0.7")
        v.type("screen /dev/ttyS0\n")
        m = peer.mark()
        v.type("atz\n")
        m = peer.wait_for("atz\r", m)
        peer.conn.sendall(b"\r\nRING\r\n")
        v.wait_for("RING")
        time.sleep(2)
        self.assertEqual(peer.text()[m:], "")               # not answered
        v._cmd("keybuf \\x01k")                          # CTRL-A k: quit
        v._cmd("x")
        peer.wait_for(self.READY, m)                        # set up again
        self.ring(peer)

    def test_a_call_is_still_up(self):
        """After a session, a card that doesn't see DTR: +++ and ATH."""
        v, peer = self.boot({b"+++": b"\r\nOK\r\n"})
        m = peer.wait_for("ATH\r")
        self.assertTrue(peer.text()[:m].endswith("+++ATH\r"), peer.text()[:m])
        peer.answers = dict(self.CARD)
        m = peer.wait_for(self.READY, m)
        self.ring(peer)

    def test_no_reply_and_wrong_speed(self):
        v, peer = self.boot({})
        v.wait_for("mgetty: no reply at 9600 baud")
        self.assertNotIn("ATH", peer.text())                # only after an OK
        peer.answers = {b"ATV1\r": b"\x80\xf1\x1e\xe0\x06"}
        v.wait_for("mgetty: speed mismatch at 9600 baud", timeout=120)
        m = peer.mark()
        peer.wait_for("ATV1", peer.wait_for("+++", m, timeout=120), timeout=120)
        self.assertEqual(v.screen().count("mgetty:"), 2)    # each said once
        peer.answers = dict(self.CARD)
        peer.wait_for(self.READY, m, timeout=120)
        self.ring(peer)

    def test_etc_ttys(self):
        v, peer = self.boot({}, "breadbin-up9600-test.d64")
        self.assertEqual(self.pid(v, "mgetty"), [])         # off there
        self.assertEqual(v.run("mgetty boot ; echo $?"), "2")
        v.run("echo 'ttyS0 1200 modem' > /etc/ttys")
        self.assertEqual(v.run("mgetty boot ; echo $?"), "0")
        self.assertIn("1200", v.run("stty -F /dev/ttyS0"))
        v.run("rm /etc/ttys")
        self.assertEqual(v.run("mgetty boot ; echo $?"), "0")

    def test_serial(self):
        ok = b"\r\nOK\r\n"
        v, peer = self.boot({}, "breadbin-up9600-test.d64")
        self.assertEqual(v.run("serial"), "ttyS0: no reply at 9600 baud")
        peer.answers = {b"ATV1\r": b"\x80\xf1\x1e\xe0\x06"}
        self.assertEqual(v.run("serial"), "ttyS0: speed mismatch at 9600 baud")
        peer.answers = {b"ATV1\r": ok, b"ATI\r": b"\r\nIP ADDRESS.: 10.0.0.7\r\nOK\r\n", b"AT&W\r": ok,
                        b"AT$SB=2400\r": b"\r\nSWITCHING TO 2400 IN 5 SECONDS\r\n\r\nOK\r\n",
                        b"AT$SB=600\r": b"\r\nERROR\r\n"}
        self.assertEqual(v.run("serial"), "ttyS0: up9600 9600 baud 10.0.0.7")
        self.assertEqual(v.run("serial save ; echo $?"), "0")
        self.assertIn("AT&W\r", peer.text())
        self.assertEqual(v.run("serial speed 600"), "serial: the modem said ERROR")
        self.assertTrue(v.run("serial speed 2400").endswith("ttyS0: up9600 2400 baud 10.0.0.7"))
        self.assertEqual(v.run("serial speed 1234"), "serial: invalid argument")
        self.assertIn("usage: serial", v.run("serial x"))
        peer.answers[b"ATI\r"] = b"\r\nIP ADDRESS.: 0.0.0.0\r\nOK\r\n"
        self.assertEqual(v.run("serial"), "ttyS0: up9600 2400 baud no network")
        self.assertEqual(v.run("fetch https://example.com/"), "fetch: https needs a TLS modem")
        self.assertIn("lmb: https needs a TLS modem", v.run("lmb https://example.com/ | cat"))


class Stty(unittest.TestCase):
    """stty and conmode's line operations: the serial line's speed."""

    SPEEDS = (300, 600, 1200, 2400, 4800, 9600)

    def boot(self, *extra):
        """A modem line, so that no login runs on it."""
        peer = SerialPeer({b"AT\r": b"OK\r\n"})
        self.addCleanup(peer.close)
        v = Vice(copy_image("stty"), reu=True, extra=[*peer.vice_args(), *extra])
        self.addCleanup(v.close)
        if SERIAL == "acia":
            peer.accept()
        v.wait_shell()
        if SERIAL == "up9600":
            peer.accept()
        self.assertEqual(v.mem(0x02a7, 0x02a7)[0], TTY_MODEM)
        peer.answers = {}
        return v, peer

    @staticmethod
    def under_rom(v, name, n):
        lbl = KLBL
        with open(os.path.join(ROOT, "build", lbl)) as f:
            at = next(int(l.split()[1], 16) for l in f if l.split()[2:] == ["." + name])
        v._cmd("bank ram")
        m = bytes(v.mem(at, at + n - 1))
        v._cmd("bank cpu")
        return m

    def test_set_and_show(self):
        v, peer = self.boot()
        self.assertEqual(v.run("stty"), "console")
        self.assertEqual(v.run("stty 1200"), "stty: invalid argument")
        show = "stty -F /dev/ttyS0"
        self.assertEqual(v.run(show), "speed 9600 baud; line: modem")
        clock = 1022727 if "-ntsc" in os.environ.get("VICEFLAGS", "") else 985248
        for i, baud in enumerate(self.SPEEDS):
            self.assertEqual(v.run("%s %d" % (show, baud)), "")
            self.assertEqual(v.run(show), "speed %d baud; line: modem" % baud)
            if SERIAL == "acia":
                self.assertEqual(v.mem(0xde03, 0xde03)[0], (0x15, 0x16, 0x17, 0x18, 0x1a, 0x1c)[i])
                continue
            word = lambda name: int.from_bytes(self.under_rom(v, name, 2), "little")
            bit = clock / baud
            self.assertAlmostEqual(word("up_bit"), bit, delta=1)
            self.assertAlmostEqual(word("up_first"), 1.5 * bit - 46, delta=2)
            self.assertAlmostEqual(word("up_lim"), 16.5 * bit + 16, delta=10)
            self.assertAlmostEqual(word("up_win"), 1.25 * bit + 16, delta=3)
            m = v.mem(0xdd06, 0xdd07)           # stopped: shows the latch
            self.assertEqual(m[0] | m[1] << 8, word("up_first"))
            # the send clock, running: the most it shows is its latch
            send = max(m[0] | m[1] << 8 for m in (v.mem(0xdc04, 0xdc05) for _ in range(5)))
            self.assertLessEqual(send, bit / 2)
            self.assertGreater(send, bit / 8)
        self.assertEqual(v.run(show + " 1234"), "stty: invalid argument")
        self.assertEqual(v.run(show + " fast"), "usage: stty [-F dev] [speed|sane]")
        self.assertEqual(v.run(show), "speed 9600 baud; line: modem")

    def test_busy_while_another_program_has_the_line(self):
        v, peer = self.boot()
        v.type("/test/cmfd hold &\n")
        v.wait_for("held")
        self.assertEqual(v.run("stty -F /dev/ttyS0 300"), "stty: device busy")
        self.assertEqual(v.run("stty -F /dev/ttyS0 sane"), "stty: device busy")
        self.assertEqual(v.run("stty -F /dev/ttyS0"), "speed 9600 baud; line: modem")

    def echo(self, baud, n):
        v, peer = self.boot(*(["-rsuserbaud", str(baud)] if SERIAL == "up9600" else []))
        self.assertEqual(v.run("stty -F /dev/ttyS0 %d" % baud), "")
        m = peer.mark()
        v.type("/test/serecho\n")
        m = peer.wait_for("ready", m)
        want = bytes(32 + (i * 7 + i // 95) % 95 for i in range(n))
        peer.conn.sendall(want)
        end, last, quiet = time.time() + 150, -1, 0
        while time.time() < end and quiet < 15:
            got = len(peer.text()) - m
            if got >= n:
                break
            quiet = quiet + 1 if got == last else 0
            last = got
            time.sleep(1)
        self.assertEqual(peer.text()[m:].encode("latin-1"), want)
        # and text from the disk, with its holds
        peer.conn.sendall(b"\x04")
        time.sleep(4)
        m = peer.mark()
        v.run("cat /etc/motd > /dev/ttyS0", timeout=120)
        with open(os.path.join(ROOT, "rootfs", "etc", "motd")) as f:
            text = f.read().replace("\n", "\r\n")
        peer.wait_for(text, m)

    def test_echo_300(self):
        self.echo(300, 400)

    def test_echo_1200(self):
        self.echo(1200, 1500)

    def test_echo_2400(self):
        self.echo(2400, 2000)

    def test_echo_4800(self):
        self.echo(4800, 4000)


def telnet_call(test, name, args="-p bbs.test 6400", wait="PETSCII mode", warp=True):
    """Boot on a modem line, start telnet ARGS; the peer (the modem) answers
    the dial for bbs.test:6400 with CONNECT. Returns v, peer."""
    peer = SerialPeer({b"AT\r": b"OK\r\n"})
    test.addCleanup(peer.close)
    v = Vice(copy_image(name), reu=True, extra=peer.vice_args())
    test.addCleanup(v.close)
    peer.accept()
    v.wait_shell()
    test.assertEqual(v.mem(0x02a7, 0x02a7)[0], TTY_MODEM)    # a modem line
    if not warp:
        v._cmd("warp off")
        test.assertIn("off", v._cmd("warp"))
        v._cmd("x")
    test.before = v.mem(0x0286, 0x0286)[0], v.mem(0x0291, 0x0291)[0]   # colour, lock
    q = "" if SERIAL == "up9600" else '"'
    peer.answers = {("ATDT%sbbs.test:6400%s\r" % (q, q)).encode(): b"\r\nCONNECT 9600\r\n"}
    v.type("telnet %s\n" % args)
    v.wait_for(wait, timeout=120)
    time.sleep(1)
    return v, peer


class ScreenKeys(unittest.TestCase):
    """screen sends the C64's keys as an ANSI terminal would (the table at
    the top of screen.s): DEL is BS ($08), the Hayes backspace."""

    def test_keys_on_the_line(self):
        peer = SerialPeer()
        self.addCleanup(peer.close)
        v = Vice(copy_image("screenkeys"), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        v.wait_shell()
        v.type("screen /dev/ttyS0\n")
        v.wait_for("k)quit")
        time.sleep(1)
        m = peer.mark()
        # a b, INST/DEL, CRSR up down right left, RETURN (PETSCII)
        v._cmd("keybuf ab\\x14\\x91\\x11\\x1d\\x9d\\x0d")
        v._cmd("x", wait=0.25)
        end = peer.wait_for("\r", since=m)
        self.assertEqual(peer.text()[m:end], "ab\x08\x1b[A\x1b[B\x1b[C\x1b[D\r")


@MODEM_NET
class TelnetPetscii(unittest.TestCase):
    """telnet -p: it starts in PETSCII mode (bytes go to CHROUT) and the
    keys go out as a C64 sends them; leaving puts the console back."""

    def test_petscii_keys_and_display(self):
        v, peer = telnet_call(self, "scrpet", wait="k)close")
        v.wait_for("PETSCII mode")
        col0, lock0 = self.before
        m = peer.mark()
        # a b, shifted A, INST/DEL, CRSR up down right left, SHIFT CLR, RETURN
        v._cmd("keybuf ab\\xc1\\x14\\x91\\x11\\x1d\\x9d\\x93\\x0d")
        v._cmd("x", wait=0.25)
        end = peer.wait_for("\r", since=m)
        self.assertEqual(peer.text()[m:end], "AB\xc1\x14\x91\x11\x1d\x9d\x93\r")
        # clear, reverse on, H: PETSCII, not code page 437
        peer.send("\x93\x12\x48")
        deadline = time.time() + 60
        while time.time() < deadline and v.mem(0x0400, 0x0400)[0] != 0x88:
            time.sleep(0.5)
        self.assertEqual(v.mem(0x0400, 0x0400)[0], 0x88)

        def wait_mem(addr, want):
            deadline = time.time() + 60
            while time.time() < deadline and list(v.mem(addr, addr + len(want) - 1)) != want:
                time.sleep(0.5)
            self.assertEqual(list(v.mem(addr, addr + len(want) - 1)), want)

        # clear forgets the line links: 41 X link row 1 to row 0, then after
        # a clear CR goes from row 0 to row 1, not past it
        peer.send("\x92\x93" + "X" * 41 + "\x93\rY")
        wait_mem(0x0428, [0x19])
        # no quote or insert mode, as in C64 terminal programs: after a "
        # reverse on acts; INST makes room and X fills it
        peer.send("\x93\"\x12A\x92\rB\x9d\x94X\r")   # CR: screen's cursor off B
        wait_mem(0x0400, [0x22, 0x81])
        wait_mem(0x0428, [0x18, 0x02])
        # the BBS tries to lock the case ($08: ignored), switches it, goes
        # red and reverse: CTRL-A k puts the console back and clears the
        # screen
        peer.send("\x08\x8e\x1c\x12")
        deadline = time.time() + 60
        while time.time() < deadline and v.mem(0xd018, 0xd018)[0] & 2:
            time.sleep(0.5)
        self.assertEqual(v.mem(0xd018, 0xd018)[0] & 2, 0)     # uppercase
        self.assertEqual(v.mem(0x0291, 0x0291)[0] & 0x80, 0)  # still unlocked
        # CTRL-A with a shifted letter (C, K) does nothing; CTRL-A c clears
        # the screen in the default colour with reverse off, and sends
        # nothing on the line
        peer.send("\x93Z")
        wait_mem(0x0400, [0x9a])                      # Z, reverse, red
        m = peer.mark()
        v._cmd("keybuf \\x01\\xc3\\x01\\xcb")
        v._cmd("x", wait=0.25)
        time.sleep(3)
        self.assertEqual(v.mem(0x0400, 0x0400)[0] & 0x7f, 0x1a)   # still there
        v._cmd("keybuf \\x01c")
        v._cmd("x", wait=0.25)
        wait_mem(0x0400, [0xa0])                      # screen's cursor, at home
        self.assertEqual(v.mem(0x0286, 0x0286)[0] & 15, col0 & 15)
        self.assertEqual(list(v.mem(0x00c7, 0x00c7)), [0])     # reverse off
        self.assertEqual({c & 15 for c in v.mem(0xd800, 0xdbe7)}, {col0 & 15})
        self.assertEqual(set(v.mem(0x0401, 0x07e7)), {0x20})
        peer.send("Y")                                # drawn plain at home
        wait_mem(0x0400, [0x19])
        self.assertEqual(v.mem(0xd800, 0xd800)[0] & 15, col0 & 15)
        self.assertEqual(peer.text()[m:], "")
        v._cmd("keybuf \\x13k")                       # HOME (CTRL-A), k: quit
        v._cmd("x", wait=0.25)
        v.wait_for("Connection closed.", timeout=60)
        self.assertEqual(v.mem(0xd018, 0xd018)[0] & 2, 2)     # lowercase
        self.assertEqual(v.mem(0x0291, 0x0291)[0], lock0)
        self.assertEqual(v.mem(0x0286, 0x0286)[0], col0)
        self.assertEqual(list(v.mem(0x00c7, 0x00c7)), [0])     # reverse off
        self.assertEqual(list(v.mem(0x00d4, 0x00d4)), [0])     # quote mode off
        self.assertEqual(v.screen_lines()[0].strip(), "Connection closed.")


class ScreenAnsi(unittest.TestCase):
    """screen is ANSI only: no -p, and a Ctrl-A p from the line is no mode
    switch."""

    def test_ansi_only(self):
        peer = SerialPeer()
        self.addCleanup(peer.close)
        v = Vice(copy_image("scransi"), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        v.wait_shell()
        for args in ("", "-p /dev/ttyS0", "-x"):
            self.assertEqual(v.run("screen " + args), "usage: screen /dev/ttyS0", args)
        col0 = v.mem(0x0286, 0x0286)[0] & 15
        v.type("screen /dev/ttyS0\n")
        v.wait_for("k)quit")
        time.sleep(1)
        # CTRL-A c: a clear screen, attributes back to the defaults; then Y
        # is drawn plain, in the default colour, at home
        peer.send("\x1b[5;5H\x1b[31;7mX")
        deadline = time.time() + 60
        while time.time() < deadline and v.mem(0x0400 + 164, 0x0400 + 164)[0] < 0x80:
            time.sleep(0.5)
        m = peer.mark()
        v._cmd("keybuf \\x01c")
        v._cmd("x", wait=0.25)
        deadline = time.time() + 60
        while time.time() < deadline and v.mem(0x0400 + 164, 0x0400 + 164)[0] != 0x20:
            time.sleep(0.5)
        self.assertEqual(set(v.mem(0x0401, 0x07e7)), {0x20})
        self.assertEqual({c & 15 for c in v.mem(0xd800, 0xdbe7)}, {col0})
        peer.send("Y")
        deadline = time.time() + 60
        while time.time() < deadline and v.mem(0x0400, 0x0400)[0] in (0x20, 0xa0):
            time.sleep(0.5)
        self.assertLess(v.mem(0x0400, 0x0400)[0], 0x80)
        self.assertNotEqual(v.mem(0x0400, 0x0400)[0], 0x20)
        self.assertEqual(v.mem(0xd800, 0xd800)[0] & 15, col0)
        self.assertEqual(peer.text()[m:], "")
        # Ctrl-A p from the line: no switch, p and C follow AB
        peer.send("\x1b[10;5HAB\x01pC")
        deadline = time.time() + 60
        while time.time() < deadline and "abpc" not in v.screen_lines()[9].lower():
            time.sleep(0.5)
        self.assertEqual(v.screen_lines()[9].strip().lower(), "abpc")
        # keys: CTRL-A p sends nothing, does nothing
        m = peer.mark()
        v._cmd("keybuf \\x01p\\x14")
        v._cmd("x", wait=0.25)
        peer.wait_for("\x08", since=m)
        time.sleep(1)
        self.assertEqual(peer.text()[m:], "\x08")


@MODEM_NET
class TelnetModes(unittest.TestCase):
    """telnet: CTRL-A p changes the mode (and the line's Ctrl-A p too);
    INST/DEL is $14 in PETSCII, BS in ANSI; the console gets its lowercase
    charset back."""

    def start(self, name):
        v, peer = telnet_call(self, name)
        peer.answers = {}
        return v, peer

    def keys(self, v, peer, k, want):
        m = peer.mark()
        v._cmd("keybuf " + k)
        v._cmd("x", wait=0.25)
        peer.wait_for(want, m)
        time.sleep(1)
        self.assertEqual(peer.text()[m:], want)

    def wait_mem(self, v, addr, want):
        deadline = time.time() + 60
        while time.time() < deadline and list(v.mem(addr, addr + len(want) - 1)) != want:
            time.sleep(0.5)
        self.assertEqual(list(v.mem(addr, addr + len(want) - 1)), want)

    def lowercase(self, v):
        deadline = time.time() + 30
        while time.time() < deadline and not v.mem(0xd018, 0xd018)[0] & 2:
            time.sleep(0.5)
        self.assertEqual(v.mem(0xd018, 0xd018)[0] & 2, 2)

    def uppercase(self, v, peer):
        peer.send("\x8e")
        deadline = time.time() + 30
        while time.time() < deadline and v.mem(0xd018, 0xd018)[0] & 2:
            time.sleep(0.5)
        self.assertEqual(v.mem(0xd018, 0xd018)[0] & 2, 0)

    def test_change_the_mode(self):
        v, peer = self.start("scrmode")
        self.keys(v, peer, "\\x14", "\x14")
        self.uppercase(v, peer)
        self.keys(v, peer, "\\x01p\\x91", "\x1b[A")       # to ANSI: cursor up
        self.assertEqual(v.screen_lines()[0].strip(), "ANSI mode")
        self.assertNotIn("Connected", v.screen())
        self.lowercase(v)
        self.keys(v, peer, "\\x14", "\x08")
        peer.send("\x1b[31;7m\x1b[3;9r")
        self.keys(v, peer, "\\x01p\\x91", "\x91")          # and back
        self.assertEqual(v.screen_lines()[0].strip(), "petscii mode")
        self.assertEqual(list(v.mem(0x00c7, 0x00c7)), [0])
        self.keys(v, peer, "\\x14", "\x14")
        self.keys(v, peer, "\\x10", "\x10")                # CTRL-P: sent
        # the line's Ctrl-A p: from ANSI to PETSCII, on a clear screen, C
        # drawn at home by CHROUT
        self.keys(v, peer, "\\x01p\\x91", "\x1b[A")
        peer.send("\x1b[10;5HAB\x01pC")
        self.wait_mem(v, 0x0400, [0x03])
        row9 = 0x0400 + 40 * 9
        self.assertEqual(list(v.mem(row9 + 4, row9 + 5)), [0x20, 0x20])  # AB gone
        # CTRL-A c: lowercase, too
        self.uppercase(v, peer)
        v._cmd("keybuf \\x01c")
        v._cmd("x", wait=0.25)
        self.lowercase(v)
        # leaving: lowercase, and locked
        self.uppercase(v, peer)
        v._cmd("keybuf \\x01k")
        v._cmd("x", wait=0.25)
        v.wait_for("Connection closed.", timeout=60)
        self.lowercase(v)
        self.assertEqual(v.mem(0x0291, 0x0291)[0] & 0x80, 0x80)

    def test_theme_after_run_stop(self):
        v, peer = self.start("scrtheme")              # RUN/STOP: no tidying up
        self.uppercase(v, peer)
        m = peer.mark()
        v._cmd("keybuf \\x03")
        v._cmd("x", wait=0.25)
        time.sleep(3)
        self.assertEqual(v.mem(0xd018, 0xd018)[0] & 2, 0)
        self.assertEqual(peer.text()[m:], "")                  # not sent: it ends telnet
        v.type("theme\n")
        self.lowercase(v)
        self.assertEqual(v.mem(0x0291, 0x0291)[0] & 0x80, 0x80)


@MODEM_NET
class TelnetPetsciiClears(unittest.TestCase):
    """A BBS picture starts with several clears ($93), as Retrocampus'
    gallery sends them: the KERNAL took ~57 ms for each, and at 9600 baud
    the bytes behind four of them overflowed the receive ring and were lost
    (rows of the picture ran together). telnet -p clears the screen itself.
    Run at normal speed: in warp mode the C64 always keeps up."""

    def test_clears_lose_nothing(self):
        v, peer = telnet_call(self, "scrclr", warp=False)
        rows = ["%02d" % r + "".join(chr(0x41 + (r + c) % 26) for c in range(38)) for r in range(24)]
        data = ("\x93\x93\r\x93\x8e\x92\r\x93" + "".join(rows)).encode("latin-1")
        for i in range(0, len(data), 24):          # 9600 baud, as a modem sends
            peer.conn.sendall(data[i:i + 24])
            time.sleep(0.025)
        want = [c - 0x40 if c >= 0x41 else c for c in "".join(rows).encode("latin-1")]
        deadline = time.time() + 30
        while time.time() < deadline and v.mem(0x0400 + 959, 0x0400 + 959) != want[-1:]:
            time.sleep(0.5)
        time.sleep(1)
        got = v.mem(0x0400, 0x0400 + 959)
        self.assertEqual(v.screen_lines()[:24], [r.lower() for r in rows])
        self.assertEqual(got, want)
        colour = v.mem(0x0286, 0x0286)[0] & 15
        self.assertEqual([c & 15 for c in v.mem(0xdbc0, 0xdbe7)], [colour] * 40)  # cleared row 24


@MODEM_NET
class TelnetPetsciiWrap(unittest.TestCase):
    """Retrocampus' logoff: 25 CRs at the bottom row, then a picture sent
    without line ends, so the screen scrolls on every CR and on every
    second wrap. The KERNAL's scroll (~30 ms a row) can't keep up at 9600
    baud: the receive ring filled and bytes were lost. Now the kernel turns
    RTS off when the ring is nearly full (VICE then stops reading its TCP
    line) until screen has caught up. Sent all at once,
    at normal speed: nothing may be lost."""

    def test_wrapped_picture_loses_nothing(self):
        v, peer = telnet_call(self, "scrwrap", warp=False)
        n = 60
        rows = ["%02d" % r + "".join(chr(0x41 + (r + c) % 26) for c in range(38)) for r in range(n)]
        peer.conn.sendall(("\r" * 25 + "".join(rows)).encode("latin-1"))
        last = rows[-1].lower()
        deadline = time.time() + 60
        while time.time() < deadline and last not in v.screen_lines():
            time.sleep(0.5)
        time.sleep(1)
        lines = v.screen_lines()
        self.assertIn(last, lines)
        end = lines.index(last)
        self.assertGreaterEqual(end, 21)        # (the rest: the rows wrapped into)
        self.assertEqual(lines[:end + 1], [r.lower() for r in rows[n - 1 - end:]])


@unittest.skipIf(SERIAL == "up9600", "needs a login on the line: none on a modem line yet")
class ScreenWithLogin(unittest.TestCase):
    """screen on a line where init's login also reads (a terminal, not a
    modem): while screen holds the line in binary mode the login waits,
    so what comes in reaches screen; after screen quits the login works."""

    def test_screen_owns_the_line(self):
        peer = SerialPeer()
        self.addCleanup(peer.close)
        v = Vice(copy_image("scrlogin"), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        peer.wait_for("login:")
        v.wait_shell()
        v.type("screen /dev/ttyS0\n")
        v.wait_for("k)quit")
        time.sleep(1)
        m = peer.mark()
        peer.send("hello\r")
        v.wait_for("hello", after="k)quit")
        time.sleep(2)
        self.assertNotIn("login:", peer.text()[m:])   # the login read nothing
        v._cmd("keybuf \\x13k")                       # HOME (CTRL-A), k: quit
        v._cmd("x", wait=0.25)
        v.wait_for("[screen is terminating]")
        self.assertNotIn("+++", peer.text()[m:])      # no hangup on a terminal
        self.assertIn("login", v.run("ps"))
        m = peer.mark()
        peer.send("\r")
        peer.wait_for("login:", since=m)
        peer.send("user\r")
        peer.wait_for("$ ", since=m)
        peer.send("echo works\r")
        peer.wait_for("works", since=m)


class ScreenBackgrounds(unittest.TestCase):
    """ANSI backgrounds (CSI 40-47, 100-107 m) in screen: the C64 has one
    background a screen, so such a cell is drawn reversed in the
    background's colour, and erasing fills with reversed spaces. A
    background equal to the screen's counts as none; under a background
    CSI 7 m turns the cell back to plain."""

    CTAB = [0, 2, 5, 9, 6, 4, 3, 15]           # ANSI 0-7 -> C64 colours

    def cells(self, v, row, n):
        a = 0x0400 + 40 * row
        c = 0xd800 + 40 * row
        return (list(v.mem(a, a + n - 1)), [b & 15 for b in v.mem(c, c + n - 1)])

    def test_backgrounds(self):
        peer = SerialPeer()
        self.addCleanup(peer.close)
        v = Vice(copy_image("scrbg"), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        v.wait_shell()
        v.type("screen /dev/ttyS0\n")
        v.wait_for("k)quit")
        time.sleep(1)
        defcol = v.mem(0x0286, 0x0286)[0] & 15
        scrbg = v.mem(0xd021, 0xd021)[0] & 15
        same = self.CTAB.index(scrbg) if scrbg in self.CTAB else None
        out = ("\x1b[2J\x1b[H\x1b[41mAb\x1b[0mc"         # row 0: red bg, then none
               "\x1b[2;1H\x1b[42m\x1b[K"                 # row 1: erased in green
               "\x1b[3;1H\x1b[33;7;44mQ\x1b[49mR"        # row 2: reversed under blue; 49
               "\x1b[0m\x1b[4;1H\x1b[1;35;101mS")        # row 3: bright red bg wins
        if same is not None:
            out += "\x1b[0m\x1b[5;1H\x1b[4%dmZ" % same    # row 4: the screen's own bg
        peer.send(out + "\x1b[0m\x1b[20;1H")
        deadline = time.time() + 60
        while time.time() < deadline and self.cells(v, 0, 3)[0] != [0xc1, 0x82, 0x03]:
            time.sleep(0.5)
        time.sleep(2)
        self.assertEqual(self.cells(v, 0, 3), ([0xc1, 0x82, 0x03], [2, 2, defcol]))
        self.assertEqual(self.cells(v, 1, 40), ([0xa0] * 40, [5] * 40))
        self.assertEqual(self.cells(v, 2, 2), ([0x51, 0xd2], [6, 9]))
        self.assertEqual(self.cells(v, 3, 1), ([0xd3], [10]))
        if same is not None:
            self.assertEqual(self.cells(v, 4, 1), ([0x5a], [defcol]))


class ScreenHangup(unittest.TestCase):
    """screen on a modem line: CTRL-A k with no call sends nothing; CTRL-A h
    always hangs up (+++ between two guard times, then ATH) and stays;
    CTRL-A k during a call (CONNECT seen) hangs up, then quits. (Real
    tcpser needs the guard times in real seconds, so it is checked at
    normal speed by hand, not here in warp mode.)"""

    def test_hangup(self):
        peer = SerialPeer({b"AT\r": b"OK\r\n"})
        self.addCleanup(peer.close)
        v = Vice(copy_image("scrhang"), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        v.wait_shell()
        self.assertEqual(v.mem(0x02a7, 0x02a7)[0], TTY_MODEM)   # a modem line
        v.type("screen /dev/ttyS0\n")
        v.wait_for("k)quit")
        time.sleep(1)
        m = peer.mark()
        v._cmd("keybuf \\x13h")                       # HOME (CTRL-A), h: hang up
        v._cmd("x", wait=0.25)
        end = peer.wait_for("ATH\r", since=m)
        self.assertEqual(peer.text()[m:end], "+++ATH\r")
        self.assertNotIn("terminating", v.screen())          # still in screen
        m = peer.mark()
        v._cmd("keybuf \\x13k")                       # no call: k just quits
        v._cmd("x", wait=0.25)
        v.wait_for("[screen is terminating]")
        time.sleep(3)
        self.assertEqual(peer.text()[m:], "")
        # a call: CONNECT, then k hangs up first
        v.type("screen /dev/ttyS0\n")
        v.wait_for("k)quit", after="terminating")
        time.sleep(1)
        peer.send("\r\nCONNECT 9600\r\n")
        time.sleep(2)
        m = peer.mark()
        v._cmd("keybuf \\x13k")
        v._cmd("x", wait=0.25)
        end = peer.wait_for("ATH\r", since=m)
        self.assertEqual(peer.text()[m:end], "+++ATH\r")
        v.wait_for("[screen is terminating]")


def uci_off(prog):
    return prog + ": UCI disabled: turn on the Ultimate's command interface"


UCI_OFF = uci_off("ipaddr")


def wrapped(text):
    """text as the 40-column screen shows it"""
    return "\n".join(text[i:i + 40] for i in range(0, len(text), 40))


@unittest.skipUnless(BUILD == "u64", "the U64 disk")
class IpAddrU64(unittest.TestCase):
    """The U64 disk's ipaddr asks only the Ultimate (UCI), never a modem.
    VICE has no command interface, so here it says UCI is disabled; the
    rest is in tools/test_uci.py."""

    def test_uci_only(self):
        peer = SerialPeer({b"AT\r": b"OK\r\n", b"ATI2\r": b"ATI2\r\n10.0.0.7\r\nOK\r\n"})
        self.addCleanup(peer.close)
        v = Vice(copy_image("ipu64"), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        v.wait_shell()
        self.assertEqual(v.mem(0x02a7, 0x02a7)[0], TTY_MODEM)   # a modem line, UCI off
        m = peer.mark()
        self.assertEqual(v.run("ipaddr"), wrapped(UCI_OFF))
        self.assertEqual(v.run("ipaddr; echo $?").splitlines()[-1], "1")
        time.sleep(1)
        self.assertEqual(peer.text()[m:], "")                 # the modem isn't asked


@unittest.skipUnless(BUILD == "u64", "the U64 disk")
class NetU64(unittest.TestCase):
    """The U64 disk's telnet, fetch and lmb go through the Ultimate (UCI),
    never the modem. VICE has no command interface: each says UCI is
    disabled, and fastfetch shows it. The rest is in tools/test_uci.py."""

    def test_uci_only(self):
        peer = SerialPeer({b"AT\r": b"OK\r\n"})
        self.addCleanup(peer.close)
        v = Vice(copy_image("netu64"), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        v.wait_shell()
        m = peer.mark()
        for cmd, prog in (("telnet bbs.test", "telnet"), ("fetch example.com", "fetch"),
                          ("lmb example.com", "lmb")):
            self.assertEqual(v.run(cmd), wrapped(uci_off(prog)), cmd)
            self.assertEqual(v.run(cmd + "; echo $?").splitlines()[-1], "1", cmd)
        out = v.run("fastfetch")
        self.assertIn("UCI: disabled", out)
        self.assertIn("Serial: 6551 ACIA", out)
        time.sleep(1)
        self.assertEqual(peer.text()[m:], "")                 # the modem isn't asked


@unittest.skipIf(BUILD == "u64", "the U64 disk's ipaddr asks only UCI (IpAddrU64, tools/test_uci.py)")
class IpAddr(unittest.TestCase):
    """ipaddr asks a WiFi modem (Zimodem) for its address with ATI2 and
    prints the dotted number in the answer; the peer here plays the
    modem, its answers changed between runs."""

    def test_answers(self):
        ASK = b"ATI\r" if SERIAL == "up9600" else b"ATI2\r"
        peer = SerialPeer({b"AT\r": b"OK\r\n"})
        self.addCleanup(peer.close)
        v = Vice(copy_image("ipaddr"), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        v.wait_shell()
        self.assertEqual(v.mem(0x02a7, 0x02a7)[0], TTY_MODEM)   # a modem line
        # Zimodem echoes the command, then the address, then OK
        peer.answers = {ASK: ASK + b"\r\n192.168.1.42\r\n\r\nOK\r\n"}
        m = peer.mark()
        self.assertEqual(v.run("ipaddr"), "192.168.1.42")
        self.assertEqual(peer.text()[m:], ASK.decode())          # nothing echoed back
        # a Zimodem off WiFi answers 0.0.0.0: no network, as on Unix
        peer.answers = {ASK: ASK + b"\r\n0.0.0.0\r\n\r\nOK\r\n"}
        self.assertEqual(v.run("ipaddr"), "ipaddr: network is down")
        peer.answers = {ASK: b"\r\nOK\r\n"}
        self.assertEqual(v.run("ipaddr"), "ipaddr: no address")
        peer.answers = {ASK: b"\r\nERROR\r\n"}
        self.assertEqual(v.run("ipaddr"), "ipaddr: the modem said ERROR")
        peer.answers = {}
        self.assertEqual(v.run("ipaddr"), "ipaddr: no answer from the modem")
        peer.answers = {ASK: b"10.0.0.7\r\nOK\r\n"}
        self.assertEqual(v.run("ipaddr | cat"), "10.0.0.7")   # stdout is ours
        # a WiFi SIXFOUR: the address somewhere in several lines
        peer.answers = {ASK: b"\r\nWIFI SIXFOUR BUILD 20210101 V1.2.3\r\nSSID.......: MY.NET 2.4\r\n"
                             b"IP ADDRESS.: 192.168.100.142\r\nGATEWAY....: 192.168.100.1\r\nOK\r\n"}
        self.assertEqual(v.run("ipaddr"), "192.168.100.142")
        peer.answers = {ASK: b"10.0.0.7\r\nOK\r\n"}
        # a process holding the line in binary mode (as screen does): busy
        v.type("/test/cmfd hold &\n")
        v.wait_for("held")
        m = peer.mark()
        self.assertEqual(v.run("ipaddr"), "ipaddr: /dev/ttyS0: device busy")
        self.assertEqual(peer.text()[m:], "")                 # nothing sent
        pid = next(l for l in v.run("ps").splitlines() if l.endswith("cmfd")).split()[0]
        v.run("kill " + pid)
        self.assertEqual(v.run("ipaddr"), "10.0.0.7")         # free again

    @unittest.skipIf(SERIAL == "up9600", "a UP9600 line is a modem by construction")
    def test_not_a_modem_line(self):
        peer = SerialPeer({b"\x1b[5n": b"\x1b[0n"})      # an ANSI terminal
        self.addCleanup(peer.close)
        v = Vice(copy_image("ipnomodem"), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        v.wait_shell()
        m = peer.mark()
        self.assertEqual(v.run("ipaddr"), "ipaddr: no modem on /dev/ttyS0")
        time.sleep(1)
        self.assertNotIn("ATI2", peer.text()[m:])


class ConmodeFd(unittest.TestCase):
    """conmode with $80 in A acts on the terminal of the descriptor in X
    (tests/progs/cmfd.s): a descriptor that isn't open or isn't a terminal
    fails, the console works; plain conmode is unchanged (the shell)."""

    def test_errors_and_the_console(self):
        with Vice(copy_image("cmfd")) as v:
            v.wait_shell()
            self.assertEqual(v.run("/test/cmfd").splitlines(),
                             ["/test/cmfd: fd7: bad file descriptor",
                              "/test/cmfd: file: invalid argument",
                              "console ok"])
            self.assertEqual(v.run("echo still cooked"), "still cooked")


@unittest.skipIf(SERIAL == "up9600", "needs a login on the line: none on a modem line yet")
class Talk(unittest.TestCase):
    """talk between the console (root) and the serial line (user): one
    process an end, lines written straight to the other terminal."""

    @classmethod
    def setUpClass(cls):
        cls.peer = SerialPeer()
        cls.v = Vice(copy_image("talk"), reu=True, extra=cls.peer.vice_args())
        try:
            cls.peer.accept()
            cls.peer.wait_for("login:")
            cls.peer.send("user\r")
            cls.peer.wait_for("$ ")
            cls.v.wait_shell()
        except Exception:
            cls.v.close()
            cls.peer.close()
            raise

    @classmethod
    def tearDownClass(cls):
        cls.v.close()
        cls.peer.close()

    def key(self, code):
        """One key into the C64's keyboard buffer (e.g. 4 = CTRL-D)."""
        self.v._cmd("keybuf \\x%02x" % code)
        self.v._cmd("x", wait=0.25)

    def connect(self):
        """The console calls, the serial line answers."""
        self.v.run("echo")                          # a clear screen
        m = self.peer.mark()
        self.v.type("talk user\n")
        self.v.wait_for("[Waiting for your party to respond]")
        self.peer.wait_for("talk: connection requested by root@console", m)
        self.peer.wait_for("talk: respond with: talk root", m)
        m = self.peer.mark()
        self.peer.send("talk root\r")
        self.peer.wait_for("talk: connected", m)
        self.v.wait_for("talk: connected")

    def shell_back_on_serial(self, since):
        self.peer.wait_for("$ ", since)

    def test_chat_both_ways_and_ctrl_d(self):
        self.connect()
        m = self.peer.mark()
        self.v.type("hello there\n")
        self.peer.wait_for("root@console: hello there", m)
        self.peer.send("hi back\r")
        self.v.wait_for("user@tty: hi back")
        m = self.peer.mark()
        self.key(4)                                 # CTRL-D on the console
        end = self.peer.wait_for("talk: connection closed", m)
        self.shell_back_on_serial(end)              # its talk was ended too
        self.assertEqual(self.v.run("echo ok"), "ok")
        self.assertNotIn("talk.", self.v.run("ls /tmp"))   # nothing left behind

    def test_other_end_killed(self):
        self.connect()
        m = self.peer.mark()
        self.key(3)                                 # RUN/STOP: no goodbye
        self.assertEqual(self.v.run("echo ok"), "ok")
        end = self.peer.wait_for("talk: connection closed", m)   # its watcher saw
        self.shell_back_on_serial(end)

    def test_ctrl_d_on_the_serial_line(self):
        self.connect()
        m = self.peer.mark()
        self.peer.send("\x04")
        self.shell_back_on_serial(m)
        self.v.wait_for("talk: connection closed")
        self.assertEqual(self.v.run("echo ok"), "ok")

    def test_no_answer(self):
        m = self.peer.mark()
        out = self.v.run("talk user", timeout=600)
        self.assertIn("talk: no answer", out)
        t = self.peer.text()[m:]
        self.assertEqual(t.count("connection requested by"), 1)   # it asks only once
        self.assertNotIn("talk.", self.v.run("ls /tmp"))

    def test_errors(self):
        self.assertIn("User not logged in", self.v.run("talk alice"))
        self.assertIn("usage: talk user", self.v.run("talk a b"))
        self.assertIn("usage: talk user", self.v.run("talk"))
        self.assertEqual(self.v.run("talk user < /etc/motd; echo $?").splitlines()[-1], "1")


@unittest.skipIf(SERIAL == "up9600", "needs a login on the line: none on a modem line yet")
class NonBlockingTTY(unittest.TestCase):
    """open("/dev/tty", O_NONBLOCK) on the serial line: a read with nothing
    typed returns EAGAIN instead of waiting (tests/progs/nbread.s)."""

    @classmethod
    def setUpClass(cls):
        cls.peer = SerialPeer()
        cls.v = Vice(copy_image("nbtty"), extra=cls.peer.vice_args())
        try:
            cls.peer.accept()
            cls.peer.wait_for("login:")
            cls.peer.send("user\r")
            cls.peer.wait_for("$ ")
        except Exception:
            cls.v.close()
            cls.peer.close()
            raise

    @classmethod
    def tearDownClass(cls):
        cls.v.close()
        cls.peer.close()

    def test_raw_returns_eagain_then_the_key(self):
        m = self.peer.mark()
        self.peer.send("/test/nbread raw\r")
        m = self.peer.wait_for("again", m)          # nothing typed: no waiting
        self.peer.send("x")
        m = self.peer.wait_for("got:x", m)
        self.peer.wait_for("$ ", m)
        m = self.peer.mark()                        # and fd 0 still blocks: the
        self.peer.send('echo o"k"\r')               # shell reads a line as before
        self.peer.wait_for("ok", m)                 # (the echoed command has o"k")

    def test_cooked_waits_for_the_whole_line(self):
        m = self.peer.mark()
        self.peer.send("/test/nbread\r")
        m = self.peer.wait_for("again", m)
        self.peer.send("ab")                        # half a line: still EAGAIN
        time.sleep(3)
        self.assertNotIn("got:", self.peer.text()[m:])
        self.peer.send("\r")
        m = self.peer.wait_for("got:ab", m)
        self.peer.wait_for("$ ", m)

    def test_tetris_on_the_serial_line(self):
        """tetris reads the line with O_NONBLOCK: pieces fall with no key
        pressed, and keys typed there reach it (q quits)."""
        m = self.peer.mark()
        self.peer.send("tetris\r")
        m = self.peer.wait_for("SCORE: ", m)
        time.sleep(3)                               # ~6 gravity steps, no keys
        self.assertGreater(self.peer.mark() - m, 30)
        self.peer.send("q")
        m = self.peer.wait_for("GAME OVER", m)
        self.peer.wait_for("$ ", m)

    def test_tetris_on_the_console(self):
        """The console still uses the KERNAL keyboard buffer."""
        self.v.wait_shell()
        self.v.type("tetris\n")
        self.v.wait_for("SCORE:")
        self.v.type("q")
        self.v.wait_for("GAME OVER")
        self.assertEqual(self.v.run("echo ok"), "ok")


class EchoOptions(unittest.TestCase):
    """echo -n (no newline) and -e (\\n \\e \\b \\a \\xHH \\\\). On the console the
    backslash is the pound key; the test types it as PETSCII $5c."""

    @classmethod
    def setUpClass(cls):
        cls.v = Vice(copy_image("echo"))
        cls.v.wait_shell()

    @classmethod
    def tearDownClass(cls):
        cls.v.close()

    def hex(self, args):
        return self.v.run("echo %s | hexdump" % args)

    def test_plain_echo_keeps_backslashes(self):
        self.assertEqual(self.v.run(r"echo a\nb"), r"a\nb")

    def test_escapes(self):
        self.assertEqual(self.v.run(r"echo -e a\nb"), "a\nb")
        self.assertIn("61 0a 62 0a", self.hex(r"-e a\nb"))
        self.assertIn("1b 52 68 69 1b 72 0a", self.hex(r"-e \eRhi\er"))
        self.assertIn("61 08 62 0a", self.hex(r"-e a\bb"))
        self.assertIn("61 07 62 0a", self.hex(r"-e a\ab"))
        self.assertIn("41 6a 07 0a", self.hex(r"-e \x41\x6A\x7"))

    def test_other_backslashes_print_as_typed(self):
        out = self.hex(r"-e x\\y\q\x\ ")
        self.assertIn("78 5c 79 5c 71 5c 78 5c", out)

    def test_no_newline(self):
        self.assertEqual(self.hex("-n hi"), "0000: 68 69                    hi")
        self.assertIn("61 0a  ", self.hex(r"-n -e a\n"))
        self.assertIn("61 0a  ", self.hex(r"-e -n a\n"))
        self.assertEqual(self.v.run("echo -n; echo ok"), "ok")

    def test_options_only_at_the_start(self):
        self.assertEqual(self.v.run(r"echo a\nb -e"), r"a\nb -e")
        self.assertEqual(self.v.run("echo -nx -e"), "-nx -e")
        self.assertEqual(self.v.run("echo -ne x"), "-ne x")   # one option per argument
        self.assertEqual(self.v.run("echo - x"), "- x")
        self.assertEqual(self.v.run("echo -e"), "")


def http_answer(page, status=b"200 OK", headers=b"Content-Type: text/html\r\n"):
    """A web server's answer, then the modem's NO CARRIER when it closes."""
    return (b"HTTP/1.0 " + status + b"\r\n" + headers + b"\r\n" + page +
            b"\r\nNO CARRIER\r\n")


def lmb_request(path, host=b"example.com"):
    return (b"GET " + path + b" HTTP/1.0\r\nHost: " + host +
            b"\r\nUser-Agent: LMB/1.0 [Lynx] breadbin\r\nConnection: close\r\n\r\n")


LMB_PAGE = (b'<html><head><title>Test &amp; page</title>\n'
            b'<script>var x = "<b>no</b>";</script><style>p{}</style></head>\n'
            b'<body><!-- hidden --><h1>Welcome</h1>\n'
            b'<p>Go to <a href="/about">About</a> or <a href="news.html">news</a>.\n'
            b'<a href="#top">top</a> <a href="mailto:a@b.c">mail</a><br>'
            b'caf\xc3\xa9 &lt;ok&gt; <a href=../up.html>up</a>\n'
            b'<p>The quick brown fox jumps over the lazy dog and keeps on running.\n'
            b'</body></html>')


class LmbBase:
    """lmb on a modem line: the peer plays the modem and the web server.
    Its answers are keyed on the exact request, so a wrongly resolved link
    gets no answer and the test fails."""

    def boot(self, name, reu):
        peer = SerialPeer({b"AT\r": b"OK\r\n"})
        self.addCleanup(peer.close)
        v = Vice(copy_image(name), reu=reu, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        v.wait_shell()
        self.assertEqual(v.mem(0x02a7, 0x02a7)[0], TTY_MODEM)   # a modem line
        return v, peer

    def top_row_reversed(self, v):
        return all(c & 0x80 for c in v.mem(0x0400, 0x0427))


@MODEM_NET
class LmbDump(LmbBase, unittest.TestCase):
    """lmb into a pipe: the page as text, then its links, resolved. Without
    an REU, so /tmp (the link file) is on the boot disk."""

    def test_page(self):
        v, peer = self.boot("lmbdump", reu=False)
        peer.answers = {
            DIAL: b"CONNECT 9600\r\n",
            lmb_request(b"/d/intro.html"): http_answer(LMB_PAGE),
        }
        m = peer.mark()
        out = v.run("lmb example.com/d/intro.html | cat", timeout=180)
        self.assertEqual(out.splitlines(), [
            "Test & page",
            "Welcome",
            "",
            "Go to About[1] or news[2]. top mail",
            "caf? <ok> up[3]",
            "",
            "The quick brown fox jumps over the lazy",
            "dog and keeps on running.",
            "",
            "References:",
            "[1] http://example.com/about",
            "[2] http://example.com/d/news.html",
            "[3] http://example.com/up.html",
        ])
        self.assertTrue(peer.text()[m:].startswith(
            DIAL.decode() + 'GET /d/intro.html HTTP/1.0\r\nHost: example.com\r\n'))
        self.assertNotIn("lmb", v.run("ls /tmp"))           # its files are gone


@unittest.skipIf(SERIAL == "up9600", "the Ultimate's modem is on the ACIA")
@MODEM_NET
class UltimateModem(unittest.TestCase):
    """fetch, lmb and ipaddr on the modem in an Ultimate 64: no quotes
    around the number, no TLS, no command for its address (ipaddr asks the
    command interface, which VICE doesn't have: tools/test_uci.py)."""

    def test_programs(self):
        dial = b"ATDTexample.com:80\r"
        peer = SerialPeer(dict(ULTIMATE))
        self.addCleanup(peer.close)
        v = Vice(copy_image("ultprogs"), reu=True, extra=peer.vice_args())
        self.addCleanup(v.close)
        peer.accept()
        v.wait_shell()
        m = peer.mark()
        self.assertEqual(v.run("ipaddr"), "ipaddr: command interface is off")
        self.assertEqual(v.run("fetch https://example.com/"), "fetch: https needs a TLS modem")
        self.assertEqual(v.run("lmb https://example.com/ | cat"), "lmb: https needs a TLS modem (or -p)")
        self.assertEqual(peer.text()[m:], "")                 # nothing sent
        peer.answers = {dial: dial + b"\r\rCONNECT\r",
                        b"Connection: close\r\n\r\n": b"HTTP/1.0 200 OK\r\n\r\nHello.\r\rNO CARRIER\r"}
        out = v.run("fetch example.com/a").splitlines()
        self.assertEqual([l for l in out if l.strip()], ["HTTP/1.0 200 OK", "Hello."])
        self.assertTrue(peer.text()[m:].startswith(dial.decode() + "GET /a HTTP/1.0\r\n"))
        self.assertEqual(v.run("lmb example.com/b | cat", timeout=180).splitlines(),
                         ["example.com/b", "Hello."])   # (no title: the address)
        peer.answers = {dial: dial + b"\r\rNO ANSWER\r"}
        self.assertEqual(v.run("fetch example.com"), "fetch: connection failed")


@MODEM_NET
class LmbProxy(LmbBase, unittest.TestCase):
    """lmb -p: every page through the proxy in /etc/proxy, dialed without
    TLS and asked for the whole address, https too."""

    def test_proxy(self):
        v, peer = self.boot("lmbproxy", reu=True)
        m = peer.mark()
        bad = "lmb: bad address in /etc/proxy"
        self.assertEqual(v.run("lmb -p example.com"), "lmb: no proxy: set it in /etc/proxy")
        for text in ("", "10.0.0.2", "10.0.0.2:", ":8888", "http://10.0.0.2:8888", "10.0.0.2:88x",
                     "a:1:2", "h" * 60 + ":1"):
            v.run("echo %s > /etc/proxy" % text)
            self.assertEqual(v.run("lmb -p example.com"), bad, text)
        usage = "usage: lmb [-p] [http[s]://]host[/page]"
        for args in ("", "-p", "-x a.com", "-px a.com"):
            self.assertEqual(v.run("lmb " + args), usage, args)
        self.assertEqual(peer.text()[m:], "")                 # nothing sent

        v.run("echo 10.0.0.2:8888 > /etc/proxy")
        quote = "" if SERIAL == "up9600" else '"'
        dial = "ATDT%s10.0.0.2:8888%s\r" % (quote, quote)
        end = b"Connection: close\r\n\r\n"
        peer.answers = {dial.encode(): b"CONNECT 9600\r\n",
                        b"GET https://example.com/a/b.html HTTP/1.0\r\nHost: example.com\r\n": b"",
                        end: http_answer(b"<title>One</title><p><a href='c.html'>next</a>")}
        v.type("clear\n")
        v.type("lmb -p https://example.com/a/b.html\n")
        v.wait_for("[End] #, url, Back, Quit:", timeout=120)
        self.assertTrue(peer.text()[m:].startswith(
            dial + "GET https://example.com/a/b.html HTTP/1.0\r\nHost: example.com\r\n"), peer.text()[m:])
        m = peer.mark()                                       # a link
        v.type("1\n")
        peer.wait_for("Connection: close\r\n\r\n", since=m)
        self.assertIn(dial + "GET https://example.com/a/c.html HTTP/1.0\r\n", peer.text()[m:])
        v.wait_for("[End] #, url, Back, Quit:", timeout=120)
        # a redirect, from a typed address
        peer.answers = {dial.encode(): b"CONNECT 9600\r\n",
                        b"GET http://old.org/ HTTP/1.0\r\nHost: old.org\r\nUser-Agent: LMB/1.0 [Lynx] breadbin\r\n" + end:
                            http_answer(b"", b"302 Found", b"Location: http://new.org/x\r\n"),
                        b"GET http://new.org/x HTTP/1.0\r\nHost: new.org\r\nUser-Agent: LMB/1.0 [Lynx] breadbin\r\n" + end:
                            http_answer(b"<title>Two</title><p>Moved.")}
        m = peer.mark()
        v.type("old.org\n")
        v.wait_for("Moved.", timeout=120)
        self.assertEqual(peer.text()[m:].count(dial), 2)
        v.wait_for("[End] #, url, Back, Quit:", timeout=120)
        v.type("q\n")
        v.wait_shell()
        # the proxy is off; without -p it is not used
        peer.answers = {dial.encode(): b"NO ANSWER\r\n", DIAL: b"BUSY\r\n"}
        self.assertEqual(v.run("lmb -p example.com | cat"), "lmb: the proxy doesn't answer")
        self.assertEqual(v.run("lmb example.com | cat"), "lmb: connection failed")


@MODEM_NET
class TelnetClient(LmbBase, unittest.TestCase):
    """telnet dials host:port itself and answers the far end's telnet
    options (RFC 854): ECHO and SGA accepted, TTYPE and NAWS told, the rest
    refused; IAC IAC is a data $FF both ways; RETURN is CR NUL once the far
    end spoke telnet."""

    def dial(self, hostport):
        q = "" if SERIAL == "up9600" else '"'
        return ("ATDT%s%s%s\r" % (q, hostport, q)).encode()

    def test_arguments_and_failures(self):
        v, peer = self.boot("tnargs", reu=True)
        usage = "usage: telnet [-p] host [port]"
        for args in ("", "-p", "-x a.org", "a.org 23 x", "a.org 2x", "a.org:23 23", "a.org 1234567"):
            self.assertEqual(v.run("telnet " + args), usage, args)
        m = peer.mark()
        peer.answers = {self.dial("bbs.test:6400"): b"\r\nNO ANSWER\r\n"}
        self.assertEqual(v.run("telnet bbs.test 6400"),
                         "Trying bbs.test...\ntelnet: Unable to connect: NO ANSWER")
        peer.answers = {self.dial("bbs.test:23"): b"\r\nBUSY\r\n"}
        self.assertIn("connect: BUSY", v.run("telnet bbs.test"))
        peer.answers = {self.dial("bbs.test:99"): b"\r\nERROR\r\n"}
        self.assertIn("connect: ERROR", v.run("telnet bbs.test:99"))
        self.assertEqual(peer.text()[m:], (self.dial("bbs.test:6400") + self.dial("bbs.test:23") +
                                           self.dial("bbs.test:99")).decode())
        # @id: an entry of /etc/phonebook
        self.assertEqual(v.run("grep c64u /etc/phonebook"), "1=c64u.club:6400 C64 Ultimate club")
        v.run("rm /etc/phonebook")
        self.assertIn("/etc/phonebook", v.run("telnet @1"))
        for line in ("my boards", "10=other.test", "1=bbs.test:6400", "x=fancy.test:64 a comment"):
            v.run("echo %s >> /etc/phonebook" % line)
        m = peer.mark()
        peer.answers = {self.dial("bbs.test:6400"): b"NO CARRIER\r\n",
                        self.dial("other.test:23"): b"NO CARRIER\r\n",
                        self.dial("fancy.test:64"): b"NO CARRIER\r\n"}
        self.assertEqual(v.run("telnet @1"), "Trying bbs.test:6400...\ntelnet: Unable to connect: NO CARRIER")
        self.assertIn("Trying other.test...", v.run("telnet -p @10"))
        self.assertIn("Trying fancy.test:64...", v.run("telnet @x"))
        self.assertEqual(v.run("telnet @2"), "telnet: @2: not in /etc/phonebook")
        self.assertEqual(v.run("telnet @"), usage)
        self.assertEqual(peer.text()[m:], (self.dial("bbs.test:6400") + self.dial("other.test:23") +
                                           self.dial("fancy.test:64")).decode())

    def test_session(self):
        v, peer = self.boot("tnses", reu=True)
        IAC = b"\xff"
        hello = (IAC + b"\xfd\x18" + IAC + b"\xfb\x01" + IAC + b"\xfb\x03" + IAC + b"\xfd\x1f" +
                 IAC + b"\xfd\x63" + IAC + b"\xfb\x62" + IAC + b"\xf1" + b"Hello" + IAC + IAC + b"!")
        peer.answers = {self.dial("bbs.test:23"): b"ATDT\r\nCONNECT 9600\r\n" + hello}
        m = peer.mark()
        v.type("clear\ntelnet bbs.test\n")
        v.wait_for("Hello", timeout=120)
        sc = v.screen()
        self.assertIn("Trying bbs.test...", sc)
        self.assertIn("Connected to bbs.test.", sc)
        self.assertIn("C-a: k)close", sc)
        replies = (IAC + b"\xfb\x18" + IAC + b"\xfd\x01" + IAC + b"\xfd\x03" +
                   IAC + b"\xfb\x1f" + IAC + b"\xfa\x1f\x00\x28\x00\x19" + IAC + b"\xf0" +
                   IAC + b"\xfc\x63" + IAC + b"\xfe\x62").decode("latin-1")
        end = peer.wait_for(replies, since=m)
        # the terminal type, asked for
        m = peer.mark()
        peer.conn.sendall(IAC + b"\xfa\x18\x01" + IAC + b"\xf0")
        peer.wait_for((IAC + b"\xfa\x18\x00ANSI" + IAC + b"\xf0").decode("latin-1"), since=m)
        # a key and RETURN: CR NUL, nothing else
        m = peer.mark()
        v._cmd("keybuf a\\x0d")
        v._cmd("x", wait=0.25)
        peer.wait_for("a\r\x00", since=m)
        time.sleep(1)
        self.assertEqual(peer.text()[m:], "a\r\x00")
        # the far end goes: the modem says so
        peer.send("\r\nNO CARRIER\r\n")
        v.wait_for("Connection closed by foreign host.", timeout=60)
        self.assertEqual(v.run("echo $?"), "0")

    def test_petscii_and_close(self):
        v, peer = self.boot("tnpet", reu=True)
        IAC = b"\xff"
        peer.answers = {self.dial("bbs.test:6400"): b"CONNECT 9600\r\n" + IAC + b"\xfa\x18\x01" + IAC + b"\xf0" +
                        b"\x93\x05W"}
        m = peer.mark()
        v.type("clear\ntelnet -p bbs.test 6400\n")
        peer.wait_for((IAC + b"\xfa\x18\x00PETSCII" + IAC + b"\xf0").decode("latin-1"), since=m)
        deadline = time.time() + 60
        while time.time() < deadline and v.mem(0x0400, 0x0400)[0] != 0x17:
            time.sleep(0.5)
        self.assertEqual(v.mem(0x0400, 0x0400)[0], 0x17)          # W, after a clear
        # PETSCII keys as they are; $FF doubled, $14 is DEL (a call is up)
        m = peer.mark()
        v._cmd("keybuf \\xc1\\xff\\x14")
        v._cmd("x", wait=0.25)
        peer.wait_for("\xc1\xff\xff\x14", since=m)
        # CTRL-A k: hang up and quit
        m = peer.mark()
        v._cmd("keybuf \\x01k")
        v._cmd("x", wait=0.25)
        peer.wait_for("ATH\r", since=m, timeout=60)
        self.assertIn("+++", peer.text()[m:])
        v.wait_for("Connection closed.", timeout=60)


@MODEM_NET
class LmbFollow(LmbBase, unittest.TestCase):
    """On the console: the title as a reverse bar, following a link (the
    relative href resolved against the page), B back, T reload, Q quit."""

    def test_follow_and_back(self):
        v, peer = self.boot("lmbfollow", reu=True)
        peer.answers = {
            DIAL: b"CONNECT 9600\r\n",
            lmb_request(b"/d/intro.html"): http_answer(
                b"<title>Start</title><p>See <a href='news.html'>news</a> and "
                b"<a href=\"/about\">about</a>."),
            lmb_request(b"/d/news.html"): http_answer(
                b"<title>Today</title><p>Nothing happened."),
        }
        v.type("clear\n")
        v.type("lmb example.com/d/intro.html\n")
        v.wait_for("[End] #, url, Back, Quit:", timeout=120)
        self.assertEqual(v.screen_lines()[0], "Start")
        self.assertTrue(self.top_row_reversed(v))           # padded to 40
        self.assertIn("See news[1] and about[2].", v.screen())

        m = peer.mark()
        v.type("1\n")
        peer.wait_for("Connection: close\r\n\r\n", since=m)
        self.assertIn("GET /d/news.html HTTP/1.0", peer.text()[m:])
        v.wait_for("[End] #, url, Back, Quit:", timeout=120)
        self.assertEqual(v.screen_lines()[0], "Today")
        self.assertTrue(self.top_row_reversed(v))

        m = peer.mark()
        v.type("b\n")
        peer.wait_for("Connection: close\r\n\r\n", since=m)
        self.assertIn("GET /d/intro.html HTTP/1.0", peer.text()[m:])
        v.wait_for("[End] #, url, Back, Quit:", timeout=120)
        self.assertEqual(v.screen_lines()[0], "Start")
        v.type("b\n")                                       # nothing before it
        v.wait_for("no page to go back to")

        m = peer.mark()
        v.type("t\n")                                       # the page again
        peer.wait_for("Connection: close\r\n\r\n", since=m)
        self.assertIn("GET /d/intro.html HTTP/1.0", peer.text()[m:])
        v.wait_for("[End] #, url, Back, Quit:", timeout=120)
        self.assertEqual(v.screen_lines()[0], "Start")

        v.type("q\n")
        self.assertNotIn("lmb", v.run("ls /tmp"))           # its files are gone
        # the line is cooked and free again: another lmb can have it
        out = v.run("lmb example.com/d/news.html | cat", timeout=180)
        self.assertEqual(out.splitlines(), ["Today", "Nothing happened."])


LMB_FORM = (b'<title>Find</title><form action="/" method="get">Leap to: '
            b'<input type=hidden name=k value=x>'
            b'<input type="text" size="30" name="q"> '
            b'<input type="submit" value="Go"></form>'
            b'<form method=post action="/login"><input name="user"></form>'
            b'<p><a href="/about">about</a>')


@MODEM_NET
class LmbForm(LmbBase, unittest.TestCase):
    """A GET form's first text field is [_][n]: following it asks for the
    words and sends them to the action as ?name=words. Hidden and submit
    fields and POST forms are skipped."""

    def test_search(self):
        v, peer = self.boot("lmbform", reu=True)
        peer.answers = {
            DIAL: b"CONNECT 9600\r\n",
            lmb_request(b"/find"): http_answer(LMB_FORM),
            lmb_request(b"/?q=commodore+64"): http_answer(
                b"<title>Results</title><p>Found it."),
        }
        out = v.run("lmb example.com/find | cat", timeout=180)
        lines = out.splitlines()
        self.assertIn("Leap to: [_][1]", lines)
        self.assertIn("about[2]", lines)
        self.assertIn("[1] ? http://example.com/?q=", lines)
        self.assertIn("[2] http://example.com/about", lines)
        self.assertNotIn("[3]", out)                        # no user field

        v.type("clear\n")
        v.type("lmb example.com/find\n")
        v.wait_for("[End] #, url, Back, Quit:", timeout=120)
        self.assertIn("Leap to: [_][1]", v.screen())
        v.type("1\n")
        v.wait_for("Search:")
        v.type("\n")                                        # nothing: stay
        v.wait_for("[End] #, url, Back, Quit:", timeout=60)
        m = peer.mark()
        v.type("1\n")
        v.wait_for("Search:")
        v.type("commodore 64\n")
        peer.wait_for("Connection: close\r\n\r\n", since=m)
        self.assertIn("GET /?q=commodore+64 HTTP/1.0", peer.text()[m:])
        v.wait_for("[End] #, url, Back, Quit:", timeout=120)
        self.assertEqual(v.screen_lines()[0], "Results")
        v.type("q\n")


@MODEM_NET
class LmbRedirect(LmbBase, unittest.TestCase):
    """A 301 is followed: the server has hung up, so no +++ATH; after a
    second of silence the Location is dialled, an https one with ATDS and
    port 443 (the modem does the TLS)."""

    @unittest.skipIf(SERIAL == "up9600", "a WiFi SIXFOUR has no TLS")
    def test_redirect_to_https(self):
        v, peer = self.boot("lmbredir", reu=True)
        peer.answers = {
            DIAL: b"CONNECT 9600\r\n",
            lmb_request(b"/old"): http_answer(b"moved", b"301 Moved Permanently",
                                              b"Location: https://secure.org/new\r\n"),
            b'ATDS"secure.org:443"\r': b"CONNECT 9600\r\n",
            lmb_request(b"/new", b"secure.org"): http_answer(b"<title>New</title>Here."),
        }
        m = peer.mark()
        out = v.run("lmb http://example.com/old | cat", timeout=180)
        self.assertEqual(out.splitlines(), ["New", "Here."])
        sent = peer.text()[m:]
        self.assertIn("GET /new HTTP/1.0\r\nHost: secure.org\r\n", sent)
        self.assertNotIn("+++", sent)
        self.assertNotIn("ATH", sent)
        self.assertLess(sent.index("GET /old HTTP/1.0"), sent.index('ATDS"secure.org:443"\r'))


@MODEM_NET
class LmbPaging(LmbBase, unittest.TestCase):
    """A long page stops after a screenful (RTS holds the rest); RETURN
    shows the next one; a link followed mid-page hangs up first."""

    def test_screenful_then_follow(self):
        v, peer = self.boot("lmbpage", reu=True)
        body = b'<a href="/next">next</a>' + b"".join(b"<p>Line %d" % i for i in range(1, 41))
        peer.answers = {
            DIAL: b"CONNECT 9600\r\n",
            # the server keeps the call up (LmbHangup has one that hangs up)
            lmb_request(b"/"): http_answer(b"<title>Long</title>" + body)
            [:-len(b"\r\nNO CARRIER\r\n")],
            b"+++ATH\r": b"\r\nOK\r\nATH\r\r\nOK\r\n",
            lmb_request(b"/next"): http_answer(b"<title>Next</title>Done."),
        }
        v.type("clear\n")
        v.type("lmb example.com\n")
        v.wait_for("#, url, Back, Quit, <RETURN>:", timeout=120)
        s = v.screen()
        self.assertEqual(v.screen_lines()[0], "Long")
        self.assertIn("next[1]", s)
        self.assertIn("Line 10", s)
        self.assertNotIn("Line 11", s)                      # waits for RETURN

        v.type("\n")
        v.wait_for("Line 22", timeout=120)
        time.sleep(2)
        self.assertNotIn("Line 23", v.screen())

        m = peer.mark()
        v.type("1\n")
        v.wait_for("[End] #, url, Back, Quit:", timeout=120)
        self.assertEqual(v.screen_lines()[0], "Next")
        sent = peer.text()[m:]
        self.assertLess(sent.index("+++ATH\r"), sent.index(DIAL.decode()))
        self.assertIn("GET /next HTTP/1.0", sent)
        v.type("q\n")
        v.wait_for(" $")


@MODEM_NET
class LmbTimeout(LmbBase, unittest.TestCase):
    """A server that goes silent: about 90 s for the answer to start, 30 s
    once it has; the message stays on the screen, under what came."""

    def silent(self, name, answer, low, high):
        v, peer = self.boot(name, reu=True)
        peer.answers = {DIAL: b"CONNECT 9600\r\n", b"+++ATH\r": b"\r\nOK\r\nATH\r\r\nOK\r\n"}
        if answer:
            peer.answers[lmb_request(b"/")] = answer
        m = peer.mark()
        v.type("clear\n")
        v.type("lmb example.com\n")
        peer.wait_for("Connection: close\r\n\r\n", since=m)
        clock = lambda: int.from_bytes(bytes(v.mem(0xa0, 0xa2)), "big") / 60
        t = clock()
        peer.wait_for("+++", since=m, timeout=120)
        self.assertTrue(low < clock() - t < high, clock() - t)
        v.wait_for("[End] #, url, Back, Quit:", timeout=60)
        self.assertIn("lmb: timed out", v.screen())
        return v

    def test_no_answer(self):
        v = self.silent("lmbtmo1", None, 85, 130)
        self.assertEqual(v.screen_lines()[0], "example.com/")
        v.type("q\n")
        v.wait_for(" $")

    def test_half_a_page(self):
        page = http_answer(b"<title>Half</title>Some words")[:-len(b"\r\nNO CARRIER\r\n")]
        v = self.silent("lmbtmo2", page, 20, 60)
        self.assertEqual(v.screen_lines()[0], "Half")
        s = v.screen()
        self.assertLess(s.index("Some words"), s.index("lmb: timed out"))


@MODEM_NET
class LmbHangup(LmbBase, unittest.TestCase):
    """The server hangs up while lmb waits at the prompt mid-page: the rest
    of the page and the modem's NO CARRIER are held by RTS. Following a link
    or quitting must drop all of it, or the next dial takes it for the
    modem's answer (an N line: "connection failed", while the modem
    connects). The modem, back in command mode, answers +++ATH with ERROR."""

    def start(self, name, nlines, closed):
        v, peer = self.boot(name, reu=True)
        body = b'<a href="/next">next</a>' + b"".join(
            b"No. %d<br>\r\n" % i for i in range(1, nlines + 1))   # N lines
        page = http_answer(b"<title>Long</title>" + body)
        if not closed:                    # the call is still up
            page = page[:-len(b"\r\nNO CARRIER\r\n")]
        peer.answers = {
            DIAL: DIAL + b'\r\nCONNECT 9600\r\n',
            b"+++ATH\r": (b"+++ATH\r\r\nERROR\r\n" if closed
                          else b"\r\nOK\r\nATH\r\r\nOK\r\n"),
            lmb_request(b"/"): page,
            lmb_request(b"/next"): http_answer(b"<title>Next</title>Done."),
        }
        v.type("clear\n")
        v.type("lmb example.com\n")
        v.wait_for("#, url, Back, Quit, <RETURN>:", timeout=120)
        time.sleep(2)                     # all of the answer is on its way
        return v, peer

    def follow(self, name, nlines):
        v, peer = self.start(name, nlines, closed=True)
        v.type("1\n")
        v.wait_for("[End] #, url, Back, Quit:", timeout=120)
        self.assertEqual(v.screen_lines()[0], "Next")
        self.assertIn("Done.", v.screen())
        v.type("q\n")
        v.wait_for(" $")

    def test_follow_after_server_hung_up(self):
        self.follow("lmbhup1", 40)

    def test_follow_after_server_hung_up_long_rest(self):
        self.follow("lmbhup2", 300)            # far more than the ring holds

    def quit(self, name, closed):
        v, peer = self.start(name, 300, closed)
        v.type("q\n")
        v.wait_for(" $", timeout=120)
        self.assertNotIn("lmb", v.run("ls /tmp"))
        # nothing of the old call is left on the line
        out = v.run("lmb example.com/next | cat", timeout=180)
        self.assertEqual(out.splitlines(), ["Next", "Done."])

    def test_quit_after_server_hung_up(self):
        self.quit("lmbhup3", closed=True)

    def test_quit_call_still_up(self):
        self.quit("lmbhup4", closed=False)

    def test_failed_link_mid_page_keeps_lmb(self):
        """A link that fails from a page shown in part goes back to the
        prompt; lmb does not end."""
        v, peer = self.start("lmbhup5", 40, closed=True)
        peer.answers[DIAL] = DIAL + b'\r\nBUSY\r\n'
        v.type("1\n")
        v.wait_for("connection failed", timeout=120)
        v.wait_for("Back, Quit:", timeout=60)
        v.type("q\n")
        v.wait_for(" $")


if __name__ == "__main__":
    unittest.main()
