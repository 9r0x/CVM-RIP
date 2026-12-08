import hashlib
import hmac
import os
import struct
import subprocess
import sys
import time

JOURNAL_MAC, RECALCULATING, FIXED_PADDING, FIXED_HMAC = 0x1, 0x2, 0x8, 0x10
FILLER = 0xF6


def sudo(*cmd, check=True, **kw):
    try:
        return subprocess.run(["sudo", *map(str, cmd)], check=check, **kw)
    except subprocess.CalledProcessError as e:
        err = e.stderr or b""
        if err and check:
            sys.exit("%s failed: %s" % (cmd[0], err.decode(errors="replace").strip()[:400]))
        raise


def wait_node(path, present, timeout=30, required=True):
    deadline = time.monotonic() + timeout
    while True:
        try:
            os.stat(path)
            exists = True
        except OSError:
            exists = False
        if exists == present:
            return True
        if time.monotonic() > deadline:
            if required:
                die("udev did not %s %s within %ds" % ("create" if present else "remove", path, timeout))
            return False
        time.sleep(0.01)


def output(*cmd):
    return sudo(*cmd, capture_output=True, text=True).stdout


def die(msg):
    sys.exit(msg)


def yes_no(flag):
    return "yes" if flag else "no"


def read_superblock(image):
    with open(image, "rb") as f:
        sb = f.read(512)
    if sb[:7] != b"integrt":
        die("%s: no dm-integrity superblock" % image)
    return bytearray(sb)


def superblock_flags(sb):
    return struct.unpack_from("<I", sb, 24)[0]


def layout(sb):
    spb, tag = 1 << sb[28], struct.unpack_from("<H", sb, 10)[0]
    sections, il = struct.unpack_from("<I", sb, 12)[0], 1 << sb[9]
    entry = (8 + 8 * spb + tag + 7) // 8 * 8
    per_ms = (504 - 8 * bool(superblock_flags(sb) & JOURNAL_MAC)) // entry
    section = 8 + 8 * per_ms * spb
    pad = 4096 if superblock_flags(sb) & FIXED_PADDING else 131072
    run = (tag * (il // spb) + pad - 1) // pad * pad // 512
    return dict(spb=spb, tag=tag, il=il, sections=sections, entry=entry, per_ms=per_ms,
                run=run, initial=8 + sections * section, section=section)


def locate(geom, block):
    area, off = divmod(block, geom["il"] // geom["spb"])
    base = (geom["initial"] + area * (geom["run"] + geom["il"])) * 512
    return base + geom["run"] * 512 + off * geom["spb"] * 512, base + off * geom["tag"]


def forge_tag(key, sb, block, data):
    prefix = bytes(sb[48:64]) if superblock_flags(sb) & FIXED_HMAC else b""
    return hmac.new(key, prefix + struct.pack("<Q", block << sb[28]) + data, hashlib.sha256).digest()


def write_bytes(image, offset, data):
    with open(image, "r+b") as f:
        f.seek(offset)
        f.write(data)
        f.flush()
        os.fsync(f.fileno())


def write_targets(image, targets, via, key=None):
    sb = read_superblock(image)
    geom = layout(sb)
    fd = os.open(image, os.O_RDWR)
    try:
        for block, off, content in targets:
            data_off, tag_off = locate(geom, block)
            data = bytearray(os.pread(fd, geom["spb"] * 512, data_off))
            data[off:off + len(content)] = content
            os.pwrite(fd, bytes(data), data_off)
            if via == "i1":
                os.pwrite(fd, forge_tag(key, sb, block, bytes(data))[:geom["tag"]], tag_off)
            elif via == "i3":
                os.pwrite(fd, bytes([FILLER]) * geom["tag"], tag_off)
        if via == "recalc":
            struct.pack_into("<I", sb, 24, (superblock_flags(sb) & ~FIXED_HMAC) | RECALCULATING)
            struct.pack_into("<Q", sb, 32, 0)
            os.pwrite(fd, bytes(sb), 0)
        os.fsync(fd)
    finally:
        os.close(fd)
    return geom


def empty_journal(image, geom):
    magic = 0x1111111111111111
    start, section = 8 * 512, geom["section"] * 512
    with open(image, "r+b") as f:
        f.seek(start)
        journal = bytearray(f.read(geom["sections"] * section))
        for i in range(geom["sections"]):
            for j in range(geom["section"]):
                sec = i * section + j * 512
                struct.pack_into("<Q", journal, sec + 504, magic ^ ((i << 32) | j))
                if j < 8:
                    for e in range(geom["per_ms"]):
                        struct.pack_into("<I", journal, sec + e * geom["entry"] + 4, 0xFFFFFFFF)
        f.seek(start)
        f.write(journal)
        f.flush()
        os.fsync(f.fileno())


def wait_retag(name):
    for _ in range(7200):
        s = output("dmsetup", "status", name).split()
        if (len(s) == 6 and s[4] == s[5]) or len(s) == 5:
            return " ".join(s)
        time.sleep(0.5)
    die("dm-integrity did not finish re-tagging")


def file_blocks(path):
    blocks = []
    for line in output("filefrag", "-b4096", "-e", path).splitlines():
        t = line.replace("..", " ").replace(":", " ").split()
        if t and t[0].isdigit():
            try:
                a, b = int(t[3]), int(t[4])
            except (IndexError, ValueError):
                continue
            blocks += range(a, b + 1)
    return blocks


def inode_block(dev, path):
    ino = output("stat", "-c", "%i", path).strip()
    for line in output("debugfs", "-R", "imap <%s>" % ino, dev).splitlines():
        if "located at block " in line:
            return int(line.split("located at block ")[1].split(",")[0])
    die("debugfs: inode of %s not found" % path)


class Volume:
    def __init__(self, image, name, size_mb=64, tag_size=None, sector_size=4096, journal_mac=False,
                 crypt=False, discards=False):
        self.image, self.name, self.size_mb = str(image), name, size_mb
        self.ikey, self.jkey, self.ckey = (self.image + n for n in (".ikey", ".jkey", ".ckey"))
        self.tag_size, self.sector_size = tag_size, sector_size
        self.journal_mac, self.crypt, self.discards = journal_mac, crypt, discards
        self.int_dev, self.crypt_dev = "/dev/mapper/" + name, "/dev/mapper/%s_c" % name
        self.loop = None
        self.geom = None

    @property
    def dev(self):
        return self.crypt_dev if self.crypt else self.int_dev

    def format(self):
        for k, n in ((self.ikey, 32), (self.jkey, 32), (self.ckey, 64)):
            if not os.path.exists(k):
                with open(k, "wb") as f:
                    f.write(os.urandom(n))
                os.chmod(k, 0o600)
        with open(self.image, "wb") as f:
            f.truncate(self.size_mb << 20)
        cmd = ["integritysetup", "format", "-q", self.image, "--integrity", "hmac-sha256",
               "--integrity-key-file", self.ikey, "--integrity-key-size", "32"]
        if self.sector_size:
            cmd += ["--sector-size", self.sector_size]
        if self.tag_size:
            cmd += ["--tag-size", self.tag_size]
        if self.journal_mac:
            cmd += ["--journal-integrity", "hmac-sha256", "--journal-integrity-key-file",
                    self.jkey, "--journal-integrity-key-size", "32"]
        sudo(*cmd, input=b"YES\n", capture_output=True)
        self.geom = layout(read_superblock(self.image))

    def attach(self):
        self.loop = output("losetup", "-f", "--show", os.path.abspath(self.image)).strip()

    def detach(self):
        if self.loop:
            sudo("losetup", "-d", self.loop, check=False, capture_output=True)
            self.loop = None

    def open(self, journal=False, table=None):
        if table:
            sudo("dmsetup", "create", "--noudevsync", self.name, "--table", table, capture_output=True)
            wait_node(self.int_dev, True)
            return
        cmd = ["integritysetup", "open", self.loop, self.name, "--integrity", "hmac-sha256",
               "--integrity-key-file", self.ikey, "--integrity-key-size", "32"]
        if self.journal_mac:
            cmd += ["--journal-integrity", "hmac-sha256", "--journal-integrity-key-file",
                    self.jkey, "--journal-integrity-key-size", "32"]
        if not journal:
            cmd += ["--integrity-no-journal"]
        if self.discards:
            cmd += ["--allow-discards"]
        sudo(*cmd, capture_output=True)
        if self.crypt:
            sudo("cryptsetup", "open", "--type", "plain", "--cipher", "aes-xts-plain64", "--key-file",
                 self.ckey, "--key-size", "512", "--sector-size", "4096", self.int_dev, self.name + "_c",
                 capture_output=True)

    def close(self):
        if self.crypt:
            sudo("dmsetup", "remove", "--noudevsync", self.name + "_c", check=False, capture_output=True)
            wait_node(self.crypt_dev, False, required=False)
        sudo("dmsetup", "remove", "--noudevsync", self.name, check=False, capture_output=True)
        wait_node(self.int_dev, False, required=False)

    def mkfs(self):
        sudo("mkfs.ext4", "-q", "-F", "-b", "4096", self.dev, capture_output=True)

    def mount(self, mnt):
        os.makedirs(mnt, exist_ok=True)
        sudo("mount", self.dev, mnt)
        sudo("chmod", "0777", mnt)

    def umount(self, mnt):
        sudo("umount", mnt, check=False, capture_output=True)

    def locate(self, block):
        return locate(self.geom, block)

    def read(self, block):
        return sudo("dd", "if=" + self.int_dev, "of=/dev/null", "bs=%d" % (self.geom["spb"] * 512),
                    "count=1", "skip=%d" % block, "status=none", capture_output=True, check=False
                    ).returncode == 0

    def bypass(self, targets, via, key=None):
        if via == "recalc":
            if self.crypt:
                sudo("dmsetup", "suspend", self.name + "_c")
            sudo("dmsetup", "suspend", self.name)
            write_targets(self.image, targets, "recalc")
            sudo("dmsetup", "resume", self.name)
            wait_retag(self.name)
            if self.crypt:
                sudo("dmsetup", "resume", self.name + "_c")
        else:
            self.close()
            write_targets(self.image, targets, via, key)
            self.open()

    def teardown(self, mnt=None):
        if mnt:
            self.umount(mnt)
        self.close()
        self.detach()
        for line in output("losetup", "-j", os.path.abspath(self.image)).splitlines():
            sudo("losetup", "-d", line.split(":")[0], check=False, capture_output=True)


def primitive(env="FI_PRIMITIVE"):
    via = {"i1": "i1", "i2": "recalc", "i3": "i3"}.get(os.environ.get(env, "i3"))
    if not via:
        die("FI_PRIMITIVE must be i1, i2 or i3")
    return via
