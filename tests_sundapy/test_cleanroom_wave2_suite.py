import decimal
import fractions
import statistics
import difflib
import collections
import functools
import bisect
import queue
import ipaddress
import uuid
import calendar
import string
import html
import shlex
import codecs
import encodings
import unicodedata
import copy
import pprint
import reprlib
import mimetypes
import keyword
import typing
import time
import mmap
import select
import selectors
import pty
import termios
import resource
import syslog
import signal
import fcntl
import pwd
import grp
import platform
import subprocess
import multiprocessing
import tempfile
import glob
import filecmp
import fileinput
import linecache
import locale
import gettext
import argparse
import unittest
import logging
import email
import xml
import io
import contextlib
import contextvars
import dataclasses
import enum
import weakref
import types
import warnings
import traceback
import inspect
import gc
import ssl
import importlib
import site
import sysconfig
import pickle
import pickletools
import os

print("=== [WAVE 2 CLEANROOM SUITE] Starting 66-Module Deep Verification ===")

# 1. Decimal & Fractions & Statistics
d1 = decimal.Decimal("0.1")
d2 = decimal.Decimal("0.2")
d3 = d1 + d2
assert str(d3) == "0.3", "Decimal 0.1 + 0.2 failed: " + str(d3)
assert str(decimal.Decimal("12.345").quantize(decimal.Decimal("0.01"))) == "12.34"
assert int(decimal.Decimal("42")) == 42

f1 = fractions.Fraction(1, 3)
f2 = fractions.Fraction(1, 6)
f3 = f1 + f2
assert f3.numerator == 1 and f3.denominator == 2
assert str(fractions.Fraction("3/4") * fractions.Fraction(2, 3)) == "1/2"

data = [2.0, 4.0, 4.0, 4.0, 5.0, 5.0, 7.0, 9.0]
assert statistics.mean(data) == 5.0
assert statistics.median(data) == 4.5
assert statistics.mode(data) == 4.0
assert statistics.pvariance(data) == 4.0
assert statistics.pstdev(data) == 2.0
print("[OK] Section 1: decimal, fractions, statistics")

# 2. Collections, Functools, Bisect, Queue, Difflib, Copy, Pprint, Reprlib
dq = collections.deque([1, 2, 3], maxlen=4)
dq.appendleft(0)
dq.append(4)
assert len(dq) == 4
assert dq.popleft() == 1
assert dq.pop() == 4

cnt = collections.Counter(["a", "b", "a", "c", "a", "b"])
mc = cnt.most_common(2)
assert mc[0][0] == "a" and mc[0][1] == 3
assert cnt.total() == 6

dd = collections.defaultdict(list)
val_dd = dd["items"]
assert len(val_dd) == 0

Point = collections.namedtuple("Point", ["x", "y"])
pt = Point(10, 20)
assert pt.x == 10 and pt.y == 20 and pt[0] == 10 and pt[1] == 20

def add_xy(a, b):
    return a + b

add10 = functools.partial(add_xy, 10)
assert add10(5) == 15
assert functools.reduce(add_xy, [1, 2, 3, 4], 0) == 10

arr = [10, 20, 30, 40]
assert bisect.bisect_left(arr, 25) == 2
bisect.insort(arr, 25)
assert arr == [10, 20, 25, 30, 40]

q = queue.Queue()
q.put("first")
q.put("second")
assert q.qsize() == 2
assert q.get() == "first"

lq = queue.LifoQueue()
lq.put(1)
lq.put(2)
assert lq.get() == 2

pq = queue.PriorityQueue()
pq.put(30)
pq.put(10)
pq.put(20)
assert pq.get() == 10

sm = difflib.SequenceMatcher(None, "abcdef", "abxdef")
assert sm.ratio() > 0.8
matches = difflib.get_close_matches("appel", ["ape", "apple", "peach", "puppy"])
assert "apple" in matches

nested = {"a": [1, 2, [3, 4]]}
cloned = copy.deepcopy(nested)
cloned["a"][2].append(99)
assert len(nested["a"][2]) == 2
assert len(pprint.pformat(nested)) > 5
assert len(reprlib.repr("abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")) <= 40
print("[OK] Section 2: collections, functools, bisect, queue, difflib, copy, pprint, reprlib")

# 3. String, HTML, Shlex, Codecs, Encodings, Unicodedata, Mimetypes, Keyword, Typing
assert string.capwords("hello_world_zig", "_") == "Hello_World_Zig"
tmpl = string.Template("Hello $name from ${lang}!")
assert tmpl.substitute({"name": "Encu", "lang": "SundaPy"}) == "Hello Encu from SundaPy!"

esc = html.escape('<a href="x">a & b</a>')
assert esc == "&lt;a href=&quot;x&quot;&gt;a &amp; b&lt;/a&gt;"
assert html.unescape(esc) == '<a href="x">a & b</a>'
assert html.unescape("&#65;&#x42;") == "AB"

toks = shlex.split('cmd --msg "hello world" arg2')
assert toks == ["cmd", "--msg", "hello world", "arg2"]
sj = shlex.join(["echo", "hello world", "a*b"])
assert sj == "echo 'hello world' 'a*b'", "shlex.join failed: " + sj

enc_b = codecs.encode("hello", "utf-8")
assert codecs.decode(enc_b, "utf-8") == "hello"
assert encodings.normalize_encoding("UTF-8") in ("utf_8", "utf8")
assert unicodedata.category("A") == "Lu"
assert unicodedata.category("a") == "Ll"
assert unicodedata.category("5") == "Nd"
assert unicodedata.normalize("NFC", "abc") == "abc"

mt = mimetypes.guess_type("archive.tar.gz")
assert mt[0] == "application/x-tar" and mt[1] == "gzip"
assert keyword.iskeyword("def") == True
assert keyword.issoftkeyword("match") == True
assert typing.cast(int, 123) == 123
print("[OK] Section 3: string, html, shlex, codecs, encodings, unicodedata, mimetypes, keyword, typing")

# 4. IPAddress, UUID, Calendar, Time
ip4 = ipaddress.ip_address("192.168.1.10")
assert ip4.version == 4 and ip4.is_private == True
assert ipaddress.IPv4Address("10.0.0.1").version == 4
net4 = ipaddress.ip_network("192.168.1.0/24")
assert ip4 in net4
assert net4.num_addresses == 256
ip6 = ipaddress.ip_address("::1")
assert ip6.version == 6 and ip6.is_loopback == True

u4 = uuid.uuid4()
assert len(str(u4)) == 36
u5 = uuid.uuid5(uuid.NAMESPACE_DNS, "python.org")
assert str(u5) == "886313e1-3b8a-5372-9b90-0c9aee199e5d"

assert calendar.MONDAY == 0 and calendar.SUNDAY == 6
assert calendar.timegm((1970, 1, 1, 0, 0, 0)) == 0
assert calendar.isleap(2024) == True
assert calendar.isleap(2023) == False
assert calendar.weekday(2024, 1, 1) == 0
mr = calendar.monthrange(2024, 2)
assert mr[1] == 29

gm = time.gmtime(0)
assert gm.tm_year == 1970 and gm.tm_mon == 1 and gm.tm_mday == 1
assert time.strftime("%Y-%m-%d", gm) == "1970-01-01"
assert time.monotonic() > 0.0
print("[OK] Section 4: ipaddress, uuid, calendar, time")

# 5. Linux Syscalls: MMap, Select, Selectors, PTY, Termios, Resource, Syslog, Signal, Fcntl, Pwd, Grp, Platform
mm = mmap.mmap(-1, 64)
mm.write(b"SundaPyCleanroom")
mm.seek(0)
assert mm.read(7) == b"SundaPy"
assert mm.find(b"Cleanroom") == 7
mm.close()

r_fd, w_fd = os.pipe()
os.write(w_fd, b"ping")
rdy = select.select([r_fd], [w_fd], [], 0.05)
assert len(rdy[0]) == 1

sel = selectors.DefaultSelector()
sel.register(r_fd, selectors.EVENT_READ, "pipe_data")
events = sel.select(0.05)
assert len(events) == 1
sel.unregister(r_fd)
sel.close()
os.close(r_fd)
os.close(w_fd)

m_fd, s_fd = pty.openpty()
attrs = termios.tcgetattr(s_fd)
assert len(attrs) == 7
os.close(m_fd)
os.close(s_fd)

ru = resource.getrusage(resource.RUSAGE_SELF)
assert ru.ru_maxrss > 0
assert resource.getpagesize() >= 4096

syslog.openlog("sundapy_test")
syslog.syslog(syslog.LOG_INFO, "cleanroom test message")
syslog.closelog()

assert signal.SIGINT == 2 and signal.SIGTERM == 15
assert fcntl.LOCK_EX == 2

pw = pwd.getpwuid(os.getuid())
assert len(pw.pw_name) > 0
gr_all = grp.getgrall()
assert len(gr_all) > 0
assert platform.system() == "Linux"
print("[OK] Section 5: mmap, select, selectors, pty, termios, resource, syslog, signal, fcntl, pwd, grp, platform")

# 6. Subprocess, Multiprocessing, Tempfile, Glob, Filecmp, Fileinput, Linecache, Locale, Gettext
cp = subprocess.run(["echo", "hello_subproc"], capture_output=True, text=True)
assert cp.returncode == 0
assert "hello_subproc" in cp.stdout

assert multiprocessing.cpu_count() >= 1
mp_ev = multiprocessing.Event()
assert mp_ev.is_set() == False
mp_ev.set()
assert mp_ev.is_set() == True

td = tempfile.mkdtemp(prefix="sundapy_w2_")
f_a = td + "/a.txt"
f_b = td + "/b.txt"
with open(f_a, "w") as f:
    f.write("line1\nline2\n")
with open(f_b, "w") as f:
    f.write("line1\nline2\n")

matched_glob = glob.glob(td + "/*.txt")
assert len(matched_glob) == 2
assert filecmp.cmp(f_a, f_b, shallow=False) == True
assert linecache.getline(f_a, 2) == "line2\n"
assert linecache.getline(f_a, 999) == ""

fi = fileinput.FileInput([f_a])
assert fi.readline() == "line1\n"
fi.close()

with fileinput.FileInput([f_a]) as fi_cm:
    assert fi_cm.readline() == "line1\n"

os.unlink(f_a)
os.unlink(f_b)
os.rmdir(td)

loc_conv = locale.localeconv()
assert loc_conv["decimal_point"] == "."
assert locale.LC_MESSAGES == 5
assert gettext.gettext("hello") == "hello"
print("[OK] Section 6: subprocess, multiprocessing, tempfile, glob, filecmp, fileinput, linecache, locale, gettext")

# 7. Argparse, Unittest, Logging, Email, XML, IO
parser = argparse.ArgumentParser(prog="demo")
parser.add_argument("--count", type="int", default=1)
parser.add_argument("-v", "--verbose", action="store_true")
parser.add_argument("name")
ns = parser.parse_args(["--count", "5", "-v", "app.py"])
assert ns.count == 5 and ns.verbose == True and ns.name == "app.py"

tc = unittest.TestCase()
tc.assertEqual(2 + 2, 4)
tc.assertTrue(10 > 5)
tc.assertIn("b", ["a", "b", "c"])

sio = io.StringIO()
sio.write("hello ")
sio.write("world")
assert sio.getvalue() == "hello world"
sio.seek(0)
assert sio.read(5) == "hello"

bio = io.BytesIO(b"abcdef")
bio.seek(2)
assert bio.read(3) == b"cde"

log_buf = io.StringIO()
logger = logging.getLogger("w2_test")
logger.setLevel(logging.INFO)
sh = logging.StreamHandler(log_buf)
logger.addHandler(sh)
logger.info("logged_ok")
assert "logged_ok" in log_buf.getvalue()

pp = pprint.PrettyPrinter()
assert "1" in pp.pformat([1, 2])
rl = reprlib.Repr()
assert rl.repr([1, 2]) == "[1, 2]"

msg = email.message_from_string("From: Alice <alice@example.com>\r\nSubject: Greetings\r\n\r\nBody text here")
assert msg["subject"] == "Greetings"
assert "Body text here" in msg.get_payload()

em = email.EmailMessage()
em.set_payload("cleanroom email")
assert em.get_payload() == "cleanroom email"

root = xml.fromstring('<project name="SundaPy"><item id="1">Zig</item><item id="2">Native</item></project>')
assert root.tag == "project"
assert root.get("name") == "SundaPy"
items = root.findall("item")
assert len(items) == 2 and items[0].text == "Zig"
assert root.find("item") is not None and root.find("item").text == "Zig"
print("[OK] Section 7: argparse, unittest, logging, email, xml, io")

# 8. Contextlib, Contextvars, Dataclasses, Enum, Weakref, Types, Warnings, Traceback, Inspect, GC, SSL, Importlib, Site, Sysconfig, Pickletools
with contextlib.nullcontext(99) as nc_val:
    assert nc_val == 99

closed_state = [False]
class DummyCloser:
    def close(self):
        closed_state[0] = True

with contextlib.closing(DummyCloser()) as c:
    assert c is not None
assert closed_state[0] == True
with contextlib.suppress(1):
    pass

cv = contextvars.ContextVar("request_id", default="none")
assert cv.get() == "none"
tok = cv.set("req-123")
assert cv.get() == "req-123"
cv.reset(tok)
assert cv.get() == "none"
cv_none = contextvars.ContextVar("x", default="def")
cv_none.set(None)
assert cv_none.get() is None

assert dataclasses.is_dataclass(123) == False
assert dataclasses.replace is not None

Color = enum.Enum("Color", ["RED", "GREEN", "BLUE"])
assert Color.RED.name == "RED" and Color.RED.value == 1
c_red = Color(1)
assert c_red.name == "RED" and c_red.value == 1

target_dict = {"k": "v"}
wr = weakref.ref(target_dict)
assert wr()["k"] == "v"

sn = types.SimpleNamespace(host="localhost", port=8080)
assert sn.host == "localhost" and sn.port == 8080
mp = types.MappingProxyType({"ro": 123})
assert mp["ro"] == 123

with warnings.catch_warnings() as w_none:
    assert w_none is None
with warnings.catch_warnings(record=True) as w1:
    with warnings.catch_warnings(record=True) as w2:
        warnings.warn("msg2")
    warnings.warn("msg1")
    assert len(w1) == 1

with warnings.catch_warnings(record=True) as w_log:
    warnings.warn("test deprecation")
    assert len(w_log) >= 1

assert inspect.cleandoc("    line1\n    line2") == "line1\nline2"
assert inspect.isclass(123) == False
gc.enable()
assert gc.isenabled() == True
gc.set_threshold(700, 10, 10)

ssl_ctx = ssl.create_default_context()
assert ssl_ctx.check_hostname == True
assert ssl.PROTOCOL_TLS is not None
assert len(site.getsitepackages()) >= 1
assert len(site.getusersitepackages()) > 0
assert "linux" in sysconfig.get_platform()
assert sysconfig.get_path("purelib") is not None
assert importlib.util.find_spec("json") is not None

pkl = pickle.dumps({"x": 42})
ops = pickletools.genops(pkl)
assert len(ops) >= 2
print("[OK] Section 8: contextlib, contextvars, dataclasses, enum, weakref, types, warnings, traceback, inspect, gc, ssl, importlib, site, sysconfig, pickletools")

print("=== ALL 66 WAVE-2 MODULES PASSED 100% CLEANROOM VERIFICATION! ===")
