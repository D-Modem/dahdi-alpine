#!/bin/sh
# Update the module dependency lists of each kernel that got DAHDI modules.
# apk gives the changed directories as arguments, for example
# /lib/modules/6.18.70-0-lts/extra/dahdi.
for dir in "$@"; do
	kabi=${dir#*/modules/}
	kabi=${kabi%%/*}
	# Skip a kernel that is not installed (the package was removed).
	[ -d "${dir%%/modules/*}/modules/$kabi/kernel" ] || continue
	depmod -a "$kabi"
done
exit 0
