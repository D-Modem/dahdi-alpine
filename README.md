# dahdi-alpine

[![part of D-Modem suite](https://raw.githubusercontent.com/D-Modem/brand/main/badges/d-modem-suite.svg)](https://github.com/D-Modem)
[![Packages](https://github.com/D-Modem/dahdi-alpine/actions/workflows/packages.yml/badge.svg)](https://github.com/D-Modem/dahdi-alpine/actions/workflows/packages.yml)

DAHDI packages for Alpine Linux.

DAHDI is the driver set that connects telephony cards (E1, T1, ISDN PRI
and BRI, analog FXS and FXO) to Asterisk and to D-PBX. Alpine does not
supply DAHDI. This repository builds it for Alpine and publishes it as
an apk repository that you add to your system.

- Kernel modules for the `linux-lts` and `linux-virt` kernels.
- The DAHDI tools: `dahdi_cfg`, `dahdi_scan`, `dahdi_test`, `fxotune`,
  `lsdahdi`, the Astribank tools and `libtonezone`.
- Card firmware and hardware echo cancellation: `dahdi-fw-get` downloads
  the Digium firmware, and builds the VPMADT032 echo canceller module on
  your system.
- All Alpine releases that are not at end of life, and edge.
- x86_64, x86 (32-bit) and aarch64.
- New packages each day that Alpine releases a new kernel or DAHDI
  has a new upstream change.
- Each build is tested: a virtual machine loads the modules and starts
  two test spans.

## Quick start

On Alpine, as root:

```sh
wget -O /etc/apk/keys/d-modem-alpine.pub \
  https://d-modem.github.io/dahdi-alpine/keys/d-modem-alpine.pub
. /etc/os-release
case "$VERSION_ID" in *_alpha*) branch=edge ;; *) branch=v${VERSION_ID%.*} ;; esac
echo "https://d-modem.github.io/dahdi-alpine/$branch/dahdi" >> /etc/apk/repositories
apk update
apk add dahdi-tools
```

`apk` also installs the modules for your kernel. For the full procedure,
refer to [Install](docs/install.md).

## Documentation

The documentation is also a website,
[d-modem.github.io/dahdi-alpine](https://d-modem.github.io/dahdi-alpine/).

- [Install](docs/install.md): add the repository, install the packages,
  and start DAHDI.
- [Technical details](docs/details.md): the packages, the patches, the
  versions, and how CI builds and publishes them.

## The D-Modem suite

| Repository | What it is |
| --- | --- |
| [D-Modem](https://github.com/D-Modem/D-Modem) | The open V.92 softmodem: dmodemd, libdmodem and the Asterisk, FreeSWITCH and ARI modules |
| [app](https://github.com/D-Modem/app) | The D-Modem app for Android and iOS: a dial-up modem on a SIP call |
| [gui](https://github.com/D-Modem/gui) | The D-Modem desktop app for Windows, macOS, Linux and Haiku, with the modem built in |
| [hardware](https://github.com/D-Modem/hardware) | pico-serial: RP2040 serial adapters and phone-line USB sticks |
| [login](https://github.com/D-Modem/login) | dmodem-login: the login, menu and LDAP provider for dial-up callers |
| [bbs](https://github.com/D-Modem/bbs) | A bulletin board for telnet, SSH, TN3270, TN5250 and modem callers |
| [pbx](https://github.com/D-Modem/pbx) | D-PBX: a telephone system for modems, fax, dial-up providers and bulletin boards |
| [brand](https://github.com/D-Modem/brand) | Logos, colours, type, the naming guide and the shared website theme |

## Licence

The packaging files are under the GNU General Public License, version 2
([LICENSE](LICENSE)). DAHDI has its own licences: GPL-2.0 for the
modules and the tools, and LGPL-2.1 for `libtonezone`.
