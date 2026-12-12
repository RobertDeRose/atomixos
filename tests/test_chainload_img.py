"""Exercise the DP105F chain-load builder with synthetic Android v0 images."""

# ruff: noqa: PT009, PT027  # Use stdlib unittest under both normal and optimized Python.
import gzip
import hashlib
import runpy
import struct
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "nix" / "build-chainload-img.py"
KERNEL = bytes(56) + b"ARMd" + bytes(4)
RESOURCE = b"RSCE\x00stock device tree and logos"


def stock_image(page=2048):
    """Returns a v0 image with unaligned payloads and nonzero padding."""
    header = struct.pack("<8s10I", b"ANDROID!", page + 1, 1, 3, 2, len(RESOURCE), 3, 4, page, 0, 5)
    return header.ljust(1632, b"x").ljust(4 * page, b"!") + RESOURCE + b"unrelated"


class ChainloadTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.kernel, self.stock, self.output = (Path(tmp.name) / name for name in ("u-boot.bin", "boot.img", "out"))
        self.kernel.write_bytes(KERNEL)
        self.stock.write_bytes(stock_image())

    def build(self):
        """Runs the builder with the test interpreter's optimization setting."""
        argv = [str(path) for path in (SCRIPT, self.kernel, self.stock, self.output)]
        with patch.object(sys, "argv", argv), redirect_stdout(None):
            runpy.run_path(str(SCRIPT), run_name="__main__")
        return self.output.read_bytes()

    def check_rejected(self, error):
        with self.assertRaisesRegex(SystemExit, error):
            self.build()
        self.assertFalse(self.output.exists())

    def test_v0_layout_and_reproducibility(self):
        for page in (2048, 4096, 8192, 16384):
            with self.subTest(page=page):
                stock = stock_image(page)
                self.stock.write_bytes(stock)
                image = self.build()
                self.assertEqual(image, self.build())
                (size,) = struct.unpack_from("<I", image, 16)
                ramdisk = image[2 * page : 2 * page + size]
                self.assertIn(b"TRAILER!!!\0", gzip.decompress(ramdisk))
                parts = (KERNEL, ramdisk, RESOURCE)
                digest = hashlib.sha1(usedforsecurity=False)
                for part in parts:
                    digest.update(part + struct.pack("<I", len(part)))
                header = bytearray(stock[:1632])
                struct.pack_into("<I", header, 8, len(KERNEL))
                struct.pack_into("<I", header, 16, size)
                header[576:608] = digest.digest() + bytes(12)
                self.assertEqual(image, b"".join(part.ljust(page, b"\0") for part in (header, *parts)))

    def test_invalid_stock(self):
        stock = stock_image()
        for offset, value, error in (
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
            (8192, b"bad!", "resource"),
        ):
            with self.subTest(offset=offset, value=value):
                data = bytearray(stock)
                data[offset : offset + 4] = value if isinstance(value, bytes) else struct.pack("<I", value)
                self.stock.write_bytes(data)
                self.check_rejected(error)
        self.stock.write_bytes(stock[:1631])
        self.check_rejected("header")
        self.stock.write_bytes(stock[:8196])
        self.check_rejected("payloads")

    def test_invalid_uboot(self):
        for kernel in (KERNEL[:60], bytes(64)):
            self.kernel.write_bytes(kernel)
            self.check_rejected("arm64")

    def test_partition_overflow(self):
        with self.kernel.open("r+b") as kernel:
            kernel.truncate(38 * 1024 * 1024 - 3 * 2048 + 1)
        self.check_rejected("partition")


if __name__ == "__main__":
    unittest.main()
