% kpkg_run(5)

# NAME
kpkg runfile - Main package format of kpkg

# DESCRIPTION
kpkg runfiles are the main package format of kpkg. They are basic scripts with specific variables and functions that enable kpkg to build packages.

# RUNFILE STRUCTURE
Runfiles are simply named `run3` and must be placed inside the package directory. It is using Kongue under the hood, see kongue(5).

## Example Runfile

```bash
name: "test-v3"
version: "0.0.1"
release: "1"
sources: 
    - "https://test.file/source/testfile.tar.gz"
    - "git::https://github.com/kreatolinux/src::543ee30eda806029fa9ea16a1f9767eda7cab4d1"
    - "https://test.file/sources/v${version.split('.')[0:2].join('.')}/testfile.tar.gz"
depends: 
    - "testpackage1" 
    - "testpackage3" 
    - "testpackage4"
depends test2: 
    - "testpackage5" 
    - "testpackage6"
no_chkupd: false
replaces: 
    - "test-v2"
backup: 
    - "etc/test-v3/main.conf"
    - "etc/test/settings.conf"
opt_depends:
    - "optional-dependency: This is a test optional dependency"
    - "optional-dependency-2: This is a second optional dependency."
build_depends: 
    - "testpackage5" 
    - "testpackage6" 
    - "testpackage10"
sha256sum: 
    - "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    - "SKIP"
    - "ab37404db60460d548e22546a83fda1eb6061cd8b95e37455149f3baf6c5fd38"
sha512sum:
    - "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e" 
    - "SKIP"  
    - "fce866720603d30cbefe5c0df9c6bacf70cbdb27caef5bcf15f125901cb23a9681ec9f87410a7d2f763af5a89c2b4e43685196ce3b0674868bf81cb3688e47c8"
b2sum: 
    - "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce"
    - "SKIP" 
    - "64fed8bce19ef14ed2d8434229dc2ec5307e06205610b1859b81b8090ae5ba7001988de896ff4878a15a7b7334e4a06e5889270b2e755fe130f7c80960e66ba2"
license:
    - "GPL-3.0-or-later"
description: "Test package"

func custom_func {
    print "This is a test custom function"
}

prepare {
    custom_func # We can run custom functions just like commands
    env TEST=1
    exec tar -xvf testfile.tar.gz
    # Or you can use:
    # macro extract --autocd=true
    # to extract all the archives in sources.
}

build {
    cd testfile
    echo "Insert build instructions here"
}

check {
    macro test --ninja
    # exec ninja -C build test
}

preupgrade {
    echo "run before upgrade"
}

preinstall {
    echo "run before first install"
}

package {
    cd testfile
    macro package --meson
}

package test2 {
    cd testfile
    exec make install_test2 # External commands require exec
}

postinstall {
    echo "Insert postinstall instructions here"
}

postupgrade {
    echo "run after upgrade"
}

postremove {
    echo "Insert postremove instructions here"
}
```

# SYNTAX AND LANGUAGE FEATURES

## BUILTIN COMMANDS
These are the built-in commands available in the runfile environment in addition to the default Kongue built-in commands (see kongue(5) for those):

* **macro**: Use macros specifically made for extracting, building, packaging, and testing packages. Supported build systems include cmake, ninja, meson, and GNU Automake. Usage: `macro [NAME] [FLAGS]`

## MACROS
Macros are helper commands that simplify common build operations. They are invoked using `macro [NAME] [FLAGS]`.

### EXTRACT MACRO
Extracts all archive files in the current directory.

Usage: `macro extract [--autocd=true|false]`

Flags:
* **--autocd**: When `true`, automatically changes into the extracted directory if there is exactly one directory after extraction. Default is `false`.

Supported archive formats: `.tar`, `.gz`, `.tgz`, `.xz`, `.txz`, `.bz2`, `.tbz2`, `.zip`

Example:
```bash
prepare {
    macro extract --autocd=true
}
```

This is useful when you need to manually control the extraction process in the `prepare` function instead of relying on automatic extraction.

### BUILD MACRO
Runs build commands based on the specified build system.

Usage: `macro build [--meson|--cmake|--ninja|--make|--autotools|--configure][=DIR] [FLAGS]`

Flags:
* **--meson**, **--cmake**, **--ninja**, **--make**, **--autotools**, **--configure**: Specifies the build system. Can optionally take a directory path (e.g., `--meson=..` or `--meson ..`) where the build files or configure script are located. Defaults to the current directory (`.`).
* **--prefix**: Installation prefix (default: `/usr`).
* **--autocd**: If `true`, automatically changes into the directory.

Any other flags are passed directly to the underlying build system. Each argument is
one shell word: it ends at whitespace, so `-Dadmin_group=wheel ${extraArgs}` is two
arguments and not one. A Kongue variable reference in an argument is expanded before
the macro runs, and an argument that expands to nothing is dropped, so a variable that
is only set on some branches can be passed unconditionally:

```bash
build {
    local extraArgs = "-Delogind=true -Dsystemdsystemunitdir=no"
    macro build --libdir=/usr/lib -Dadmin_group=wheel ${extraArgs}
}
```

Example:
```bash
build {
    macro build --meson=.. -Dfeature=enabled
}
```

### PACKAGE MACRO
Runs installation commands based on the specified build system.

Usage: `macro package [--meson|--cmake|--ninja|--make|--autotools|--configure] [FLAGS]`

Flags:
* **--prefix**: Installation prefix (default: `/usr`).

### TEST MACRO
Runs the test suite based on the specified build system.

Usage: `macro test [--meson|--cmake|--ninja|--make|--autotools|--configure] [FLAGS]`


## REQUIRED VARIABLES
* **name**: Name of your package. Displayed in info command output.
* **version**: Version of your package. Displayed in info command output. Updating this will trigger package upgrade.
* **release**: Release number of your package. Displayed in info command output. Updating this will trigger package upgrade.
* **description**: Description of the package. Displayed in info command output.

## REQUIRED FUNCTIONS
* **package**: The installation function that defines how the package should be installed.

## SOURCE AND DEPENDENCY VARIABLES
* **sources**: Source URLs of your package. Can be specified as a list. Supports git URLs as shown in the example.
* **sources arch**: Sources for one architecture, where `arch` is kpkg's normalized architecture name -- the same value `KPKG_ARCH` carries (`x86_64`, `aarch64`, `armv7l`, `armv6l`, `riscv64`, `ppc64le`, `ppc64`, `s390x`, `loongarch64`, `x86`). The list is appended after `sources` for the target architecture only, so a patch or tarball every architecture needs stays in `sources`. Upstream spellings are normalized first, so `sources_arm64:` and `sources_aarch64:` are the same list, as are `sources_amd64:`, `sources_x64:` and `sources_x86_64:`.
* **depends**: Runtime dependencies of your package. Supports version specifications like:
  - `test<=1.8.1`: Less than or equal to version 1.8.1
  - `test=1.8.1`: Exactly version 1.8.1
  - `test>=1.8.1`: Greater than or equal to version 1.8.1
  - `test<1.8.1`: Less than version 1.8.1
  - `test>1.8.1`: Greater than version 1.8.1
* **build_depends**: Build-time dependencies of your package.
* **bootstrap_depends**: Dependencies needed during bootstrap builds. When a package is built with `--bootstrap`, only these dependencies are installed (not the full `build_depends`). This allows packages like `glib` to be built without circular dependencies like `gobject-introspection`.
* **depends packagename**: Specify dependencies for a specific sub-package. The space-separated syntax is preferred, but the legacy underscore syntax (`depends_packagename:`) is also supported for backward compatibility. Can be modified using:
  - `depends packagename+: "packagename"` to add a dependency
  - `depends packagename-: "packagename"` to remove a dependency
  - `depends packagename: "packagename"` to replace dependencies completely
* **depends arch**: Dependencies for one architecture, using the same architecture names and aliases as `sources arch`. They are added to `depends` for the target architecture only. `build_depends arch` and `bootstrap_depends arch` work the same way. A qualifier that is not a known architecture is still read as a sub-package name, so glibc's `depends_aarch64_linux_gnu_glibc` keeps addressing its sub-package.

## CHECKSUM VARIABLES
* **sha256sum**: SHA-256 checksums of the sources. Should align with the sources in order.
* **sha512sum**: SHA-512 checksums of the sources. Should align with the sources in order.
* **b2sum**: BLAKE2 checksums of the sources. Should align with the sources in order.
* **sha256sum arch**, **sha512sum arch**, **b2sum arch**: Checksums for one architecture's `sources arch` list. Every group has its own parallel list, so the entries line up with that group's sources and not with the combined list, and a group must have exactly as many checksums as it has sources. A group may only use one checksum family: `sha256sum_aarch64` and `b2sum_aarch64` cannot both describe `sources_aarch64`.

Do mind that Git repositories don't have the checksum ability. You can use `SKIP` for git sources as this value is ignored.

### PER-ARCHITECTURE SOURCES AND DEPENDENCIES
A package whose upstream publishes a separate file per architecture -- a prebuilt browser
binary, a firmware blob, a cross toolchain -- declares one source group per architecture
instead of listing every architecture's file in `sources` and picking one at build time.
The group that matches the target architecture is appended after the common `sources`
entries, so a patch that every architecture needs stays in one place:

```bash
name: "vivaldi"
version: "8.3.4191.44"
release: "1"
description: "An advanced browser made with the power user in mind"

# Common to every architecture: a local patch the build applies.
sources:
  - "vivaldi-desktop.patch"
sha256sum:
  - "6b1e0d1c8a0cbb1a4d0e6a3f6b9d1f2c9a7e5d3b1c8f0a2e4d6b8c0a1e3f5d7b"

# One .deb per architecture, each with its own parallel checksum list.
sources_arm64:
  - "https://downloads.vivaldi.com/stable/vivaldi-stable_${version}-1_arm64.deb"
sha256sum_arm64:
  - "f8a9cddd25a939123c6b570af5ff9aa133483fc1642423cdee28dfc1dd3022f2"
sources_amd64:
  - "https://downloads.vivaldi.com/stable/vivaldi-stable_${version}-1_amd64.deb"
sha256sum_amd64:
  - "67edd2d1476397ec537cf8f2bfcd482bba47e62eb438d77eb704f9314adcd2cb"

# A .deb is an `ar` archive, so kpkg's extractor leaves it alone; `prepare`
# unpacks the one that was downloaded.
extract: false

depends:
  - "gtk3"
  - "nss"
# A dependency only the arm64 build needs.
depends_aarch64:
  - "vulkan-loader"
build_depends:
  - "libarchive"
# A build-time dependency only the arm64 build needs.
build_depends_aarch64:
  - "binutils"

prepare {
  # Exactly one .deb is in the source directory, because only the target
  # architecture's group was downloaded. The shell glob picks it up.
  exec "mkdir -p deb"
  exec "bsdtar -xf vivaldi-stable_*.deb -C deb"
  exec "bsdtar -xf deb/data.tar.xz"
}

package {
  exec "mkdir -p \"$ROOT/opt\""
  exec "cp -a opt/vivaldi \"$ROOT/opt/vivaldi\""
}
```

Rules:

* **Selection**: only the target architecture's group is used, and the target is what `--target` names. `--target=default` means the host architecture. A cross build therefore downloads the target's file and never the builder's.
* **Appending**: architecture entries come after the common `sources` entries and do not replace them. Sources are downloaded and verified in that order, so a shared local patch is fetched once and an architecture's file is fetched only for that architecture.
* **Checksums**: every group has its own parallel checksum list, with exactly as many entries as that group has sources, and every group uses exactly one checksum family (sha256, sha512 or b2).
* **Aliases**: upstream spellings are normalized before the key is matched, so `sources_arm64:` and `sources_aarch64:` address the same group, as do `sources_amd64:`, `sources_x64:` and `sources_x86_64:`.
* **Spelling**: `sources_aarch64:` and `sources aarch64:` parse identically. `krep fmt` rewrites the space-separated form to the underscore form.
* **Dependencies**: `depends arch`, `build_depends arch` and `bootstrap_depends arch` add dependencies for the target architecture only, and follow the same alias rules. A qualifier that is not a known architecture is still read as a sub-package name, so glibc's `depends_aarch64_linux_gnu_glibc` keeps addressing its sub-package.
* **Tooling**: `kpkg info` lists every group with its entry count, `krep lint` checks each group (known architecture, one checksum family, matching entry counts, no two groups for one architecture) and `krep update` refreshes each group's checksums independently.

**When to use it.** Use a per-architecture group when upstream publishes a different artifact per architecture and a build only ever needs one of them. A single `sources:` list cannot express it: sources are resolved while the runfile is parsed, before `KPKG_ARCH` is defined, so a URL cannot refer to `${KPKG_ARCH}` and every architecture's file would be downloaded, checksummed and cached on every build. Declare each architecture's file in its own group, let the parser select the target's, and unpack whatever `prepare` finds.

## OPTIONAL VARIABLES
* **epoch**: Only use when versioning logic fails for the package.
* **no_chkupd**: Disables auto-updating through chkupd. Default is `false`. 
* **extract**: Controls whether source archives are automatically extracted before building. Default is `true`. Set to `false` for packages that handle extraction manually or don't need it.
* **autocd**: Controls whether kpkg automatically changes into the extracted directory after extraction. Default is `true` when `extract` is `true`, and `false` when `extract` is `false`. When enabled and there is exactly one directory after extraction, kpkg will automatically `cd` into it.
* **replaces**: Specifies packages that this package replaces.
* **opt_depends**: Optional dependencies for the package, with description after colon.
* **conflicts**: Specifies packages that conflict with this package.
* **is_group**: Indicates if the package is a group package. Default is `false`.
* **backup**: Preserves files (such as configuration files) during upgrades. Don't include leading slash (use `etc/bluetooth/main.conf` instead of `/etc/bluetooth/main.conf`).
* **license**: List of SPDX license identifiers for the package (e.g., "MIT", "GPL-3.0-or-later", "Apache-2.0").

## OPTIONAL FUNCTIONS
* **build**: Main build function. Only optional for packages that don't need to be built (e.g., binary-only packages).
* **prepare**: Custom preparation procedure. Files from sources are extracted by default unless this function is defined.
* **check**: Function to test the package.
* **preinstall**: Runs when the package is installed for the first time (not during upgrades).
* **postinstall**: Runs after the package is installed.
* **preupgrade**: Runs before an upgrade occurs.
* **postupgrade**: Runs after an upgrade completes.
* **postremove**: Runs after the package is removed. When removing from a
  foreign root, the hook runs inside that root when it has `/bin/sh`; if the
  target has no shell the hook is skipped rather than executed on the host.
* **package packagename**: Installation function for a sub-package. Allows packaging multiple components in the same runfile. The space-separated syntax is preferred, but the legacy underscore syntax (`package_packagename {}`) is also supported for backward compatibility.

## BUILT-IN OBJECTS
kpkg provides a built-in `kpkg` object that contains build context information. This object is automatically populated and available in all function blocks.

### kpkg object properties
* **kpkg["isBootstrap"]**: Returns `"1"` if the package is being built in bootstrap mode, `"0"` otherwise. Useful for conditionally disabling features that require already-built dependencies.

Example usage in a runfile:

```yaml
name: "glib"
version: "2.86.3"
release: "2"
build_depends:
    - "meson"
    - "ninja"
    - "gobject-introspection"
bootstrap_depends:
    - "meson"
    - "ninja"

build {
    local INTROSPECTION = "enabled"
    if kpkg["isBootstrap"] == "1" {
        global INTROSPECTION = "disabled"
    }
    macro build -Dintrospection=$INTROSPECTION
}
```

You can also declare custom objects inline in the header using YAML-like syntax:

```yaml
name: "my-package"
version: "1.0.0"

build_info:
    compiler: "gcc"
    flags: "-O2"

package {
    print "Using ${build_info.compiler} with ${build_info.flags}"
}
```

# AUTHOR
Written by Kreato.

# COPYRIGHT
kpkg is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

kpkg is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with kpkg.  If not, see <https://www.gnu.org/licenses/>.
