% krep(8)

# NAME
krep - maintain Kreato Linux repositories and build images

# SYNOPSIS
**krep** **check**|**update** [*options*]

**krep** **clean**|**lint**|**fmt**|**convert** [*options*]

**krep** **rootfs** [*options*]

**krep** **iso** **--rootfs=***directory-or-archive* **--output=***directory* [*options*]

**krep** **disk** **--rootfs=***directory-or-archive* **--output=***directory* [*options*]

**krep** **generate** **matrix**|**markdown**|**manpage** [*options*]

# DESCRIPTION
krep contains the repository maintenance and image-building implementation in
its own commands, modules, and data directories. Existing configuration and
runfile formats are unchanged. krep replaces the removed chkupd, run3tools,
kreastrap, and kreaiso standalone tools. It does not replace kpkg.

Use **krep --help**, **krep TASK --help**, and
**krep generate GENERATOR --help** for complete task-specific options.

# TASKS
**check**
: Check upstream package versions without changing repository versions or
checksums. Accepts **--package**, **--repo**, and **--backend**. The backend is
one of `repology`, `arch`, `githubReleases`, `gnome` or `gitlab`; a package's
`chkupd.cfg` selects its own backend and overrides **--backend**. Quote package
wildcards to prevent shell expansion. Network access may be required. See
chkupd.cfg(5) for the per-package configuration, including the `gnome`
backend's module, series and stability rules and the `gitlab` backend's
host, project and tag handling.

**update**
: Explicitly attempt to update package versions and checksums from upstream.
The backend is one of `repology`, `arch`, `githubReleases`, `gnome` or `gitlab`;
a package's `chkupd.cfg` selects its own backend and overrides **--backend**.
Review repository changes before committing them. Unlike update, check never
requests automatic package updates.

A version bump is fatal when a fetched source URL is hardcoded, that is, does
not contain `${version}`: the old tarball would still be downloaded while only
the version line changed.
Local sources and checksum entries marked `SKIP` are exempt. Migrate such a
recipe by templating its URL, or configure `gnome tarball=download` or
`gitlab archive=gitlab` so the backend writes a templated URL through a
`SourceRewrite`. A `SourceRewrite` targets an index in the common `sources:`
list only; per-architecture source groups are checked separately.

**clean**
: Delete outdated archives from the cache selected by **--dir**. This is not
repository cleanup. The default cache is `/var/cache/kpkg/archives/arch/amd64`.
Requires root privileges.

**lint**
: Check run3 files selected by **--path**, without rewriting them.

**fmt**
: Format run3 files selected by **--path**. Rewrites files by default.
**--check** only reports whether formatting is needed.

**convert**
: Convert runfiles with **--fromVer=2 --toVer=3 --path=PATH**. Prints the result
by default. **--write** writes a sibling run3 file; **--inPlace** replaces the
source. Review and back up source files before writing conversions.

**rootfs**
: Build a root filesystem with the existing kreastrap configuration format and
kpkg internals. Requires Linux and root privileges.

**iso**
: Build a live ISO from a trusted rootfs directory or tar archive. Requires Linux,
root privileges, and preinstalled host build tools. Uses no mounts, loop devices,
host kernel assets, or host package installs.

**disk**
: Build a GPT disk image (`NAME.img`) whose single partition holds a read-only
EROFS root, plus `NAME.vmlinuz`, `NAME.initramfs.img` and `NAME.cmdline` (kernel
command line using `root=PARTLABEL=... init=...`) beside it. Same requirements
as **iso**, plus `mkfs.erofs`, `sgdisk` and `dd`.

**generate matrix**
: Generate a JSON build matrix. Accepts **--repo**, **--output**, **--limit**,
and **--splitIfLimit**.

**generate markdown**
: Generate package documentation. Accepts **--pkgPath**, **--output**, and
**--all** for a repository. Create the output directory before generating all
package pages.

**generate manpage**
: Convert Markdown manpage input to website Markdown with front matter.
Requires **--file** and **--output**. This does not generate roff output.

# IMAGE OPTIONS
## rootfs
**--buildType=TYPE**
: Configuration name. Default: builder.

**--arch=ARCH**
: Target architecture. Default: amd64.

**--useCacheIfPossible=BOOL**
: Reuse cached packages where possible. Default: true.

**--noSandbox**
: Disable the kpkg sandbox for source builds. Default: false. Use only when an
external chroot or other suitable isolation boundary is already in place.

**--configPath=FILE**
: Use an explicit declarative Kongue rootfs configuration instead of the selected
 resource directory's `arch/ARCH/configs/TYPE.kg`.

**--overlayPath=DIRECTORY**
: Use an explicit rootfs overlay directory instead of the selected resource
 directory's `overlay/`. The configuration's `useOverlay` setting still applies.

## iso
**--rootfs=PATH**
: Trusted rootfs directory or tar archive. Required. The source is copied into a
private workspace without modifying the input.

**--output=DIRECTORY**
: Output directory for the ISO. Required; created if needed. Must be outside a
directory input rootfs.

**--init=PATH**
: Absolute init path inside the rootfs. Default: /sbin/init. The init and its
runtime dependencies and service configuration must already be present.

**--kernelVersion=VERSION**
: Select a module version inside the rootfs. Automatic only when exactly one
version exists under `/usr/lib/modules` or `/lib/modules`. Ambiguous or
conflicting module trees are rejected. The selected tree must contain
`modules.dep`, including when **--initramfs** is supplied. Its resolved path must
end in `/lib/modules/VERSION` (including `/usr/lib/modules/VERSION`), not an
arbitrary symlink target elsewhere.

**--kernelImage=PATH**
: Absolute path inside the rootfs, not a host path. Asserts that this image
matches the selected module version. By default, searches `/boot/vmlinuz-VERSION`
then `/boot/Image-VERSION`; `/boot/vmlinuz` and `/boot/Image` are fallbacks only
when the rootfs has one module version. Symlinks resolve within the rootfs.

**--initramfs=FILE**
: Existing host initramfs file to copy instead of generating one with dracut.
Bypasses dracut and its host udev/tool preflight requirements, but not rootfs
kernel/module checks. Must match the selected kernel and support the live layout:
ISO label `ISOIMAGE`, `LiveOS/squashfs.img` containing `LiveOS/rootfs.img` (ext4),
and handoff to the selected final-root init. Contents are not validated.

**--workDir=DIRECTORY**
: Existing parent for a private build workspace. Default: system temporary
directory. Must be outside a directory input rootfs.

**--imageSizeMiB=SIZE**
: Size of the ext4 rootfs image in MiB, not the final ISO size. Default: 0
(automatic estimate). Explicit sizes must be positive.

**--clearRootPassword**
: Clear the staged root password. Default: false. Requires a valid root entry in
`/etc/shadow`; does not enable autologin. The source rootfs is not changed.

**--name=FILE.iso**
: Override the generated ISO filename. Must be a visible filename ending in
`.iso`, not a path. Default: `kreatolinux-DATE-VERSION-KERNEL.iso`. Optional
`/etc/kreato-release` metadata supplies `[General] dateBuilt` and `klinuxVersion`;
missing values default to the current date and `live`.

**--overwrite**
: Allow atomic replacement of an existing output ISO. Default: false. Does not
bypass another build's output lock.

**--grubConfig=FILE**
: Use an explicit GRUB template instead of the selected resource directory's
`grub.cfg`. The template must contain `@INIT@`.

**--trim=NAME|none|FILE**
: Trim a private staged copy of the rootfs. Default: `none`. A bare name selects
`<dataDir>/trim/<NAME>.kg`; the bundled `live` policy keeps GNOME desktop files
and drops build-only files, documentation and unused locales; a path selects an
explicit policy. The input rootfs is never modified.

**--firmware=keep|trim**
: Override the trim policy's firmware rule. `trim` requires a policy with
`firmware_exclude` (the bundled `live` policy has one); `keep` ships all blobs.

**--squashfsCompression=TYPE**
: Override the policy's squashfs compressor (`gzip`, `lzo`, `xz`, `zstd`,
`lz4`). An explicit value clears an incompatible policy compression level.

**--squashfsBlockSize=SIZE**
: Override the policy's squashfs block size, a power of two from 4K to 1M.

**--squashfsCompressionLevel=N**
: Override the policy's compressor level (9 for gzip/lzo, up to 22 for zstd).

**--initramfsGenerator=dracut|booster|kickoff**
: Initramfs generator. Default: dracut. `booster` is rejected for **iso** (it
cannot assemble the live squashfs-on-ISO root); it is valid for **disk**.
`kickoff` is valid for both.

: With `kickoff` the rootfs is squashfs'd directly to `LiveOS/rootfs.squashfs`
and loop-mounted by the generated init, with no ext4 layer, no `dmsquash-live`
and no dracut toolchain. The init writes a tmpfs-backed overlay so the running
root is writable, finds the medium by its ISO9660 volume label (`ISOIMAGE`)
rather than a partition label, and execs whatever `init=` names, so it does not
assume an init system. No host udev, `depmod` or `switch_root` is needed; the
preflight then requires only `kickoff` (its companion `kickoff-init` is looked
for beside it).

## Live overlay fragments
For **iso** the asset directory is staged in this order: `overlay/`, then
`overlays/<init>/` (the `[Core] init` value of `/etc/kreato-release`), then
every fragment in `fragments/` whose conditions the rootfs meets. A fragment is
what makes an optional piece of an image modular: an image only receives the
files of features it has, for any init.

No Kreato live policy is bundled. A live medium's host name, live user,
published password, per-boot machine ID, sshd rule and display-manager getty are
package content (`kreato-live-essentials` for a Jumpstart medium), so they reach
an image through the package manager and never change an installed system. The
bundled directory only defines the mechanism, for **--dataDir** of your own.

A fragment is a directory with a declarative Kongue `fragment.kg` manifest and
an `overlay/` tree:

```kongue
description: "One line, required"
init: "jumpstart"        # optional: only for this init; absent means any init
requires: [ ... ]        # every path must exist in the input rootfs
requires_any: [ ... ]    # at least one must exist
excludes: [ ... ]        # none may exist
```

Only those five fields are accepted, and a list may not be empty. Conditions are
literal rootfs-relative paths, not patterns, evaluated against the input rootfs
before any overlay is copied, and resolved with the same chroot semantics as the
copy:
`usr/sbin/sshd` matches through a `usr/sbin -> bin` link, and an absolute link
never reaches the host. A fragment may replace a file from `overlay/` or
`overlays/<init>/`; two fragments writing the same path is an error. Fragments
apply in directory-name order.

## disk
Accepts **--rootfs**, **--output**, **--init**, **--kernelVersion**,
**--kernelImage**, **--initramfs**, **--workDir**, **--clearRootPassword**,
**--name** (must end in `.img`), **--overwrite** and **--initramfsGenerator** as
for **iso**, plus:

**--partLabel=LABEL**
: GPT PARTLABEL of the root partition and EROFS volume label. Default: `jsroot`.

**--writableMounts**
: Append tmpfs mounts for `/var`, `/tmp`, `/root` and `/home` to the staged
`/etc/fstab` (the EROFS root is read-only). Default: true; the init must mount
them. Never replaces existing fstab content.

**--bootloader=none|grub**
: Default `none`. `grub` makes the image UEFI-bootable: partition 1 is a FAT32
ESP (type EF00, `JSESP`) with `/boot/vmlinuz-VERSION`, `/boot/initramfs-VERSION.img`,
`/boot/grub/grub.cfg` and a removable-media GRUB at `/EFI/BOOT/BOOTAA64.EFI`
(aarch64) or `BOOTX64.EFI` (x86_64); partition 2 is the EROFS root. The kernel
command line is the usual `root=PARTLABEL=... rootfstype=erofs ro init=...` plus
**--console** and **--kernelArgs**. Needs `mkfs.vfat`, `mcopy`,
`grub-mkstandalone` and the GRUB EFI platform files. The following options
require it.

**--arch=aarch64|x86_64**
: GRUB platform of the image. Default: detected from the ELF header of the init.

**--espSizeMiB=N**
: ESP size in MiB (at least 64). Default: 256. It must hold the kernel, initramfs
and GRUB.

**--console=TOKENS**
: Space separated console devices, each passed as `console=TOKEN`, e.g.
`"tty0 ttyAMA0,115200"`. A `ttyS<N>` token also enables the GRUB serial terminal.
Default: none.

**--kernelArgs=TOKENS**
: Extra kernel command line tokens.

With **--initramfsGenerator=booster**, Booster is run as `chroot ROOTFS booster
build --force --universal --kernel-version VERSION`, so it must be installed in
the rootfs for the same architecture; krep does not provide it. Needs `chroot`.

## Both image tasks
**--dataDir=DIRECTORY**
: Override the command-specific asset directory. For rootfs this directory
contains `arch/` and optionally `overlay/`. For iso it may contain `overlay/`,
`overlays/`, `fragments/`, and `grub.cfg`; the bundled directory ships the GRUB
templates and the trim policy (`trim/live.kg`), because live policy is package
content. Live rootfs configurations live under the rootfs asset directory's
`arch/ARCH/configs/` (for example `gnome-live.kg` and `tty-live.kg`) and are
selected with **rootfs --buildType**. This takes precedence over normal resource
lookup.

# ENVIRONMENT
**KREP_DATA_DIR**
: Unified image resource root containing `rootfs/` and `iso/` children. Unlike
**--dataDir**, this selects the parent data root, not one command's directory.
When using sudo, ensure the variable is passed to the privileged process.

# FILES
`krep/data/rootfs/`, `krep/data/iso/`
: Source image resources.

`out/krep`, `out/share/krep/`
: Build-tree executable and image resources, produced by **make krep**.

`PREFIX/bin/krep`, `PREFIX/share/krep/`
: Installed executable and image resources. **make install_krep** defaults to
`PREFIX=/usr/local`. **DESTDIR** stages a package without changing the runtime
prefix. For example, **make install_krep PREFIX=/usr DESTDIR=/tmp/package**.

`share/krep/rootfs/arch/ARCH/configs/TYPE.kg`
: Declarative Kongue rootfs configuration, described in kreastrap.kg(5).

# EXAMPLES
Check versions without updating packages:

```sh
krep check --package='*' --repo=/path/repo --backend=repology
```

Explicitly update one package:

```sh
krep update --package=example --repo=/path/repo --backend=repology
```

Check formatting without writing:

```sh
krep fmt --path=/path/repo --check
```

Build images with explicit resources:

```sh
sudo krep rootfs --arch=amd64 --dataDir=/opt/assets/rootfs
sudo krep iso --rootfs=/path/rootfs.tar.gz --output=/path/images --dataDir=/opt/assets/iso
```

# ISO HOST REQUIREMENTS
ISO executable preflight always requires **cp**, **truncate**, **mkfs.ext4**,
**mksquashfs**, **grub-mkrescue**, and **xorriso** on PATH. Archive input also
requires **tar** with GNU-compatible extraction, ownership, extended-attribute
(`--xattrs`, `--xattrs-include=*`), and ACL (**--acls**) options. Without
**--initramfs**, preflight also requires **dracut**, **udevadm**, **depmod**,
**modprobe**, **dmsetup**, and **switch_root**. Install these tools before building;
krep does not install them for ISO assembly.

Executable preflight is not a complete dependency check. Supply a compatible
native-architecture toolchain, dracut shell/live modules and dependencies, and a
working host udev provider with daemon and rules when generating an initramfs.
The dracut toolchain and GRUB platform must match the target architecture.
Dracut site configuration is suppressed, but vendor and runtime drop-ins can
still apply; host configuration is not fully isolated.
No host kernel is required: the kernel and modules come from the rootfs.
GRUB needs platform modules for each target firmware mode, such as `i386-pc` for
x86 BIOS and `x86_64-efi` for x86-64 UEFI, plus its platform packaging dependencies
(such as mtools for EFI image creation). Secure Boot is not configured. The target
kernel must support the host-generated ext4 features, required live/storage
drivers, and target hardware firmware. Architecture compatibility is not checked;
arbitrary cross-builds are not configured.

# WARNINGS
Both image tasks require Linux and root privileges. Rootfs builds can install
host packages and use chroots and mounts. ISO assembly uses no mounts or loop
devices; root is needed to preserve ownership and device nodes. Use trusted inputs
and overlays only. Arbitrary untrusted archive extraction as root is unsupported.

The rootfs must supply its own working init, runtime, and services. Init path
checks do not verify libraries or service configuration; the builder cannot
generate every init system's configuration. `/etc/kreato-release` is optional.
Its `[Core] init` field selects only an optional init-specific overlay. Passwords
are preserved by default. Bundled resources do not configure autologin or remove
firstboot services; custom overlays may intentionally change this policy.
**--clearRootPassword** produces an empty root password; do not treat such an
image as a secure installed system.

ISO builds use private `krep-iso-*` workspaces and adjacent `NAME.iso.lock`
directories. Different output names can build concurrently. A second build for
a locked output fails. Publication is atomic; unfinished output is not published
as the final ISO. Normal completion, errors, SIGINT, and SIGTERM clean up owned
workspaces, partial files, and locks. SIGKILL, power loss, or cleanup failures can
leave stale workspaces, output `.krep-iso-*.partial` files, and locks. Locks are
not automatically reclaimed. Verify that no build or child process uses these
paths before removing them manually.

Compilation and unit tests do not prove bootability. Linux integration and VM
boot validation remain required before release; no boot-verified claim is made.
Inspect the initramfs and test each intended BIOS/UEFI mode, live-root handoff,
console login, and shutdown. See `krep/ISO.md` for detailed requirements.

# SEE ALSO
kpkg(8), kreastrap.kg(5), chkupd.cfg(5)

# COPYRIGHT
Copyright (C) Kreato Linux contributors.
Licensed under the GNU General Public License version 3 or later.
See <https://www.gnu.org/licenses/>.
