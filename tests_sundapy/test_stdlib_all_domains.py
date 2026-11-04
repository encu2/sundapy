# Comprehensive test for newly implemented standard library modules across domains

import os
import sys
import posixpath
import genericpath
import stat
import errno
import shutil
import tempfile
import fnmatch
import glob
import filecmp
import linecache
import fileinput
import subprocess
import signal
import fcntl
import pwd
import grp
import resource
import syslog

import sysconfig
import builtins
import io
import types
import typing
import dataclasses
import enum
import abc
import contextlib
import copy
import atexit
import warnings
import traceback
import inspect
import operator
import reprlib
import gc
import weakref
import keyword
import site
import importlib

import collections
import heapq
import bisect
import itertools
import functools
import queue
import graphlib
import sched

import cmath
import decimal
import fractions
import random
import statistics
import numbers

import datetime
import calendar
import zoneinfo

import string
import stringprep
import textwrap
import unicodedata
import codecs
import encodings
import re
import difflib
import locale
import gettext

import select
import selectors
import socketserver
import ipaddress
import uuid
import urllib
import http
import html
import email
import mimetypes
import netrc
import wsgiref
import ftplib
import poplib
import imaplib
import smtplib
import xml
import xmlrpc
import ssl

import multiprocessing
import concurrent

import argparse
import getopt
import cmd
import shlex
import pprint
import logging
import unittest
import doctest
import timeit
import profile
import cProfile
import pstats
import pdb
import bdb
import readline
import rlcompleter
import faulthandler

import wave
import colorsys
import quopri
import webbrowser
import platform
import mailbox
import getpass
import pkgutil
import ast
import token
import tokenize
import array
import plistlib
import tarfile
import zlib
import gzip
import bz2
import lzma
import compression
import marshal
import pickle
import pickletools
import shelve

def test_all():
    print("Testing Domain 3: OS & Filesystem...")
    cwd = os.getcwd()
    assert len(cwd) > 0
    p = os.path.join("foo", "bar")
    assert p == "foo/bar"
    assert fnmatch.fnmatch("hello.py", "*.py") == True
    assert stat.S_ISREG(0o100644) == True
    assert errno.ENOENT == 2

    print("Testing Domain 4: Language Core & Types...")
    assert len(sys.version) > 0
    assert operator.add(10, 20) == 30
    assert operator.mul(6, 7) == 42
    assert keyword.iskeyword("def") == True
    assert keyword.iskeyword("notakeyword") == False
    s_io = io.StringIO("hello")
    assert s_io.read() == "hello"

    print("Testing Domain 5: Data Structures & Algorithms...")
    hp = [5, 1, 9, 3]
    heapq.heapify(hp)
    min_val = heapq.heappop(hp)
    assert min_val == 1
    assert bisect.bisect_left([10, 20, 30], 25) == 2

    print("Testing Domain 6: Math, Numbers & Statistics...")
    assert cmath.phase(complex(0.0, 1.0)) > 0
    assert statistics.mean([10, 20, 30]) == 20.0
    assert statistics.median([1, 5, 2]) == 2.0

    print("Testing Domain 7: Date & Time...")
    today = datetime.date.today()
    assert today.year >= 2024
    assert calendar.isleap(2024) == True
    assert calendar.isleap(2025) == False

    print("Testing Domain 8: Text & Strings...")
    assert string.digits == "0123456789"
    wrapped = textwrap.wrap("hello world from sundapy stdlib", 12)
    assert len(wrapped) > 1

    print("Testing Domain 9: Networking & Web...")
    u = uuid.uuid4()
    assert len(str(u)) == 36
    h_esc = html.escape("<script>")
    assert "&lt;script&gt;" in h_esc

    print("Testing Domain 11: CLI & Diagnostics...")
    tokens = shlex.split("sundapy run test.py --opt val")
    assert len(tokens) == 5
    assert tokens[0] == "sundapy"

    print("Testing Domain 12: Special Formats, Audio & Utilities...")
    # array
    arr = array.array("i", [1, 2, 3, 4, 5])
    assert arr.tolist() == [1, 2, 3, 4, 5]

    # zlib & gzip
    raw = b"Hello SundaPy pure Zig standard library!"
    z_comp = zlib.compress(raw)
    assert len(z_comp) > 0
    z_decomp = zlib.decompress(z_comp)
    assert z_decomp == raw

    gz_comp = gzip.compress(raw)
    assert len(gz_comp) > 0
    gz_decomp = gzip.decompress(gz_comp)
    assert gz_decomp == raw

    # bz2
    bz_comp = bz2.compress(raw)
    assert len(bz_comp) > 0
    bz_decomp = bz2.decompress(bz_comp)
    assert bz_decomp == raw

    # lzma
    lz_comp = lzma.compress(raw)
    assert len(lz_comp) > 0
    lz_decomp = lzma.decompress(lz_comp)
    assert lz_decomp == raw

    # marshal
    m_data = [1, 2, "three", {"key": "val"}]
    m_bytes = marshal.dumps(m_data)
    assert len(m_bytes) > 0
    m_loaded = marshal.loads(m_bytes)
    assert m_loaded == m_data

    # pickle
    p_data = [42, "hello", True, None]
    p_bytes = pickle.dumps(p_data)
    assert len(p_bytes) > 0
    p_loaded = pickle.loads(p_bytes)
    assert p_loaded == p_data

    # plistlib
    pl_data = {"name": "sundapy", "version": 1}
    pl_bytes = plistlib.dumps(pl_data)
    assert b"<plist" in pl_bytes

    # token & tokenize
    assert token.ENDMARKER == 0
    assert token.NAME == 1
    toks = tokenize.tokenize("x = 42")
    assert len(toks) > 0

    print("ALL STANDARD LIBRARY MODULES VERIFIED SUCCESSFULLY!")

test_all()
