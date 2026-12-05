#!/bin/sh

zapret_version=0.9.20260307-r1
zapret_tag=v0.9.20260307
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
	asset_name="zapret2_${zapret_tag}_$arch.zip"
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

fetch_zapret_package() {
	local archive="$1" package="$2"
	if [ -n "${FORKOP_ZAPRET2_RELEASE_ARCHIVE:-}" ]; then
		cp "$FORKOP_ZAPRET2_RELEASE_ARCHIVE" "$archive"
	else
		curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
			--connect-timeout 15 --max-time 180 --output "$archive" "$release_url/$asset_name"
	fi
	[ "$(sha "$archive")" = "$asset_hash" ] || die "Release checksum mismatch for $asset_name."
	unzip -p "$archive" "$apk_rel" > "$package"
	[ -s "$package" ] || die "Package $apk_rel is missing from $asset_name."
}

remember_zapret_package() {
	atomic_copy "$1" "$state/active-zapret2.apk" 600 || return 1
	printf '%s %s\n' "$zapret_version" "$(sha "$1")" > "$state/active-zapret2.version"
}

install_zapret_package() {
	local archive="$state/download.zip" package="$state/zapret2.apk"
	# This virtual package owns only the dependencies needed by this transaction.
	apk_cmd add --force-non-repository --virtual "$deps_group" unzip coreutils coreutils-sleep coreutils-sort curl gzip \
		kmod-nft-nat kmod-nft-offload kmod-nft-queue libc libcap libmnl0 libnetfilter-queue1 nftables zlib
	fetch_zapret_package "$archive" "$package"

	# Dependencies are already installed with their normal scripts. The pinned package's
	# post-install script starts standalone Zapret2, so only this package skips scripts.
	apk_cmd --no-network --repositories-file /dev/null --no-scripts \
		add --allow-untrusted --force-non-repository "$package"
	apk_cmd info -e zapret2 >/dev/null || die 'The pinned APK did not install.'
	[ -f "$mod_root/$defaults_rel" ] || die 'Unexpected Zapret2 package layout.'
	mv "$mod_root/$defaults_rel" "$state/zapret2-uci-defaults"
	remember_zapret_package "$package"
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
