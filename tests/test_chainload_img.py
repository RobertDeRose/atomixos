"""Exercise the DP105F chain-load builder with synthetic Android v0 images."""

import gzip
import hashlib
import struct
import subprocess
import sys
from pathlib import Path

import pytest


SCRIPT = Path(__file__).resolve().parents[1] / "nix" / "build-chainload-img.py"
KERNEL = bytes(56) + b"ARMd" + bytes(4)
RESOURCE = b"RSCE\x00stock device tree and logos"


def stock_image(page=2048):
    """Returns a v0 image with unaligned payloads and nonzero padding.

    Args:
        page: Stock boot image page size in bytes.

    Returns:
        Header, padded payloads and a recognizable second stage.
    """
    # Magic, size/address pairs, tags address, page size, version and OS version.
    header = struct.pack("<8s10I", b"ANDROID!", page + 1, 1, 3, 2, len(RESOURCE), 3, 4, page, 0, 5)
    return header.ljust(1632, b"x").ljust(4 * page, b"!") + RESOURCE + b"unrelated"


def build(tmp_path, *, stock=None, kernel=KERNEL, error=None):
    """Runs the builder on synthetic inputs and checks rejected output.

    Args:
        tmp_path: Test directory.
        stock: Android boot image or None for the default fixture.
        kernel: Raw U-Boot bytes.
        error: Expected diagnostic for invalid input.

    Returns:
        The output bytes on success or None on an expected rejection.
    """
    raw, boot, out = (tmp_path / name for name in ("u-boot.bin", "boot.img", "out"))
    raw.write_bytes(kernel)
    boot.write_bytes(stock if stock is not None else stock_image())
    result = subprocess.run([sys.executable, SCRIPT, raw, boot, out], text=True, capture_output=True, check=False)
    assert raw.read_bytes() == kernel
    if error:
        assert result.returncode != 0
        assert error in result.stderr
        assert not out.exists()
        return None
    assert result.returncode == 0, result.stderr
    return out.read_bytes()


@pytest.mark.parametrize("page", [2048, 4096, 8192, 16384])
def test_v0_layout_and_reproducibility(tmp_path, page):
    """Verifies alignment, inherited fields and the digest of the patched payloads."""
    stock = stock_image(page)
    image = build(tmp_path, stock=stock)
    assert image == build(tmp_path, stock=stock)
    (size,) = struct.unpack_from("<I", image, 16)
    ramdisk = image[2 * page : 2 * page + size]
    assert b"TRAILER!!!\0" in gzip.decompress(ramdisk)
    kernel = bytearray(KERNEL)
    struct.pack_into("<Q", kernel, 16, 4096)
    parts = (kernel, ramdisk, RESOURCE)
    digest = hashlib.sha1(usedforsecurity=False)
    for part in parts:
        digest.update(part + struct.pack("<I", len(part)))
    header = bytearray(stock[:1632])
    struct.pack_into("<I", header, 8, len(kernel))
    struct.pack_into("<I", header, 16, size)
    header[576:608] = digest.digest() + bytes(12)
    assert image == b"".join(part.ljust(page, b"\0") for part in (header, *parts))


@pytest.mark.parametrize(("declared", "expected"), [(64, 8192), (10000, 12288)])
def test_image_size_includes_relocations_and_bss(tmp_path, declared, expected):
    """Both file-backed relocations and larger runtime requirements are preserved."""
    raw = bytearray(KERNEL + bytes(4096))
    struct.pack_into("<Q", raw, 16, declared)
    image = build(tmp_path, kernel=raw)
    assert struct.unpack_from("<Q", image, 2048 + 16) == (expected,)


@pytest.mark.parametrize(
    ("offset", "value", "error"),
    [
        (0, b"bad!", "magic"),
        (8, 0, "kernel"),
        (8, 0xFFFFFFFF, "payloads"),
        (16, 0xFFFFFFFF, "payloads"),
        (24, 0, "resource"),
        (24, 0xFFFFFFFF, "payloads"),
        (36, 0, "page size"),
        (36, 512, "page size"),
        (36, 3072, "page size"),
        (40, 1, "v0"),
        (4 * 2048, b"bad!", "resource"),  # Header, two kernel pages and one ramdisk page.
    ],
)
def test_invalid_stock(tmp_path, offset, value, error):
    """Rejects malformed Android headers and invalid resource data."""
    data = bytearray(stock_image())
    data[offset : offset + 4] = value if isinstance(value, bytes) else struct.pack("<I", value)
    build(tmp_path, stock=data, error=error)


# Truncate after the header page, two kernel pages, the ramdisk page and the resource magic.
@pytest.mark.parametrize(("length", "error"), [(1631, "header"), (4 * 2048 + 4, "payloads")])
def test_truncated_stock(tmp_path, length, error):
    """Rejects short headers and truncated resource data."""
    build(tmp_path, stock=stock_image()[:length], error=error)


@pytest.mark.parametrize("kernel", [KERNEL[:60], bytes(64)])
def test_invalid_uboot(tmp_path, kernel):
    """Requires a complete arm64 Image header."""
    build(tmp_path, kernel=kernel, error="arm64")


def test_image_size_overflow(tmp_path):
    """Rejects alignment overflow in the arm64 header."""
    raw = bytearray(KERNEL)
    struct.pack_into("<Q", raw, 16, 2**64 - 1)
    build(tmp_path, kernel=raw, error="64-bit")


def test_partition_overflow(tmp_path):
    """Rejects an image one byte beyond the space available for its kernel."""
    build(tmp_path, kernel=KERNEL.ljust(38 * 1024 * 1024 - 3 * 2048 + 1, b"\0"), error="partition")
