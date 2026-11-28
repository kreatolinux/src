## Hardening tests for upstream backends and the autoupdater.
## All HTTP responses are supplied by mock getters: no network access.
import std/[json, os, strutils, unittest, tempfiles]
import ../../kpkg/modules/run3/run3
import ../../krep/modules/autoupdater
import ../../krep/modules/backends/[gitlab, gnome, stability]

const repoRoot = currentSourcePath().parentDir / "../.."

proc newPackage(repo, body: string, config = ""): string =
  result = repo / "demo"
  createDir(result)
  writeFile(result / "run3", body)
  if config.len > 0: writeFile(result / "chkupd.cfg", config)

proc escapeJson(value: string): string =
  result = "\""
  for c in value:
    case c
    of '"': result.add("\\\"")
    of '\\': result.add("\\\\")
    of '\n': result.add("\\n")
    of '\r': result.add("\\r")
    of '\t': result.add("\\t")
    else:
      if ord(c) < 0x20: result.add("\\u00" & toHex(ord(c), 2))
      else: result.add(c)
  result.add("\"")


proc tagDoc(tags: openArray[string]): string =
  var body = "["
  for index, tag in tags:
    if index > 0: body.add(",")
    body.add("{\"name\":" & escapeJson(tag) & "}")
  body.add("]")
  body

suite "upstream trust: version allowlist":
  test "hostile tags never become candidates or archive URLs":
    let cfg = GitlabConfig(host: "gitlab.example.org", project: "grp/demo")
    let document = parseJson(tagDoc(["1.2.3", "1.2.4\n; rm -rf /",
      "1.2.5$HOME", "1.2.6`id`", "1.2.7\u0001", "1.2.8 \"quoted\"",
      "1.2.9|sh", "0.9.9"]))
    check tagCandidates(document, cfg) == @["1.2.3", "0.9.9"]
    check normalizeTag("1.2.4\n; rm -rf /", cfg) == ""
    check not isSafeUpstreamVersion("1.2.3;id")
    check not isSafeUpstreamVersion("1.2.3 id")
    expect ValueError:
      discard archiveUrl(cfg, "1.2.3;id", "demo")

  test "cache.json keys with control characters are skipped":
    let cache = parseJson("""[1,{"demo":{
      "1.2.3":{"tar.xz":"1.2/demo-1.2.3.tar.xz"},
      "1.2.4\n;id":{"tar.xz":"1.2/bad.tar.xz"},
      "1.2.5$HOME":{"tar.xz":"1.2/bad2.tar.xz"}}}]""")
    check selectGnomeVersion(cache, "demo", stAny) == "1.2.3"

  test "hostile cache.json tarball paths are rejected before templating":
    proc cacheWithPath(path: string): JsonNode =
      %*[1, %*{"demo": %*{"1.2.3": %*{"tar.xz": path}}}]
    for hostile in ["1.2/../../etc/passwd", "/etc/passwd", "1.2/./demo.tar.xz",
        "1.2/demo-1.2.3.tar.xz;id", "1.2/demo-1.2.3.tar.xz`id`",
        "1.2/demo-${version}.tar.xz", "1.2/demo-1.2.3.tar.xz|sh",
        "1.2/demo-1.2.3.tar.xz&", "1.2/demo-*.tar.xz",
        "1.2/demo-?.tar.xz", "1.2/demo-1.2.3.tar.xz\"",
        "1.2/demo-1.2.3.tar.xz\n"]:
      let cache = cacheWithPath(hostile)
      check not isSafeTarballPath(hostile)
      check tarballPath(cache, "demo", "1.2.3") == ""
      check tarballUrl(cache, "demo", "1.2.3") == ""
      check selectGnomeVersion(cache, "demo", stAny) == ""
      expect ValueError:
        discard tarballUrlTemplate(cache, "demo", "1.2.3")
    check isSafeTarballPath("1.2/demo-1.2.3.tar.xz")
    check not isSafeModuleName("../../etc")

  test "very long numeric components cannot overflow the parser":
    let huge = "9".repeat(24) & "8"
    check hasPrereleaseMarker("1.2." & huge & "0") == false
    check isStable("1." & huge & ".2", stEvenMinor)
    let hugeOdd = huge[0 ..< huge.high] & "9"
    check not isStable("1." & hugeOdd & ".3", stEvenMinor)
    check isSafeUpstreamVersion("1." & huge & ".2")

suite "upstream trust: mocked backend checks":
  test "gitlabCheck updates a recipe from a mocked API response":
    let repo = createTempDir("krep-gitlab-mock-", "")
    defer: removeDir(repo)
    let dir = newPackage(repo, """name: "demo"
version: "1.0.0"
release: "1"
sources:
 - "https://gitlab.example.org/grp/demo/-/archive/${version}/demo-${version}.tar.gz"
sha256sum:
 - "SKIP"
""", """[gitlab]
host="gitlab.example.org"
project="grp/demo"
archive="gitlab"
""")
    var seen: seq[string] = @[]
    proc get(url: string): string =
      seen.add(url)
      tagDoc(["1.2.3", "1.1.0"])
    gitlabCheck(dir, repo, true, false, false, get)
    check seen.len == 1
    check seen[0].contains("page=1")
    let updated = readFile(dir / "run3")
    check updated.contains("version: \"1.2.3\"")
    check updated.contains("- \"https://gitlab.example.org/grp/demo/-/archive/${version}/demo-${version}.tar.gz\"")

  test "gitlabCheck fails explicitly when five pages are all full":
    let repo = createTempDir("krep-gitlab-pages-", "")
    defer: removeDir(repo)
    let dir = newPackage(repo, """name: "demo"
version: "1.0.0"
release: "1"
sources:
 - "https://gitlab.example.org/grp/demo/-/archive/${version}/demo-${version}.tar.gz"
sha256sum:
 - "SKIP"
""", """[gitlab]
host="gitlab.example.org"
project="grp/demo"
""")
    var pages = 0
    proc fullPage(url: string): string =
      inc pages
      var body = "["
      for index in 0 ..< 100:
        if index > 0: body.add(",")
        body.add("{\"name\":\"1.0." & $index & "\"}")
      body.add("]")
      body
    expect IOError:
      gitlabCheck(dir, repo, false, true, false, fullPage)
    check pages == 5

  test "gnomeCheck rewrites to a template and a second bump still works":
    let repo = createTempDir("krep-gnome-mock-", "")
    defer: removeDir(repo)
    let dir = newPackage(repo, """name: "demo"
version: "1.0.0"
release: "1"
sources:
 - "https://example.invalid/demo/${version}/demo-${version}.tar.xz"
sha256sum:
 - "SKIP"
""", """[gnome]
module="demo"
tarball="download"
""")
    var calls = 0
    proc get(url: string): string =
      inc calls
      check url == "https://download.gnome.org/sources/demo/cache.json"
      if calls == 1:
        return """[1,{"demo":{"1.2.3":{"tar.xz":"1.2/demo-1.2.3.tar.xz"}}}]"""
      """[1,{"demo":{"1.2.4":{"tar.xz":"1.2/demo-1.2.4.tar.xz"}}}]"""
    gnomeCheck(dir, repo, true, false, false, get)
    let first = readFile(dir / "run3")
    check first.contains("version: \"1.2.3\"")
    check first.contains("https://download.gnome.org/sources/demo/1.2/demo-${version}.tar.xz")
    check not first.contains("demo-1.2.3.tar.xz\"")
    gnomeCheck(dir, repo, true, false, false, get)
    let second = readFile(dir / "run3")
    check calls == 2
    check second.contains("version: \"1.2.4\"")
    check second.contains("https://download.gnome.org/sources/demo/1.2/demo-${version}.tar.xz")

  test "an arch source declared first is not used as the common list":
    let repo = createTempDir("krep-source-group-", "")
    defer: removeDir(repo)
    let dir = newPackage(repo, """name: "demo"
version: "1.0.0"
release: "1"
sources_aarch64:
 - "https://example.invalid/demo-${version}-arm64.tar.xz"
sha256sum_aarch64:
 - "SKIP"
sources:
 - "https://example.invalid/demo-${version}.tar.xz"
sha256sum:
 - "SKIP"
""")
    let recipe = parseRun3(dir)
    check recipe.commonSourceGroup().sources ==
      @["https://example.invalid/demo-${version}.tar.xz"]
    check recipe.allSourceUrls().len == 2

  test "a stale directory marker does not block an autoupdate":
    let repo = createTempDir("krep-stale-lock-", "")
    defer: removeDir(repo)
    let dir = newPackage(repo, """name: "demo"
version: "1.0.0"
release: "1"
sources:
 - "https://example.invalid/demo-${version}.tar.xz"
sha256sum:
 - "SKIP"
""")
    let stale = dir / ".run3-autoupdate.lock"
    createDir(stale)
    defer: removeDir(stale)
    proc noFetch(source, destination: string) = discard
    autoUpdaterWithFetcher(parseRun3(dir), dir, "1.0.1", false, "", noFetch)
    check readFile(dir / "run3").contains("version: \"1.0.1\"")

  test "a symlinked recipe alias shares the physical run3 lock":
    let repo = createTempDir("krep-alias-lock-", "")
    defer: removeDir(repo)
    let dir = newPackage(repo, """name: "demo"
version: "1.0.0"
release: "1"
sources:
 - "https://example.invalid/demo-${version}.tar.xz"
sha256sum:
 - "SKIP"
""")
    let alias = repo / "alias"
    createSymlink(dir, alias)
    proc noFetch(source, destination: string) = discard
    var held = acquireRun3Lock(dir / "run3")
    expect IOError:
      autoUpdaterWithFetcher(parseRun3(alias), alias, "1.0.1", false, "", noFetch)
    check readFile(dir / "run3").contains("version: \"1.0.0\"")
    held.close()
    # The alias is a valid spelling after the lock is released: it must write
    # the physical recipe, not a second file beside the symlink.
    autoUpdaterWithFetcher(parseRun3(alias), alias, "1.0.1", false, "", noFetch)
    check readFile(dir / "run3").contains("version: \"1.0.1\"")

  test "a hostile rewritten source is refused before it reaches the recipe":
    expect ValueError:
      discard recipeScalarValue("https://example.invalid/x\nrm -rf /")

suite "docs and data agree":
  test "manpage no longer describes removed bundled fragments":
    let manpage = readFile(repoRoot / "man" / "krep.8.md")
    check not manpage.contains("bundled Jumpstart set")
    check manpage.contains("No Kreato live policy is bundled")
    check manpage.contains("trim/live.kg")
    check manpage.contains("--trim=NAME")
    let updateSection = manpage.split("\n**update**\n")[1].split("**clean**")[0]
    check updateSection.contains("githubReleases")
    check updateSection.contains("hardcoded")
    check updateSection.contains("SourceRewrite")
    let cfgMan = readFile(repoRoot / "man" / "chkupd.cfg.5.md")
    check cfgMan.contains("VERSION BUMPS AND SOURCE REWRITES")
    check cfgMan.contains("hardcoded")
    check cfgMan.contains("SourceRewrite")

  test "documented assets exist and fragment directory is mechanism-only":
    check fileExists(repoRoot / "krep/data/iso/trim/live.kg")
    check fileExists(repoRoot / "krep/data/iso/grub.cfg")
    check fileExists(repoRoot / "krep/data/iso/fragments/README.md")
    for arch in ["amd64", "arm64"]:
      for name in ["gnome-live.kg", "tty-live.kg"]:
        check fileExists(repoRoot / "krep/data/rootfs/arch" / arch / "configs" / name)
    var fragments: seq[string] = @[]
    for kind, path in walkDir(repoRoot / "krep/data/iso/fragments"):
      if kind == pcDir: fragments.add(path.lastPathPart)
    check fragments.len == 0
