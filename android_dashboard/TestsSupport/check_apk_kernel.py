"""Check the Lean kernel Android will load, before publishing an APK."""
from pathlib import Path
import struct
import sys
import zipfile

LIB = "liborb_kernel.so"
ABIS = ("arm64-v8a", "x86_64")
JNI = Path(__file__).resolve().parents[1] / "app/src/main/jniLibs"


def check(apk, jni=JNI):
    with apk.open("rb") as stream, zipfile.ZipFile(stream) as archive:
        # A dependency can advertise a device ABI with no kernel of its own.
        packaged = {name.split("/")[1] for name in archive.namelist()
                    if name.startswith("lib/") and name.endswith(".so")}
        if packaged != set(ABIS):
            raise ValueError(f"{apk}: packaged ABIs {sorted(packaged)} must match {ABIS}")
        entries = [item for item in archive.infolist()
                   if item.filename.startswith("lib/") and item.filename.endswith("/" + LIB)]
        expected = {f"lib/{abi}/{LIB}": jni / abi / LIB for abi in ABIS}
        if sorted(item.filename for item in entries) != sorted(expected):
            raise ValueError(f"{apk}: expected exactly one kernel for each of {ABIS}")
        for item in entries:
            if item.compress_type != zipfile.ZIP_STORED:
                raise ValueError(f"{item.filename}: kernel must be uncompressed")
            # The local header can have different padding from the central directory.
            stream.seek(item.header_offset + 26)
            name_size, extra_size = struct.unpack("<HH", stream.read(4))
            if (stream.tell() + name_size + extra_size) % 16384:
                raise ValueError(f"{item.filename}: kernel is not 16 KiB aligned")
            if archive.read(item) != expected[item.filename].read_bytes():
                raise ValueError(f"{item.filename}: kernel differs from the checked JNI binary")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("expected exactly one APK")
    check(Path(sys.argv[1]))
