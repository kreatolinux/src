## Regression tests for the Kongue audit fixes. Standalone: imports only
## Kongue modules, so it runs without the kpkg/Jumpstart build chain.

import std/[strutils, tables, unittest]
import ../../kongue/[ast, lexer, parser, manifest]
import ../../kongue/[context, builtins, executor, utils, variables]

proc newCtx(): ExecutionContext =
  result = initExecutionContext()
  result.silent = true

proc parseAll(script: string): ParsedScript =
  var p = initParser(tokenize(script))
  p.parse()

proc valueOf(script, name: string): string =
  for v in parseAll(script).variables:
    if v.kind == nkVariable and v.varName == name:
      return v.varValue
  ""

proc bodyOf(script, name: string): seq[AstNode] =
  for fn in parseAll(script).functions:
    if fn.funcName == name:
      return fn.funcBody
  @[]

var errors: seq[string] = @[]
proc captureError(msg: string) = errors.add(msg)

suite "audit: manifest expression scanning":
  test "nested references are legal references, not computed call names":
    let parsed = parseManifest(
      "name: \"x\"\ni: \"0\"\ninit {\n  print \"${v[${i}]}\"\n}\n")
    check parsed.manifestCalls.len == 0

  test "a computed call name is still rejected":
    expect ManifestParseError:
      discard parseManifest("name: \"x\"\ninit {\n print \"${${name}(\\\"x\\\")}\"\n}\n")

  test "a call inside a triple-quoted string is not hidden by a # line":
    let parsed = parseManifest("name: \"x\"\ninit {\n  write \"f\" \"\"\"\n" &
      "# not a comment\n${spawn(\"/bin/true\", \"a\")}\n\"\"\"\n}\n")
    check parsed.manifestCalls.len == 1
    check parsed.manifestCalls[0].name == "spawn"
    check parsed.manifestCalls[0].args == @["/bin/true", "a"]

suite "audit: lexer and parser diagnostics":
  test "an unterminated ${...} inside a quoted string is an error":
    expect ValueError:
      discard tokenize("build {\n  print \"${v\n")

  test "an assignment value stops at a trailing comment":
    let stmts = bodyOf("build {\n  env X = \"v\" # note\n  exec \"true\"\n}\n", "build")
    check stmts.len == 2
    check stmts[0].envValue == "\"v\""

  test "an unindented key does not become the previous key's value":
    let script = "empty:\nnext: \"v\"\nbuild {}\n"
    check valueOf(script, "empty") == ""
    check valueOf(script, "next") == "v"

  test "comments between object properties are skipped":
    let parsed = parseAll("object o {\n  # first\n  a: \"1\"\n  # second\n  b: \"2\"\n}\n")
    check parsed.variables.len == 1
    check parsed.variables[0].objectProperties.len == 2
    check parsed.variables[0].objectProperties[0].key == "a"

  test "trailing comments after macro and custom calls are not arguments":
    let stmts = bodyOf("func helper {\n  print \"x\"\n}\nbuild {\n" &
      "  macro build --flag # note\n" &
      "  helper \"arg\" # note\n" &
      "  exec \"true\"\n}\n", "build")
    check stmts.len == 3
    check stmts[0].macroArgs == @["--flag"]
    check stmts[1].callArgs == @["\"arg\""]

  test "a same-line body with statements is rejected, but build {} parses":
    expect ParseError:
      discard parseAll("build { print \"x\" }\n")
    check parseAll("build {}\n").functions.len == 1

suite "audit: literal dollars and decoding":
  test "adjacent quoted literals decode as new parser literals":
    let ctx = newCtx()
    ctx.setVariable("name", "N")
    let (decoded, quoted) = decodeStringExpr("\"a\"${name}\"b\"")
    check quoted
    check ctx.resolveVariables(decoded) == "aNb"

  test "an original $$ pair is not rewritten as an object access":
    var props = initTable[string, VarValue]()
    props["k"] = newStringValue("V")
    let ctx = newCtx()
    ctx.setObjectVariable("obj", newObjectValue(props))
    check ctx.resolveVariables("$$obj[\"k\"]") == "$$obj[\"k\"]"

  test "marker bytes in authored input are rejected":
    expect ValueError:
      discard tokenize("name: \"x\x01\"")
    expect ValueError:
      discard parseManifest("name: \"x\x02\"\ninit {}\n")

  test "stored escaped dollars reach the shell escaped":
    let ctx = newCtx()
    ctx.shellVariables = true
    ctx.setVariable("LITERAL", $escapedDollar & "HOME")
    var seen = ""
    ctx.execHook = proc(c: ExecutionContext, command: string,
                        silent: bool): tuple[output: string, exitCode: int] =
      seen = command
      ("", 0)
    discard ctx.builtinExec("$LITERAL")
    check seen.endsWith("\\$HOME")
    check seen.count("$HOME") == 1

  test "assignments decode escaped literals like print and write":
    let parsed = parseAll("build {\n  global L = \"a\\nb\"\n}\n")
    let ctx = newCtx()
    ctx.loadAllFunctions(parsed)
    check ctx.executeFunctionByName(parsed, "build") == 0
    check ctx.getVariable("L") == "a\nb"

  test "an unsupported shell transform is reported outside exec":
    errors = @[]
    utils.errorProc = captureError
    defer: utils.errorProc = nil
    let ctx = newCtx()
    check ctx.resolveVariables("${name@Q}") == "${name@Q}"
    check errors.len == 1
    check "unsupported shell transform" in errors[0]

  test "a shell transform is left for the shell in exec text":
    let ctx = newCtx()
    ctx.setVariable("name", "x")
    check ctx.resolveVariables("${name@Q}", shellVariables = true) == "${name@Q}"

  test "an optional location is included in a bad-reference error":
    errors = @[]
    utils.errorProc = captureError
    defer: utils.errorProc = nil
    let ctx = newCtx()
    discard ctx.resolveVariables("${v.nope()}", location = "line 7")
    check errors.len == 1
    check "line 7" in errors[0]

  test "the executor supplies the line for a bad-reference error":
    errors = @[]
    utils.errorProc = captureError
    defer: utils.errorProc = nil
    let parsed = parseAll("build {\n  print ${v.nope()}\n}\n")
    let ctx = newCtx()
    ctx.loadAllFunctions(parsed)
    discard ctx.executeFunctionByName(parsed, "build")
    check errors.len == 1
    check "line 2" in errors[0]

suite "audit: file writes and env boundary":
  test "a failed write is reported as a non-zero statement result":
    let parsed = parseAll("build {\n  write \"/no/such/dir/f\" \"x\"\n}\n")
    let ctx = newCtx()
    ctx.loadAllFunctions(parsed)
    check ctx.executeFunctionByName(parsed, "build") != 0

  test "write and append hooks receive the resolved path and content":
    var seen: seq[tuple[path, content: string]] = @[]
    let ctx = newCtx()
    ctx.writeHook = proc(c: ExecutionContext, path, content: string): int =
      seen.add((path, content)); 0
    ctx.appendHook = proc(c: ExecutionContext, path, content: string): int =
      seen.add((path, content)); 0
    check ctx.builtinWrite("a.txt", "one") == 0
    check ctx.builtinAppend("b.txt", "two") == 0
    check seen.len == 2
    check seen[0].path.endsWith("/a.txt")
    check seen[0].content == "one"
    check seen[1].content == "two"

  test "stored literal dollars are plain at the environment boundary":
    let ctx = newCtx()
    ctx.envVars["LITERAL"] = $escapedDollar & "5"
    var seen = ""
    ctx.execHook = proc(c: ExecutionContext, command: string,
                        silent: bool): tuple[output: string, exitCode: int] =
      seen = command
      ("", 0)
    discard ctx.builtinExec("$LITERAL")
    check escapedDollar notin seen
    check "\\$5" in seen

suite "audit: protocol follow-ups":
  test "manifest scanner skips an escaped dollar in a function string":
    let parsed = parseManifest("name: \"x\"\ninit {\n  print \"\\${not_a_call}\"\n}\n")
    check parsed.manifestCalls.len == 0

  test "triple strings emit the dollar escape marker but keep other backslashes":
    let script = "build {\n  print \"\"\"\n\\$HOME \\n ${missing}\n\"\"\"\n}\n"
    let parsed = parseAll(script)
    let text = parsed.functions[0].funcBody[0].printText
    check escapedDollar in text
    check "\\n" in text

  test "shell escaping keeps a marked dollar plain inside single quotes":
    let ctx = newCtx()
    ctx.setVariable("L", $escapedDollar & "HOME")
    var seen = ""
    ctx.execHook = proc(c: ExecutionContext, command: string,
                        silent: bool): tuple[output: string, exitCode: int] =
      seen = command
      ("", 0)
    discard ctx.builtinExec("echo '$L'")
    check "echo '$HOME'" in seen
    check "\\$HOME" notin seen

  test "a condition is interpolated only once":
    let parsed = parseAll("build {\n  if \"\\$HOME\" == \"$HOME\" {\n" &
      "    print \"same\"\n  }\n}\n")
    let ctx = newCtx()
    check not ctx.evaluateCondition(parsed.functions[0].funcBody[0].condition)

  test "methods and indexes apply in source order":
    let ctx = newCtx()
    ctx.setVariable("version", "2.78.1")
    check ctx.resolveVariables("${version.split('.')[0:2].join('.')}") == "2.78"

  test "exec without an output/exit suffix is reported":
    errors = @[]
    utils.errorProc = captureError
    defer: utils.errorProc = nil
    let ctx = newCtx()
    ctx.execHook = proc(c: ExecutionContext, command: string,
                        silent: bool): tuple[output: string, exitCode: int] =
      ("", 0)
    discard ctx.resolveVariables("${exec(\"true\")}")
    check errors.len == 1
    check "must be followed by .output() or .exit()" in errors[0]

  test "a comment between an if body and else is skipped":
    let parsed = parseAll("build {\n  if true {\n    print \"a\"\n  }\n" &
      "  # note\n  else {\n    print \"b\"\n  }\n}\n")
    check parsed.functions[0].funcBody[0].elseBranch.len == 1

  test "an inline object stops at an unindented header key":
    let parsed = parseAll("obj:\n  a: \"1\"\nnext: \"v\"\nbuild {}\n")
    check parsed.variables.len == 2
    check parsed.variables[0].objectProperties.len == 1
    check parsed.variables[1].varName == "next"
