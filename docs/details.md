# Technical details

This page tells how dahdi-alpine makes, tests and publishes the DAHDI
packages. For the user procedure, refer to [Install](install.md).

## Repository layout

| Path | What it is |
| --- | --- |
| `packages/dahdi-linux/` | APKBUILD for `dahdi-linux` (Astribank firmware) and `dahdi-linux-dev` (headers) |
| `packages/dahdi-linux-kmod/` | APKBUILD template for the kernel module packages, one for each kernel flavor |
| `packages/dahdi-tools/` | APKBUILD, patches and OpenRC script for `dahdi-tools` |
| `keys/` | The public key that signs the packages (refer to "Signing key") |
| `scripts/dahdi_ci.py` | Finds the upstream versions, the Alpine releases and kernels, and the targets to build |
| `scripts/build.sh` | Builds the packages in an Alpine container |
| `scripts/test.sh` | Tests the packages in a clean Alpine container and in a QEMU virtual machine |
| `scripts/publish.sh` | Adds packages to the published repository and signs its index |
| `scripts/site-packages.sh` | Puts the published repository into the site |
| `.github/workflows/packages.yml` | Plans, builds, tests and publishes |
| `.github/workflows/pages.yml` | Builds and deploys the site |

## Packages

| Package | Source | Contents |
| --- | --- | --- |
| `dahdi-linux` | dahdi-linux | Astribank firmware and card scripts in `/usr/share/dahdi`, and `dahdi-fw-get` |
| `dahdi-linux-dev` | dahdi-linux | Headers in `/usr/include/dahdi` |
| `dahdi-linux-vpmadt032-src` | dahdi-linux | Source to build the VPMADT032 loader with akms (refer to "The VPMADT032 loader") |
| `dahdi-linux-lts` | dahdi-linux | Modules for `linux-lts` in `/lib/modules/<kernel>/extra/dahdi` |
| `dahdi-linux-virt` | dahdi-linux | Modules for `linux-virt` |
| `dahdi-tools` | dahdi-tools | Tools, perl modules, sample configuration |
| `dahdi-tools-openrc` | dahdi-tools | `/etc/init.d/dahdi` |
| `dahdi-tools-udev` | dahdi-tools | udev rules. `apk` installs it when `eudev` is installed. |
| `libtonezone` | dahdi-tools | The tone zone library |
| `dahdi-tools-dev` | dahdi-tools | `tonezone.h` |

The packages use the upstream sources from
[asterisk/dahdi-linux](https://github.com/asterisk/dahdi-linux) and
[asterisk/dahdi-tools](https://github.com/asterisk/dahdi-tools).

### Module packages

One template, `packages/dahdi-linux-kmod/APKBUILD`, makes the package of
each flavor. `build.sh` copies the template to `dahdi-linux-<flavor>/`
and gives the flavor and the kernel version in environment variables.
To add a flavor, add it to `FLAVORS` in `scripts/dahdi_ci.py` and in
`scripts/build.sh`.

Each module package:

- depends on one exact kernel package version, for example
  `linux-lts=6.18.70-r0`;
- has the version `<kernel version>_git<DAHDI date>`, for example
  `6.18.70_git20260814`. Thus a new kernel or a new DAHDI commit gives a
  higher version, and `apk upgrade` replaces the modules;
- has `install_if="linux-<flavor>=<version> dahdi-tools"`. Thus `apk`
  installs the modules when you install `dahdi-tools` on a system with
  that kernel;
- has a trigger that runs `depmod` for the kernel;
- checks in `check()` that each module has the vermagic of the kernel.

The modules are stripped of debug data and compressed with gzip, the
same as the modules of the Alpine kernels.

### Digium firmware

The Digium card firmware has its own licence, and the packages do not
include it. `packages/dahdi-linux/dahdi-fw-get` downloads it on the
user's system from downloads.digium.com. `firmware.list` gives the name,
the version and the SHA-256 sum of each archive. The tool stops if a
sum is not correct.

The `check()` of `dahdi-linux` compares the versions in `firmware.list`
with `drivers/dahdi/firmware/Makefile` of the upstream source. If
upstream changes a version, the build fails. Then download the new
archive, put its version and SHA-256 sum in `firmware.list`, and build
again.

HPEC is not used. It is a software echo canceller that needed a paid
licence key. Digium discontinued it, and the build does not download it.

### The VPMADT032 loader

The VPMADT032 loader module (`dahdi_vpmadt032_loader`) links a binary
object from Digium (`dahdi-fwload-vpmadt032`) with a small GPL source
file. The licence of the object is "Digium Commercial", and the archive
gives no permission to redistribute it. Thus this repository does not
build or publish the module. The user's system builds it with akms
(Alpine Kernel Module Support).

| Part | Where |
| --- | --- |
| `dahdi-linux-vpmadt032-src` (noarch) | The GPL loader source, the DAHDI headers, `Kbuild` and `AKMBUILD` in `/usr/share/dahdi/vpmadt032-src`. It depends on `akms`. |
| `dahdi-linux-<flavor>` | `Module.symvers` of the DAHDI modules in `/usr/share/dahdi/symvers/<kernel>`. The loader uses symbols from `dahdi_voicebus`. |
| `dahdi-fw-get vpmadt032` | Downloads the object, checks its SHA-256 sum (`firmware.list`), copies the source and the object to `/usr/src/dahdi-vpmadt032-<version>`, then runs `akms install` for each kernel in `/lib/modules`. |

akms builds the module in a sandbox and installs it in
`/lib/modules/<kernel>/kernel/extra/akms`. Its kernel hook builds the
module again when a new kernel is installed. `dahdi_voicebus` loads the
loader with `request_module()` when a card with a VPMADT032 starts.

Two problems of the binary object have solutions in the build files:

- Kbuild does not copy `.o_shipped` files any more. `vpmadt032.Kbuild`
  copies the object, and writes the `.cmd` file that modpost reads.
- objtool rejects the object ("unannotated intra-function call"), and
  the kernel runs objtool on the linked module. `vpmadt032.AKMBUILD`
  sets `objtool=true` for this module only. The object makes indirect
  calls only to the kernel functions that the loader gives it. These
  functions have `endbr` instructions, thus Indirect Branch Tracking
  does not stop the calls.

The VM test (`scripts/test.sh boot`) builds the loader with akms for
`linux-virt` on x86_64 and x86, and loads it with `modprobe`. akms needs
a privileged container and a `/tmp` that is not overlayfs, thus the
workflow starts the test container with `--privileged --tmpfs /tmp:exec`.
The install test downloads all firmware with `dahdi-fw-get`, which also
checks each SHA-256 sum in `firmware.list` against the Digium server.

### Patches

| Patch | Why |
| --- | --- |
| `dahdi-linux-kmod/no-firmware-download.patch` | The `firmware-loaders` target downloads binary objects from downloads.digium.com during the build. The patch removes this step. Without the objects, the build skips the VPMADT032 and HPEC loader modules. `dahdi-fw-get` builds the VPMADT032 loader on the user's system. |
| `dahdi-tools/musl-cdefs.patch` | `xpp/hexfile.h` uses the glibc macros `__BEGIN_DECLS` and `__END_DECLS`. musl does not define them. |
| `dahdi-tools/musl-no-execinfo.patch` | `xpp/xtalk/debug.c` uses `backtrace()`. musl does not have it. The patch prints a message in place of the backtrace. |

### The objtool shim

The Alpine kernel headers include `objtool`, which the kernel build runs
on each module object. objtool sets an alternate signal stack with the
size `SIGSTKSZ`. On musl, `SIGSTKSZ` is a fixed value. On CPUs with AMX
(for example Intel Sapphire Rapids), the kernel needs a larger signal
stack, `sigaltstack()` fails, and the build stops with
`sigaltstack failed: Out of memory`. The 7.x kernels show this problem.

`packages/common/sigaltstack-shim.c` is a small library that replaces `sigaltstack()`
and makes the stack large enough. The module build runs objtool through
a wrapper that loads this library with `LD_PRELOAD`. objtool does the
same work as before.

## Versions

`scripts/dahdi_ci.py upstream` finds the version of each upstream
source:

- The commit is the head of `master`, or the ref that you give in
  `DAHDI_LINUX_REF` or `DAHDI_TOOLS_REF`.
- The version is the highest release tag in the history of the commit,
  for example `3.4.0`. If the commit is not the tagged commit, the
  version also has the commit date, for example `3.4.0_git20260814`.

The packages download the source archive of the exact commit from
GitHub. GitHub does not guarantee that an archive stays the same byte
for byte, so `build.sh` makes the checksums at build time
(`abuild checksum`). The commit hash identifies the source.

## Targets

A target is one Alpine branch on one architecture. `dahdi_ci.py` reads
<https://alpinelinux.org/releases.json> and selects each branch whose
end-of-life date is not in the past, and edge. When Alpine makes a new
release, the next run builds for it. When a release gets to its end of
life, the runs stop building for it. The published packages of that
release stay on the site. To use a fixed list, set `ALPINE_BRANCHES`,
for example `ALPINE_BRANCHES="v3.23 edge"`.

The architectures are x86_64, x86 (32-bit) and aarch64. Each
architecture builds on a GitHub runner that runs its code natively, so
no CPU emulation is necessary for the build. x86 uses a `linux/386`
container on the x86_64 runner. `build.sh` and `test.sh` start again
under `linux32` in that container, so that `uname -m` reports a 32-bit
machine. The boot test of x86 starts the 32-bit kernel with
`qemu-system-i386`. Alpine 3.24 and later have no QEMU package for x86.
Then `test.sh boot` makes the VM image in `vm/` and writes `vm/pending`,
and the workflow starts the VM with `test.sh vm` in an x86_64 container.

Alpine also has kernels for armv7, armhf, ppc64le, riscv64, loongarch64
and s390x. This repository does not build for them, because they need
CPU emulation in CI and telephony cards are rare on them. To add one,
add it to `ARCHES`, `RUNNERS` and `PLATFORMS` in `scripts/dahdi_ci.py`
and to `arch` in the APKBUILD files.

## CI

The Packages workflow (`.github/workflows/packages.yml`) has four jobs.

### plan

`dahdi_ci.py plan` finds the inputs of each target:

- the versions of `linux-lts` and `linux-virt`, from the `APKINDEX` of
  the branch and architecture on the Alpine mirror;
- the upstream commits of dahdi-linux and dahdi-tools;
- a hash of the files in `packages/` and `scripts/`.

The plan compares these inputs with the published state,
`state.json` on the site. It selects the targets whose inputs changed.

| Event | Targets | Packages | Publish |
| --- | --- | --- | --- |
| Pull request | All | Only the packages whose directories changed. A change to `scripts/` or to the workflow builds all. | No |
| Push to main | All | All | Yes |
| Schedule (each day, 05:23 UTC) | Only those whose inputs changed | All | Yes |
| Run workflow | Changed, or all with the `all` input | All | Yes |

A change to the module template also builds `dahdi-tools`, because the
boot test needs it.

### build

One job for each target. The job runs `scripts/build.sh` in the
`alpine:<release>` container, then `scripts/test.sh` in a new container.

`build.sh` installs `alpine-sdk`, makes the signing key from the
`APK_BUILD_PRIVATE_KEY` secret (or a temporary key for a pull request),
gets the kernel version from the package index of the container, and
runs `abuild` for each package. The packages go to
`out/<branch>/dahdi/<arch>/`.

`test.sh` has two parts:

1. **Install test.** It installs the packages, then checks that the
   trigger ran `depmod`, that each kernel has the symbols that the
   modules use (`depmod -e` with the kernel's `System.map`), that the
   vermagic is correct, and that the tools and the perl modules start.
2. **Boot test.** It makes an initramfs with `busybox`, the
   `linux-virt` kernel, `dahdi-linux-virt` and `dahdi-tools`, and starts
   it in QEMU. In the VM, the test loads `dahdi` and
   `dahdi_dynamic_loc`, configures two local dynamic spans that are
   connected to each other, then runs `dahdi_cfg`, `dahdi_scan`,
   `lsdahdi` and `dahdi_test`. The test passes when the VM prints
   `RESULT: PASS`. The job uses KVM when the runner has it.

The job caches the downloaded Alpine packages and the source archives
for each target. The cache changes each week.

### publish

This job runs after the builds, also if some of them failed. It
publishes the targets that built:

1. It gets the published repository from the `gh-pages` branch. A run
   with the `all` input starts from an empty repository, because it
   builds all targets again.
2. For each branch, `publish.sh` runs in a container of that branch. It
   copies the new packages, removes old ones, makes `APKINDEX.tar.gz`
   and signs it.
3. `dahdi_ci.py merge-state` writes the new `state.json`. A target that
   did not build keeps its old inputs, so the next run tries it again.
4. The job writes the repository to `gh-pages` as one commit with no
   history, so that old packages do not stay in git.
5. It makes a GitHub release `packages-<date>-<run>` with one archive
   for each target, the public key and `state.json`.

`publish.sh` keeps the module packages of the three newest kernels of
each flavor (one build for each kernel), and the two newest versions of
the other packages. Set `KEEP_KERNELS` and `KEEP_OTHER` to change this.

### site

The site job calls the Pages workflow. It uses the shared site workflow
of D-Modem/brand. Before the build, `scripts/site-packages.sh` copies
the `gh-pages` branch into `docs/`. The site then serves the pages and
the apk repository together:

```
https://d-modem.github.io/dahdi-alpine/
├── index.html, install/, details/    the pages
├── keys/d-modem-dahdi-alpine.rsa.pub the public key
├── state.json                        the published state
└── <branch>/dahdi/<arch>/            an apk repository
    ├── APKINDEX.tar.gz
    └── *.apk
```

## Signing key

The packages and the indexes are signed with an RSA key. The private
key is the repository secret `APK_BUILD_PRIVATE_KEY`. The public key
has the name `d-modem-dahdi-alpine.rsa.pub` (the `ABUILD_KEY_NAME`
variable of the workflow). `apk` finds the key by this name in
`/etc/apk/keys`.

The public key is in the repository at `keys/d-modem-dahdi-alpine.rsa.pub`.
The site and the releases publish this file. `publish.sh` stops if the
secret is not the private half of this key.

To make a new key:

```sh
openssl genrsa -out d-modem-dahdi-alpine.rsa 4096
gh secret set APK_BUILD_PRIVATE_KEY -R D-Modem/dahdi-alpine < d-modem-dahdi-alpine.rsa
openssl pkey -in d-modem-dahdi-alpine.rsa -pubout -out keys/d-modem-dahdi-alpine.rsa.pub
```

Commit the new public key. Keep the private key in a safe place. If you change the key, run the
workflow with `all` set, and tell users to get the new public key.

If the secret is not set, the workflow builds and tests, but it does
not publish.

The site must have GitHub Actions as its Pages source (Settings, Pages).

## Build on your computer

You need Docker and Python 3.

```sh
python3 scripts/dahdi_ci.py upstream > upstream.env
docker run --rm -v "$PWD:/work" --env-file upstream.env alpine:3.23 /work/scripts/build.sh
docker run --rm -v "$PWD:/work" alpine:3.23 /work/scripts/test.sh
```

To build some packages only, give their names to `build.sh`, for
example `build.sh dahdi-tools`. Without a signing key, `build.sh`
makes a temporary key and puts the public key in `out/keys/`.
