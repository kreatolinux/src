import std/[unittest, os, strutils]
import ../../../kpkg/modules/builder/cache
import ../../../kpkg/modules/commonPaths

suite "archive cache path safety":
  test "version and target components cannot traverse the cache root":
    let path = archivePathFor("pkg", "1.0/../../escape", "../target")
    check path.startsWith(kpkgArchivesDir & "/system/")
    check not path.contains("..")
    check not path.contains("/../")
    check lastPathPart(path).startsWith("pkg-")
