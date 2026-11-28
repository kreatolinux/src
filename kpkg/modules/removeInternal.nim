import lockfile
import transactions/barrier
import os
import sqlite
import fileowners
import std/sets
import ../../common/logging
import strutils
import sequtils
import dephandler
import commonTasks
import runparser
import run3/run3
import transactions/main

proc dependencyCheck(package: string, root: string, force: bool,
    noWarnErr = false, ignorePackage: seq[string]): bool =
  ## Checks if a package is a dependency on another package.
  for i in getListPackages(root):
    let d = getPackage(i, root).deps.split("!!k!!")
    for a in d:
      if a == package and not (i in ignorePackage):
        if not noWarnErr:
          if force:
            warn(i&" is dependent on "&package&", removing anyway")
          else:
            fatal(i&" is dependent on "&package)
        else:
          return false
  return true

proc tryRemoveFileCustom(file: string): bool =
  # tryRemoveFile wrapper
  # that checks if the file is a
  # dir or not.
  if dirExists(file):
    return # We remove dirs on the second check
  return tryRemoveFile(file)


proc bloatDepends*(package: string, root: string): seq[string] =
  ## Returns unused dependent packages, if they are available.
  let depends = dephandler(@[package], root = root, forceInstallAll = true,
      chkInstalledDirInstead = true)
  var returnStr: seq[string]

  for dep in depends:
    debug "bloatDepends: checking "&dep
    if dependencyCheck(dep, root, false, true, ignorePackage = @[package]) and
        not getPackage(package, root).manualInstall:
      debug "bloatDepends: adding "&dep
      returnStr = returnStr&dep
  return returnStr

proc removeInternal*(package: string, root = "",
        installedDir = root&"/var/cache/kpkg/installed",
        ignoreReplaces = false, force = true, depCheck = false,
            noRunfile = false, fullPkgList = @[""], removeConfigs = false,
                runPostRemove = false, initCheck = true, kreatoPath = "",
                historyTx: Transaction = nil, preservePaths: seq[string] = @[]) =

  createLockfile()
  defer: removeLockfile()
  assertNoAbandonedHistory(if root == "": "/" else: root)

  if initCheck:
    let init = getInit(root, kreatoPath)

    if dirExists(installedDir&"/"&package&"-"&init):
      if historyTx != nil:
        markHistoryBarrier(root, "init-specific package removal is not supported by rollback")
      removeInternal(package&"-"&init, root, installedDir, ignoreReplaces,
          force, depCheck, noRunfile, fullPkgList, removeConfigs, runPostRemove,
          kreatoPath = kreatoPath, historyTx = historyTx,
          preservePaths = preservePaths)

  var actualPackage: string

  if symlinkExists(installedDir&"/"&package):
    if historyTx != nil:
      markHistoryBarrier(root, "removal through a package alias is not supported by rollback")
    actualPackage = expandSymlink(installedDir&"/"&package)
  else:
    actualPackage = package

  if not packageExists(actualPackage, root):
    fatal("package "&package&" is not installed")

  if historyTx != nil:
    historyTx.recordTreeDeleted(installedDir & "/" & package)

  var pkg = getPackage(actualPackage, root)
  debug "removeInternal: getPackage completed for '"&actualPackage&"'"

  if not noRunfile:
    debug "removeInternal: noRunfile is false, entering block"

    if depCheck:
      debug "Dependency check starting"
      debug package&" "&installedDir&" "&root
      discard dependencyCheck(package, root, force, ignorePackage = fullPkgList)

    debug "removeInternal: pkg.isGroup = " & $pkg.isGroup
    if not pkg.isGroup:
      debug "Starting removal process"

  debug "removeInternal: about to call getListFiles"
  let listFiles = getListFiles(actualPackage, root)
  debug "removeInternal: getListFiles returned " & $listFiles.len & " files"

  # A path may reach a file another package owns under a different spelling
  # (bin/passwd vs usr/bin/passwd). Leave those in place.
  var protectedPaths = initHashSet[string]()
  # Keep the ownership lock through the database delete: releasing it between
  # file removal and rmPackage lets a concurrent installer observe a mixed
  # owner index and restore files this removal has already deleted.
  withOwnershipLock:
    let ownerIndex = loadOwnerIndex(root)
    let aliasLinks = dirAliases(root)
    let preserved = if preservePaths.len > 0: preservePaths
                    else: pkg.backup.split("!!k!!")
    var preservedSet = initHashSet[string]()
    for path in preserved:
      preservedSet.incl(path.strip(chars = {'/', '\\'}))
    for line in listFiles:
      if removalProtected(root, actualPackage, line, ownerIndex, aliasLinks):
        debug "keeping '" & line & "': owned by another package"
        protectedPaths.incl(line)
        continue
      if not removeConfigs and not noRunfile:
        if not preservedSet.contains(line.strip(chars = {'/', '\\'})):
          discard tryRemoveFileCustom(root&"/"&line)
      else:
        discard tryRemoveFileCustom(root&"/"&line)
    debug "files removed"

    # Double check so every empty dir gets removed
    for line in listFiles:
      if line in protectedPaths:
        continue
      if isEmptyOrWhitespace(toSeq(walkDir(root&"/"&line)).join("")) and
          dirExists(root&"/"&line):
        if symlinkExists(root&"/"&line):
          removeFile(root&"/"&line)
        else:
          removeDir(root&"/"&line)
    rmPackage(actualPackage, root)
  debug "dirs removed and database updated"

  if not ignoreReplaces and not noRunfile:
    for i in pkg.replaces.split("!!k!!"):
      if symlinkExists(installedDir&"/"&i):
        if historyTx != nil:
          historyTx.recordTreeDeleted(installedDir & "/" & i)
        removeFile(installedDir&"/"&i)


  if runPostRemove:
    var run3Path = installedDir&"/"&actualPackage&"/run3"

    if not fileExists(run3Path) and fileExists(
        installedDir&"/"&actualPackage&"/run"):
      run3Path = installedDir&"/"&actualPackage&"/run"

    if fileExists(run3Path):
      # Keep barrier publication outside the hook error handler: a failed fsync
      # must abort, not become a warning followed by untracked execution.
      if currentHistoryPath(root).len > 0:
        markHistoryBarrier(root, "package hooks may change untracked files")
      try:
        # We use parseRunfile to get the parsed Run3 object
        let parsedPkg = runparser.parseRunfile(installedDir&"/"&actualPackage)

        # Init context
        let ctx = initRun3ContextFromParsed(parsedPkg.run3Data.parsed,
            destDir = root, srcDir = installedDir&"/"&actualPackage,
                buildRoot = root)
        ctx.builtinEnv("ROOT", root)
        ctx.builtinEnv("DESTDIR", root)
        # A foreign root without /bin/sh cannot run its own hooks. Running
        # them on the host would change the wrong system, so skip them.
        let targetRoot = if root.len == 0: "/" else: root
        var foreignHost = false
        try: foreignHost = expandFilename(targetRoot) != "/"
        except OSError: foreignHost = false
        if foreignHost and not (fileExists(targetRoot & "/bin/sh") or
            symlinkExists(targetRoot & "/bin/sh")):
          warn "skipping postremove of " & actualPackage &
              ": target root has no shell"
        else:
          ctx.passthrough = true
          configureHookRoot(ctx, root)

          var postremoveFunc = ""
          if parsedPkg.run3Data.parsed.hasFunction("postremove_"&replace(
              actualPackage, '-', '_')):
            postremoveFunc = "postremove_"&replace(actualPackage, '-', '_')
          elif parsedPkg.run3Data.parsed.hasFunction("postremove"):
            postremoveFunc = "postremove"

          if postremoveFunc != "":
            if executeRun3Stage(ctx, parsedPkg.run3Data.parsed,
                postremoveFunc) != 0:
              fatal "postremove failed"
      except:
        warn "Failed to execute Run3 postremove: " & getCurrentExceptionMsg()

  removeDir(installedDir&"/"&package)
