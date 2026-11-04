# Deep invocation verification of stdlib modules
import shutil
import tempfile
import filecmp
import linecache
import fileinput
import subprocess
import signal
import pwd
import grp
import resource
import sysconfig
import types
import dataclasses
import copy
import collections
import itertools
import functools
import queue
import random
import decimal
import fractions
import re
import difflib
import locale
import gettext
import ipaddress
import argparse
import getopt
import pprint
import logging
import timeit
import platform
import getpass
import ast
import pickletools
import colorsys
import urllib.parse

def add_fn(x, y):
    return x + y

def test_deep():
    print("1. Testing shutil & tempfile...")
    assert len(tempfile.gettempdir()) > 0
    t_file = tempfile.mktemp()
    assert len(t_file) > 0
    w = shutil.which("sh")
    assert w is not None

    print("2. Testing pwd, grp, resource, signal...")
    assert signal.SIGINT == 2
    assert signal.SIGTERM == 15
    u = pwd.getpwuid(0)
    assert u[0] == "root"
    g = grp.getgrgid(0)
    assert g[0] == "root"
    r = resource.getrlimit(resource.RLIMIT_NOFILE)
    assert len(r) == 2

    print("3. Testing sysconfig & platform...")
    plat = platform.system()
    assert plat in ["Linux", "Darwin", "Windows"]
    arch = platform.architecture()
    assert len(arch) == 2
    usr = getpass.getuser()
    assert len(usr) > 0
    p_cfg = sysconfig.get_platform()
    assert len(p_cfg) > 0

    print("4. Testing types, dataclasses, copy...")
    ns = types.SimpleNamespace()
    assert ns is not None
    orig = [1, [2, 3], {"a": 4}]
    cp = copy.copy(orig)
    assert cp == orig
    dcp = copy.deepcopy(orig)
    assert dcp == orig

    print("5. Testing collections, itertools, functools, queue...")
    c = collections.Counter(["a", "b", "a"])
    assert c["a"] == 2
    assert c["b"] == 1
    dq = collections.deque([1, 2, 3])
    assert len(dq) == 3
    dd = collections.defaultdict()
    assert dd is not None

    ch = list(itertools.chain([1, 2], [3, 4]))
    assert ch == [1, 2, 3, 4]
    iso = list(itertools.islice([10, 20, 30, 40], 2))
    assert iso == [10, 20]

    red = functools.reduce(add_fn, [1, 2, 3, 4, 5])
    assert red == 15

    q = queue.Queue()
    q.put(100)
    q.put(200)
    assert q.qsize() == 2
    assert q.get() == 100
    assert q.get() == 200

    print("6. Testing random, decimal, fractions...")
    r_val = random.randint(1, 10)
    assert 1 <= r_val <= 10
    ch_val = random.choice([42])
    assert ch_val == 42

    d1 = decimal.Decimal(10)
    assert d1 is not None
    fr = fractions.Fraction(1, 3)
    assert fr is not None

    print("7. Testing re, difflib, locale, gettext...")
    m = re.match("hello", "hello world")
    assert m is not None
    fa = re.findall("[0-9]+", "a12b34c")
    assert fa == ["12", "34"]

    matches = difflib.get_close_matches("appel", ["apple", "banana", "peach"])
    assert "apple" in matches

    loc = locale.getlocale()
    assert loc is not None
    gt = gettext.gettext("hello")
    assert gt == "hello"

    print("8. Testing ipaddress, urllib.parse...")
    ip = ipaddress.ip_address("127.0.0.1")
    assert ip.version == 4
    u_parsed = urllib.parse.urlparse("https://example.com/path?q=1")
    assert u_parsed["scheme"] == "https"
    q_str = urllib.parse.quote("hello world")
    assert q_str == "hello%20world"
    unq = urllib.parse.unquote("hello%20world")
    assert unq == "hello world"

    print("9. Testing argparse, getopt, pprint, logging...")
    parser = argparse.ArgumentParser()
    assert parser is not None
    opts, args = getopt.getopt(["-a", "foo"], "a:")
    assert len(opts) == 1
    pp_str = pprint.pformat({"k": "v"})
    assert "k" in pp_str
    logger = logging.getLogger("test")
    assert logger is not None

    print("10. Testing colorsys, ast, pickletools...")
    hsv = colorsys.rgb_to_hsv(1.0, 0.0, 0.0)
    assert len(hsv) == 3
    parsed_ast = ast.parse("x = 10")
    assert parsed_ast is not None
    p_dis = pickletools.dis(b"")
    assert p_dis is None

    print("DEEP STANDARD LIBRARY INVOCATION TEST PASSED!")

test_deep()
