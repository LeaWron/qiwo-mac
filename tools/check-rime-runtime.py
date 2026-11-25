"""Initialize the packaged engine and verify Lua is loaded, not merely present."""
import ctypes as c
from pathlib import Path
import sys
import tempfile


class Traits(c.Structure):
    _fields_ = [("data_size", c.c_int)] + [
        (name, c.c_char_p) for name in
        ("shared", "user", "name", "code", "version", "app")
    ] + [("modules", c.POINTER(c.c_char_p)), ("level", c.c_int)] + [
        (name, c.c_char_p) for name in ("log", "prebuilt", "staging")
    ]


class Api(c.Structure):
    _fields_ = [("size", c.c_int)] + [(name, c.c_void_p) for name in
        ("setup", "notify", "initialize", "finalize")]


class Module(c.Structure):
    _fields_ = [("data_size", c.c_int), ("module_name", c.c_char_p),
                ("initialize", c.c_void_p), ("finalize", c.c_void_p),
                ("get_api", c.c_void_p)]


app = Path(sys.argv[1]).resolve()
lib = c.CDLL(str(app / "Contents/Frameworks/librime.1.dylib"))
lib.rime_get_api.restype = c.POINTER(Api)
lib.RimeFindModule.argtypes = [c.c_char_p]
lib.RimeFindModule.restype = c.POINTER(Module)
api = lib.rime_get_api().contents
with tempfile.TemporaryDirectory(prefix="qiwo-runtime-") as temporary:
    traits = Traits()
    traits.data_size = c.sizeof(Traits) - c.sizeof(c.c_int)
    traits.shared = str(app / "Contents/SharedSupport").encode()
    traits.user = temporary.encode()
    traits.app = b"rime.qiwo-runtime-check"
    traits.log = b""
    c.CFUNCTYPE(None, c.POINTER(Traits))(api.setup)(c.byref(traits))
    c.CFUNCTYPE(None, c.POINTER(Traits))(api.initialize)(None)
    try:
        # A registered library alone is insufficient: the loader must have run.
        module = lib.RimeFindModule(b"lua")
        if not module:
            raise SystemExit("Packaged librime did not load the Lua plugin")
        # Check the initialization trace in CI as well as module registration.
        print("PASS: packaged engine loaded Lua")
    finally:
        c.CFUNCTYPE(None)(api.finalize)()
