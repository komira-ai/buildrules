"""shared_native: Mojo over two shared libraries the package provides: `libsdk`, which a program links, and `libengine`, which the package opens itself."""

from std.ffi import OwnedDLHandle, external_call
from std.sys.info import CompilationTarget

comptime _ENGINE: StaticString = (
    "libengine.dylib" if CompilationTarget.is_macos() else "libengine.so"
)


def sdk_answer() -> Int:
    return Int(external_call["sdk_answer", Int32]())


def engine_answer() raises -> Int:
    var lib = OwnedDLHandle(_ENGINE)
    return Int(lib.call["engine_answer", Int32]())
