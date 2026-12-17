#!/usr/bin/env python3
"""Build the DP105F chain-load boot image.

Usage: build-chainload-img.py <u-boot.bin> <stock boot.img> <output>

The output is an Android boot image (header v0) for the frame's stock
`boot` partition, which the stock Rockchip U-Boot starts with booti:

- kernel: the chain-loaded mainline U-Boot (an arm64 Linux Image),
- ramdisk: an empty gzipped newc cpio (U-Boot is not Linux; nothing
  consumes it, but the format wants one),
- second: the stock resource image (stock DTB and boot logos) copied
  verbatim from the stock boot image, because stock U-Boot reads its
  own device tree and logos from it,
- header fields (page size, load addresses, OS version, name, kernel
  command line) inherited from the stock image; the v0 id field is
  recomputed as SHA-1 over the three payloads and their sizes.

The approach follows the framarchy project's chain-load build for the
sibling frame. The result must fit the 38 MiB stock boot partition.
"""

import gzip
import hashlib
import struct
import sys
from pathlib import Path


BOOT_PARTITION_LIMIT = 38 * 1024 * 1024
V0_HEADER_SIZE = 1632  # Through the 1024-byte extra command line.
KERNEL_SIZE_OFFSET = 8
RAMDISK_SIZE_OFFSET = 16
PAGE_SIZE_OFFSET = 36
IMAGE_ID = slice(576, 608)
PAGE_SIZES = (2048, 4096, 8192, 16384)


def align(n: int, page: int) -> int:
    """Rounds a byte count up to a page boundary.

    Args:
        n: Nonnegative byte count.
        page: Positive page size in bytes.

    Returns:
        The smallest multiple of page greater than or equal to n.
    """
    return (n + page - 1) // page * page


def empty_ramdisk() -> bytes:
    """Returns a gzipped newc archive containing only the trailer entry."""
    name = b"TRAILER!!!\x00"
    # newc: inode, mode, uid, gid, links, mtime, size, device pairs, name size, checksum.
    fields = [0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, len(name), 0]
    blob = b"070701" + b"".join(b"%08x" % v for v in fields) + name
    blob += b"\0" * ((4 - len(blob) % 4) % 4)
    blob += b"\0" * 1024
    return gzip.compress(blob, compresslevel=9, mtime=0)


def kernel_payload(path: Path) -> bytearray:
    """Extends the arm64 Image size to cover the U-Boot relocation table.

    Args:
        path: Raw U-Boot binary with the embedded arm64 Image header.

    Returns:
        A copy whose declared runtime size covers the entire file.

    Raises:
        SystemExit: The arm64 header is incomplete or its aligned size overflows.
    """
    with path.open("rb") as uboot:
        # A read this large always fails the partition limit after adding the v0 header.
        kernel = bytearray(uboot.read(BOOT_PARTITION_LIMIT))
    if len(kernel) < 64 or kernel[56:60] != b"ARMd":
        sys.exit("u-boot.bin has no complete arm64 Image header")
    # Stock firmware copies only image_size bytes. Relocations can follow _end.
    (declared,) = struct.unpack_from("<Q", kernel, 16)
    size = align(max(declared, len(kernel)), 4096)
    if size >= 1 << 64:
        sys.exit("aligned arm64 Image size exceeds the 64-bit header field")
    struct.pack_into("<Q", kernel, 16, size)
    return kernel


def main() -> None:
    """Reads u-boot.bin and stock boot.img and writes the chain-load image.

    Raises:
        SystemExit: Invalid arguments, invalid inputs or an oversized image.
    """
    if len(sys.argv) != 4:
        sys.exit("usage: build-chainload-img.py <u-boot.bin> <stock boot.img> <output>")
    uboot_path, stock_path, out_path = map(Path, sys.argv[1:])
    with stock_path.open("rb") as stock:
        header = bytearray(stock.read(V0_HEADER_SIZE))
        if len(header) != V0_HEADER_SIZE:
            sys.exit("truncated stock boot header")
        if header[:8] != b"ANDROID!":
            sys.exit("stock image has no Android boot magic")
        kernel_size, ramdisk_size, second_size = struct.unpack_from("<I4xI4xI", header, KERNEL_SIZE_OFFSET)
        page_size, header_version = struct.unpack_from("<II", header, PAGE_SIZE_OFFSET)
        if header_version != 0:
            sys.exit("expected a v0 stock boot image")
        if page_size not in PAGE_SIZES:
            sys.exit(f"unsupported stock boot page size: {page_size}")
        if not kernel_size:
            sys.exit("stock boot image has no kernel")

        second_off = page_size + align(kernel_size, page_size) + align(ramdisk_size, page_size)
        if second_off + second_size > min(stock_path.stat().st_size, BOOT_PARTITION_LIMIT):
            sys.exit("stock payloads exceed the boot image or partition")
        stock.seek(second_off)
        second = stock.read(second_size)
        if len(second) != second_size or not second.startswith(b"RSCE"):
            sys.exit("missing or invalid stock resource image (second stage)")

    kernel = kernel_payload(uboot_path)
    ramdisk = empty_ramdisk()
    parts = (kernel, ramdisk, second)
    image_size = page_size + sum(align(len(part), page_size) for part in parts)
    if image_size > BOOT_PARTITION_LIMIT:
        sys.exit(f"chainload image exceeds the {BOOT_PARTITION_LIMIT}-byte stock boot partition")

    # Android v0 requires SHA-1 for its image ID, not for authentication.
    digest = hashlib.sha1(usedforsecurity=False)
    for part in parts:
        digest.update(part)
        digest.update(struct.pack("<I", len(part)))

    # Inherit the v0 fields, replacing only the changed sizes and image ID.
    struct.pack_into("<I", header, KERNEL_SIZE_OFFSET, len(kernel))
    struct.pack_into("<I", header, RAMDISK_SIZE_OFFSET, len(ramdisk))
    header[IMAGE_ID] = digest.digest().ljust(32, b"\0")
    with out_path.open("wb") as output:
        for part in (header, *parts):
            output.write(part.ljust(align(len(part), page_size), b"\0"))
    print(f"chainload image: {image_size} bytes (kernel {len(kernel)}, ramdisk {len(ramdisk)}, second {len(second)})")


if __name__ == "__main__":
    main()
