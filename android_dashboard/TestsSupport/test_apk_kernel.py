import struct
import tempfile
import unittest
import warnings
import zipfile
from pathlib import Path

from check_apk_kernel import ABIS, JNI, LIB, check


class PackagedKernelTest(unittest.TestCase):
    def test_only_exact_loadable_pair_passes(self):
        for fault in ("none", "missing", "extra", "dependency", "duplicate", "stale", "compressed", "misaligned"):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory() as tmp:
                apk = Path(tmp) / "app.apk"
                with zipfile.ZipFile(apk, "w") as archive:
                    for abi in (*ABIS, "x86"):
                        if abi == "x86" and fault != "extra":
                            continue
                        if abi == ABIS[0] and fault == "missing":
                            continue
                        entry = zipfile.ZipInfo(f"lib/{abi}/{LIB}")
                        pad = -(archive.fp.tell() + 30 + len(entry.filename) + 4) % 16384
                        if fault != "misaligned":
                            entry.extra = struct.pack("<HH", 0xCAFE, pad) + bytes(pad)
                        if fault == "compressed":
                            entry.compress_type = zipfile.ZIP_DEFLATED
                        data = b"wrong" if fault == "stale" or abi == "x86" else (JNI / abi / LIB).read_bytes()
                        archive.writestr(entry, data)
                    if fault == "dependency":
                        archive.writestr("lib/armeabi-v7a/libandroidx.graphics.path.so", b"dependency")
                    if fault == "duplicate":
                        with warnings.catch_warnings():
                            warnings.filterwarnings("ignore", message="Duplicate name:")
                            archive.writestr(f"lib/{ABIS[0]}/{LIB}", b"duplicate")
                if fault == "none":
                    check(apk)
                else:
                    with self.assertRaises(ValueError):
                        check(apk)


if __name__ == "__main__":
    unittest.main()
