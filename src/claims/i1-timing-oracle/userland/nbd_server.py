"""Minimal, correct read+write NBD server (pure Python 3 stdlib).

Serves a backing image FILE over a UNIX socket, usable as a QEMU -drive backend.
Newstyle FIXED handshake + option haggling (NBD_OPT_GO, NBD_OPT_EXPORT_NAME).
Transmission: READ / WRITE / DISC / FLUSH with simple replies.

NPFSM uses this so lab.py can BE the backend for the guest's dm-integrity trigger
disk (/dev/vdb). The key property: NbdServer(sock, image, on_read=cb) invokes
`cb(offset, length)` at the START of every NBD_CMD_READ and only sends the data
reply AFTER the callback returns. lab.py hangs "NP the R range" on that callback,
so the guest's dm-integrity processing (dm_integrity_rw_tag) is GUARANTEED to find
R non-present and fault into the NPFSM hook. on_read may be None.
"""

import os
import socket
import struct
import threading

NBDMAGIC = 0x4E42444D41474943
IHAVEOPT = 0x49484156454F5054
NBD_OPT_REPLY_MAGIC = 0x0003E889045565A9
NBD_FLAG_FIXED_NEWSTYLE = 1 << 0
NBD_FLAG_NO_ZEROES = 1 << 1
NBD_FLAG_C_FIXED_NEWSTYLE = 1 << 0
NBD_FLAG_C_NO_ZEROES = 1 << 1

NBD_OPT_EXPORT_NAME = 1
NBD_OPT_ABORT = 2
NBD_OPT_LIST = 3
NBD_OPT_GO = 7
NBD_OPT_INFO = 6

NBD_REP_ACK = 1
NBD_REP_SERVER = 2
NBD_REP_INFO = 3
NBD_REP_FLAG_ERROR = 1 << 31
NBD_REP_ERR_UNSUP = NBD_REP_FLAG_ERROR | 1
NBD_REP_ERR_INVALID = NBD_REP_FLAG_ERROR | 4

NBD_INFO_EXPORT = 0

NBD_FLAG_HAS_FLAGS = 1 << 0
NBD_FLAG_READ_ONLY = 1 << 1
NBD_FLAG_SEND_FLUSH = 1 << 2
NBD_FLAG_SEND_FUA = 1 << 3
NBD_FLAG_ROTATIONAL = 1 << 4
NBD_FLAG_SEND_TRIM = 1 << 5
NBD_FLAG_SEND_WRITE_ZEROES = 1 << 6

NBD_REQUEST_MAGIC = 0x25609513
NBD_SIMPLE_REPLY_MAGIC = 0x67446698

NBD_CMD_READ = 0
NBD_CMD_WRITE = 1
NBD_CMD_DISC = 2
NBD_CMD_FLUSH = 3
NBD_CMD_WRITE_ZEROES = 6

NBD_EPERM = 1
NBD_EIO = 5
NBD_EINVAL = 22
NBD_ENOSPC = 28


class NbdServer:
    """Single-client newstyle-fixed NBD server backed by a file.

    Parameters
    ----------
    sock_path : str   UNIX socket path to listen on.
    image_path : str  backing image file (opened read+write).
    on_read : callable or None
        on_read(offset, length) invoked at the start of every NBD_CMD_READ,
        before the data is read/sent.
    """

    def __init__(self, sock_path, image_path, on_read=None):
        self.sock_path = sock_path
        self.image_path = image_path
        self.on_read = on_read

        self._fd = os.open(image_path, os.O_RDWR)
        st = os.fstat(self._fd)
        self.size = st.st_size

        self.transmission_flags = (
            NBD_FLAG_HAS_FLAGS
            | NBD_FLAG_SEND_FLUSH
            | NBD_FLAG_SEND_WRITE_ZEROES
        )

        self._lsock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            os.unlink(sock_path)
        except FileNotFoundError:
            pass
        self._lsock.bind(sock_path)
        try:
            os.chmod(sock_path, 0o666)
        except OSError:
            pass
        self._lsock.listen(1)
        self._lsock.settimeout(0.5)

        self._stop = threading.Event()
        self._thread = None

    def serve_forever(self):
        """Accept one client at a time and serve until stop() is called."""
        try:
            while not self._stop.is_set():
                try:
                    conn, _ = self._lsock.accept()
                except socket.timeout:
                    continue
                except OSError:
                    break
                try:
                    self._handle_client(conn)
                except (ConnectionError, BrokenPipeError, OSError):
                    pass
                finally:
                    try:
                        conn.close()
                    except OSError:
                        pass
        finally:
            self._cleanup()

    def start_thread(self):
        """Convenience: run serve_forever() in a daemon thread."""
        self._thread = threading.Thread(target=self.serve_forever, daemon=True)
        self._thread.start()
        return self._thread

    def stop(self):
        self._stop.set()
        try:
            self._lsock.close()
        except OSError:
            pass
        if self._thread is not None:
            self._thread.join(timeout=2.0)

    def _cleanup(self):
        try:
            self._lsock.close()
        except OSError:
            pass
        try:
            os.close(self._fd)
        except OSError:
            pass
        try:
            os.unlink(self.sock_path)
        except OSError:
            pass

    @staticmethod
    def _recvn(conn, n):
        """Read exactly n bytes or raise ConnectionError on early EOF."""
        buf = bytearray()
        while len(buf) < n:
            chunk = conn.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("client closed connection")
            buf += chunk
        return bytes(buf)

    @staticmethod
    def _sendall(conn, data):
        conn.sendall(data)

    def _handle_client(self, conn):
        hs_flags = NBD_FLAG_FIXED_NEWSTYLE | NBD_FLAG_NO_ZEROES
        self._sendall(conn, struct.pack(">QQH", NBDMAGIC, IHAVEOPT, hs_flags))

        (client_flags,) = struct.unpack(">I", self._recvn(conn, 4))
        no_zeroes = bool(client_flags & NBD_FLAG_C_NO_ZEROES)

        if not self._option_haggle(conn, no_zeroes):
            return
        self._transmission(conn)

    def _option_haggle(self, conn, no_zeroes):
        while True:
            hdr = self._recvn(conn, 16)
            opt_magic, option, length = struct.unpack(">QII", hdr)
            data = self._recvn(conn, length) if length else b""

            if opt_magic != IHAVEOPT:
                return False

            if option == NBD_OPT_EXPORT_NAME:
                reply = struct.pack(">QH", self.size, self.transmission_flags)
                if not no_zeroes:
                    reply += b"\x00" * 124
                self._sendall(conn, reply)
                return True

            if option in (NBD_OPT_GO, NBD_OPT_INFO):
                if not self._handle_go(conn, option, data):
                    continue
                if option == NBD_OPT_GO:
                    return True
                continue

            if option == NBD_OPT_ABORT:
                self._opt_reply(conn, option, NBD_REP_ACK, b"")
                return False

            if option == NBD_OPT_LIST:
                name = b""
                self._opt_reply(
                    conn, option, NBD_REP_SERVER,
                    struct.pack(">I", len(name)) + name,
                )
                self._opt_reply(conn, option, NBD_REP_ACK, b"")
                continue

            self._opt_reply(conn, option, NBD_REP_ERR_UNSUP, b"")

    def _opt_reply(self, conn, option, rep_type, payload):
        self._sendall(
            conn,
            struct.pack(">QIII", NBD_OPT_REPLY_MAGIC, option, rep_type,
                        len(payload))
            + payload,
        )

    def _handle_go(self, conn, option, data):
        """Handle NBD_OPT_GO / NBD_OPT_INFO. Returns True on success (ACK sent)."""
        if len(data) < 4:
            self._opt_reply(conn, option, NBD_REP_ERR_INVALID, b"")
            return False
        (name_len,) = struct.unpack(">I", data[:4])
        pos = 4
        if len(data) < pos + name_len + 2:
            self._opt_reply(conn, option, NBD_REP_ERR_INVALID, b"")
            return False
        pos += name_len
        (n_info,) = struct.unpack(">H", data[pos:pos + 2])
        pos += 2

        info_payload = struct.pack(
            ">HQH", NBD_INFO_EXPORT, self.size, self.transmission_flags
        )
        self._opt_reply(conn, option, NBD_REP_INFO, info_payload)
        self._opt_reply(conn, option, NBD_REP_ACK, b"")
        return True

    def _transmission(self, conn):
        while not self._stop.is_set():
            try:
                hdr = self._recvn(conn, 28)
            except ConnectionError:
                return
            magic, flags, cmd_type, handle, offset, length = struct.unpack(
                ">IHHQQI", hdr
            )
            if magic != NBD_REQUEST_MAGIC:
                return

            if cmd_type == NBD_CMD_DISC:
                return

            if cmd_type == NBD_CMD_READ:
                if self.on_read is not None:
                    try:
                        self.on_read(offset, length)
                    except Exception:
                        self._simple_reply(conn, NBD_EIO, handle)
                        continue
                if offset + length > self.size:
                    self._simple_reply(conn, NBD_EINVAL, handle)
                    continue
                try:
                    data = os.pread(self._fd, length, offset)
                    if len(data) < length:
                        data = data + b"\x00" * (length - len(data))
                except OSError:
                    self._simple_reply(conn, NBD_EIO, handle)
                    continue
                self._simple_reply(conn, 0, handle)
                self._sendall(conn, data)
                continue

            if cmd_type == NBD_CMD_WRITE:
                try:
                    data = self._recvn(conn, length)
                except ConnectionError:
                    return
                if offset + length > self.size:
                    self._simple_reply(conn, NBD_ENOSPC, handle)
                    continue
                try:
                    written = 0
                    while written < length:
                        n = os.pwrite(self._fd, data[written:], offset + written)
                        if n <= 0:
                            raise OSError("short write")
                        written += n
                except OSError:
                    self._simple_reply(conn, NBD_EIO, handle)
                    continue
                self._simple_reply(conn, 0, handle)
                continue

            if cmd_type == NBD_CMD_FLUSH:
                try:
                    os.fsync(self._fd)
                    err = 0
                except OSError:
                    err = NBD_EIO
                self._simple_reply(conn, err, handle)
                continue

            if cmd_type == NBD_CMD_WRITE_ZEROES:
                if offset + length > self.size:
                    self._simple_reply(conn, NBD_ENOSPC, handle)
                    continue
                try:
                    zeros = b"\x00" * 65536
                    written = 0
                    while written < length:
                        chunk = min(length - written, len(zeros))
                        n = os.pwrite(self._fd, zeros[:chunk], offset + written)
                        if n <= 0:
                            raise OSError("short write")
                        written += n
                    err = 0
                except OSError:
                    err = NBD_EIO
                self._simple_reply(conn, err, handle)
                continue

            self._simple_reply(conn, NBD_EINVAL, handle)

    def _simple_reply(self, conn, error, handle):
        self._sendall(
            conn, struct.pack(">IIQ", NBD_SIMPLE_REPLY_MAGIC, error, handle)
        )


if __name__ == "__main__":
    import sys

    if len(sys.argv) < 3:
        print("usage: nbd_server.py <sock_path> <image_path>")
        sys.exit(1)

    def _trace(off, ln):
        print(f"on_read(offset={off}, length={ln})", flush=True)

    srv = NbdServer(sys.argv[1], sys.argv[2], on_read=_trace)
    print(f"serving {sys.argv[2]} ({srv.size} bytes) on {sys.argv[1]}",
          flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        srv.stop()
