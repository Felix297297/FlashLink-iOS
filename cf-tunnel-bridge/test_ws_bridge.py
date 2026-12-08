import asyncio
import os
import struct
import unittest

import flashlink_ws_bridge as bridge


class FakeReader:
    def __init__(self, data: bytes):
        self.buf = memoryview(data)
        self.pos = 0

    async def readexactly(self, n: int) -> bytes:
        if self.pos + n > len(self.buf):
            raise asyncio.IncompleteReadError(bytes(self.buf[self.pos:]), n)
        chunk = bytes(self.buf[self.pos : self.pos + n])
        self.pos += n
        return chunk


def run_sync(coro):
    try:
        coro.send(None)
    except StopIteration as exc:
        return exc.value
    raise AssertionError("Coroutine yielded unexpectedly")


def encode_client_ws_frame(opcode: int, payload: bytes) -> bytes:
    header = bytearray([0x80 | (opcode & 0x0F)])
    n = len(payload)
    if n < 126:
        header.append(0x80 | n)
    elif n <= 0xFFFF:
        header.append(0x80 | 126)
        header.extend(struct.pack("!H", n))
    else:
        header.append(0x80 | 127)
        header.extend(struct.pack("!Q", n))
    mask = os.urandom(4)
    header.extend(mask)
    masked = bytearray(payload)
    for i in range(n):
        masked[i] ^= mask[i & 3]
    return bytes(header) + bytes(masked)


class TestWsBridgeFraming(unittest.TestCase):
    def test_encode_and_read_ws_frames(self):
        for size in (0, 5, 125, 126, 1024, 70000):
            payload = os.urandom(size)
            raw = encode_client_ws_frame(0x02, payload)
            opcode, decoded = run_sync(bridge.read_ws_frame(FakeReader(raw)))
            self.assertEqual(opcode, 0x02)
            self.assertEqual(decoded, payload)

            server_raw = bridge.encode_ws_frame(0x02, payload)
            opcode2, decoded2 = run_sync(bridge.read_ws_frame(FakeReader(server_raw)))
            self.assertEqual(opcode2, 0x02)
            self.assertEqual(decoded2, payload)


if __name__ == "__main__":
    unittest.main()
