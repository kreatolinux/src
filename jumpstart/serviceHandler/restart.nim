## Automatic restarts of native services (jumpstart_dec(5), Appendix A).
##
## A service whose main process exits on its own is started again after
## `restart_delay` when its unit's `restart` policy says so. The daemon drives
## this from its event loop: `runDueRestarts` performs what is due and
## `nextRestartInMs` tells the loop how long it may sleep. Restarts never run
## inside a reaper callback, and a service restarted more than
## RestartStartLimitBurst times inside RestartStartLimitWindowMs is given up on,
## so a service that cannot stay up cannot spin.
import std/tables
import ../../common/logging
import globalVariables, start

proc restartDue(ctx: NativeContext; name: string; record: ServiceRecord) =
  ## Start `name` again, or give up when its rate window is full. The start can
  ## wait in execPre while nested turns stop or replace the unit; the captured
  ## generation makes that older restart give up instead of resurrecting it.
  if ctx.stopping(): return
  let now = restartNowMs()
  let generation = ctx.currentGeneration(name)
  record.restartDueMs = 0
  ctx.pruneRestartAttempts(name, now)
  if ctx.restartAttempts.getOrDefault(name).len >= RestartStartLimitBurst:
    error "Not restarting " & name & ": " & $RestartStartLimitBurst &
      " restarts in " & $(RestartStartLimitWindowMs div 1000) &
      " seconds; run jumpctl start to try again"
    return
  # The attempt is counted before it runs: a start that always fails must not
  # be retried faster than the limit allows.
  ctx.noteRestartAttempt(name, now)
  info "Restarting " & name
  try:
    if not ctx.startService(name, automatic = true): return
  except CatchableError as e:
    # A stop, explicit start or shutdown that happened during execPre wins.
    if ctx.generationChanged(name, generation): return
    warn "Restart of " & name & " failed: " & e.msg
    # `startService` leaves the old record in place when the start fails, so a
    # later attempt still has this service's policy. A zero delay may not spin
    # the loop: at least one millisecond must pass before the next attempt.
    let failed = ctx.findService(name)
    if not failed.isNil and not failed.requestedStop:
      failed.restartDueMs = restartNowMs() + int64(max(1, failed.restartDelayMs))

proc runDueRestarts*(ctx: NativeContext) =
  ## Perform every restart whose delay expired. Called once per daemon loop
  ## turn, never from a reaper callback.
  let now = restartNowMs()
  var due: seq[string]
  for name, record in ctx.services:
    if record.restartDueMs > 0 and record.restartDueMs <= now: due.add name
  for name in due:
    if ctx.stopping(): return
    let record = ctx.findService(name)
    if record.isNil or record.restartDueMs == 0: continue
    if record.running or record.requestedStop:
      record.restartDueMs = 0
      continue
    if record.postRunning:
      # execPost is not cut short: try again after one more delay. Even with a
      # zero `restart_delay`, a 0 ms wake would spin the loop before execPost
      # can finish, so the deferral is floored at one millisecond.
      record.restartDueMs = now + int64(max(1, record.restartDelayMs))
      continue
    ctx.restartDue(name, record)

proc nextRestartInMs*(ctx: NativeContext): int =
  ## Milliseconds until the next due restart, or -1 when none is pending.
  var next = high(int64)
  for _, record in ctx.services:
    if record.restartDueMs > 0 and record.restartDueMs < next:
      next = record.restartDueMs
  if next == high(int64): return -1
  let now = restartNowMs()
  if ctx.stopping(): return -1
  if next <= now: 1 else: int(next - now)
