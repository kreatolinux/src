## Kongue - A simple scripting language for automation
##
## Kongue is a domain-specific language designed for build automation and
## scripting tasks. It provides:
## - Variable declarations and manipulation
## - Function definitions
## - Control flow (if/else, for loops)
## - Built-in commands (exec, print, cd, env, local, global, write, append)
## - Extensible through hooks (execHook, macroHook, writeHook, appendHook,
##   commandResultHook, commandResultContextHook)
## - Optional shell-variable mode via ExecutionContext.shellVariables
##
## Basic usage:
##   import kongue
##
##   let content = readFile("script.kongue")
##   let tokens = tokenize(content)
##   var parser = initParser(tokens)
##   let parsed = parser.parse()
##
##   var ctx = initExecutionContext()
##   ctx.loadVariablesFromParsed(parsed)
##   ctx.loadAllFunctions(parsed)
##   discard ctx.executeFunctionByName(parsed, "build")
##
## For custom execution (e.g., sandboxed execution), set the execHook:
##   ctx.execHook = proc(ctx: ExecutionContext, cmd: string, silent: bool): tuple[output: string, exitCode: int] =
##     # Custom execution logic
##     ...
##
## File writes can be confined by installing the FileHook fields:
##   ctx.writeHook = proc(ctx: ExecutionContext, path, content: string): int =
##     # Validate `path`, write `content`, return 0 on success or non-zero on error
##   ctx.appendHook = proc(ctx: ExecutionContext, path, content: string): int =
##     # Same contract for append
##
## Set `ctx.shellVariables = true` when command text will be run by a shell:
## undefined Kongue names are then left for that shell instead of resolving to
## an empty string. Literal-dollar markers are escaped only at the exec boundary.

# Core modules
import ast
import lexer
import parser
import manifest
import variables
import utils
import context
import builtins
import executor

# Re-export all public symbols
export ast
export lexer
export parser
export manifest
export variables
export utils
export context
export builtins
export executor
