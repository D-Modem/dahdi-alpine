#!/bin/sh
# publish.sh - add new packages to the published apk repository of one
# Alpine branch, remove old ones, and sign a new index.
#
# Usage: publish.sh
#
# Run it in a container of the same Alpine branch, so that the index has
# the format that this branch's apk reads. The repository must be at
# /work. The script reads:
#   /work/out/<branch>/dahdi/<arch>/*.apk   the new packages (from build.sh)
#   /work/site/<branch>/dahdi/<arch>/       the published repository
# and writes the result to the published repository.
#
# Environment:
#   APK_BUILD_PRIVATE_KEY  The private signing key (PEM text). Required.
#   ABUILD_KEY_NAME        The key file name (default d-modem-dahdi-alpine.rsa).
#   KEEP_KERNELS           For how many kernel versions to keep each module
#                          package (default 3). Users who have not yet
#                          upgraded the kernel can still install modules.
#   KEEP_OTHER             How many versions of other packages to keep
#                          (default 2).
set -eu

WORK=/work
KEEP_KERNELS=${KEEP_KERNELS:-3}
KEEP_OTHER=${KEEP_OTHER:-2}
keyname=${ABUILD_KEY_NAME:-d-modem-dahdi-alpine.rsa}

release=$(cut -d. -f1,2 /etc/alpine-release)
case "$(cat /etc/alpine-release)" in
	*_alpha*) branch=edge ;;
	*) branch=v$release ;;
esac

# log - print a progress line.
log() {
	printf '\n==> %s\n' "$*"
}

# pkginfo - print one field of an .apk file's .PKGINFO.
#   $1: the .apk file.  $2: the field, for example pkgname.
pkginfo() {
	tar -xzOf "$1" .PKGINFO 2>/dev/null | sed -n "s/^$2 = //p" | head -n1
}

# newest_first - read "version file" lines, write them newest first.
newest_first() {
	sort -rV
}

# prune_kmod - keep the module packages of the newest kernels only.
# For each kernel, keep only the newest build (the newest DAHDI).
#   $1: the directory.  $2: the package name.
prune_kmod() {
	local dir=$1 name=$2
	for f in "$dir"/"$name"-[0-9]*.apk; do
		printf '%s %s\n' "$(pkginfo "$f" pkgver)" "$f"
	done | newest_first | awk -v keep="$KEEP_KERNELS" '
		# The kernel version is the part before "_git".
		{ k = $1; sub(/_git.*/, "", k) }
		seen[k]++ { print $2; next }
		{ kernels++ }
		kernels > keep { print $2 }
	' | while read -r file; do
		log "Removing old $(basename "$file")"
		rm -f "$file"
	done
}

# prune_other - keep the newest $KEEP_OTHER versions of a package.
#   $1: the directory.  $2: the package name.
prune_other() {
	local dir=$1 name=$2
	for f in "$dir"/"$name"-[0-9]*.apk; do
		printf '%s %s\n' "$(pkginfo "$f" pkgver)" "$f"
	done | newest_first | tail -n +$((KEEP_OTHER + 1)) | while read -r _ver file; do
		log "Removing old $(basename "$file")"
		rm -f "$file"
	done
}

# prune - remove old packages from a directory.
#   $1: the directory.
prune() {
	local dir=$1 name
	for name in $(for f in "$dir"/*.apk; do pkginfo "$f" pkgname; done | sort -u); do
		case "$name" in
		dahdi-linux-lts | dahdi-linux-virt) prune_kmod "$dir" "$name" ;;
		*) prune_other "$dir" "$name" ;;
		esac
	done
}

[ -n "${APK_BUILD_PRIVATE_KEY:-}" ] || { echo "APK_BUILD_PRIVATE_KEY is not set" >&2; exit 1; }
apk add --quiet abuild openssl
mkdir -p /root/.abuild
printf '%s\n' "$APK_BUILD_PRIVATE_KEY" > /root/.abuild/"$keyname"
chmod 600 /root/.abuild/"$keyname"
# "apk index" checks the package signatures. Trust the signing key, and
# the keys that build.sh used (the same key in CI).
openssl rsa -in /root/.abuild/"$keyname" -pubout -out /etc/apk/keys/"$keyname".pub 2>/dev/null
# The secret must be the private half of the public key in the
# repository (keys/), which users install.
if [ -f "$WORK"/keys/"$keyname".pub ] \
	&& ! cmp -s /etc/apk/keys/"$keyname".pub "$WORK"/keys/"$keyname".pub; then
	echo "APK_BUILD_PRIVATE_KEY does not match keys/$keyname.pub" >&2
	exit 1
fi
cp "$WORK"/out/keys/*.rsa.pub /etc/apk/keys/

for new in "$WORK"/out/"$branch"/dahdi/*/; do
	[ -d "$new" ] || continue
	arch=$(basename "$new")
	dest=$WORK/site/$branch/dahdi/$arch
	log "Publishing $branch/$arch"
	mkdir -p "$dest"
	cp "$new"/*.apk "$dest"/
	prune "$dest"
	rm -f "$dest"/APKINDEX.tar.gz
	apk index --quiet --no-warnings --rewrite-arch "$arch" \
		--description "dahdi-alpine $branch $(date -u +%Y-%m-%d)" \
		-o "$dest"/APKINDEX.tar.gz "$dest"/*.apk
	abuild-sign -k /root/.abuild/"$keyname" "$dest"/APKINDEX.tar.gz
	ls -l "$dest"
done
