import std/[unittest, os, posix]
import ../../../kpkg/modules/transactions/barrier

suite "history barrier without a session":
  test "keepTransaction does not need a pending history record":
    let root = getTempDir() / ("kpkg-barrier-" & $getpid())
    createDir(root)
    defer: removeDir(root)
    markHistoryBarrier(root, "package hooks may change untracked files")
    check currentHistoryPath(root) == ""
    check not dirExists(root / "var/lib/kpkg/history")
