"""Prints the TCP ports that answer at an address: open_ports.py <ip> [first] [last]

Run on the phone against its own Wi-Fi address, this finds everything other devices
could connect to, whichever app opened it. Ports open only to 127.0.0.1 don't answer.
(Android doesn't let Termux list open ports, so each one is tried.)
"""
import socket
import sys
from concurrent.futures import ThreadPoolExecutor


def is_open(ip, port):
    with socket.socket() as s:
        s.settimeout(1)
        if s.connect_ex((ip, port)) != 0:
            return False
        try:
            # Linux can connect a socket to itself when it picks the port as its own
            return s.getsockname() != s.getpeername()
        except OSError:
            return False


if __name__ == "__main__":
    ip = sys.argv[1]
    first, last = (int(sys.argv[2]), int(sys.argv[3])) if len(sys.argv) > 3 else (1, 65535)
    ports = range(first, last + 1)
    with ThreadPoolExecutor(32) as pool:
        for port, found in zip(ports, pool.map(lambda p: is_open(ip, p), ports, chunksize=1)):
            if found:
                print(port)
