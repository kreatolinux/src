import os
import posix
import sqlite
import config
import ../../common/logging
import tables
import strutils
import sequtils
import parsecfg
import runparser
import posix_utils
import gitutils
import times
import hostSystem
import rootfs/types as rootfsTypes
import rootfs/profile as rootfsProfile
import rootfs/plan as rootfsPlan

export hostSystem

proc isEmptyDir(dir: string): bool =
  # Checks if a directory is empty or not.
  return toSeq(walkdir dir).len == 0

proc getDependents*(packages: seq[string], root = "/",
        addIfOutdated = true): seq[string] =
  # Gets dependents of a package
  # Eg. getDependents("neofetch") will return
  # @["bash"]
  var res: seq[string]

  for p in getListPackages(root):

    let pkg = getPackage(p, root)

    for package in packages:
      if package in pkg.deps.split("!!k!!"):
        if addIfOutdated:
          # A consumer needs invalidation when its provider changes, not when
          # the consumer and provider happen to have different versions.
          if not packageExists(package, root):
            res = res&p
            continue
          let packageLocalVer = getPackage(package, root).version
          let packageUpstreamVer = parseRunfile(findPkgRepo(
                  package)&"/"&package).versionString
          if packageLocalVer != packageUpstreamVer:
            res = res&p
          else:
            continue
        else:
          res = res&p

  return res


proc getRuntimeDependents*(packages: seq[string], root: string): seq[string] =
  ## Gets packages that have runtime dependencies on the given packages
  ## Eg. getRuntimeDependents("perl") will return packages that depend on perl at runtime
  var res: seq[string]

  for p in getListPackages():

    let pkg = getPackage(p, root)

    for package in packages:
      if package in pkg.deps.split("!!k!!"):
        res = res&p

  return res


proc copyFileWithPermissionsAndOwnership*(source, dest: string, options = {
        cfSymlinkAsIs}) =
  ## Copies a file with both permissions and ownership.

  if dirExists(source) and not symlinkExists(source):
    debug "\""&source&"\" is a dir (and not a symlink), just going to ignore"
    debug "this shouldn't happen"
    return

  # Return early if dest is a dir
  if dirExists(dest) and not symlinkExists(dest):
    fatal("\""&dest&"\" is a directory, cannot overwrite with a file")

  #debug "removing \""&dest&"\""
  removeFile(dest)

  if symlinkExists(source):
    #debug "overwriting \""&dest&"\" with the symlink at \""&source&"\""
    copyFile(source, dest, options = {cfSymlinkAsIs})
    return

  var statVar: Stat
  assert stat(source, statVar) == 0

  try:
    copyFileWithPermissions(source, dest, options = options)
    #debug "copyFileWithPermissions successful, setting chown"
    assert posix.chown(dest, statVar.st_uid, statVar.st_gid) == 0
    # Restore setuid/setgid/sticky, which chown cleared and Nim cannot express.
    assert posix.chmod(dest, statVar.st_mode and Mode(0o7777)) == 0
  except Exception:
    debug "fatal, source: \""&source&"\", dest: \""&dest&"\""
    raise getCurrentException()

proc copyFileAtomicWithPermissionsAndOwnership*(source, dest: string) =
  ## Copies a regular file or symlink into a same-directory temporary path,
  ## applies metadata, then atomically renames it into `dest`.
  ##
  ## The temporary name is beside the destination so rename(2) remains atomic
  ## even when the package root is on a different filesystem.
  if dirExists(dest) and not symlinkExists(dest):
    # Raise, not fatal: callers run inside a transaction that must roll back.
    raise newException(IOError, "\"" & dest &
        "\" is a directory, cannot overwrite with a file")

  let tmp = dest & ".kpkg-tmp-" & $getpid() & "-" &
      $int(epochTime() * 1_000_000)
  try:
    if symlinkExists(source):
      createSymlink(expandSymlink(source), tmp)
    else:
      var statVar: Stat
      if stat(source, statVar) != 0:
        raise newException(IOError, "cannot stat " & source)
      copyFileWithPermissions(source, tmp)
      if posix.chown(tmp.cstring, statVar.st_uid, statVar.st_gid) != 0:
        raise newException(IOError, "cannot set ownership on " & tmp)
      # chmod with the raw mode: Nim's FilePermission set has no setuid,
      # setgid or sticky bits. This must come after chown, or su, passwd and
      # unix_chkpwd lose setuid.
      if posix.chmod(tmp.cstring, statVar.st_mode and Mode(0o7777)) != 0:
        raise newException(IOError, "cannot set mode on " & tmp)

    # POSIX rename replaces an existing regular file/symlink atomically.
    moveFile(tmp, dest)
  except CatchableError:
    if fileExists(tmp) or symlinkExists(tmp):
      try:
        removeFile(tmp)
      except CatchableError:
        discard
    raise

proc createDirWithPermissionsAndOwnership*(source, dest: string,
        followSymlinks = true) =

  if fileExists(dest) or symlinkExists(dest):
    fatal("\""&dest&"\" is a file/symlink, cannot overwrite with a directory")

  if isEmptyDir(dest):
    #debug "\""&dest&"\" is empty, just going to overwrite"
    #debug "removing directory \""&dest&"\""
    removeDir(dest)
  else:
    return

  var statVar: Stat
  assert stat(source, statVar) == 0
  createDir(dest)
  #debug "createDir successful, setting chown and chmod"
  assert posix.chown(dest, statVar.st_uid, statVar.st_gid) == 0
  #debug "chown successful, setting permissions"
  # Raw mode keeps sticky (1777 tmp dirs) and setgid directory bits.
  assert posix.chmod(dest, statVar.st_mode and Mode(0o7777)) == 0

proc getInit*(root: string, kreatoPath = ""): string =
  ## Init system of `root`. On a foreign host this comes from the synthesized
  ## release (see hostSystem) instead of fataling.
  resolveRelease(root, kreatoPath).getSectionValue("Core", "init")

proc getLibc*(root: string, kreatoPath = ""): string =
  ## libc of `root`. On a foreign host this comes from the synthesized release.
  resolveRelease(root, kreatoPath).getSectionValue("Core", "libc")

proc systemTarget*(root: string, kreatoPath = ""): string =
  var target = uname().machine&"-linux"

  case getLibc(root, kreatoPath):
    of "glibc":
      target = target&"-gnu"
    of "musl":
      target = target&"-musl"

  return target


proc kpkgTarget*(root: string, customTarget = "",
        releasePath = ""): string =
  ## Full kpkg target string: <arch>-linux-<libc>-<init>-<tlsLibrary>.
  ##
  ## Reads the release file for `root` through hostSystem, so a foreign host
  ## without /etc/kreato-release resolves to a synthesized target instead of
  ## aborting the whole command.
  let conf = resolveRelease(root, releasePath)
  var system: string
  if not isEmptyOrWhitespace(customTarget):
    system = customTarget
  else:
    system = systemTarget(root, releasePath)

  return system&"-"&conf.getSectionValue("Core",
          "init")&"-"&conf.getSectionValue("Core", "tlsLibrary")

proc targetSystem*(target: string, root = "/"): string =
  ## Return the architecture/OS/libc part of a build target.
  ## Init and TLS variants do not make a build a cross-compilation.
  if target == "default":
    return systemTarget(root)
  let parts = target.split("-")
  if parts.len == 5:
    return parts[0 .. 2].join("-")
  return target

proc targetInit*(target: string, root = "/"): string =
  ## Return the requested init variant, falling back to the root's init.
  let parts = target.split("-")
  if target != "default" and parts.len == 5:
    return parts[3]
  return getInit(root)

proc isCrossTarget*(target: string, root = "/"): bool =
  ## A different package variant is native when its system triplet matches.
  target != "default" and targetSystem(target, root) != systemTarget(root)

proc rootfsProfileForTarget*(target: string, root = "/",
    extraPackages: seq[string] = @[]): rootfsTypes.RootfsProfile =
  let release = resolveRelease(root)
  let requested = if target == "default": kpkgTarget(root) else: target
  let parsed = rootfsProfile.parseTarget(requested)
  var coreutils = release.getSectionValue("Core", "coreutils")
  if parsed.init == "systemd": coreutils = "gnu"
  result = rootfsTypes.RootfsProfile(schemaVersion: 1, arch: parsed.arch,
    os: parsed.os, libc: parsed.libc,
    compiler: release.getSectionValue("Core", "compiler"),
    coreutils: coreutils, init: parsed.init, tlsLibrary: parsed.tlsLibrary,
    extraPackages: extraPackages)
  rootfsProfile.validateProfile(result)
  result.packageRoots = rootfsProfile.resolvedPackageRoots(result)
  rootfsProfile.finalizeProfile(result)

proc sandboxProfileForTarget*(target: string, root = "/"): rootfsTypes.RootfsProfile =
  result = rootfsProfileForTarget(target, root,
      @["git", "kpkg", "ca-certificates", "python", "python-pip", "gmake"])
  var roots = @[result.libc]
  roots.add(if result.compiler == "clang": "llvm" else: result.compiler)
  case result.coreutils
  of "gnu": roots.add("gnu-core")
  of "busybox": roots.add("busybox")
  else: discard
  roots.add(result.tlsLibrary)
  case result.init
  of "systemd": roots.add(["dbus", "systemd"])
  of "busybox": discard
  else: roots.add(result.init)
  roots.add(["kreato-fs-essentials", "git", "kpkg", "ca-certificates",
    "python", "python-pip", "gmake"])
  result.packageRoots = roots.filterIt(it.len > 0).deduplicate()
  rootfsProfile.finalizeProfile(result)

proc targetCoreutils*(target: string, root = "/"): string =
  rootfsProfileForTarget(target, root).coreutils

proc targetSandboxPackages*(target: string, root = "/",
    exclusions: seq[string] = @[]): seq[string] =
  if target == "default" or isCrossTarget(target, root): return
  let source = rootfsProfileForTarget("default", root)
  let desired = rootfsProfileForTarget(target, root)
  let plan = rootfsPlan.makeRootfsPlan(desired, rootfsTypes.rmSeeded, source,
      exclusions)
  let sourceRoots = rootfsProfile.sourceProfileRoots(source)
  for package in plan.install:
    if package in rootfsProfile.sourceProfileRoots(desired) and
        package notin sourceRoots:
      result.add(package)

proc targetSandboxReplacedPackages*(target: string, root = "/",
    exclusions: seq[string] = @[]): seq[string] =
  if target == "default" or isCrossTarget(target, root): return
  let source = rootfsProfileForTarget("default", root)
  let desired = rootfsProfileForTarget(target, root)
  let desiredIdentity = rootfsProfile.sourceProfileRoots(desired)
  if desiredIdentity.anyIt(it in exclusions): return @[]
  rootfsPlan.makeRootfsPlan(desired, rootfsTypes.rmSeeded, source,
      exclusions).remove

proc green*(s: string): string = "\e[32m" & s & "\e[0m"
proc blue*(s: string): string = "\e[34m" & s & "\e[0m"

proc appendInternal(f: string, t: string): string =
  # convenience proc to append.
  if isEmptyOrWhitespace(t):
    return f
  else:
    return t&" "&f

proc parsePkgInfo*(pkg: string): tuple[name: string, repo: string,
        version: string, commit: string, nameWithRepo: string] =
  ## Returns the package name, repo, version, commit and nameWithRepo.
  ## Version is empty when not specified.
  ## Commit is empty when not specified, or when the suffix is a version (not a commit hash).
  ## nameWithRepo outputs something like main/kpkg if the pkg includes the repo. It outputs the name if it doesn't.
  ##
  ## The '#' suffix is interpreted as:
  ## - A commit hash if it's a 4-40 character hex string (e.g., "e24958", "abc123def")
  ## - A version string otherwise (e.g., "v7.0.0-alpha2", "1.2.3")
  var name: string
  var repo: string
  var version: string
  var commit: string
  var nameWithRepo: string

  let pkgSplitVer = pkg.split("#")
  let pkgSplit = pkg.split("/")

  if pkgSplitVer.len > 1:
    let suffix = pkgSplitVer[1]

    # Determine if suffix is a commit hash or a version
    # Commit hashes are 4-40 character hex strings
    if isCommitHash(suffix):
      commit = suffix
      version = ""
    else:
      version = suffix
      commit = ""

    if pkgSplit.len > 1:
      name = pkgSplitVer[0].split("/")[1]
      repo = "/etc/kpkg/repos/"&pkgSplitVer[0].split("/")[0]
      nameWithRepo = pkgSplitVer[0]
    else:
      name = pkgSplitVer[0]
      repo = findPkgRepo(pkgSplitVer[0])

  else:
    version = ""
    commit = ""


  if pkgSplit.len > 1 and version == "" and commit == "":
    repo = "/etc/kpkg/repos/"&pkgSplit[0]
    name = pkgSplit[1]
    nameWithRepo = pkgSplitVer[0]

  if name == "":
    name = pkg
    repo = findPkgRepo(pkg)

  if nameWithRepo == "":
    nameWithRepo = name

  debug "parsePkgInfo ran, name: '"&name&"', repo: '"&repo&"', version: '"&version&"', commit: '"&commit&"', nameWithRepo: '"&nameWithRepo&"'"
  return (name: name, repo: repo, version: version, commit: commit,
          nameWithRepo: nameWithRepo)


proc recipeFileExists(path: string): bool =
  ## parseRunfile() exits the process on a recipe it cannot open, so the recipe
  ## directory is checked before it is parsed.
  return fileExists(path / "run") or fileExists(path / "run3")

proc recipeDeclaredName*(repo, directory: string): string =
  ## The `name:` an existing recipe directory declares, or "" if it has none.
  ##
  ## Recipe directories are the package identity in this repository (a
  ## symlinked alias such as linux-headers -> linux is its own package), so the
  ## declared name is only a diagnostic and never renames a build.
  if repo.len == 0 or directory.len == 0:
    return ""
  let path = repo / directory
  if not recipeFileExists(path):
    return ""
  try:
    return parseRunfile(path).pkg
  except CatchableError:
    debug "could not read the recipe name of " & path
    return ""

proc aliasesOf(repo: string): Table[string, seq[string]] =
  ## Computed per call: a shared mutable cache races with repository refreshes
  ## in threaded builds. Recipes are a small directory walk compared with a
  ## package build.
  var index = initTable[string, seq[string]]()
  for kind, path in walkDir(repo, checkDir = true):
    if kind notin {pcDir, pcLinkToDir}:
      continue
    index.mgetOrPut(expandFilename(path), @[]).add(lastPathPart(path))
  index

proc recipeAliases*(repo, directory: string): seq[string] =
  ## Repository names that resolve to the same recipe directory as `directory`,
  ## starting with `directory` itself. Empty when the name has no recipe.
  if repo.len == 0 or directory.len == 0:
    return @[]
  let target = repo / directory
  if not dirExists(target):
    return @[]
  result.add(directory)
  for candidate in aliasesOf(repo).getOrDefault(expandFilename(target), @[]):
    if candidate != directory:
      result.add(candidate)

proc recipeIdentityNote*(repo, directory: string): string =
  ## One line naming the recipe a package name builds from, or "" when the
  ## name, its recipe directory and the declared name agree.
  if repo.len == 0 or directory.len == 0:
    return ""
  let declared = recipeDeclaredName(repo, directory)
  if declared.len == 0 or declared == directory:
    return ""
  let aliases = recipeAliases(repo, directory)
  result = "'" & directory & "' builds from the recipe that declares name: '" &
      declared & "'"
  if aliases.len > 1:
    result.add("; the same recipe is also published as: " &
        aliases.filterIt(it != directory).join(", "))
  result.add(" (one archive per requested name)")

proc appenderInternal(r: string, a: string, b: string, c = "",
        removeInt = 0): string =
  # Appends spaces so it looks nicer.
  var final = r

  for i in 1 .. 40 - (a.len + b.len + c.len - removeInt):
    final = final&" "

  return final


proc printPackagesPrompt*(packages: string, yes: bool, no: bool,
        isInstallDir = @[""], dependents = @[""], binary = false) =
  ## Prints the packages summary prompt.
  var finalPkgs: string
  var pkgLen: int

  if parseBool(getConfigValue("Options", "verticalSummary", "false")):
    pkgLen = packages.split(" ").len
    echo "Packages ("&($pkgLen)&")                             New Version\n"
    for i in packages.split(" "):
      var pkgRepo: string
      var pkg = i
      var pkgFancy: string
      var pkgVer: string

      if i in isInstallDir:
        pkgRepo = absolutePath(pkg).parentDir()
        pkg = lastPathPart(pkg)
      else:
        let pkgSplit = parsePkgInfo(i)
        pkgRepo = pkgSplit.repo
        pkg = pkgSplit.name
        pkgFancy = pkgSplit.nameWithRepo
        pkgVer = pkgSplit.version

      let upstreamRunf = parseRunfile(pkgRepo&"/"&pkg)

      if isEmptyOrWhitespace(pkgVer):
        pkgVer = upstreamRunf.versionString

      var r = lastPathPart(pkgRepo)&"/"&pkg
      if packageExists(pkg, "/"):
        let localPkg = getPackage(pkg, "/")
        if localPkg.version != pkgVer:
          r = r&"-"&localPkg.version
          r = appenderInternal(r, pkgFancy, lastPathPart(pkgRepo),
                  localPkg.version)
          r = r&pkgVer
        else:
          r = r&"-"&localPkg.version
          r = appenderInternal(r, pkgFancy, lastPathPart(pkgRepo),
                  localPkg.version)
          if i in dependents:
            if binary:
              r = r&"reinstall"
            else:
              r = r&"rebuild"
          else:
            r = r&"up-to-date"
      else:
        r = appenderInternal(r, pkgFancy, "", lastPathPart(pkgRepo), 1)
        r = r&upstreamRunf.versionString

      echo r

  else:
    for i in packages.split(" "):
      inc(pkgLen)
      var upstreamRunf: runFile

      var pkgRepo: string
      var pkgVer: string
      var pkgFancy: string
      var pkg = i

      if i in isInstallDir:
        pkgRepo = absolutePath(pkg).parentDir()
        pkg = lastPathPart(pkg)
      else:
        var pkgSplit = parsePkgInfo(i)
        pkgRepo = pkgSplit.repo
        pkg = pkgSplit.name
        pkgFancy = pkgSplit.nameWithRepo
        pkgVer = pkgSplit.version

      if packageExists(pkg, "/") and pkgRepo != "":
        upstreamRunf = parseRunfile(pkgRepo&"/"&pkg)

        if isEmptyOrWhitespace(pkgVer):
          pkgVer = upstreamRunf.versionString

        if getPackage(pkg, "/").version != pkgVer:
          finalPkgs = appendInternal(pkgFancy&" -> ".green&pkgVer, finalPkgs)
          continue
        elif pkg in dependents:
          if binary:
            finalPkgs = appendInternal(
                    pkgFancy&" -> ".blue&"reinstall", finalPkgs)
          else:
            finalPkgs = appendInternal(
                    pkgFancy&" -> ".blue&"rebuild", finalPkgs)

          continue


      finalPkgs = appendInternal(pkgFancy, finalPkgs)

    echo "Packages ("&($pkgLen)&"): "&finalPkgs

  var output: string

  if yes:
    output = "y"
  elif no:
    output = "n"
  else:
    stdout.write "Do you want to continue? (y/N) "
    output = readLine(stdin)

  if output.toLower() != "y":
    info("exiting")
    quit(0)

proc ctrlc*() {.noconv.} =
  for path in walkFiles("/var/cache/kpkg/archives/arch/"&hostCPU&"/*.partial"):
    removeFile(path)

  echo ""
  info "ctrl+c pressed, shutting down"
  quit(130)

proc printReplacesPrompt*(pkgs: seq[string], root: string, isDeps = false,
        isInstallDir = false) =
  ## Prints a replacesPrompt.
  for i in pkgs:
    var pkg = i
    var pkgRepo: string

    if isInstallDir:
      pkgRepo = absolutePath(pkg).parentDir()
      pkg = lastPathPart(pkg)
    else:
      let pkgSplit = parsePkgInfo(i)
      pkg = pkgSplit.name
      pkgRepo = pkgSplit.repo

    for p in parseRunfile(pkgRepo&"/"&pkg).replaces:
      if isDeps and packageExists(p, root):
        continue
      if packageExists(p, root) and not isReplaced(p, root).replaced:
        info "'"&i&"' replaces '"&p&"'"

