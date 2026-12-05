#!/usr/bin/env python3
"""above.py <window title> [x y w h]: ask the window manager to keep the window above
(_NET_WM_STATE_ABOVE) and optionally move/resize it (_NET_MOVERESIZE_WINDOW). libX11 via
ctypes; no wmctrl needed."""
import ctypes, ctypes.util, sys
X = ctypes.cdll.LoadLibrary(ctypes.util.find_library('X11'))
X.XOpenDisplay.restype = ctypes.c_void_p
X.XDefaultRootWindow.restype = ctypes.c_ulong
X.XInternAtom.restype = ctypes.c_ulong
X.XDefaultRootWindow.argtypes = [ctypes.c_void_p]
X.XInternAtom.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
X.XFlush.argtypes = [ctypes.c_void_p]
X.XRaiseWindow.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
d = X.XOpenDisplay(None)
root = X.XDefaultRootWindow(d)
class XClientMessageEvent(ctypes.Structure):
    _fields_ = [('type', ctypes.c_int), ('serial', ctypes.c_ulong), ('send_event', ctypes.c_int),
                ('display', ctypes.c_void_p), ('window', ctypes.c_ulong), ('message_type', ctypes.c_ulong),
                ('format', ctypes.c_int), ('data', ctypes.c_long * 5)]
class XEvent(ctypes.Union):
    _fields_ = [('xclient', XClientMessageEvent), ('pad', ctypes.c_long * 24)]
def atom(n): return X.XInternAtom(d, n.encode(), 0)
# find the window by WM_NAME among the client list
X.XGetWindowProperty.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_long, ctypes.c_long, ctypes.c_int,
                                 ctypes.c_ulong, ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_int),
                                 ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_void_p)]
def prop(w, name, typ):
    t, f, n, b, p = ctypes.c_ulong(), ctypes.c_int(), ctypes.c_ulong(), ctypes.c_ulong(), ctypes.c_void_p()
    X.XGetWindowProperty(d, w, atom(name), 0, 4096, 0, typ, ctypes.byref(t), ctypes.byref(f), ctypes.byref(n), ctypes.byref(b), ctypes.byref(p))
    return p, n.value, f.value
p, n, _ = prop(root, '_NET_CLIENT_LIST', 33)  # XA_WINDOW
wins = ctypes.cast(p, ctypes.POINTER(ctypes.c_ulong))[:n] if n else []
target = None
for w in wins:
    q, m, _ = prop(w, '_NET_WM_NAME', atom('UTF8_STRING'))
    if not m:
        q, m, _ = prop(w, 'WM_NAME', 0)  # AnyPropertyType: xterm sets WM_NAME only
    name = ctypes.string_at(q, m).decode(errors='replace') if m else ''
    if name == sys.argv[1]:
        target = w
if target is None:
    sys.exit(f'no window named {sys.argv[1]!r}')
def send(msg, *data):
    e = XEvent()
    e.xclient.type = 33; e.xclient.send_event = 1; e.xclient.display = d
    e.xclient.window = target; e.xclient.message_type = atom(msg); e.xclient.format = 32
    for i, v in enumerate(data): e.xclient.data[i] = v
    X.XSendEvent.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_int, ctypes.c_long, ctypes.POINTER(XEvent)]
    X.XSendEvent(d, root, 0, (1 << 20) | (1 << 19), ctypes.byref(e))
send('_NET_WM_STATE', 1, atom('_NET_WM_STATE_ABOVE'), 0, 1)
if len(sys.argv) == 6:
    x, y, w, h = map(int, sys.argv[2:])
    send('_NET_MOVERESIZE_WINDOW', (1 << 8) | (1 << 9) | (1 << 10) | (1 << 11) | 10, x, y, w, h)
X.XRaiseWindow(d, target)
X.XFlush(d)
print(f'{sys.argv[1]}: above' + (' and placed' if len(sys.argv) == 6 else ''))
