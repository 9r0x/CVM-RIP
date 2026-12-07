import os
import struct
import subprocess
import sys
from pathlib import Path

SECTOR_SIZE = 512
SB_SECTORS = 8
JOURNAL_BLOCK_SECTORS = 8
JOURNAL_SECTOR_DATA = 504
JOURNAL_ENTRY_ROUNDUP = 8
JOURNAL_MAC_PER_SECTOR = 8
METADATA_PADDING_SECTORS = 8
SB_FLAG_HAVE_JOURNAL_MAC = 0x01
SB_FLAG_FIXED_PADDING = 0x08
SB_FLAG_FIXED_HMAC = 0x10


def roundup(x, n):
    return ((x + n - 1) // n) * n


def read_sb(img):
    blob = bytearray(Path(img).read_bytes()[:SECTOR_SIZE])
    if blob[:7] != b"integrt":
        sys.exit(f"bad superblock magic in {img}")
    return blob


def compute_layout(blob):
    tag_size, = struct.unpack_from("<H", blob, 10)
    journal_sections, = struct.unpack_from("<I", blob, 12)
    log2_il = struct.unpack_from("b", blob, 9)[0]
    log2_spb = blob[28]
    flags, = struct.unpack_from("<I", blob, 24)

    spb = 1 << log2_spb
    block_size = spb * SECTOR_SIZE
    interleave = 1 << log2_il

    je_size = roundup(8 + 8 * spb + tag_size, JOURNAL_ENTRY_ROUNDUP)
    sector_space = JOURNAL_SECTOR_DATA - (
        JOURNAL_MAC_PER_SECTOR if flags & SB_FLAG_HAVE_JOURNAL_MAC else 0)
    entries_per_ms = sector_space // je_size
    section_entries = entries_per_ms * JOURNAL_BLOCK_SECTORS
    section_sectors = JOURNAL_BLOCK_SECTORS + section_entries * spb
    initial_sectors = SB_SECTORS + journal_sections * section_sectors

    padding = (METADATA_PADDING_SECTORS << 9) if (flags & SB_FLAG_FIXED_PADDING) \
        else (1 << 9 << METADATA_PADDING_SECTORS)

    blocks_per_run = interleave // spb
    metadata_run_bytes = roundup(tag_size * blocks_per_run, padding)
    metadata_run_sectors = metadata_run_bytes // SECTOR_SIZE

    return dict(tag_size=tag_size, journal_sections=journal_sections,
                sectors_per_block=spb, block_size=block_size,
                interleave_sectors=interleave,
                journal_entry_size=je_size,
                entries_per_ms=entries_per_ms,
                section_sectors=section_sectors,
                initial_sectors=initial_sectors,
                blocks_per_run=blocks_per_run,
                metadata_run_sectors=metadata_run_sectors)


def block_locations(L, block):
    area = block // L["blocks_per_run"]
    off = block % L["blocks_per_run"]
    area_base = (L["initial_sectors"]
                 + area * (L["metadata_run_sectors"] + L["interleave_sectors"])) * SECTOR_SIZE
    tag_byte = area_base + off * L["tag_size"]
    block_byte = area_base + L["metadata_run_sectors"] * SECTOR_SIZE + off * L["block_size"]
    return block_byte, tag_byte


def empty_journal(img, L):
    COMMIT_IDS = [0x1111111111111111, 0x2222222222222222,
                  0x3333333333333333, 0x4444444444444444]
    MASK64 = (1 << 64) - 1
    j_start = SB_SECTORS * SECTOR_SIZE
    j_bytes = L["journal_sections"] * L["section_sectors"] * SECTOR_SIZE
    with open(img, "r+b") as f:
        f.seek(j_start)
        journal = bytearray(f.read(j_bytes))
        for i in range(L["journal_sections"]):
            sec_off = i * L["section_sectors"] * SECTOR_SIZE
            for j in range(L["section_sectors"]):
                sb = sec_off + j * SECTOR_SIZE
                cid = (COMMIT_IDS[0] ^ ((i << 32) | j)) & MASK64
                struct.pack_into("<Q", journal, sb + JOURNAL_SECTOR_DATA, cid)
                if j < JOURNAL_BLOCK_SECTORS:
                    for e in range(L["entries_per_ms"]):
                        struct.pack_into("<I", journal,
                                         sb + e * L["journal_entry_size"] + 4,
                                         0xFFFFFFFF)
        f.seek(j_start)
        f.write(journal)
        f.flush()
        os.fsync(f.fileno())


def brute_force(img, loop, tag_off, name, alg, key, key_size):
    for i in range(256):
        with open(img, "r+b") as f:
            f.seek(tag_off)
            f.write(bytes([i]))
            f.flush()
            os.fsync(f.fileno())
        subprocess.run(["sudo", "integritysetup", "open", loop, name,
                        "--integrity", alg,
                        "--integrity-key-file", str(key),
                        "--integrity-key-size", str(key_size)],
                       check=True, capture_output=True)
        r = subprocess.run(
            ["sudo", "dd", f"if=/dev/mapper/{name}", "of=/dev/null",
             "bs=4096", "count=1", "status=none"],
            capture_output=True)
        if r.returncode == 0:
            return i
        subprocess.run(["sudo", "integritysetup", "close", name], check=True)
        if (i + 1) % 32 == 0:
            print(f"  tried 0x00..0x{i:02x} ({i+1}/256)")
    return None
