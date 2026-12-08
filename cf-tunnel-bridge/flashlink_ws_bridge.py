#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Zero-dependency WebSocket-to-FlashLink TCP/UDP multiplexer for Cloudflare Tunnel."""

import argparse
import asyncio
import base64
import hashlib
import hmac
import struct
import sys
from typing import Dict, Optional

WS_GUID = b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
ALLOWED_TCP_OFFSETS = {-8, -5, 0, 21}
UDP_OFFSETS = (9, 10, 11)

FRAME_TCP_OPEN = 0x01
FRAME_TCP_DATA = 0x02
FRAME_TCP_CLOSE = 0x03
FRAME_UDP_DATA = 0x04


def encode_ws_frame(opcode: int, payload: bytes) -> bytes:
    header = bytearray([0x80 | (opcode & 0x0F)])
    n = len(payload)
    if n < 126:
        header.append(n)
    elif n <= 0xFFFF:
        header.append(126)
        header.extend(struct.pack("!H", n))
    else:
        header.append(127)
        header.extend(struct.pack("!Q", n))
    return bytes(header) + payload


async def read_ws_frame(reader: asyncio.StreamReader) -> Optional[tuple[int, bytes]]:
    try:
        b1, b2 = await reader.readexactly(2)
    except asyncio.IncompleteReadError:
        return None
    opcode = b1 & 0x0F
    masked = (b2 & 0x80) != 0
    length = b2 & 0x7F
    if length == 126:
        length = struct.unpack("!H", await reader.readexactly(2))[0]
    elif length == 127:
        length = struct.unpack("!Q", await reader.readexactly(8))[0]
    if length > 4 * 1024 * 1024:
        raise ValueError("WebSocket frame too large")
    mask = await reader.readexactly(4) if masked else b""
    payload = bytearray(await reader.readexactly(length))
    if masked:
        for i in range(length):
            payload[i] ^= mask[i & 3]
    return opcode, bytes(payload)


class UdpRelayProtocol(asyncio.DatagramProtocol):
    def __init__(self, route_idx: int, send_ws):
        self.route_idx = route_idx
        self.send_ws = send_ws
        self.transport: Optional[asyncio.DatagramTransport] = None

    def connection_made(self, transport: asyncio.BaseTransport) -> None:
        self.transport = transport  # type: ignore[assignment]

    def datagram_received(self, data: bytes, addr) -> None:
        self.send_ws(bytes([FRAME_UDP_DATA, self.route_idx]) + data)


class BridgeSession:
    def __init__(self, writer: asyncio.StreamWriter, base_port: int, target_host: str):
        self.writer = writer
        self.base_port = base_port
        self.target_host = target_host
        self.tcp_writers: Dict[int, asyncio.StreamWriter] = {}
        self.tcp_tasks: Dict[int, asyncio.Task] = {}
        self.udp_transports: list[asyncio.DatagramTransport] = []
        self.closed = False

    def send_binary(self, data: bytes) -> None:
        if self.closed or self.writer.is_closing():
            return
        self.writer.write(encode_ws_frame(0x02, data))

    async def start_udp(self) -> None:
        loop = asyncio.get_running_loop()
        for idx, offset in enumerate(UDP_OFFSETS):
            transport, _ = await loop.create_datagram_endpoint(
                lambda i=idx: UdpRelayProtocol(i, self.send_binary),
                remote_addr=(self.target_host, self.base_port + offset),
            )
            self.udp_transports.append(transport)

    async def handle_frame(self, payload: bytes) -> None:
        if not payload:
            return
        kind = payload[0]
        if kind == FRAME_TCP_OPEN and len(payload) >= 7:
            flow_id, offset = struct.unpack("!Ih", payload[1:7])
            if offset not in ALLOWED_TCP_OFFSETS:
                self.send_binary(struct.pack("!BI", FRAME_TCP_CLOSE, flow_id))
                return
            await self._open_tcp(flow_id, self.base_port + offset)
        elif kind == FRAME_TCP_DATA and len(payload) >= 5:
            flow_id = struct.unpack("!I", payload[1:5])[0]
            w = self.tcp_writers.get(flow_id)
            if w and not w.is_closing():
                w.write(payload[5:])
                await w.drain()
        elif kind == FRAME_TCP_CLOSE and len(payload) >= 5:
            flow_id = struct.unpack("!I", payload[1:5])[0]
            await self._close_tcp(flow_id)
        elif kind == FRAME_UDP_DATA and len(payload) >= 2:
            idx = payload[1]
            if 0 <= idx < len(self.udp_transports):
                self.udp_transports[idx].sendto(payload[2:])

    async def _open_tcp(self, flow_id: int, port: int) -> None:
        try:
            r, w = await asyncio.open_connection(self.target_host, port)
        except OSError:
            self.send_binary(struct.pack("!BI", FRAME_TCP_CLOSE, flow_id))
            return
        self.tcp_writers[flow_id] = w
        self.tcp_tasks[flow_id] = asyncio.create_task(self._pump_tcp(flow_id, r))

    async def _pump_tcp(self, flow_id: int, reader: asyncio.StreamReader) -> None:
        try:
            while not self.closed:
                chunk = await reader.read(16384)
                if not chunk:
                    break
                self.send_binary(struct.pack("!BI", FRAME_TCP_DATA, flow_id) + chunk)
                await self.writer.drain()
        except Exception:
            pass
        finally:
            self.send_binary(struct.pack("!BI", FRAME_TCP_CLOSE, flow_id))
            await self._close_tcp(flow_id)

    async def _close_tcp(self, flow_id: int) -> None:
        w = self.tcp_writers.pop(flow_id, None)
        if w and not w.is_closing():
            w.close()
        task = self.tcp_tasks.pop(flow_id, None)
        if task and task is not asyncio.current_task():
            task.cancel()

    async def close(self) -> None:
        self.closed = True
        for fid in list(self.tcp_writers.keys()):
            await self._close_tcp(fid)
        for tr in self.udp_transports:
            tr.close()
        self.udp_transports.clear()


async def handle_client(
    reader: asyncio.StreamReader,
    writer: asyncio.StreamWriter,
    base_port: int,
    target_host: str,
    token: str,
) -> None:
    session: Optional[BridgeSession] = None
    try:
        raw_req = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=10)
        lines = raw_req.decode("utf-8", errors="replace").split("\r\n")
        headers: Dict[str, str] = {}
        for line in lines[1:]:
            if ":" in line:
                k, v = line.split(":", 1)
                headers[k.strip().lower()] = v.strip()

        if token:
            auth = headers.get("authorization", "")
            expected = f"Bearer {token}"
            if not hmac.compare_digest(auth, expected):
                writer.write(b"HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                await writer.drain()
                return

        ws_key = headers.get("sec-websocket-key")
        if not ws_key or headers.get("upgrade", "").lower() != "websocket":
            body = b"FlashLink WSS Tunnel Bridge Ready\n"
            writer.write(
                b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: "
                + str(len(body)).encode()
                + b"\r\nConnection: close\r\n\r\n"
                + body
            )
            await writer.drain()
            return

        accept = base64.b64encode(hashlib.sha1(ws_key.encode("ascii") + WS_GUID).digest()).decode("ascii")
        resp = (
            "HTTP/1.1 101 Switching Protocols\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
        )
        writer.write(resp.encode("ascii"))
        await writer.drain()

        session = BridgeSession(writer, base_port, target_host)
        await session.start_udp()

        while True:
            frame = await read_ws_frame(reader)
            if frame is None:
                break
            opcode, payload = frame
            if opcode == 0x08:  # Close
                writer.write(encode_ws_frame(0x08, b""))
                await writer.drain()
                break
            if opcode == 0x09:  # Ping -> Pong
                writer.write(encode_ws_frame(0x0A, payload))
                await writer.drain()
            elif opcode == 0x02:  # Binary
                await session.handle_frame(payload)
    except Exception:
        pass
    finally:
        if session is not None:
            await session.close()
        if not writer.is_closing():
            writer.close()


async def serve(listen_host: str, listen_port: int, base_port: int, target_host: str, token: str) -> None:
    server = await asyncio.start_server(
        lambda r, w: handle_client(r, w, base_port, target_host, token),
        listen_host,
        listen_port,
    )
    print(f"FlashLink WSS Bridge listening on http://{listen_host}:{listen_port} -> {target_host}:{base_port}", flush=True)
    async with server:
        await server.serve_forever()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--listen-host", default="127.0.0.1")
    parser.add_argument("--listen-port", type=int, default=47995)
    parser.add_argument("--base-port", type=int, default=47989)
    parser.add_argument("--target-host", default="127.0.0.1")
    parser.add_argument("--token", default="", help="Optional Bearer token required from iPhone client")
    args = parser.parse_args()
    try:
        asyncio.run(serve(args.listen_host, args.listen_port, args.base_port, args.target_host, args.token))
    except KeyboardInterrupt:
        return 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
