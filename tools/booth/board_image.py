#!/usr/bin/env python3
"""board_image.py [ELF]: is the board running this image? Compares the board's flash
with the ELF's loadable segments (up to 64 KiB of each, from its start) over SWD,
attached, so the running island is neither halted nor reset. Exit 0: the same image.
Run it with the island's board venv (pyocd, pyelftools)."""
import sys
from pathlib import Path

from elftools.elf.elffile import ELFFile
from pyocd.core.helpers import ConnectHelper

REPO = Path(__file__).resolve().parents[2]
elf = Path(sys.argv[1]) if len(sys.argv) > 1 else REPO / 'third-party/safety-island/build-board-booth/zephyr/zephyr.elf'
LIMIT = 64 * 1024
segs = []
with open(elf, 'rb') as f:
    for s in ELFFile(f).iter_segments():
        # the S32K344's program flash: 0x00400000-0x007fffff
        if s['p_type'] == 'PT_LOAD' and s['p_filesz'] and 0x00400000 <= s['p_paddr'] < 0x00800000:
            segs.append((s['p_paddr'], s.data()[:LIMIT]))
if not segs:
    sys.exit(f'board_image: no flash segment in {elf}')
with ConnectHelper.session_with_chosen_probe(blocking=False, target_override='s32k344',
                                             connect_mode='attach',
                                             options={'frequency': 4000000}) as s:
    if s is None:
        sys.exit('board_image: no probe (MCU-LINK)')
    t = s.board.target
    for addr, want in segs:
        got = bytes(t.read_memory_block8(addr, len(want)))
        if got != want:
            n = next(i for i in range(len(want)) if got[i] != want[i])
            sys.exit(f'board_image: flash differs from {elf.name} at 0x{addr + n:08x}')
print(f'board_image: flash matches {elf.name} ({sum(len(w) for _, w in segs)} B compared in {len(segs)} segment(s))')
