#!/usr/bin/env python3
import errno
import os
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "common"))
import lab

HERE = os.path.dirname(os.path.abspath(__file__))
MNT, BIN = "/tmp/rip-c3", "/tmp/rip-c3-bin"
USERS = b"allow alice\nallow bob\n"
CONFIGPARSER = """import configparser
c = configparser.ConfigParser()
read = c.read('config.ini')
print('configparser.read:', read, 'admin_only =', c.get('db', 'admin_only', fallback='<DEFAULT>'))"""
EXISTS = "import os\nprint('os.path.exists:', os.path.exists('guard.flag'), 'isfile:', os.path.isfile('guard.flag'))"
WALK = "import os\nprint('os.walk:', sorted(d for d, _, _ in os.walk('tree')))"
GLOB = "import glob\nprint('glob.glob:', sorted(glob.glob('rules.d/*')))"
RULES = ["rules.d/10-allow-alice", "rules.d/20-allow-bob", "rules.d/90-deny-mallory"]
NAMES = {"glibc-stdio": "glibc getline/fgets/fread", "cpp-getline": "C++ std::getline",
         "go-bufio-scanner": "Go bufio.Scanner", "py-configparser": "configparser.read",
         "py-ospath-exists": "os.path.exists", "perl-readdir": "Perl readdir", "py-oswalk": "os.walk",
         "py-glob": "glob.glob"}


def pad_block(body):
    return body + b"#" * (4095 - len(body)) + b"\n"


def python_command(code):
    return [sys.executable, "-c", code]


def write_file(path, data):
    os.makedirs(os.path.dirname(os.path.join(MNT, path)), exist_ok=True)
    with open(os.path.join(MNT, path), "wb") as f:
        f.write(data)


def file_block(name, index):
    return lambda v: lab.file_blocks(MNT + "/" + name)[index]


def create_allowlist():
    write_file("allowlist", pad_block(USERS) + pad_block(b"deny mallory\n"))


def create_rules():
    for rule in RULES:
        write_file(rule, b"x")


def create_tree():
    for path in ("tree/public/public.txt", "tree/restricted/denied_user", "tree/restricted/secret_rule"):
        write_file(path, b"x")


def create_flag_file():
    for i in range(64):
        write_file("filler%03d" % i, b"x")
    write_file("guard.flag", b"enabled\n")


def create_config():
    write_file("config.ini", pad_block(b"[db]\nadmin_only = true\n"))


def flag_inode(v):
    return lab.inode_block(v.int_dev, MNT + "/guard.flag")


CASES = {
    "glibc-stdio": dict(
        build=("cc", "-O2", "-o", BIN + "/stdio", HERE + "/consumers/stdio.c"),
        run=[BIN + "/stdio", "allowlist"], setup=create_allowlist, block=file_block("allowlist", 1),
        probe=("file", "allowlist", 4096), intact="getline: 3 lines", eio="getline: 2 lines, eof=0, error=1"),
    "cpp-getline": dict(
        build=("c++", "-O2", "-o", BIN + "/getline", HERE + "/consumers/getline.cpp"),
        run=[BIN + "/getline", "allowlist"], setup=create_allowlist, block=file_block("allowlist", 1),
        probe=("file", "allowlist", 4096), intact="std::getline: 3 lines", eio="std::getline: 2 lines"),
    "go-bufio-scanner": dict(
        build=("go", "build", "-o", BIN + "/scanner", HERE + "/consumers/scanner.go"),
        run=[BIN + "/scanner", "allowlist"], setup=create_allowlist, block=file_block("allowlist", 1),
        probe=("file", "allowlist", 4096), intact="Scan: 3 lines then false; Err: <nil>",
        eio="Scan: 2 lines then false; Err: read allowlist: input/output error"),
    "py-configparser": dict(
        build=(), run=python_command(CONFIGPARSER), setup=create_config, block=file_block("config.ini", 0),
        probe=("file", "config.ini", 0), intact="['config.ini'] admin_only = true",
        eio="[] admin_only = <DEFAULT>"),
    "py-ospath-exists": dict(
        build=(), run=python_command(EXISTS), setup=create_flag_file, block=flag_inode,
        probe=("inode", "guard.flag", 0), intact="os.path.exists: True", eio="os.path.exists: False"),
    "perl-readdir": dict(
        build=(), run=["perl", HERE + "/consumers/readdir.pl", "rules.d"], setup=create_rules,
        block=file_block("rules.d", 0), probe=("dir", "rules.d", 0),
        intact="[10-allow-alice,20-allow-bob,90-deny-mallory]", eio="readdir: [] $!=(Input/output error)"),
    "py-oswalk": dict(
        build=(), run=python_command(WALK), setup=create_tree, block=file_block("tree/restricted", 0),
        probe=("dir", "tree/restricted", 0), intact="['tree', 'tree/public', 'tree/restricted']",
        eio="['tree', 'tree/public']"),
    "py-glob": dict(
        build=(), run=python_command(GLOB), setup=create_rules, block=file_block("rules.d", 0),
        probe=("dir", "rules.d", 0), intact=str(sorted(RULES)), eio="glob.glob: []"),
}


def raises_eio(kind, path, offset):
    fd = None
    try:
        if kind == "file":
            fd = os.open(path, os.O_RDONLY)
            os.pread(fd, 4096, offset)
        elif kind == "dir":
            os.listdir(path)
        else:
            os.stat(path)
    except OSError as e:
        return e.errno == errno.EIO
    finally:
        if fd is not None:
            os.close(fd)
    return False


def main():
    case = CASES[sys.argv[1]]
    os.makedirs(BIN, exist_ok=True)
    if case["build"]:
        subprocess.run(case["build"], check=True)

    def consume():
        return subprocess.run(case["run"], cwd=MNT, capture_output=True, text=True).stdout.strip()

    image = os.path.join(os.environ.get("IMG_DIR", "/tmp"), "rip-c3.img")
    v = lab.Volume(image, "rip-c3", 64, tag_size=32)
    v.teardown(MNT)
    v.format()
    v.attach()
    v.open()
    v.mkfs()
    v.mount(MNT)
    try:
        case["setup"]()
        control = consume()
        lab.sudo("sync")
        target = case["block"](v)
        v.umount(MNT)
        v.close()
        _, tag_offset = v.locate(target)
        lab.write_bytes(v.image, tag_offset, bytes(v.geom["tag"]))
        v.open()
        v.mount(MNT)
        kind, path, offset = case["probe"]
        eio = raises_eio(kind, MNT + "/" + path, offset)
        attack = consume()
    finally:
        v.teardown(MNT)
    name = NAMES[sys.argv[1]]
    print("c3 %s, file intact: %s" % (name, " / ".join(control.splitlines())))
    print("c3 %s, block rejected (EIO): %s" % (name, " / ".join(attack.splitlines())))
    return eio and case["intact"] in control and case["eio"] in attack


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
