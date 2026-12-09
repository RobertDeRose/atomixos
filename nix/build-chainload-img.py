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


def align(n, page):
    return (n + page - 1) // page * page


def empty_ramdisk():
    # A newc archive holding only the trailer entry, gzipped.
    name = b"TRAILER!!!\x00"
    fields = [0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, len(name), 0]
    blob = b"070701" + b"".join(b"%08x" % v for v in fields) + name
    blob += b"\0" * ((4 - len(blob) % 4) % 4)
    blob += b"\0" * 1024
    return gzip.compress(blob, mtime=0)


def main():
    uboot_path, stock_path, out_path = sys.argv[1:4]
    stock = Path(stock_path).read_bytes()
    assert stock[:8] == b"ANDROID!", "stock image has no Android boot magic"
    (
        kernel_size,
        kernel_addr,
        ramdisk_size,
        ramdisk_addr,
        second_size,
        second_addr,
        tags_addr,
        page_size,
        header_version,
        os_version,
    ) = struct.unpack_from("<10I", stock, 8)
    assert header_version == 0, "expected a v0 stock boot image"

    second_off = page_size + align(kernel_size, page_size) + align(ramdisk_size, page_size)
    second = stock[second_off : second_off + second_size]
    assert len(second) == second_size, "stock resource image (second stage) not found"
    assert second[:4] == b"RSCE", "stock resource image (second stage) not found"

    kernel = Path(uboot_path).read_bytes()
    assert kernel[56:60] == b"ARMd", "u-boot.bin has no arm64 Image header"
    ramdisk = empty_ramdisk()

    # Android v0 requires SHA-1 for its image ID, not for authentication.
    digest = hashlib.sha1(usedforsecurity=False)
    for part in (kernel, ramdisk, second):
        digest.update(part)
        digest.update(struct.pack("<I", len(part)))
    ident = digest.digest() + b"\0" * 12

    header = (
        struct.pack(
            "<8s10I",
            b"ANDROID!",
            len(kernel),
            kernel_addr,
            len(ramdisk),
            ramdisk_addr,
            len(second),
            second_addr,
            tags_addr,
            page_size,
            0,
            os_version,
        )
        + stock[48:576]  # name + kernel command line, inherited
        + ident
        + stock[608:page_size]  # extra command line + padding, inherited
    )
    img = (
        header
        + kernel.ljust(align(len(kernel), page_size), b"\0")
        + ramdisk.ljust(align(len(ramdisk), page_size), b"\0")
        + second
    )
    assert len(img) <= BOOT_PARTITION_LIMIT, (
        f"chainload image is {len(img)} bytes, over the "
        f"{BOOT_PARTITION_LIMIT}-byte stock boot partition"
    )
    Path(out_path).write_bytes(img)
    print(
        f"chainload image: {len(img)} bytes "
        f"(kernel {len(kernel)}, ramdisk {len(ramdisk)}, second {len(second)})"
    )


if __name__ == "__main__":
    main()
