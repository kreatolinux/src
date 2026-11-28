## Shared utilities for Kongue scripting language
## Contains common constants, regex patterns, helper functions, and logging shims

import regex
import strutils

# Logging shims for standalone Kongue
# These can be overridden by setting custom procs at runtime
var
  debugProc*: proc(msg: string) {.nimcall.} = nil
  warnProc*: proc(msg: string) {.nimcall.} = nil
  errorProc*: proc(msg: string) {.nimcall.} = nil

proc debug*(msg: string) =
  ## Debug logging - no-op by default, can be enabled by setting debugProc
  if debugProc != nil:
    debugProc(msg)

proc logStderr(msg: string) =
  ## Write to stderr. There is no stderr in the JS target, so ``echo`` is used
  ## there; embedders can capture it along with normal output.
  when defined(js):
    echo msg
  else:
    stderr.writeLine(msg)

proc warn*(msg: string) =
  ## Warning logging - prints to stderr by default
  if warnProc != nil:
    warnProc(msg)
  else:
    logStderr("[warn] " & msg)

proc error*(msg: string) =
  ## Error logging - prints to stderr by default
  if errorProc != nil:
    errorProc(msg)
  else:
    logStderr("[error] " & msg)

# Literal dollars are carried as out-of-band marker bytes until resolution
# finishes. ``escapedDollar`` comes from a written ``\$``; ``protectedDollar``
# marks the SECOND ``$`` of an original ``$$`` pair, so a later pass cannot
# mistake the following identifier for a variable or object reference. Both
# bytes are rejected in authored source (see ``rejectMarkerBytes``), so a
# marker in script text can only have been produced by the lexer/resolver.
const
  escapedDollar* = '\x01'
  protectedDollar* = '\x02'

proc rejectMarkerBytes*(text: string, source = "input") =
  ## Reject authored marker bytes before lexing; accepting them would let a
  ## script forge an escaped dollar and bypass interpolation.
  if escapedDollar in text:
    raise newException(ValueError, source & " contains reserved byte 0x01")
  if protectedDollar in text:
    raise newException(ValueError, source & " contains reserved byte 0x02")

proc markProtectedDollars*(text: string): string =
  ## Replace each original ``$$`` pair with ``$`` + protectedDollar. The first
  ## dollar remains real shell syntax; the second is hidden from all variable
  ## passes and restored afterwards.
  result = ""
  var i = 0
  while i < text.len:
    if text[i] == '$' and i + 1 < text.len and text[i + 1] == '$' and
        (i == 0 or text[i - 1] notin {escapedDollar, protectedDollar}):
      result.add('$')
      result.add(protectedDollar)
      i += 2
    else:
      result.add(text[i])
      inc i

proc restoreEscapedDollars*(value: string): string =
  ## Turn both marker bytes back into literal ``$``.
  ##
  ## ``resolveVariables`` already restores them, but a value read out of the
  ## variable table and used WITHOUT going through it -- a header value handed
  ## to an embedder, a recipe's package metadata -- would otherwise keep a
  ## marker byte.
  if escapedDollar in value or protectedDollar in value:
    return value.replace($escapedDollar, "$").replace($protectedDollar, "$")
  value

proc escapeMarkersForShell*(text: string): string =
  ## Convert markers to shell text only at the exec boundary. A ``\$`` from
  ## the script must reach the shell as an escaped dollar; an original ``$$``
  ## is the shell's own process-id expansion and stays unescaped. Inside POSIX
  ## single quotes a backslash is literal, so a marked dollar becomes plain
  ## ``$`` there instead of ``\$``.
  result = ""
  var singleQuoted = false
  for c in text:
    case c
    of '\'':
      singleQuoted = not singleQuoted
      result.add(c)
    of escapedDollar:
      result.add(if singleQuoted: "$" else: "\\$")
    of protectedDollar:
      result.add('$')
    else:
      result.add(c)

# Safety limits for parsing/execution
const
  maxIterations* = 10000
  maxRecursionDepth* = 10
  maxStringLen* = 1000000
  maxTokens* = 100000
  maxStatements* = 10000
  maxArgs* = 1000
  maxItems* = 10000
  defaultMaxCallDepth* = 256
    # Ceiling for nested custom-function calls. Without a guard a recursive
    # function consumes the host stack until it dies: SIGSEGV natively,
    # RangeError in the browser. 256 is far past any real Kongue script
    # and stays clear of the browser's ~870 frame ceiling, so the failure
    # is a reported error on every target.

# Regex patterns for variable resolution
# Note: These handle simple cases; complex nested expressions need manual parsing
let
  varSimplePattern* = re2(r"\$([a-zA-Z_][a-zA-Z0-9_]*|\d+)") # $varname or $0, $1, etc.

# Regex patterns for condition parsing
# These capture: left operand, operator, right operand
let
  conditionOpPattern* = re2(r"^(.+?)\s*(=~|==|!=)\s*(.+)$") # matches: left op right

# Boolean value sets
const
  trueBooleans* = ["true", "1", "yes", "y", "on"]
  falseBooleans* = ["false", "0", "no", "n", "off", ""]

proc stripQuotes*(s: string): string =
  ## Strip outer quotes if present (single or double)
  if s.len >= 2 and ((s[0] == '"' and s[^1] == '"') or (s[0] == '\'' and s[
      ^1] == '\'')):
    return s[1..^2]
  return s

proc copyBraceExpr(s: string, i: var int, dest: var string) =
  ## Copy a ``${...}`` region starting at ``s[i] == '$'`` verbatim into
  ## ``dest``, advancing ``i`` past the matching ``}``. The brace counting must
  ## mirror ``escapeStringForOutput`` in parser.nim, its exact inverse.
  var depth = 0
  while i < s.len:
    let c = s[i]
    dest.add(c)
    inc i
    if c == '{':
      inc depth
    elif c == '}':
      dec depth
      if depth == 0:
        break

proc decodeStringExpr*(expr: string): tuple[text: string, quoted: bool] =
  ## Turn a parsed expression back into the literal text it denotes.
  ##
  ## The parser keeps statement arguments (write/append content, print, ...) as
  ## expression source: each string literal is re-wrapped in double quotes and
  ## re-escaped, except inside ``${...}`` which stays verbatim. This undoes
  ## exactly that. Variables are NOT resolved here; callers resolve afterwards so
  ## interpolated values are never escape-processed.
  var i = 0
  while i < expr.len:
    let c = expr[i]
    if c == '$' and i + 1 < expr.len and expr[i + 1] == '{':
      copyBraceExpr(expr, i, result.text)
    elif c == '"' and (i == 0 or expr[i - 1] in {' ', '\t', '"', '}'}):
      # A string literal emitted by the parser (e"..." regex literals are
      # preceded by `e` and are left alone).
      result.quoted = true
      inc i
      while i < expr.len and expr[i] != '"':
        let d = expr[i]
        if d == '\\' and i + 1 < expr.len:
          case expr[i + 1]
          of 'n': result.text.add('\n')
          of 't': result.text.add('\t')
          of 'r': result.text.add('\r')
          of '\\': result.text.add('\\')
          of '"': result.text.add('"')
          else:
            # Not produced by the parser; keep it as written.
            result.text.add(d)
            result.text.add(expr[i + 1])
          i += 2
        elif d == '$' and i + 1 < expr.len and expr[i + 1] == '{':
          copyBraceExpr(expr, i, result.text)
        else:
          result.text.add(d)
          inc i
      inc i # closing quote
    else:
      result.text.add(c)
      inc i

proc findMatchingBrace*(text: string, start: int): int =
  ## Find the position of the closing brace matching the opening brace at start
  ## Returns -1 if not found
  ## Assumes text[start] == '{' or text[start-1..start] == "${"
  var braceCount = 1
  var i = start
  if i < text.len and text[i] == '$':
    i += 1
  if i < text.len and text[i] == '{':
    i += 1
  else:
    return -1

  while i < text.len and braceCount > 0:
    if text[i] == '{':
      braceCount += 1
    elif text[i] == '}':
      braceCount -= 1
    i += 1

  if braceCount == 0:
    return i - 1 # Position of closing brace
  return -1

proc extractBraceExpr*(text: string, start: int): tuple[expr: string, endPos: int] =
  ## Extract expression from ${...} starting at position of $
  ## Returns the expression (without ${}) and the position after }
  if start + 1 >= text.len or text[start] != '$' or text[start + 1] != '{':
    return ("", start)

  let closingPos = findMatchingBrace(text, start + 1)
  if closingPos == -1:
    return ("", start)

  result.expr = text[start + 2 ..< closingPos]
  result.endPos = closingPos + 1

proc isSimpleVarName*(expr: string): bool =
  ## Check if expression is a simple variable name (no methods, indexing, or special chars)
  if expr.len == 0:
    return false

  # First char must be letter or underscore
  if not (expr[0].isAlphaAscii() or expr[0] == '_'):
    return false

  # Rest must be alphanumeric, underscore, or dash
  for i in 1 ..< expr.len:
    let c = expr[i]
    if not (c.isAlphaNumeric() or c == '_' or c == '-'):
      return false

  return true

proc replaceSimpleVars*(text: string, getVar: proc(
    name: string): string, keepVar: proc(name: string): bool = nil): string =
  ## Replace simple $varname references using regex
  ## Does NOT handle ${...} expressions
  ##
  ## ``keepVar``, when given, reports names to leave untouched (shell mode: a
  ## name the script does not define belongs to the shell that runs the command).
  result = text
  var matches: RegexMatch2
  var offset = 0

  while offset < result.len:
    let searchText = result[offset..^1]
    if searchText.find(varSimplePattern, matches):
      let matchStart = offset + matches.boundaries.a
      let matchEnd = offset + matches.boundaries.b
      let varName = searchText[matches.group(0)]

      # Make sure this isn't part of ${...}
      if matchStart > 0 and result[matchStart - 1] == '{':
        offset = matchEnd + 1
        continue

      # ...or of ``$$``, the shell's own process id: the second ``$`` starts a
      # match, and substituting there would turn ``$$version`` into ``$1.2.3``.
      if matchStart > 0 and result[matchStart - 1] == '$':
        offset = matchEnd + 1
        continue

      if keepVar != nil and keepVar(varName):
        offset = matchEnd + 1
        continue

      let value = getVar(varName)
      result = result[0 ..< matchStart] & value & result[matchEnd + 1 .. ^1]
      offset = matchStart + value.len
    else:
      break

type
  ConditionParts* = object
    ## Parsed condition with operator
    left*: string
    op*: string
    right*: string
    valid*: bool

proc parseConditionOperator*(condition: string): ConditionParts =
  ## Parse a condition string into left, operator, right parts using regex
  ## Returns valid=false if no operator found
  var matches: RegexMatch2
  if condition.find(conditionOpPattern, matches):
    result.left = condition[matches.group(0)].strip()
    result.op = condition[matches.group(1)]
    result.right = condition[matches.group(2)].strip()
    result.valid = true
  else:
    result.valid = false

proc stripPatternWrapper*(pattern: string): string =
  ## Strip e"..." or e'...' or regular quotes from regex pattern
  result = pattern
  if result.startsWith("e\"") and result.endsWith("\""):
    result = result[2..^2]
  elif result.startsWith("e'") and result.endsWith("'"):
    result = result[2..^2]
  elif result.startsWith("\"") and result.endsWith("\""):
    result = result[1..^2]
  elif result.startsWith("'") and result.endsWith("'"):
    result = result[1..^2]

proc isTrueBoolean*(s: string): bool =
  ## Check if string represents a true boolean value
  s.toLowerAscii() in trueBooleans

proc isFalseBoolean*(s: string): bool =
  ## Check if string represents a false boolean value
  s.toLowerAscii() in falseBooleans

proc splitLogicalOr*(condition: string): seq[string] =
  ## Split condition by || operator
  result = condition.split("||")
  for i in 0 ..< result.len:
    result[i] = result[i].strip()

proc splitLogicalAnd*(condition: string): seq[string] =
  ## Split condition by && operator
  result = condition.split("&&")
  for i in 0 ..< result.len:
    result[i] = result[i].strip()
