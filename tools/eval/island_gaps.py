#!/usr/bin/env python3
"""island_gaps.py [--elf ELF] [--reset]: the island's input gaps while driving.

The island's mrm_handler counts, on its own clock and only while AUTONOMOUS,
how far apart it takes the heartbeat (/system/operation_mode/availability)
and the trajectory's advances (/si/in/trajectory_tick), and the heartbeat's
largest gap while not driving, into the RAM struct
`island_input_gaps` (mrm_handler_core.cpp). Those gaps bound the timeouts: a
timeout shorter than the longest gap the link delivers while nothing is wrong
stops the car for nothing. This reads the struct over SWD (MCU-Link + pyocd)
from the running board without halting it, and prints the histograms.
`--reset` zeroes the struct after reading (the counters also restart at
every board reset, which `just booth up` and `booth scenario` do).

Run it with the island's board venv (pyocd, pyelftools):
  third-party/safety-island/.venv-board/bin/python tools/eval/island_gaps.py
"""
import argparse
import struct
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
ELF = REPO / 'third-party/safety-island/build-board-booth/zephyr/zephyr.elf'
SYMBOL = 'island_input_gaps'
MAGIC = 0x47415053
WORDS = 1 + 6 + 1 + 6 + 1 + 1 + 3
AVAIL_EDGES = ('<=12', '<=20', '<=30', '<=50', '<=100', '>100')
TRAJ_EDGES = ('<=120', '<=150', '<=200', '<=300', '<=500', '>500')


def address(elf):
    from elftools.elf.elffile import ELFFile
    with open(elf, 'rb') as f:
        for sec in ELFFile(f).iter_sections():
            if sec.header.sh_type != 'SHT_SYMTAB':
                continue
            for sym in sec.get_symbol_by_name(SYMBOL) or []:
                return sym['st_value'], sym['st_size']
    sys.exit(f'island_gaps: no symbol {SYMBOL} in {elf} (an image before the gap counters?)')


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--elf', default=str(ELF))
    ap.add_argument('--reset', action='store_true', help='zero the counters after reading')
    a = ap.parse_args()
    addr, size = address(a.elf)
    if size != WORDS * 4:
        sys.exit(f'island_gaps: {SYMBOL} is {size} B, this reader expects {WORDS * 4}')
    from pyocd.core.helpers import ConnectHelper
    # as the island's tools/board/readout.py: attach, so the running image is not reset
    with ConnectHelper.session_with_chosen_probe(blocking=False, target_override='s32k344',
                                                 connect_mode='attach',
                                                 options={'frequency': 4000000}) as s:
        mem = s.board.target
        raw = bytes(mem.read_memory_block8(addr, size))
        if a.reset:
            mem.write_memory_block8(addr, [0] * size)
    w = struct.unpack(f'<{WORDS}I', raw)
    if w[0] != MAGIC and not w[16]:
        print('island_gaps: nothing counted yet (no take while AUTONOMOUS since the board reset)')
        return
    ah, amax, th, tmax, idle = w[1:7], w[7], w[8:14], w[14], w[15]
    print(f'heartbeat gaps (ms)   n={sum(ah)}  max {amax / 1000:.2f}')
    print('  ' + '  '.join(f'{e} {n}' for e, n in zip(AVAIL_EDGES, ah)))
    print(f'trajectory gaps (ms)  n={sum(th)}  max {tmax / 1000:.2f}')
    print('  ' + '  '.join(f'{e} {n}' for e, n in zip(TRAJ_EDGES, th)))
    print(f'heartbeat, largest gap while not driving (ms)  {idle / 1000:.2f}')
    bits, age, up = w[16], w[17], w[18]
    if bits:
        names = [n for b, n in ((1, 'heartbeat timeout'), (2, 'init failure'), (4, 'supervisor latch'),
                                (8, 'trajectory stale'), (16, 'mode unavailable'), (32, 'driving'))
                 if bits & b]
        print(f'first fault in AUTONOMOUS control: {", ".join(names) or "?"}; heartbeat age '
              f'{age / 1000:.2f} ms; uptime {up / 1000:.3f} s')


if __name__ == '__main__':
    main()
