#!/usr/bin/env python3
"""compose5.py <proof dir> <act> [<act> ...] -> <proof dir>/proof.mp4

The one-command proof runs: per act, the Orin's screen (RViz + the terminal running
`just booth <act>`) beside the laptop's CARLA chase view, aligned on their wall-clock
start stamps, with a caption band (title, the board's LED from the act's events, the
wall clock). Cut on the act's cue times (<act>.cues, from demo.sh's DEMO_CUES):
clean + bring-up + spawn at 8x, from 8 s before the planner runs to 8 s after the
standstill in real time, the verdict and the LED readout at 4x; a badge says which.
"""
import datetime
import os
import re
import subprocess
import sys
import time

ENC = (['-c:v', 'h264_nvenc', '-preset', 'p5', '-cq', '23', '-pix_fmt', 'yuv420p', '-threads', '8']
       if os.environ.get('PROOF_ENC') == 'nvenc'
       else ['-c:v', 'libx264', '-preset', 'veryfast', '-crf', '23', '-pix_fmt', 'yuv420p'])
D = sys.argv[1]
ACTS = sys.argv[2:]
TITLE = {
    'odd-exit': 'just booth odd-exit - the vehicle leaves its ODD, nobody answers: the safety island invokes the comfortable stop',
    'hpc-cutoff': 'just booth hpc-cutoff - the main computer freezes (Autoware and its heartbeat): the safety island stops the car',
    'planner-hang': 'just booth planner-hang - the planner hangs, the heartbeat lives on: the safety island sees no new plan and stops the car',
}
H, BAND, TOP = 720, 120, 44
FONT = '/usr/share/fonts/truetype/roboto/unhinted/RobotoTTF/Roboto-Bold.ttf'
if os.path.isdir(f'{D}/fonts'):
    FONT = f'{D}/fonts/Roboto-Bold.ttf'


def t0(p):
    return float(open(p).read().split()[0])


def dur(p):
    return float(subprocess.check_output(
        ['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', p]).decode())


def ts(s):
    s = max(s, 0.0)
    return f'{int(s // 3600)}:{int(s % 3600 // 60):02d}:{s % 60:05.2f}'


def cues(tag):
    out = []
    for ln in open(f'{D}/{tag}.cues'):
        w, text = ln.rstrip('\n').split(' ', 1)
        out.append((float(w), text))
    return out


def events(tag, day):
    """[(wall, kind)] from the act's evidence (demo.sh's build/demo/<run>)."""
    ev = f'{D}/{tag}.evidence'
    out = []
    utc0 = datetime.datetime.fromtimestamp(day, datetime.timezone.utc).replace(
        hour=0, minute=0, second=0, microsecond=0).timestamp()

    def epoch(hms):
        h, m, s = hms.split(':')
        return utc0 + int(h) * 3600 + int(m) * 60 + float(s)
    for ln in open(f'{ev}/act.log'):
        m = re.match(r'act_listener (\S+) mono=\S+: (\S+): frozen', ln)
        if m:
            out.append((epoch(m.group(1)), 'FAULT ' + m.group(2)))
    for ln in open(f'{ev}/takeover.log'):
        m = re.search(r'wall=(\d+\.\d+)', ln)
        if m and ('-> TOR_ACTIVE' in ln or 'mrm_state' in ln):
            out.append((float(m.group(1)), ln.split(' wall=')[0]))
    for ln in open(f'{ev}/arbiter.log'):
        m = re.search(r'wall=(\S+) mono', ln)
        if not m:
            continue
        if 'island EMERGENCY_STOP' in ln:
            out.append((epoch(m.group(1)), 'island mrm_state MRM_OPERATING/EMERGENCY_STOP'))
        elif 'MRM_SUCCEEDED' in ln:
            out.append((epoch(m.group(1)), 'island mrm_state MRM_SUCCEEDED/EMERGENCY_STOP'))
    return sorted(out)


GREEN, AMBER, RED, BLUE = '&H0060BF2F&', '&H0000A9F2&', '&H002D32E5&', '&H00E0A040&'


def led(tag, start, cue):
    drive = next((w for w, t in cue if t.startswith('planner running')), None)
    out = [(start, 'the island is reset with the booth; blue while it waits for Autoware, then green', BLUE)]
    if drive:
        out.append((drive, 'green - NORMAL (the island watches the main computer)', GREEN))
    seen = set()
    for w, k in events(tag, start):
        if k == 'FAULT hpc-lost':
            out.append((w, 'green - the main computer just froze: the island misses its heartbeat', GREEN))
        elif k.startswith('FAULT planner-stuck'):
            out.append((w, 'green - the planner just froze: the island misses new plans (the heartbeat is fine)', GREEN))
        elif '-> TOR_ACTIVE' in k:
            out.append((w, 'amber blinking - takeover requested (10 s to respond)', AMBER))
        elif 'MRM_OPERATING/COMFORTABLE_STOP' in k and 'c' not in seen:
            seen.add('c'); out.append((w, 'amber - the island: comfortable stop', AMBER))
        elif 'MRM_OPERATING/EMERGENCY_STOP' in k and 'e' not in seen:
            seen.add('e'); out.append((w, 'red blinking - the island: emergency stop', RED))
        elif 'MRM_SUCCEEDED' in k and 's' not in seen:
            seen.add('s'); out.append((w, 'red - the island stopped the car safely', RED))
    return sorted(out)


def blur(ow, until, src='s0', dst='s'):
    """[s0] -> [s]: until the booth is up, the desktops behind the terminals blurred (the
    browsers there are not part of the demo): the Orin left of its terminal column, the
    laptop all but its command-gate pane."""
    k, kl = H / 1200, H / 1080
    boxes = [(0, 0, round(1488 * k), H),                                   # Orin, left of the terminals
             (ow, 0, round(1920 * kl), round(860 * kl)),                   # laptop, above the pane
             (ow, round(860 * kl), round(725 * kl), H - round(860 * kl)),  # left of the pane
             (ow + round(1215 * kl), round(860 * kl), round(705 * kl), H - round(860 * kl))]
    g = f'[{src}]split=2[sa][sb];[sb]boxblur=28:3,split={len(boxes)}' + ''.join(f'[b{i}]' for i in range(len(boxes))) + ';'
    prev = 'sa'
    for i, (x, y, w, h) in enumerate(boxes):
        out = dst if i == len(boxes) - 1 else f'x{i}'
        g += f"[b{i}]crop={w}:{h}:{x}:{y}[c{i}];[{prev}][c{i}]overlay={x}:{y}:enable='lt(t,{until:.2f})'[{out}];"
        prev = out
    return g


def act(tag):
    o, l = f'{D}/{tag}.orin.mp4', f'{D}/{tag}.laptop.mp4'
    to, tl = t0(f'{D}/{tag}.orin.t0'), t0(f'{D}/{tag}.laptop.t0')
    start = max(to, tl)
    length = min(to + dur(o), tl + dur(l)) - start
    cue = cues(tag)
    drive = next(w for w, t in cue if t.startswith('planner running'))
    stop = next(w for w, t in cue if 'standstill' in t)
    a, b = max(0.0, drive - 8 - start), min(length, stop + 8 - start)
    segs = [(0.0, a, 8), (a, b, 1), (b, length, 4)]
    W = round(1920 * H / 1200 / 2) * 2 + round(1920 * H / 1080 / 2) * 2
    ass = f'{D}/{tag}.ass'
    with open(ass, 'w') as f:
        f.write(f'''[Script Info]
ScriptType: v4.00+
PlayResX: {W}
PlayResY: {H + BAND + TOP}

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, OutlineColour, BackColour, Bold, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV
Style: Title,Roboto,32,&H00F6F4F2&,&H00000000&,&H00000000&,1,1,0,0,1,24,24,{BAND - 48}
Style: Led,Roboto,30,&H00F6F4F2&,&H00000000&,&H00000000&,1,1,0,0,1,24,24,14
Style: Clock,Roboto,28,&H00B1A59A&,&H00000000&,&H00000000&,0,1,0,0,3,24,24,{BAND - 48}
Style: Head,Roboto,26,&H00F6F4F2&,&H00000000&,&H00000000&,1,1,0,0,7,16,16,8

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,{ts(0)},{ts(length)},Title,,0,0,0,,{TITLE[tag]}
Dialogue: 0,{ts(0)},{ts(length)},Head,,0,0,0,,AGX Orin: Autoware 2.1.0 in RViz + the command, typed and run
Dialogue: 0,{ts(0)},{ts(length)},Head,,{round(1920 * H / 1200 / 2) * 2 + 16},0,0,,Laptop: CARLA 1.0 chase view + the vehicle's command gate
''')
        lt = led(tag, start, cue)
        for i, (w, text, col) in enumerate(lt):
            s0 = w - start
            s1 = lt[i + 1][0] - start if i + 1 < len(lt) else length
            if s1 <= 0 or s0 >= length:
                continue
            f.write(f'Dialogue: 0,{ts(s0)},{ts(s1)},Led,,0,0,0,,NXP board (safety island) LED: '
                    f'{{\\c{col}}}●{{\\c&H00F6F4F2&}} {text}\n')
        s = 0
        while s < length:
            f.write(f'Dialogue: 0,{ts(s)},{ts(min(s + 1, length))},Clock,,0,0,0,,'
                    f'{time.strftime("%H:%M:%S", time.localtime(start + s))}\n')
            s += 1
    fd = f':fontsdir={D}/fonts' if os.path.isdir(f'{D}/fonts') else ''
    until = next(w for w, t in cue if t.startswith('booth up')) - start
    n = len(segs)
    # Per part: cut first, then thin to the frames the part will show (30/speed fps), so the
    # filters (blur, captions, overlays) run on those only; timestamps stay the recording's,
    # so the captions land right; the speed-up comes last. The blur only where it is needed.
    vf = f'[0:v]split={n}' + ''.join(f'[o{k}]' for k in range(n)) + ';'
    vf += f'[1:v]split={n}' + ''.join(f'[l{k}]' for k in range(n)) + ';'
    for k, (x, y, sp) in enumerate(segs):
        lbl = 'real time' if sp == 1 else f'{sp}x speed'
        col = '0x60BF2F' if sp == 1 else '0xF2A900'
        thin = f'trim={x:.3f}:{y:.3f},fps={30 / sp:.4f},scale=-2:{H}'
        vf += f'[o{k}]{thin}[oo{k}];[l{k}]{thin}[ll{k}];[oo{k}][ll{k}]hstack=inputs=2[h{k}];'
        if x < until:
            vf += blur(round(1920 * H / 1200 / 2) * 2, until, f'h{k}', f'hb{k}')
        else:
            vf += f'[h{k}]null[hb{k}];'
        vf += (f'[hb{k}]pad=iw:ih+{BAND}+{TOP}:0:{TOP}:color=0x101418,ass={ass}{fd},'
               f'setpts=(PTS-STARTPTS)/{sp},fps=30,'
               f"drawtext=fontfile={FONT}:text='{lbl}':fontcolor={col}:fontsize=26:"
               f'box=1:boxcolor=0x101418:boxborderw=6:x=w-tw-20:y=8[v{k}];')
    vf += ''.join(f'[v{k}]' for k in range(n)) + f'concat=n={n}:v=1:a=0[v]'
    outp = f'{D}/{tag}.side.mp4'
    hw = ['-hwaccel', 'cuda'] if os.environ.get('PROOF_ENC') == 'nvenc' else []
    subprocess.run(['nice', '-n', '19', 'ffmpeg', '-y', '-loglevel', 'error',
                    *hw, '-ss', f'{start - to:.3f}', '-i', o,
                    *hw, '-ss', f'{start - tl:.3f}', '-i', l,
                    '-t', f'{length:.3f}', '-filter_complex', vf, '-map', '[v]', *ENC, outp], check=True)
    print(f'{tag}: {length:.0f} s recorded -> {dur(outp):.0f} s; real time {a:.0f}-{b:.0f} s')
    return outp


parts = [act(t) for t in ACTS]
lst = f'{D}/parts.txt'
open(lst, 'w').write(''.join(f"file '{os.path.basename(p)}'\n" for p in parts))
subprocess.run(['ffmpeg', '-y', '-loglevel', 'error', '-f', 'concat', '-safe', '0', '-i', lst,
                '-c', 'copy', '-movflags', '+faststart', f'{D}/proof.mp4'], check=True)
print('->', f'{D}/proof.mp4', f'{os.path.getsize(f"{D}/proof.mp4") / 1e6:.0f} MB', f'{dur(f"{D}/proof.mp4"):.0f} s')
