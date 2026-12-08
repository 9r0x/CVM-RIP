#!/usr/bin/env python3
import os
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "common"))
import lab

HERE = os.path.dirname(os.path.abspath(__file__))
MNT, VENV = "/tmp/rip-c3-sup", "/tmp/rip-c3-venv"
AUTH_FILE = MNT + "/conf.d/http-auth.ini"
MAIN_CONFIG = "[supervisord]\n[include]\nfiles = conf.d/*.ini\n[inet_http_server]\nport = 127.0.0.1:9001\n"
READ_SERVER_CONFIG = """import sys
from supervisor.options import ServerOptions
options = ServerOptions()
options.configfile = sys.argv[1]
options.read_config(sys.argv[1])
servers = [c for c in options.configroot.supervisord.server_configs if c['family'].name == 'AF_INET']
print(servers[0]['port'], servers[0]['username'], servers[0]['password'])"""


def pad_block(body):
    return body + b"#" * (4095 - len(body)) + b"\n"


def read_server_config():
    return subprocess.run([VENV + "/bin/python", "-c", READ_SERVER_CONFIG, MNT + "/supervisord.conf"],
                          capture_output=True, text=True).stdout.split()


def describe(config):
    port, user, password = config
    auth = "user '%s', password set" % user if user != "None" else "no user, no password"
    return "inet_http_server on port %s, %s" % (port, auth)


def main():
    if not os.path.exists(VENV):
        subprocess.run([sys.executable, "-m", "venv", VENV], check=True)
        subprocess.run([VENV + "/bin/pip", "install", "-q", "-r", HERE + "/requirements.txt"], check=True)
    image = os.path.join(os.environ.get("IMG_DIR", "/tmp"), "rip-c3-sup.img")
    v = lab.Volume(image, "rip-c3sup", 64, tag_size=32)
    v.teardown(MNT)
    v.format()
    v.attach()
    v.open()
    v.mkfs()
    v.mount(MNT)
    try:
        os.makedirs(MNT + "/conf.d")
        with open(MNT + "/supervisord.conf", "w") as f:
            f.write(MAIN_CONFIG)
        with open(AUTH_FILE, "wb") as f:
            f.write(pad_block(b"[inet_http_server]\n") + pad_block(b"username = admin\npassword = admin-password\n"))
        lab.sudo("sync")
        control = read_server_config()
        block = lab.file_blocks(AUTH_FILE)[1]
        v.umount(MNT)
        v.close()
        _, tag_offset = v.locate(block)
        lab.write_bytes(v.image, tag_offset, bytes(v.geom["tag"]))
        v.open()
        v.mount(MNT)
        attack = read_server_config()
    finally:
        v.teardown(MNT)
    print("c3 supervisord include, file intact: %s" % describe(control))
    print("c3 supervisord include, block rejected (EIO): %s" % describe(attack))
    return control[1:] == ["admin", "admin-password"] and attack[1:] == ["None", "None"]


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
