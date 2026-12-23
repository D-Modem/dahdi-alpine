#!/bin/sh
# test.sh - test the built DAHDI packages in a clean Alpine container.
#
# Usage: test.sh [install|boot|all|vm]
#   install  Install every package, then check the modules and the tools.
#   boot     Make a VM image with the linux-virt kernel. Start it in QEMU,
#            load the modules and configure two looped test spans.
#   all      Do install and boot (the default).
#   vm       Start the VM image that boot made, only. Use this in an
#            x86_64 container when Alpine has no QEMU for the package
#            architecture (x86 from Alpine 3.24): then boot writes the
#            file /work/vm/pending and does not start the VM.
#
# The repository must be at /work and build.sh must have run first.
set -eu

# A 32-bit x86 container on an x86_64 host reports the host machine type.
# Run again with a 32-bit personality, so that uname and the tools agree
# with the packages.
if [ "$(apk --print-arch)" = x86 ] && [ "$(uname -m)" = x86_64 ]; then
	exec linux32 "$0" "$@"
fi

WORK=/work
MODE=${1:-all}

release=$(cut -d. -f1,2 /etc/alpine-release)
case "$(cat /etc/alpine-release)" in
	*_alpha*) branch=edge ;;
	*) branch=v$release ;;
esac
arch=$(apk --print-arch)
REPO=$WORK/out/$branch/dahdi
# The VM image: vmlinuz, initramfs.gz and arch (the package architecture).
VMDIR=$WORK/vm

# log - print a progress line.
log() {
	printf '\n==> %s\n' "$*"
}

# fail - print an error and stop.
fail() {
	printf '\nFAIL: %s\n' "$*" >&2
	exit 1
}

# built - succeed if the local repository has a package.
#   $1: the package name.
built() {
	ls "$REPO"/"$arch"/"$1"-[0-9]*.apk >/dev/null 2>&1
}

# setup_repo - trust the build key and add the local repository.
setup_repo() {
	cp "$WORK"/out/keys/*.rsa.pub /etc/apk/keys/
	echo "$REPO" >> /etc/apk/repositories
	apk update --quiet
}

# vpmadt032_kabi - print the linux-virt module directory name, if this
# run must test the VPMADT032 loader. Digium supplies it for x86 only.
vpmadt032_kabi() {
	case "$arch" in x86_64 | x86) ;; *) return 0 ;; esac
	built dahdi-linux-vpmadt032-src && built dahdi-linux-virt || return 0
	apk info -L dahdi-linux-virt 2>/dev/null | sed -n 's|^usr/share/dahdi/symvers/||p'
}

# test_install - install the built packages and check them.
# A pull request can build only some packages. Test only those.
test_install() {
	local dir kabi base map pkg want=""

	for pkg in dahdi-linux-dev dahdi-linux-lts dahdi-linux-virt; do
		built "$pkg" && want="$want $pkg"
	done
	built dahdi-tools && want="$want dahdi-tools dahdi-tools-openrc dahdi-tools-dev"
	log "Installing on $branch/$arch:$want"
	# shellcheck disable=SC2086 # $want is a list of names.
	apk add --quiet linux-firmware-none kmod $want

	for dir in /lib/modules/*/extra/dahdi /usr/lib/modules/*/extra/dahdi; do
		[ -d "$dir" ] || continue
		base=${dir%/extra/dahdi}
		kabi=${base##*/}
		log "Checking the modules for $kabi"
		# The package trigger must have run depmod.
		grep -q 'extra/dahdi/dahdi.ko' "$base"/modules.dep \
			|| fail "dahdi.ko is not in modules.dep of $kabi"
		# Every symbol that the modules use must exist in the kernel.
		map=/boot/System.map-$kabi
		if depmod -n -e -F "$map" "$kabi" 2>&1 >/dev/null | grep -i 'unknown symbol'; then
			fail "unresolved symbols for $kabi"
		fi
		modinfo -k "$kabi" dahdi | grep -q "^vermagic:.*$kabi" \
			|| fail "dahdi vermagic does not match $kabi"
	done

	if built dahdi-linux-dev; then
		test -f /usr/include/dahdi/user.h || fail "dahdi/user.h is missing"
	fi
	if built dahdi-linux; then
		# Get each firmware from Digium: this also checks the SHA-256 sums
		# in firmware.list. GNU wget, because busybox wget cannot use some
		# proxies.
		log "Checking dahdi-fw-get"
		apk add --quiet dahdi-linux wget
		dahdi-fw-get -d /tmp/fw || fail "dahdi-fw-get failed"
		ls /tmp/fw/dahdi-fw-*.bin
	fi
	if built dahdi-tools; then
		log "Checking the tools"
		dahdi_cfg -h 2>&1 | grep -q Usage || fail "dahdi_cfg does not start"
		perl -MDahdi -e 1 || fail "the Dahdi perl module does not load"
		test -f /usr/include/dahdi/tonezone.h || fail "dahdi/tonezone.h is missing"
		test -x /etc/init.d/dahdi || fail "the OpenRC script is missing"
	fi
	log "Install test passed"
}

# make_initramfs - make a root file system for the VM as a cpio archive.
#   $1: the output file.
make_initramfs() {
	local root=/tmp/vmroot kabi
	rm -rf "$root"
	mkdir -p "$root"/etc/apk
	cp -a /etc/apk/keys "$root"/etc/apk/
	cp /etc/apk/repositories "$root"/etc/apk/
	# Skip the package scripts: mkinitfs cannot run in a foreign root.
	# Then do the one step that the VM needs, depmod.
	apk add --quiet --root "$root" --initdb --no-scripts linux-firmware-none busybox kmod perl \
		dahdi-tools dahdi-linux-virt linux-virt
	chroot "$root" /bin/busybox --install -s
	# The VPMADT032 loader that akms built (see test_boot).
	kabi=$(vpmadt032_kabi)
	if [ -n "$kabi" ]; then
		mkdir -p "$root"/lib/modules/"$kabi"/kernel/extra
		cp -R /lib/modules/"$kabi"/kernel/extra/akms "$root"/lib/modules/"$kabi"/kernel/extra/
	fi
	for kabi in "$root"/lib/modules/*; do
		depmod -a -b "$root" "${kabi##*/}"
	done

	# Two local dynamic spans, connected to each other: no hardware needed.
	cat > "$root"/etc/dahdi/system.conf <<-EOF
		dynamic=loc,1:0,24,0
		dynamic=loc,1:1,24,0
		bchan=1-23,25-47
		dchan=24,48
		loadzone=us
		defaultzone=us
	EOF

	cat > "$root"/init <<-'EOF'
		#!/bin/sh
		# The VM test. The host looks for the RESULT line.
		export PATH=/usr/sbin:/usr/bin:/sbin:/bin
		mount -t proc proc /proc
		mount -t sysfs sys /sys
		mount -t devtmpfs dev /dev
		# dahdi_cfg uses a POSIX semaphore, which needs /dev/shm.
		mkdir -p /dev/shm
		mount -t tmpfs shm /dev/shm
		result=PASS
		step() {
			echo "--- $*"
			"$@" || { echo "--- FAILED: $*"; result=FAIL; }
		}
		step modprobe dahdi
		step modprobe dahdi_dynamic_loc
		if modinfo dahdi_vpmadt032_loader >/dev/null 2>&1; then
			step modprobe dahdi_vpmadt032_loader
		fi
		step test -c /dev/dahdi/ctl
		step dahdi_cfg -vv
		step dahdi_scan
		step lsdahdi
		step dahdi_test -c 3 -v
		cat /proc/dahdi/* 2>/dev/null
		echo "RESULT: $result"
		poweroff -f
	EOF
	chmod +x "$root"/init

	cp "$root"/boot/vmlinuz-virt "$VMDIR"/vmlinuz
	# The VM does not need the kernel image or the apk cache.
	rm -rf "${root:?}"/boot "${root:?}"/var/cache/apk/*
	(cd "$root" && find . | cpio -o -H newc --quiet | gzip -1) > "$1"
}

# test_boot - make the VM image, then start it if this container can.
test_boot() {
	# The VM needs the modules and the tools. A run that builds the
	# modules also builds the tools (see PACKAGE_DIRS in dahdi_ci.py).
	if ! built dahdi-linux-virt; then
		log "Boot test skipped: dahdi-linux-virt was not built"
		return 0
	fi
	log "Making the VM image"
	apk add --quiet cpio gzip
	if built dahdi-linux-vpmadt032-src; then
		case "$arch" in
		x86_64 | x86)
			# Build the VPMADT032 loader with akms, as a user does. akms
			# needs a privileged container and an exec /tmp that is not
			# overlayfs.
			log "Building the VPMADT032 loader with akms"
			apk add --quiet linux-virt dahdi-linux-virt dahdi-linux-vpmadt032-src wget
			dahdi-fw-get vpmadt032 || fail "dahdi-fw-get vpmadt032 failed"
			;;
		esac
	fi
	rm -rf "$VMDIR"
	mkdir -p "$VMDIR"
	echo "$arch" > "$VMDIR"/arch
	make_initramfs "$VMDIR"/initramfs.gz

	if apk add --quiet "$(qemu_package "$arch")" 2>/dev/null; then
		run_vm
	else
		: > "$VMDIR"/pending
		log "No QEMU for $arch on $branch: run 'test.sh vm' in an x86_64 container"
	fi
}

# qemu_package - print the QEMU package that runs a VM of an architecture.
#   $1: the package architecture.
qemu_package() {
	case "$1" in
	x86_64) echo qemu-system-x86_64 ;;
	x86) echo qemu-system-i386 ;;
	aarch64) echo qemu-system-aarch64 ;;
	*) fail "no VM test for $1" ;;
	esac
}

# run_vm - start the VM image in $VMDIR and check the result of the test.
run_vm() {
	local vmarch qemu console accel log=/tmp/vm.log

	vmarch=$(cat "$VMDIR"/arch)
	apk add --quiet "$(qemu_package "$vmarch")"
	case "$vmarch" in
	x86_64) qemu="qemu-system-x86_64 -M q35" console=ttyS0 ;;
	x86) qemu="qemu-system-i386 -M q35" console=ttyS0 ;;
	aarch64) qemu="qemu-system-aarch64 -M virt" console=ttyAMA0 ;;
	esac
	# Use KVM when the host gives it, else emulate the CPU (slower).
	if [ -w /dev/kvm ]; then
		accel="-accel kvm -cpu host"
	else
		accel="-accel tcg -cpu max"
	fi

	log "Starting the $vmarch VM ($accel)"
	# shellcheck disable=SC2086 # $qemu and $accel hold several words.
	timeout 900 $qemu $accel -m 1024 -smp 2 -nographic -no-reboot \
		-kernel "$VMDIR"/vmlinuz -initrd "$VMDIR"/initramfs.gz \
		-append "console=$console rdinit=/init panic=-1 quiet" \
		| tee "$log" || true

	rm -f "$VMDIR"/pending
	grep -q '^RESULT: PASS' "$log" || fail "the VM test did not pass"
	log "Boot test passed"
}

case "$MODE" in
install) setup_repo; test_install ;;
boot) setup_repo; test_boot ;;
all) setup_repo; test_install; test_boot ;;
vm) run_vm ;;
*) fail "unknown mode $MODE" ;;
esac
