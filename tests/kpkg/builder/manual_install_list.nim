import std/[unittest]
import ../../../kpkg/commands/buildcmd

suite "manual install list":
  test "forced rebuilds are included exactly once":
    check manualInstallList(@["libfoo"], @["app-a", "app-b", "app-a"]) ==
        @["libfoo", "app-a", "app-b"]
    let empty: seq[string] = @[]
    check manualInstallList(empty, empty) == empty
