#!/bin/sh
# build.sh - build the DAHDI packages in an Alpine container.
#
# Usage: build.sh [package ...]
#   package: dahdi-linux, dahdi-tools, dahdi-linux-lts or dahdi-linux-virt.
#            With no package, build all of them.
#
# The repository must be at /work. The packages go to
# /work/out/<branch>/dahdi/<arch>/ (an apk repository).
#
# Environment:
#   DAHDI_LINUX_COMMIT, DAHDI_LINUX_VER, DAHDI_LINUX_SNAP,
#   DAHDI_TOOLS_COMMIT, DAHDI_TOOLS_VER
#       The upstream versions. Get them with "scripts/dahdi_ci.py upstream".
#   APK_BUILD_PRIVATE_KEY  The private signing key (PEM text). If it is not set,
#                   the script makes a temporary key.
#   ABUILD_KEY_NAME The key file name, default d-modem-dahdi-alpine.rsa.
set -eu

# A 32-bit x86 container on an x86_64 host reports the host machine type.
# Run again with a 32-bit personality, so that uname and the tools agree
# with the packages.
if [ "$(apk --print-arch)" = x86 ] && [ "$(uname -m)" = x86_64 ]; then
	exec linux32 "$0" "$@"
fi

WORK=/work
FLAVORS="lts virt"
ALL="dahdi-linux dahdi-tools $(for f in $FLAVORS; do printf 'dahdi-linux-%s ' "$f"; done)"
PACKAGES=${*:-$ALL}

# Alpine branch name as the mirror uses it: v3.23 or edge.
release=$(cut -d. -f1,2 /etc/alpine-release)
case "$(cat /etc/alpine-release)" in
	*_alpha*) branch=edge ;;
	*) branch=v$release ;;
esac
arch=$(apk --print-arch)
REPODEST=$WORK/out/$branch
export REPODEST

# log - print a progress line.
log() {
	printf '\n==> %s\n' "$*"
}

# setup_tools - install the build tools and make the signing key.
setup_tools() {
	log "Installing build tools on $branch/$arch"
	# linux-firmware-none satisfies the firmware dependency of the kernel
	# packages, so the build does not download all the firmware.
	apk add --quiet alpine-sdk curl kmod linux-firmware-none

	mkdir -p /root/.abuild
	if [ -n "${APK_BUILD_PRIVATE_KEY:-}" ]; then
		keyname=${ABUILD_KEY_NAME:-d-modem-dahdi-alpine.rsa}
		printf '%s\n' "$APK_BUILD_PRIVATE_KEY" > /root/.abuild/"$keyname"
		chmod 600 /root/.abuild/"$keyname"
		openssl rsa -in /root/.abuild/"$keyname" -pubout \
			-out /root/.abuild/"$keyname".pub 2>/dev/null
		echo "PACKAGER_PRIVKEY=/root/.abuild/$keyname" > /root/.abuild/abuild.conf
	else
		log "No signing key given: making a temporary key"
		abuild-keygen -a -n -q
		keyname=$(basename "$(ls /root/.abuild/*.rsa)")
	fi
	# Trust the key, so that apk can install packages built here.
	# Also give it to test.sh and to the publish step.
	cp /root/.abuild/"$keyname".pub /etc/apk/keys/
	mkdir -p "$WORK"/out/keys
	cp /root/.abuild/"$keyname".pub "$WORK"/out/keys/
	echo "PACKAGER=\"D-Modem Authors <321592+Neo-Desktop@users.noreply.github.com>\"" \
		>> /root/.abuild/abuild.conf
}

# stage - copy the package files to a temporary aports tree.
# A kernel module package is made from the shared kmod template. Every
# package also gets the shared files in packages/common.
#   $1: the package name.
stage() {
	pkg=$1
	dir=/tmp/aports/dahdi/$pkg
	rm -rf "$dir"
	mkdir -p "$dir"
	case "$pkg" in
	dahdi-linux-*)
		cp -R "$WORK"/packages/dahdi-linux-kmod/. "$dir"/
		mv "$dir"/dahdi-linux-kmod.trigger "$dir"/"$pkg".trigger
		;;
	*)
		cp -R "$WORK"/packages/"$pkg"/. "$dir"/
		;;
	esac
	cp "$WORK"/packages/common/* "$dir"/
	echo "$dir"
}

# kernel_env - set the kernel variables for a flavor from the package index.
#   $1: the flavor, for example lts.
kernel_env() {
	DAHDI_KFLAVOR=$1
	# "apk policy" prints the versions in the index, newest first.
	kpkgver=$(apk policy linux-"$1"-dev | sed -n '2s/^ *\([^:]*\):.*/\1/p')
	DAHDI_KVER=${kpkgver%-r*}
	DAHDI_KREL=${kpkgver##*-r}
	export DAHDI_KFLAVOR DAHDI_KVER DAHDI_KREL
	log "linux-$1 is $kpkgver"
}

# build_one - build one package and add it to the local repository.
#   $1: the package name.
build_one() {
	pkg=$1
	case "$pkg" in
	dahdi-linux-*) kernel_env "${pkg#dahdi-linux-}" ;;
	esac
	dir=$(stage "$pkg")
	log "Building $pkg"
	cd "$dir"
	abuild -F checksum
	# -r installs the build dependencies; -F permits root in the container.
	abuild -F -r
}

setup_tools
apk update --quiet
mkdir -p "$REPODEST"
# Let abuild and apk use the packages that this run already built.
echo "$REPODEST/dahdi" >> /etc/apk/repositories

# dahdi-tools needs dahdi-linux-dev. Build dahdi-linux first if needed.
case " $PACKAGES " in
*" dahdi-tools "*)
	case " $PACKAGES " in
	*" dahdi-linux "*) ;;
	*) PACKAGES="dahdi-linux $PACKAGES" ;;
	esac
	;;
esac

for pkg in $ALL; do
	case " $PACKAGES " in
	*" $pkg "*) build_one "$pkg" ;;
	esac
done

log "Packages in $REPODEST/dahdi/$arch"
ls -l "$REPODEST"/dahdi/"$arch"/
