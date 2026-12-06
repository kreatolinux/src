#[
  This module handles cache checking and early package installation
  for the builder.
  
  Extracted from buildcmd.nim to provide a clean interface for
  checking if a cached tarball exists and installing from it.
]#

import os
import posix
import strutils
import std/httpclient
import std/sysrand
import ./types
import ../runparser
import ../libarchive
import ../commonPaths
import ../config
import ../checksums
import ../downloader
import ../../../common/logging

proc archiveUsable*(path: string): bool =
  ## Whether a package archive can be read in full and carries a file manifest.
  ##
  ## Every entry is read, so a truncated or corrupt archive fails, but only
  ## pkgsums.ini is written: probing a large provider must not copy its payload.
  if path.len == 0 or not fileExists(path):
    return false
  # A per-thread counter collides between threads of one process and a PID
  # alone collides after a PID wrap or across containers sharing a temp dir.
  # Use a random token and let mkdir fail closed on collision.
  var token: array[16, byte]
  if not urandom(token):
    return false
  var probe: string
  for value in token: probe.add(toHex(value, 2))
  probe = kpkgTempDir2 & "/archive-probe-" & $getpid() & "-" & probe
  createDir(kpkgTempDir2)
  # createDir() is a no-op when the path already exists; require a fresh
  # mkdir so two threads or processes can never share a probe directory.
  if posix.mkdir(probe.cstring, Mode(0o700)) != 0:
    return false
  defer: removeDir(probe)
  try:
    let entries = extract(path, probe, getFiles = @["pkgsums.ini"])
    return entries.len > 0 and fileExists(probe / "pkgsums.ini")
  except CatchableError:
    debug "archive probe failed for '" & path & "': " & getCurrentExceptionMsg()
    return false

proc cacheComponent(value: string): string =
  ## Cache keys become path components: separators and traversal spellings
  ## must never escape the per-kind archive directory.
  result = value.replace("\\", "_").replace("/", "_").replace("..", "__")
  if result.len == 0 or result == "." or result == "..":
    result = "invalid"

proc archivePathFor*(actualPackage, versionString, kTarget: string,
                       isBootstrap = false): string =
  ## Archive cache path for one exact version-release of a package.
  let kind = if isBootstrap: "bootstrap" else: "system"
  kpkgArchivesDir & "/" & kind & "/" & cacheComponent(kTarget) & "/" &
      cacheComponent(actualPackage) & "-" & cacheComponent(versionString) & ".kpkg"

proc cacheArchivePath*(actualPackage: string, pkg: runFile,
                       kTarget: string, isBootstrap = false): string =
  ## Return the private archive path for this build kind. Bootstrap packages
  ## are cycle-breaking seeds and must never satisfy a normal cache lookup.
  archivePathFor(actualPackage, pkg.versionString, kTarget, isBootstrap)

proc checkCacheExists*(actualPackage: string, pkg: runFile,
                       kTarget: string, isBootstrap = false): bool =
  ## A cached archive must be readable in full before it can satisfy a build.
  ## Corrupt or truncated files are evicted so later runs do not reuse them.
  let path = cacheArchivePath(actualPackage, pkg, kTarget, isBootstrap)
  if not fileExists(path):
    return false
  if archiveUsable(path):
    return true
  warn "discarding unusable cached archive " & path
  try:
    removeFile(path)
  except CatchableError as e:
    debug "cannot evict unusable cache archive " & path & ": " & e.msg
  false

proc shouldInstallFromCache*(cache: CacheConfig, pkg: runFile): bool =
  ## Determines if the package should be installed from cache.
  ##
  ## Returns true if:
  ##   - Cache exists
  ##   - useCacheIfAvailable or binCache is true
  ##   - dontInstall is false
  ##   - Package is not in ignoreUseCacheIfAvailable list
  ##
  ## binCache alone is enough: `--useCacheIfAvailable=false --binCache` means
  ## "rebuild what was requested, take dependencies from published binaries".
  ## The build command puts the requested packages into
  ## ignoreUseCacheIfAvailable in that case, so only dependencies get here.

  if not cache.useCacheIfAvailable and not cache.binCache:
    return false

  if cache.dontInstall:
    return false

  if cache.actualPackage in cache.ignoreUseCacheIfAvailable:
    return false

  return checkCacheExists(cache.actualPackage, pkg, cache.kTarget,
      cache.isBootstrap)

proc cleanupAfterCacheInstall*() =
  ## Cleans up build directories after installing from cache.

  removeDir(kpkgBuildRoot)
  removeDir(kpkgSrcDir)

proc binaryExists(url: string): bool =
  ## Cheap existence probe so a missing archive can fall back to a source
  ## build instead of reaching download(), whose failure path is fatal.
  try:
    var client = newHttpClient(timeout = 10000, userAgent = "kpkg")
    defer: client.close()
    return client.request(url, HttpHead).code.is2xx
  except CatchableError:
    debug "binaryExists: HEAD failed for " & url & ": " &
        getCurrentExceptionMsg()
    return false


proc seedBinaryArchive*(pkg: runFile, kTarget: string,
        targetArch = ""): bool =
  ## Populate the local archive cache for `pkg` from a binary repository.
  ##
  ## `build` normally only consults the local archive cache, so every
  ## dependency is compiled from source even when a matching binary exists on
  ## a mirror. With --binCache we fetch those binaries up front: the existing
  ## cache-hit path in builderImpl() then installs them instead of rebuilding.
  ##
  ## Returns true when an archive is present in the cache afterwards. Missing
  ## binaries, unreachable mirrors and checksum failures all return false so
  ## the caller silently falls back to building from source.
  let binrepos = getConfigValue("Repositories", "binRepos").split(" ")
  if binrepos.len == 0 or (binrepos.len == 1 and isEmptyOrWhitespace(binrepos[0])):
    return false

  let tarball = pkg.pkg & "-" & pkg.versionString & ".kpkg"
  # The remote URL keeps the recipe's exact spelling, but the local path must
  # use the same sanitized components as every other cache lookup.
  let dest = archivePathFor(pkg.pkg, pkg.versionString, kTarget)

  if fileExists(dest):
    return true

  discard existsOrCreateDir(parentDir(dest))

  for binrepo in binrepos:
    if isEmptyOrWhitespace(binrepo):
      continue
    let url = "https://" & binrepo & "/archives/system/" & kTarget & "/" & tarball
    # download() calls fatal() when raiseWhenFail is false, which exits the
    # whole process. That is fine for a download the user asked for, but a
    # binCache miss must degrade to a source build, so probe first and only
    # download when the archive is actually there.
    if not binaryExists(url):
      debug "binCache: no binary at " & url
      continue
    try:
      download(url, dest, raiseWhenFail = true)
    except CatchableError:
      # A mirror that advertised the archive but failed mid-transfer must not
      # abort the build; fall back to compiling from source instead.
      warn "binCache: download failed for " & tarball & ": " &
          getCurrentExceptionMsg()
      continue

    if fileExists(dest):
      # Binaries are checksummed against the first source entry when the
      # recipe provides one; otherwise the mirror is trusted as install does.
      #
      # `pkg` is parsed for this build's target architecture, so entry 0 is
      # always a source this build uses, never another arch's.
      #
      # The b2sum is only a sanity check on the mirror: a recipe whose first
      # source is a local patch (no b2sum) or uses another checksum family has
      # no value here, and the mirror is trusted exactly as `kpkg install`
      # trusts it. Do not borrow another family's digest: it is a different
      # file's digest.
      let expected = if pkg.sources.len > 0: pkg.sources[0].b2sum else: ""
      if expected != "":
        let actual = getSum(dest, "b2")
        if expected != actual:
          warn "binCache: checksum mismatch for " & tarball &
              ", falling back to a source build"
          removeFile(dest)
          return false
      info "using cached binary for " & pkg.pkg
      return true

  return false
