#!/usr/bin/env python3
"""Check the local firmware inputs for the WCN3990 RAM image."""
import argparse
import re
import struct
from pathlib import Path

BOARD_FILES = {
    "bd_davinci.bin", "bd_wlan.bin", "bd_f10cn.bin",
    "bd_f10gl.bin", "bd_f11cn.bin", "bd_f11gl.bin",
}
NV_SIZES = {
    "nv-modemst1": 0x800000,
    "nv-modemst2": 0x800000,
    "nv-fsg": 0x800000,
    "nv-fsc": 0x40000,
}


def check(directory, board):
    allowed = {
        *NV_SIZES, *BOARD_FILES, "modem.mdt", "wlanmdsp.mbn",
        "firmware-5.bin", "0-rmtfs-ram",
    }
    segments = set()
    for entry in directory.iterdir():
        if entry.is_symlink() or not entry.is_file():
            raise ValueError(f"{entry.name}: expected a regular local file")
        if re.fullmatch(r"modem\.b[0-9]{2}", entry.name):
            segments.add(entry.name)
        elif entry.name not in allowed:
            raise ValueError(f"{entry.name}: unexpected file in the RAM firmware directory")
    if not segments:
        raise ValueError("no MPSS modem.bNN segments")

    required = {
        *NV_SIZES, *segments, board, "modem.mdt", "wlanmdsp.mbn",
        "firmware-5.bin", "0-rmtfs-ram",
    }
    for name in sorted(required):
        path = directory / name
        if not path.is_file() or path.stat().st_size == 0:
            raise ValueError(f"{name}: missing or empty")
    for name, size in NV_SIZES.items():
        if (directory / name).stat().st_size != size:
            raise ValueError(f"{name}: expected an unmodified {size}-byte snapshot")
    if (directory / board).stat().st_size > 128 * 1024:
        raise ValueError(f"{board}: exceeds the ICNSS driver limit of 128 KiB")
    if (directory / "0-rmtfs-ram").stat().st_size < 0x310000:
        raise ValueError("0-rmtfs-ram: insufficient space for DMA and page alignment")
    with (directory / "firmware-5.bin").open("rb") as stream:
        if stream.read(10) != b"QCA-ATH10K":
            raise ValueError("firmware-5.bin: missing ath10k API-5 header")


def prepare(directory):
    """Create the two host-generated files if they are absent."""
    metadata = bytearray(b"QCA-ATH10K\0".ljust(12, b"\0"))
    for kind, data in (
        (1, struct.pack("<I", 0x5BBEE4A4)),
        (2, bytes.fromhex("40 00 0c")),
        (5, struct.pack("<I", 4)),
        (6, struct.pack("<I", 3)),
    ):
        metadata.extend(struct.pack("<II", kind, len(data)))
        metadata.extend(data)
        metadata.extend(bytes(-len(data) % 4))

    for name in ("firmware-5.bin", "0-rmtfs-ram"):
        try:
            with (directory / name).open("xb") as stream:
                if name == "firmware-5.bin":
                    stream.write(metadata)
                else:
                    stream.truncate(0x310000)
        except FileExistsError:
            continue


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("board", choices=sorted(BOARD_FILES))
    parser.add_argument("--prepare", action="store_true",
                        help="create missing API-5 metadata and the blank RMTFS RAM file")
    args = parser.parse_args()
    try:
        if args.prepare:
            prepare(args.directory)
        check(args.directory, args.board)
    except (OSError, ValueError) as error:
        parser.exit(1, f"davinci Wi-Fi: {error}\n")


if __name__ == "__main__":
    main()
