"""A tiny VNC server for the self-test: four colour blocks, recording the input it receives.
Usage: vnc.py PORT LOGFILE"""
import socket, struct, sys
W, H = 640, 400
COLORS = [(200, 40, 40), (40, 160, 60), (40, 80, 200), (230, 180, 40)]

def need(c, n):
    b = b""
    while len(b) < n:
        d = c.recv(n - len(b))
        if not d: raise ConnectionError
        b += d
    return b

def main():
    s = socket.create_server(("127.0.0.1", int(sys.argv[1])))
    while True:
        c, _ = s.accept()
        with open(sys.argv[2], "a", buffering=1) as log:
            try: serve(c, log)
            except ConnectionError: log.write("closed\n")

def serve(c, log):
    c.sendall(b"RFB 003.008\n"); need(c, 12)
    c.sendall(b"\1\1"); need(c, 1); c.sendall(struct.pack(">I", 0)); need(c, 1)
    c.sendall(struct.pack(">HH", W, H) + struct.pack(">BBBBHHHBBBxxx", 32, 24, 0, 1, 255, 255, 255, 16, 8, 0) + struct.pack(">I", 4) + b"Test")
    shifts, big, sent = (16, 8, 0), 0, False
    while True:
        t = need(c, 1)[0]
        if t == 0:
            f = struct.unpack(">BBBBHHHBBBxxx", need(c, 19)[3:]); big, shifts = f[2], f[7:10]
            log.write(f"format {f[0]} {shifts}\n")
        elif t == 2: need(c, 4 * struct.unpack(">xH", need(c, 3))[0])
        elif t == 3:
            need(c, 9)
            if sent: continue
            sent = True
            px = [struct.pack(">I" if big else "<I", sum(v << k for v, k in zip(rgb, shifts))) for rgb in COLORS]
            top, bot = px[0] * (W // 2) + px[1] * (W // 2), px[2] * (W // 2) + px[3] * (W // 2)
            c.sendall(struct.pack(">BxH", 0, 1) + struct.pack(">HHHHi", 0, 0, W, H, 0) + top * (H // 2) + bot * (H // 2))
        elif t == 4:
            down, key = struct.unpack(">BxxI", need(c, 7)); log.write(f"key {down} {key:#x}\n")
        elif t == 5:
            b, x, y = struct.unpack(">BHH", need(c, 5)); log.write(f"pointer {b} {x} {y}\n")
        elif t == 6: need(c, struct.unpack(">xxxI", need(c, 7))[0])
        else: raise ConnectionError
main()
