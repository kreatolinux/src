import unittest
import os
import strutils
import sequtils
import json
import posix
import ../../../kpkg/modules/transactions/main
import ../../../kpkg/modules/commonPaths

suite "append-only transaction journal":
  test "records append and rollback restores original file":
    if not isAdmin():
      skip()
    else:
      let root = "/tmp/kpkg-tx-test-" & $getpid()
      let target = root & "/payload"
      createDir(root)
      writeFile(target, "original")

      let tx = newTransaction("journal-test-" & $getpid(), root)
      let backup = tx.backupFile(target)
      tx.recordFileReplaced(target, backup)
      writeFile(target, "replacement")
      tx.recordFileCreated(target)

      let records = readFile(tx.journalPath).splitLines().filterIt(it.len > 0)
      check records.len == 3
      check parseJson(records[0])["record"].getStr() == "header"
      check parseJson(records[1])["record"].getStr() == "operation"
      check parseJson(records[2])["record"].getStr() == "operation"

      tx.rollback()
      check readFile(target) == "original"
      let finalRecords = readFile(tx.journalPath).splitLines().filterIt(it.len > 0)
      check parseJson(finalRecords[^1])["state"].getStr() == "tsRolledBack"

      if fileExists(tx.journalPath):
        removeFile(tx.journalPath)
      if dirExists(root):
        removeDir(root)

  test "loads large append-only journal without whole-file splitting":
    if not isAdmin():
      skip()
    else:
      let root = "/tmp/kpkg-tx-large-" & $getpid()
      createDir(root)
      let tx = newTransaction("journal-large-test-" & $getpid(), root)
      for i in 0 ..< 20000:
        tx.recordFileCreated(root & "/file-" & $i)
      let loaded = getActiveTransactions().filterIt(it.id == tx.id)[0]
      check loaded.operations.len == 20000
      tx.rollback()
      # The journal lives outside the test root, in the shared journal dir.
      if fileExists(tx.journalPath):
        removeFile(tx.journalPath)
      removeDir(kpkgBackupDir / tx.id)
      removeDir(root)

  test "commit without a history record retires the crash journal":
    if not isAdmin():
      skip()
    else:
      let root = "/tmp/kpkg-tx-commit-" & $getpid()
      createDir(root)
      let tx = newTransaction("journal-commit-test-" & $getpid(), root)
      tx.recordFileCreated(root & "/new-file")
      writeFile(root & "/new-file", "new")
      check tx.historyPath.len == 0
      tx.commit()
      # Nothing references the operations, so no journal is kept.
      check not fileExists(tx.journalPath)
      expect IOError: discard loadTransaction(tx.journalPath)
      if fileExists(tx.journalPath): removeFile(tx.journalPath)
      removeDir(kpkgBackupDir / tx.id)
      if dirExists(root):
        removeDir(root)

  test "reloaded journal restores empty directories with original metadata":
    if not isAdmin():
      skip()
    else:
      let root = "/tmp/kpkg-tx-directory-" & $getpid()
      let empty = root & "/etc/security/limits.d"
      createDir(empty)
      doAssert posix.chmod(empty.cstring, Mode(0o750)) == 0
      doAssert posix.chown(empty.cstring, Uid(123), Gid(456)) == 0
      let tx = newTransaction("journal-dir-test-" & $getpid(), root)
      tx.recordDirDeleted(empty)
      removeDir(empty)
      # Reinstallation creates the directory with different metadata.
      createDir(empty)
      tx.recordDirCreated(empty)
      doAssert posix.chmod(empty.cstring, Mode(0o755)) == 0
      # Rollback via a reloaded journal, as batch failure/crash recovery does.
      let loaded = getActiveTransactions().filterIt(it.id == tx.id)[0]
      loaded.rollback()
      check dirExists(empty)
      var st: Stat
      check posix.stat(empty.cstring, st) == 0
      check (int(st.st_mode) and 0o7777) == 0o750
      check st.st_uid == Uid(123)
      check st.st_gid == Gid(456)
      tx.commit() # Close the original journal handle and clean its record.
      if fileExists(tx.journalPath):
        removeFile(tx.journalPath)
      removeDir(kpkgBackupDir / tx.id)
      removeDir(root)

  test "rollback restores removed nested directory without file backups":
    if not isAdmin():
      skip()
    else:
      let root = "/tmp/kpkg-tx-nested-" & $getpid()
      let parent = root & "/usr/lib/modprobe.d"
      let empty = parent & "/empty"
      createDir(empty)
      let tx = newTransaction("journal-nested-test-" & $getpid(), root)
      tx.recordDirDeleted(parent)
      tx.recordDirDeleted(empty)
      removeDir(parent)
      tx.rollback()
      check dirExists(parent)
      check dirExists(empty)
      removeFile(tx.journalPath)
      removeDir(root)


suite "journal tail boundary":
  test "tail summary ignores a leading fragment and a trailing partial record":
    createDir(kpkgJournalDir)
    let path = kpkgJournalDir / "tail-boundary-" & $getpid() & ".journal"
    let header = %* {"record": "header", "version": 2, "id": "tail-boundary",
      "package": "test", "root": "/", "historyPath": "", "timestamp": 0.0}
    let first = "not-a-record-" & "x".repeat(6000)
    let committed = %* {"record": "state", "state": $tsCommitted,
      "timestamp": 1.0}
    writeFile(path, $header & "\n" & first & "\n" & $committed & "\n" &
        "{\"record\":\"state\",\"state\":\"tsRolledBack\"")
    check journalSummary(path).state == tsCommitted
    removeFile(path)


suite "journal tail at record boundary":
  test "settled state is found when the tail window starts on a newline":
    createDir(kpkgJournalDir)
    let id = "tail-boundary-" & $getpid()
    let root = "/tmp/kpkg-tail-boundary-root"
    let header = %* {"record": "header", "version": "2", "id": id,
      "packageName": "fixture", "state": $tsActive, "root": root,
      "historyPath": "", "timestamp": 0.0}
    var op = %* {"record": "operation", "kind": $opFileCreated,
      "path": "", "backupPath": "", "mode": 0, "uid": 0, "gid": 0,
      "timestamp": 0.0}
    let padding = 4096 - len($header) - len($op) - 4
    op["path"] = %"x".repeat(max(0, padding))
    let final = %* {"record": "state", "state": $tsCommitted,
      "timestamp": 1.0}
    let journal = kpkgJournalDir / (id & ".journal")
    writeFile(journal, $header & "\n" & $op & "\n" & $final & "\n")
    check journalSummary(journal).state == tsCommitted
    removeFile(journal)
