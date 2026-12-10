"""Read-only integration check: Windows CF_DIB pixels equal an expected PNG."""
import argparse
import ctypes as c
import json
import struct
import time
from pathlib import Path
from PIL import Image, ImageChops

parser = argparse.ArgumentParser()
parser.add_argument('png', type=Path)
args = parser.parse_args()
user, kernel = c.WinDLL('user32', use_last_error=True), c.WinDLL('kernel32', use_last_error=True)
user.OpenClipboard.argtypes = [c.c_void_p]
user.OpenClipboard.restype = c.c_int
user.GetClipboardData.argtypes = [c.c_uint]
user.GetClipboardData.restype = c.c_void_p
kernel.GlobalLock.argtypes = [c.c_void_p]
kernel.GlobalLock.restype = c.c_void_p
kernel.GlobalUnlock.argtypes = [c.c_void_p]
kernel.GlobalSize.argtypes = [c.c_void_p]
kernel.GlobalSize.restype = c.c_size_t
for _ in range(20):
    if user.OpenClipboard(None):
        break
    time.sleep(0.05)
else:
    raise RuntimeError('Clipboard is busy')
handle = pointer = None
try:
    handle = user.GetClipboardData(8)
    if not handle:
        raise RuntimeError('Clipboard does not contain CF_DIB')
    pointer = kernel.GlobalLock(handle)
    if not pointer:
        raise RuntimeError('Cannot lock CF_DIB')
    size = kernel.GlobalSize(handle)
    raw = c.string_at(pointer, size)
finally:
    if pointer:
        kernel.GlobalUnlock(handle)
    user.CloseClipboard()
header, width, height, planes, bits, compression = struct.unpack_from('<IiiHHI', raw)
if header < 40 or width <= 0 or height == 0 or planes != 1 or bits != 32 or compression != 0:
    raise RuntimeError('Expected uncompressed 32-bit Windows DIB')
stride = width * 4
pixels = raw[header:header + stride * abs(height)]
actual = Image.frombytes('RGB', (width, abs(height)), pixels, 'raw', 'BGRX', stride, -1 if height > 0 else 1)
expected = Image.open(args.png).convert('RGB')
same = actual.size == expected.size and ImageChops.difference(actual, expected).getbbox() is None
print(json.dumps({'png': str(args.png), 'clipboard_size': actual.size, 'pixels_equal': same}))
if not same:
    raise SystemExit(1)
