#!/usr/bin/env python3
"""Verify captured PNG type, pixel size and nonempty decoded output."""
import struct, sys
from pathlib import Path
file=Path(sys.argv[1])
head=file.read_bytes()[:32]
assert head[:8]==b"\x89PNG\r\n\x1a\n" and head[12:16]==b'IHDR', file
w,h,depth,kind=struct.unpack(">IIBB",head[16:26])
want=tuple(int(z) for z in sys.argv[2].split("x"))
assert (w,h)==want,(file,(w,h),want)
assert depth==8 and kind in (2,6), (file,depth,kind)
assert file.stat().st_size>25_000,file
print(f"{file.name} {w}×{h} RGB{'A' if kind==6 else ''} {file.stat().st_size} B")
