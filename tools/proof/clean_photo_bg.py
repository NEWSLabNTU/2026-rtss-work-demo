#!/usr/bin/env python3
"""clean_photo_bg.py <photo> <out.jpg>: the booth-table photo for the pitch deck.

Keeps the laptop, the Orin's screen, the keyboard, the Orin and the NXP board
(traced as polygons, in the 2000-px-wide preview's pixels, for the photo taken
2026-12-04), paints everything else in the deck's page colour (#fcfcfa), crops
to the objects and writes a label on each machine.
"""
import sys

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont

PAGE = (255, 255, 255)                       # RGB of the deck's page (white)
KEEP = {
    'laptop': [(24, 196), (654, 184), (666, 592), (674, 625), (668, 792), (658, 846), (560, 872),
               (0, 888), (0, 748), (44, 645), (84, 625), (76, 570), (66, 480), (56, 380), (44, 280)],
    'screen': [(724, 342), (1279, 338), (1268, 703), (738, 705)],
    'keyboard': [(756, 744), (764, 734), (1395, 740), (1412, 752), (1426, 772), (1438, 802), (1448, 842), (1462, 885), (1475, 928), (1466, 943), (768, 947), (755, 935)],
    'orin': [(1466, 760), (1478, 744), (1500, 741), (1746, 739), (1797, 880), (1757, 1002), (1503, 1005), (1466, 936), (1451, 845), (1460, 792)],
    'board': [(1588, 702), (1770, 698), (1792, 758), (1700, 790), (1598, 792)],
    'probe': [(1698, 636), (1797, 636), (1797, 702), (1698, 702)],
    'harness': [(1752, 748), (1815, 765), (1852, 845), (1960, 868), (2000, 885), (2000, 978), (1935, 962), (1786, 862)],
}
SOFT = ('board', 'probe', 'harness')
CORE = [(1620, 712, 1750, 770), (1712, 648, 1785, 694), (1770, 790, 1808, 828)]   # sure board
LABELS = [  # text, anchor (preview px) the arrow points at, box centre (preview px), colour
    ('Laptop (Ubuntu): CARLA 1.0 server', (330, 700), (330, 960), (83, 83, 83)),
    ('HPC screen: Autoware 2.1.0 in RViz', (1000, 520), (1000, 290), (66, 133, 244)),
    ('HPC: Jetson AGX Orin', (1610, 870), (1450, 1060), (66, 133, 244)),
    ('Safety island: NXP S32K344', (1690, 740), (1760, 560), (0, 151, 167)),
]


def main():
    src, out = sys.argv[1], sys.argv[2]
    img = cv2.imread(src)
    H, W = img.shape[:2]
    k = W / 2000.0
    mask = np.zeros((H, W), np.uint8)
    pts = {n: np.array([(int(x * k), int(y * k)) for x, y in p], np.int32) for n, p in KEEP.items()}
    for n, p in pts.items():
        if n not in SOFT:
            cv2.fillPoly(mask, [p], 255)
    # the board, its probe and its wires lie among table and cables: GrabCut inside
    # their outlines (outside them is sure background)
    x0, y0r, x1, y1r = int(1540 * k), int(600 * k), W, int(1000 * k)
    roi = img[y0r:y1r, x0:x1]
    gm = np.full(roi.shape[:2], cv2.GC_BGD, np.uint8)
    for n in SOFT:
        cv2.fillPoly(gm, [pts[n] - (x0, y0r)], cv2.GC_PR_FGD)
    for (cx0, cy0, cx1, cy1) in CORE:
        gm[int(cy0 * k) - y0r:int(cy1 * k) - y0r, int(cx0 * k) - x0:int(cx1 * k) - x0] = cv2.GC_FGD
    bgm, fgm = np.zeros((1, 65), np.float64), np.zeros((1, 65), np.float64)
    cv2.grabCut(roi, gm, None, bgm, fgm, 6, cv2.GC_INIT_WITH_MASK)
    sub = np.where((gm == cv2.GC_FGD) | (gm == cv2.GC_PR_FGD), 255, 0).astype(np.uint8)
    sub = cv2.morphologyEx(sub, cv2.MORPH_OPEN, np.ones((5, 5), np.uint8))
    mask[y0r:y1r, x0:x1] = np.maximum(mask[y0r:y1r, x0:x1], sub)
    a = cv2.GaussianBlur(mask, (0, 0), 1.5 * k).astype(np.float32)[..., None] / 255.0
    back = np.full_like(img, PAGE[::-1])
    res = (img * a + back * (1 - a)).astype(np.uint8)
    # crop: the objects plus room for the labels
    y0, y1 = int(150 * k), int(1110 * k)
    pil = Image.fromarray(cv2.cvtColor(res[y0:y1], cv2.COLOR_BGR2RGB))
    d = ImageDraw.Draw(pil)
    font = ImageFont.truetype('/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf', int(34 * k))
    for text, (ax, ay), (bx, by), col in LABELS:
        ax, ay, bx, by = ax * k, ay * k - y0, bx * k, by * k - y0
        tw, th = d.textbbox((0, 0), text, font=font)[2:]
        pad = int(12 * k)
        box = (bx - tw / 2 - pad, by - th / 2 - pad, bx + tw / 2 + pad, by + th / 2 + pad)
        # the arrow from the box's nearest edge to the anchor
        ey = box[3] if ay > by else box[1]
        d.line([(bx, ey), (ax, ay)], fill=col, width=int(4 * k))
        r = int(7 * k)
        d.ellipse([ax - r, ay - r, ax + r, ay + r], fill=col)
        d.rounded_rectangle(box, radius=int(10 * k), fill=(255, 255, 255), outline=col, width=int(4 * k))
        d.text((bx - tw / 2, by - th / 2 - int(3 * k)), text, font=font, fill=col)
    pil.save(out, quality=92)
    print(out, pil.size)


if __name__ == '__main__':
    main()
