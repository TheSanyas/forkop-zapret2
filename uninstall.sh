#!/bin/sh
set -eu
umask 077
base=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

mod_root=${FORKOP_ZAPRET2_TEST_ROOT:-}
if [ -n "$mod_root" ]; then
	case "$mod_root" in
		/tmp/forkop-zapret2-fixture.*) [ -d "$mod_root/etc/config" ] ;;
		*) echo 'Invalid test root.' >&2; exit 2 ;;
	esac
fi
state="$mod_root/root/forkop-zapret2-mod"

die() { echo "$*" >&2; exit 1; }
sha() { sha256sum "$1" | cut -d ' ' -f 1; }

fingerprint() {
	if [ -f "$1" ] && [ ! -L "$1" ]; then
		sha "$1"
	elif [ -e "$1" ] || [ -L "$1" ]; then
		echo special
	else
		echo absent
	fi
}

atomic_copy() {
	local src="$1" path="$2" mode="$3" temp
	mkdir -p "$(dirname "$path")"
	temp=$(mktemp "$path.fz.XXXXXX")
	if ! {
		case "$mode" in
			preserve) cp -p "$src" "$temp" ;;
			keep-mode) cp -p "$path" "$temp" && cat "$src" > "$temp" ;;
			*) cp "$src" "$temp" && chmod "$mode" "$temp" ;;
		esac && mv -f "$temp" "$path"
	}; then
		rm -f "$temp"
		return 1
	fi
}

forkop_running() {
	if [ -n "$mod_root" ]; then
		[ -f "$mod_root/forkop-running" ]
	else
		pidof sing-box >/dev/null && nft list table inet ForkopTable >/dev/null 2>&1
	fi
}

reload_forkop() {
	[ -n "$mod_root" ] || /etc/init.d/forkop reload
}

restart_forkop_state() {
	if [ -z "$mod_root" ] && /etc/init.d/forkop-state status >/dev/null 2>&1; then
		/etc/init.d/forkop-state restart
	fi
}

reload_luci() {
	[ -n "$mod_root" ] || /etc/init.d/rpcd reload
}

zapret_version=0.9.20260307-r1
deps_group=forkop-zapret2-mod-deps
release_url=https://example.invalid/archived-package
apk_rel="apk/zapret2-$zapret_version.apk"
defaults_rel=etc/uci-defaults/zapret2-uci-def-cfg.sh

apk_cmd() {
	if [ -n "$mod_root" ]; then
		apk --root "$mod_root" --no-network --repositories-file /dev/null "$@"
	else
		apk "$@"
	fi
}

select_asset() {
	arch=$(sed -n "s/^DISTRIB_ARCH='\([A-Za-z0-9_-][A-Za-z0-9_-]*\)'$/\1/p" "$mod_root/etc/openwrt_release")
	asset_hash=$(awk -v arch="$arch" '$1 == arch {print $2}' "$base/archived-assets.sha256")
	[ "${#asset_hash}" -eq 64 ] || die "No verified legacy package release for OpenWrt architecture: ${arch:-unknown}."
	asset_name="zapret2_v0.9.20260307_$arch.zip"
}

check_fresh_package() {
	command -v apk >/dev/null || die 'Automatic Zapret2 installation requires OpenWrt with apk.'
	select_asset
	if apk_cmd info -e zapret2 >/dev/null 2>&1; then
		die 'Zapret2 is registered but its files are missing. Repair that installation first.'
	fi
	for path in /opt/zapret2 /etc/config/zapret2 /etc/init.d/zapret2 "/$defaults_rel" /etc/hotplug.d/iface/90-zapret2; do
		[ "$(fingerprint "$mod_root$path")" = absent ] || die "Found an existing Zapret2 file: $path."
	done
	if apk_cmd info -e "$deps_group" >/dev/null 2>&1; then
		die "Previous dependency transaction still exists: $deps_group."
	fi
}

install_zapret_package() {
	local archive="$state/download.zip" package="$state/zapret2.apk"
	# This virtual package owns only the dependencies needed by this transaction.
	apk_cmd add --force-non-repository --virtual "$deps_group" unzip coreutils coreutils-sleep coreutils-sort curl gzip \
		kmod-nft-nat kmod-nft-offload kmod-nft-queue libc libcap libmnl0 libnetfilter-queue1 nftables zlib
	if [ -n "${FORKOP_ZAPRET2_RELEASE_ARCHIVE:-}" ]; then
		cp "$FORKOP_ZAPRET2_RELEASE_ARCHIVE" "$archive"
	else
		curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
			--connect-timeout 15 --max-time 180 --output "$archive" "$release_url/$asset_name"
	fi
	[ "$(sha "$archive")" = "$asset_hash" ] || die "Release checksum mismatch for $asset_name."
	unzip -p "$archive" "$apk_rel" > "$package"
	[ -s "$package" ] || die "Package $apk_rel is missing from $asset_name."

	# Dependencies are already installed with their normal scripts. The pinned package's
	# post-install script starts standalone Zapret2, so only this package skips scripts.
	apk_cmd --no-network --repositories-file /dev/null --no-scripts \
		add --allow-untrusted --force-non-repository "$package"
	apk_cmd info -e zapret2 >/dev/null || die 'The pinned APK did not install.'
	[ -f "$mod_root/$defaults_rel" ] || die 'Unexpected Zapret2 package layout.'
	mv "$mod_root/$defaults_rel" "$state/zapret2-uci-defaults"
	rm -f "$archive" "$package"
}

remove_bootstrapped_package() {
	[ -f "$state/bootstrap-owned" ] || return 0
	if apk_cmd info -e zapret2 >/dev/null 2>&1; then
		apk_cmd list --installed zapret2 | awk '{print $1}' | grep -qx "zapret2-$zapret_version" ||
			die 'Zapret2 was replaced after installation; leaving the package untouched.'
		apk_cmd --no-scripts del zapret2
		if apk_cmd info -e zapret2 >/dev/null 2>&1; then
			die 'Another package still requires Zapret2; leaving its dependencies installed.'
		fi
	fi
	if apk_cmd info -e "$deps_group" >/dev/null 2>&1; then
		apk_cmd del "$deps_group"
	fi
	# APK owns the shipped files only. Preserve configs and host lists generated later.
	if [ -e "$mod_root/etc/config/zapret2" ] || [ -L "$mod_root/etc/config/zapret2" ]; then
		mv "$mod_root/etc/config/zapret2" "$state/zapret2-retained.uci"
	fi
	if [ -e "$mod_root/opt/zapret2" ] || [ -L "$mod_root/opt/zapret2" ]; then
		mv "$mod_root/opt/zapret2" "$state/zapret2-retained"
	fi
}
case "${1:-}" in
	'') repair=0 ;;
	--repair-install) repair=1 ;;
	*) die 'Usage: sh uninstall.sh' ;;
esac

legacy_uninstall() {
	die 'Use the rollback script saved with this installation.'
}


if [ -z "$mod_root" ]; then
	[ "$(id -u)" = 0 ] || die 'Run on OpenWrt as root.'
	[ -z "$(uci changes forkop)" ] || die 'Apply or discard pending Forkop changes first.'
fi
if [ ! -s "$state/installed" ]; then
	if [ -f "$state/bootstrap-owned" ]; then
		remove_bootstrapped_package
		mv "$state" "$state.removed.$(date +%Y%m%d-%H%M%S).$$"
		echo 'Incomplete Zapret2 package installation removed.'
		exit 0
	fi
	legacy_uninstall
	exit 0
fi

# Preflight the full restore before changing files or disabling sections.
conflicts=0
while read -r original patched mode path; do
	target="$mod_root/$path"
	current=$(fingerprint "$target")
	if [ "$current" != "$original" ] && [ "$current" != "$patched" ]; then
		echo "Modified since installation: /$path" >&2
		conflicts=$((conflicts + 1))
	fi
	if [ "$original" != absent ]; then
		[ "$(fingerprint "$state/original/$path")" = "$original" ] ||
			die "Backup missing or damaged: /$path"
	fi
done < "$state/installed"
[ "$conflicts" -eq 0 ] || die "No changes made. Keep $state and inspect the files listed above."

if [ -z "$mod_root" ] && grep -q ' etc/init.d/forkop-xray-groups$' "$state/installed" &&
	[ -x /etc/init.d/forkop-xray-groups ]; then
	if /etc/init.d/forkop-xray-groups status >/dev/null 2>&1; then
		/etc/init.d/forkop-xray-groups stop
	fi
	/etc/init.d/forkop-xray-groups disable
fi

was_running=0
if forkop_running; then was_running=1; fi
if [ -z "$mod_root" ] && pidof nfqws2 >/dev/null; then
	/etc/init.d/zapret2 stop
	! pidof nfqws2 >/dev/null || die 'Zapret2 is still running.'
fi

if [ "$repair" -eq 0 ]; then
	cp "$mod_root/etc/config/forkop" "$state/forkop-before-uninstall.uci"
	if [ -z "$mod_root" ]; then
		sections=$(uci -q show forkop | sed -n "s/^\(forkop\.[^.]*\)\.action='zapret2'$/\1/p")
		for section in $sections; do uci set "$section.enabled=0"; done
		if [ -n "$sections" ]; then uci commit forkop; fi
	fi
fi

while read -r original patched mode path; do
	target="$mod_root/$path"
	if [ "$(fingerprint "$target")" = "$patched" ]; then
		if [ "$original" = absent ]; then
			rm -f "$target"
		else
			atomic_copy "$state/original/$path" "$target" preserve
		fi
	fi
done < "$state/installed"
plan="$mod_root/var/run/forkop-zapret2-profiles"
if [ -d "$plan" ]; then
	rm -f "$plan"/manifest "$plan"/*.args
	rmdir "$plan"
fi
rmdir "$mod_root/www/luci-static/resources/view/forkop-zapret2" 2>/dev/null || true
remove_bootstrapped_package
[ "$was_running" -eq 0 ] || reload_forkop
if grep -q ' usr/lib/forkop/service/state_service\.uc$' "$state/installed"; then
	restart_forkop_state
fi
reload_luci
archive="$state.removed.$(date +%Y%m%d-%H%M%S).$$"
mv "$state" "$archive"
echo "Mod removed. Original files and configuration copies: $archive"
