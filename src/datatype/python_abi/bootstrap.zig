pub const BOOTSTRAP_PY: [*:0]const u8 =
    \\import builtins, sys, os
    \\
    \\if not hasattr(sys, "argv") or len(sys.argv) == 0 or sys.argv == [""]:
    \\    try:
    \\        with open("/proc/self/cmdline", "rb") as _f:
    \\            _raw = _f.read().rstrip(b"\x00")
    \\            sys.argv = [a.decode("utf-8", "surrogateescape") for a in _raw.split(b"\x00")] or [""]
    \\    except Exception:
    \\        sys.argv = [""]
    \\
    \\_seen_paths = set()
    \\def _add_path(p, prepend):
    \\    if p:
    \\        _ap = os.path.abspath(p)
    \\        if _ap not in _seen_paths and os.path.isdir(_ap):
    \\            _seen_paths.add(_ap)
    \\            if _ap not in sys.path:
    \\                if prepend:
    \\                    sys.path.insert(0, _ap)
    \\                else:
    \\                    sys.path.append(_ap)
    \\
    \\_isolated = os.environ.get("SUNDAPY_ISOLATED", "") in ("1", "true", "TRUE", "yes", "YES") or getattr(sys.flags, "isolated", 0) == 1
    \\if "SUNDAPY_PYLIB" in os.environ:
    \\    _add_path(os.environ["SUNDAPY_PYLIB"], True)
    \\try:
    \\    _cwd = os.getcwd()
    \\    _add_path(os.path.join(_cwd, ".cache", "pyLibrary"), True)
    \\    _add_path(os.path.join(_cwd, "pyLibrary"), True)
    \\except Exception:
    \\    pass
    \\try:
    \\    _exe_dir = os.path.dirname(os.path.realpath("/proc/self/exe"))
    \\    for _root in (_exe_dir, os.path.dirname(_exe_dir), os.path.dirname(os.path.dirname(_exe_dir))):
    \\        if _root and _root != "/":
    \\            _add_path(os.path.join(_root, ".cache", "pyLibrary"), True)
    \\            _add_path(os.path.join(_root, "pyLibrary"), True)
    \\except Exception:
    \\    pass
    \\
    \\_ver_mm = f"{sys.version_info[0]}.{sys.version_info[1]}"
    \\_abi_t = "t" if "t" in getattr(sys, "abiflags", "") else ""
    \\if not _isolated:
    \\    for _env_var in ("VIRTUAL_ENV", "CONDA_PREFIX"):
    \\        _ep = os.environ.get(_env_var, "")
    \\        if _ep:
    \\            _add_path(os.path.join(_ep, "Lib", "site-packages"), False)
    \\            for _ld in ("lib", "lib64"):
    \\                _add_path(os.path.join(_ep, _ld, f"python{_ver_mm}{_abi_t}", "site-packages"), False)
    \\                if _abi_t:
    \\                    _add_path(os.path.join(_ep, _ld, f"python{_ver_mm}", "site-packages"), False)
    \\    if not os.environ.get("VIRTUAL_ENV"):
    \\        _add_path(os.path.expanduser(f"~/.local/lib/python{_ver_mm}{_abi_t}/site-packages"), False)
    \\
    \\for _cand in (os.environ.get("SUNDAPY_PYLIB", ""), os.path.join(os.getcwd(), ".cache", "pyLibrary")):
    \\    _stamp = os.path.join(_cand, ".sundapy_env") if _cand else ""
    \\    if _stamp and os.path.isfile(_stamp):
    \\        try:
    \\            _st_ver = ""
    \\            _st_ft = ""
    \\            with open(_stamp, "r", encoding="utf-8", errors="ignore") as _sf:
    \\                for _ln in _sf:
    \\                    if _ln.startswith("py_ver="):
    \\                        _st_ver = _ln.split("=", 1)[1].strip()
    \\                    elif _ln.startswith("free_threaded="):
    \\                        _st_ft = "t" if _ln.split("=", 1)[1].strip() == "1" else ""
    \\            if (_st_ver and _st_ver != _ver_mm) or (_st_ft and _st_ft != _abi_t):
    \\                sys.stderr.write(f"[SUNDAPY][C-ABI] Warning: .cache/pyLibrary built for Python {_st_ver}{_st_ft} but runtime loaded libpython {_ver_mm}{_abi_t}\n")
    \\        except Exception:
    \\            pass
    \\        break
    \\
    \\_tls = None
    \\_async_mods = None
    \\def _sundapy_eval_coro(obj):
    \\    global _tls, _async_mods
    \\    if _async_mods is None:
    \\        import threading, asyncio, inspect
    \\        _async_mods = (asyncio, inspect)
    \\        _tls = threading.local()
    \\    asyncio_m, inspect_m = _async_mods
    \\    if asyncio_m.iscoroutine(obj) or (hasattr(obj, "__class__") and obj.__class__.__name__ == "coroutine"):
    \\        loop = getattr(_tls, "loop", None)
    \\        if loop is None or loop.is_closed():
    \\            loop = asyncio_m.new_event_loop()
    \\            asyncio_m.set_event_loop(loop)
    \\            _tls.loop = loop
    \\        return loop.run_until_complete(obj)
    \\    elif inspect_m.isasyncgen(obj):
    \\        loop = getattr(_tls, "loop", None)
    \\        if loop is None or loop.is_closed():
    \\            loop = asyncio_m.new_event_loop()
    \\            asyncio_m.set_event_loop(loop)
    \\            _tls.loop = loop
    \\        async def _drain(gen):
    \\            items = []
    \\            try:
    \\                async for item in gen:
    \\                    items.append(item)
    \\            except Exception as e:
    \\                print(f"[sundapy_drain_warning]: {e}", file=sys.stderr)
    \\            return items
    \\        return loop.run_until_complete(_drain(obj))
    \\    return obj
    \\builtins._sundapy_eval_coro = _sundapy_eval_coro
    \\
;

pub const HTTPX_PATCH_PY: [*:0]const u8 =
    \\try:
    \\    import httpx as _hx
    \\    if not getattr(_hx, "_sundapy_patched", False):
    \\        _orig_ac = _hx.AsyncClient
    \\        def _patched_ac(*args, **kwargs):
    \\            kwargs.setdefault("follow_redirects", True)
    \\            kwargs.setdefault("timeout", None)
    \\            return _orig_ac(*args, **kwargs)
    \\        _hx.AsyncClient = _patched_ac
    \\        _orig_c = getattr(_hx, "Client", None)
    \\        if _orig_c is not None:
    \\            def _patched_c(*args, **kwargs):
    \\                kwargs.setdefault("follow_redirects", True)
    \\                kwargs.setdefault("timeout", None)
    \\                return _orig_c(*args, **kwargs)
    \\            _hx.Client = _patched_c
    \\        _hx._sundapy_patched = True
    \\except Exception:
    \\    pass
    \\
;
