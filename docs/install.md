# Install DAHDI on Alpine

This procedure adds the dahdi-alpine repository to an Alpine system,
installs DAHDI, and starts it when the system starts.

## Before you start

- Use an Alpine release that is not at end of life, or edge. The
  repository has packages for x86_64 and aarch64.
- Use the `linux-lts` or the `linux-virt` kernel. Other kernels, for
  example `linux-rpi`, do not have DAHDI modules.
- Do all the steps as root.

To see your kernel flavor, type:

```sh
uname -r
```

The last part of the result is the flavor, for example `6.18.70-0-lts`.

## 1. Add the repository

1. Get the public key that signs the packages:

    ```sh
    wget -O /etc/apk/keys/d-modem-dahdi-alpine.rsa.pub \
      https://d-modem.github.io/dahdi-alpine/keys/d-modem-dahdi-alpine.rsa.pub
    ```

2. Add the repository for your Alpine release:

    ```sh
    . /etc/os-release
    case "$VERSION_ID" in *_alpha*) branch=edge ;; *) branch=v${VERSION_ID%.*} ;; esac
    echo "https://d-modem.github.io/dahdi-alpine/$branch/dahdi" >> /etc/apk/repositories
    ```

3. Read the new index:

    ```sh
    apk update
    ```

## 2. Install the packages

1. Bring your kernel up to date. The modules in the repository are for
   the newest kernel of your release:

    ```sh
    apk upgrade linux-lts    # or linux-virt
    ```

    If the kernel changes, restart the system before you continue.

2. Install the tools. `apk` also installs the modules for your kernel:

    ```sh
    apk add dahdi-tools dahdi-tools-openrc
    ```

    To install the modules yourself, install `dahdi-linux-lts` or
    `dahdi-linux-virt`.

3. Make sure that the modules are installed:

    ```sh
    modinfo dahdi
    ```

    The result shows the file name and the version of the module.

| Package | What it has |
| --- | --- |
| `dahdi-linux-lts` | The kernel modules for `linux-lts` |
| `dahdi-linux-virt` | The kernel modules for `linux-virt` |
| `dahdi-tools` | `dahdi_cfg`, `dahdi_scan`, `dahdi_test`, `fxotune`, `lsdahdi`, `dahdi_genconf` and the Astribank tools |
| `dahdi-tools-openrc` | The OpenRC service `dahdi` |
| `dahdi-tools-udev` | The udev rules (installed with `eudev`) |
| `libtonezone` | The tone zone library |
| `dahdi-tools-dev` | The `libtonezone` headers |
| `dahdi-linux` | The Astribank firmware and card scripts |
| `dahdi-linux-dev` | The DAHDI headers, to build Asterisk `chan_dahdi` or other programs |

## 3. Configure DAHDI

1. Load the core module and the driver of your card:

    ```sh
    modprobe dahdi
    modprobe wct4xxp    # an example: use the driver of your card
    ```

2. Make the configuration from the cards that DAHDI found:

    ```sh
    dahdi_genconf
    ```

    This writes `/etc/dahdi/system.conf` and
    `/etc/asterisk/dahdi-channels.conf`. Examine the two files and
    change them for your lines.

3. Write the names of the driver modules in `/etc/dahdi/modules`, one
   name on each line. The service loads them in this order.

4. Apply the configuration and examine the spans:

    ```sh
    dahdi_cfg -vv
    lsdahdi
    ```

## 4. Start DAHDI when the system starts

```sh
rc-update add dahdi default
rc-service dahdi start
```

The service loads the modules in `/etc/dahdi/modules`, then applies
`/etc/dahdi/system.conf`. It starts before Asterisk.

## Kernel updates

Each module package needs one exact kernel version. When Alpine
releases a new kernel, the Packages workflow builds new modules on the
same day. Until the new modules are in the repository, `apk upgrade`
keeps the old kernel, so DAHDI continues to work. The repository keeps
the modules for the three newest kernels of each release.

After a kernel upgrade, restart the system to use the new kernel and
the new modules.

## Remove DAHDI

```sh
rc-service dahdi stop
rc-update del dahdi default
apk del dahdi-tools dahdi-tools-openrc dahdi-linux-lts dahdi-linux-virt dahdi-linux
```

Then remove the repository line from `/etc/apk/repositories` and the
key `/etc/apk/keys/d-modem-dahdi-alpine.rsa.pub`.

## Firmware that is not in the packages

Some Digium cards load firmware from `/lib/firmware`: the echo
cancellers (Octasic `dahdi-fw-oct6114-*`), the VPMADT032 and HPEC
modules, and the TC400B transcoder. This firmware has its own licence,
and the packages do not include it. Get it from Sangoma
(downloads.digium.com), then put the files in `/lib/firmware`. The cards operate without it, but with no hardware
echo cancellation.
