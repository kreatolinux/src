## --binCache must let published or cached archives satisfy dependencies even
## when the build asks for --useCacheIfAvailable=false, which CI always does,
## while the packages the build was asked for are still rebuilt.
import std/[os, parsecfg, sequtils, unittest]
import ../../../kpkg/modules/builder/[cache, types]
import ../../../kpkg/modules/[checksums, libarchive, runparser]

const target = "x86_64-linux-gnu-bincache-test"

proc buildArchive(path, version: string) =
  ## A binary package archive shaped like the one a build publishes.
  let buildRoot = path & ".d"
  removeDir(buildRoot)
  createDir(buildRoot & "/usr/share/probe")
  writeFile(buildRoot & "/usr/share/probe/version", version & "\n")
  var info = newConfig()
  info.setSectionKey("", "pkgVer", version)
  info.setSectionKey("", "apiVer", "8.0.0")
  info.setSectionKey("", "depends", "")
  info.writeConfig(buildRoot & "/pkgInfo.ini")
  var sums = newConfig()
  for file in toSeq(walkDirRec(buildRoot, {pcFile, pcLinkToFile})):
    let rel = relativePath(file, buildRoot)
    if rel in ["pkgInfo.ini", "pkgsums.ini"]:
      continue
    sums.setSectionKey("", "\"" & rel & "\"", getSum(file, "b2"))
  sums.writeConfig(buildRoot & "/pkgsums.ini")
  createDir(parentDir(path))
  createArchive(path, buildRoot, format = "gnutar", filter = "gzip")
  removeDir(buildRoot)

proc cfg(useCache, binCache: bool; ignore: seq[string] = @[]): CacheConfig =
  CacheConfig(actualPackage: "bincache-probe", kTarget: target,
    useCacheIfAvailable: useCache, dontInstall: false,
    ignoreUseCacheIfAvailable: ignore, isBootstrap: false, binCache: binCache)

let pkg = runFile(pkg: "bincache-probe", version: "1.0", release: "1",
  versionString: "1.0-1")

suite "binCache and the archive cache":
  test "without either flag the cache is never used":
    check not shouldInstallFromCache(cfg(false, false), pkg)

  test "a requested package is rebuilt even with binCache":
    check not shouldInstallFromCache(cfg(false, true, @["bincache-probe"]), pkg)

  test "no archive means a source build":
    let path = archivePathFor("bincache-probe", "1.0-1", target)
    if fileExists(path):
      removeFile(path)
    check not shouldInstallFromCache(cfg(false, true), pkg)

  test "binCache lets an archived dependency satisfy the build":
    if not isAdmin():
      skip()
    else:
      let path = archivePathFor("bincache-probe", "1.0-1", target)
      defer: removeDir(parentDir(path))
      buildArchive(path, "1.0-1")
      check shouldInstallFromCache(cfg(false, true), pkg)
      check shouldInstallFromCache(cfg(true, false), pkg)
      check not shouldInstallFromCache(cfg(false, false), pkg)
      check not shouldInstallFromCache(cfg(false, true, @["bincache-probe"]), pkg)
