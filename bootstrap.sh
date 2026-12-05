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

stable_zapret_asset() {
	ucode -e '
		let releases = json(require("fs").readfile(ARGV[0]));
		let arch = ARGV[1];
		if (type(releases) != "array")
			die("GitHub did not return a release list.");
		let stable = filter(releases, (release) =>
			release.draft === false && release.prerelease === false &&
			match(release.tag_name ?? "", /^v[0-9]+(\.[0-9]+)+(-r[0-9]+)?$/) &&
			length(filter(release.assets ?? [], (asset) =>
				index(asset.name ?? "", "zapret2_" + release.tag_name + "_") == 0)) > 0);
		sort(stable, (left, right) => left.created_at == right.created_at ? 0 :
			left.created_at > right.created_at ? -1 : 1);
		let release = stable[0];
		if (!release)
			die("No stable Zapret2 release found in legacy package/zapret-openwrt.");
		let tag = release.tag_name;
		let name = "zapret2_" + tag + "_" + arch + ".zip";
		let asset = filter(release.assets, (item) => item.name == name)[0];
		let expected = "https://example.invalid/archived-package" + tag + "/" + name;
		if (asset?.browser_download_url != expected || asset?.state != "uploaded" ||
			!match(asset?.digest ?? "", /^sha256:[0-9a-f]{64}$/))
			die("The latest stable Zapret2 release lacks a verified archive for " + arch + ".");
		print(tag, " ", name, " ", substr(asset.digest, 7), "\n");
	' "$1" "$2"
}

apk_metadata() {
	apk adbdump "$1" | awk '
		/^info:$/ {info=1; next}
		info && /^[^[:space:]]/ {exit}
		info && $1=="name:" {name=$2}
		info && $1=="version:" {version=$2}
		info && $1=="arch:" {arch=$2}
		END {if (name && version && arch) print name, version, arch; else exit 1}
	'
}

update_zapret_component() (
	grep -q ' opt/zapret2/config$' "$state/installed" || die 'Zapret2 is not installed by the mod.'
	current=$(apk_cmd list --installed zapret2 | awk 'NR==1 {sub(/^zapret2-/, "", $1);print $1}')
	[ -n "$current" ] || die 'The Zapret2 package is missing.'
	select_asset
	work=$(mktemp -d "$state/update.XXXXXX")
	keep_work=0
	probe=
	trap 'if [ -n "$probe" ]; then rm -rf -- "$probe"; fi; [ "$keep_work" -eq 1 ] || rm -rf -- "$work"' EXIT
	rollback_candidate="$state/active-zapret2.apk"
	if [ -f "$state/active-zapret2.version" ]; then
		read -r old_version old_hash < "$state/active-zapret2.version"
		[ "$old_version" = "$current" ] && [ "$(fingerprint "$rollback_candidate")" = "$old_hash" ] ||
			die 'The rollback APK does not match the installed version.'
	fi
	curl -qfsS --proto '=https' --connect-timeout 10 --max-time 25 --max-filesize 8388608 \
		'https://api.github.com/repos/legacy package/zapret-openwrt/releases?per_page=50' > "$work/releases.json"
	choice=$(stable_zapret_asset "$work/releases.json" "$arch") || exit 1
	read -r stable_tag stable_name stable_hash <<EOF
$choice
EOF
	if { [ "$current" = "$zapret_version" ] && [ "$stable_hash" = "$asset_hash" ]; } ||
		[ "$stable_hash" = "$(cat "$state/active-zapret2.release.sha" 2>/dev/null || true)" ]; then
		echo "Уже установлен последний стабильный Zapret2 ($current)."
		exit 0
	fi

	curl -qfsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 180 \
		--max-filesize 33554432 --output "$work/package.zip" \
		"https://example.invalid/archived-package"
	[ "$(sha "$work/package.zip")" = "$stable_hash" ] || die 'The stable archive failed SHA-256 verification.'
	apk_path=$(unzip -Z1 "$work/package.zip" | awk '
		/^apk\/zapret2-[0-9][0-9A-Za-z._+-]*\.apk$/ {name=$0; count++}
		END {if (count==1) print name; else exit 1}
	') || die 'Expected exactly one Zapret2 APK in the stable archive.'
	unzip -p "$work/package.zip" "$apk_path" > "$work/update.apk"
	metadata=$(apk_metadata "$work/update.apk")
	read -r apk_name target apk_arch <<EOF
$metadata
EOF
	[ "$apk_name" = zapret2 ] && [ "$apk_arch" = "$arch" ] &&
		[ "$apk_path" = "apk/zapret2-$target.apk" ] || die 'Unexpected Zapret2 APK name or architecture.'
	case "$(apk_cmd version -t "$current" "$target")" in
		=|'>') echo "Установленная версия Zapret2 ($current) актуальна."; exit 0 ;;
		'<') ;;
		*) die 'Could not compare Zapret2 package versions.' ;;
	esac
	if [ ! -f "$state/active-zapret2.version" ]; then
		[ "$current" = "$zapret_version" ] || die 'No verified rollback APK is available for this installed version.'
		rollback_candidate="$work/baseline.apk"
		fetch_zapret_package "$work/baseline.zip" "$rollback_candidate"
	fi
	mkdir "$work/stock"
	apk --no-network --allow-untrusted extract --destination "$work/stock" "$work/update.apk"
	cp "$rollback_candidate" "$work/rollback.apk"
	printf '%s %s\n' "$current" "$(sha "$work/rollback.apk")" > "$work/rollback.version"
	if [ -f "$state/active-zapret2.release.sha" ]; then
		cp -p "$state/active-zapret2.release.sha" "$work/rollback.release.sha"
	fi
	mkdir "$work/previous-stock"
	apk --no-network --allow-untrusted extract --destination "$work/previous-stock" "$work/rollback.apk"
	for path in etc/init.d/zapret2 opt/zapret2/init.d/openwrt/functions opt/zapret2/config; do
		[ "$(fingerprint "$work/stock/$path")" != absent ] &&
			cmp -s "$work/previous-stock/$path" "$work/stock/$path" ||
			die "The stable release changes an unpatched Zapret2 integration file: /$path."
	done
	if [ -f "$mod_root/etc/config/zapret2" ]; then
		cp -p "$mod_root/etc/config/zapret2" "$work/zapret2.uci"
	fi
	while read -r original patched mode path; do
		case "$path" in
			opt/zapret2/config) ;;
			opt/zapret2/*)
				[ "$(fingerprint "$work/stock/$path")" = "$original" ] ||
					die "This Zapret2 version changes an integration file: /$path."
				;;
			*) continue ;;
		esac
		[ "$(fingerprint "$mod_root/$path")" = "$patched" ] || die "Modified file: /$path."
		mkdir -p "$work/current/$(dirname "$path")"
		cp -p "$mod_root/$path" "$work/current/$path"
	done < "$state/installed"
	# nfqws2 drops to daemon before reading Lua. Keep user backups private
	# and expose only files from the verified public package for this check.
	probe=$(mktemp -d /tmp/forkop-zapret2-check.XXXXXX)
	cp -a "$work/stock/opt" "$probe/"
	chmod 711 "$probe"
	ucode -L "$mod_root/usr/lib/forkop" -e '
		let strategy = require("singbox.zapret2");
		let cursor = require("uci").cursor(ARGV[0] + "/etc/config");
		let exec = require("core.exec");
		let sections = [];
		cursor.foreach("forkop", "section", (section) => push(sections, section));
		let groups = [strategy.profiles(sections), strategy.profiles([{".name":"test",action:"zapret2"}])];
		for (let profiles in groups)
			for (let name in keys(profiles)) {
				let args = map(strategy.argv(profiles[name]), (arg) => replace(arg, /\/opt\/zapret2\//g, ARGV[1] + "/opt/zapret2/"));
				if (exec.status([ARGV[1] + "/opt/zapret2/nfq2/nfqws2", "--dry-run", ...args]) != 0)
					die("The stable release rejected a Forkop Zapret2 strategy.");
			}
	' "$mod_root" "$probe"
	replace_package() {
		apk_cmd --no-network --repositories-file /dev/null --no-scripts \
			add --allow-untrusted --force-non-repository "$1" || return 1
		apk_cmd list --installed zapret2 | awk 'NR==1 {print $1}' | grep -Fxq "zapret2-$2" || return 1
		if [ -f "$mod_root/$defaults_rel" ]; then
			mv "$mod_root/$defaults_rel" "$work/replaced-uci-defaults" || return 1
		fi
		while read -r original patched mode path; do
			case "$path" in
				opt/zapret2/*) atomic_copy "$work/current/$path" "$mod_root/$path" preserve || return 1 ;;
			esac
		done < "$state/installed"
		if [ -f "$work/zapret2.uci" ]; then
			atomic_copy "$work/zapret2.uci" "$mod_root/etc/config/zapret2" preserve || return 1
		fi
	}
	apk_cmd --no-network --repositories-file /dev/null --no-scripts --simulate \
		add --allow-untrusted --force-non-repository "$work/update.apk" >/dev/null
	running=0
	zapret_running=0
	if forkop_running; then running=1; fi
	if [ -z "$mod_root" ]; then
		if [ "$(/usr/libexec/forkop-zapret2-control status)" = running ]; then zapret_running=1; fi
		/usr/libexec/forkop-zapret2-control stop
	fi
	zapret_version=$target
	if replace_package "$work/update.apk" "$target" &&
		{ [ "$running" -eq 0 ] || reload_forkop; } &&
		{ [ "$zapret_running" -eq 0 ] || [ "$(/usr/libexec/forkop-zapret2-control status)" = running ]; } &&
		remember_zapret_package "$work/update.apk" &&
		printf '%s\n' "$stable_hash" > "$state/active-zapret2.release.sha"; then
		keep_work=1
		rm -rf -- "$work/stock" "$work/previous-stock"
		rm -f -- "$work/package.zip" "$work/update.apk" "$work/baseline.zip" "$work/baseline.apk"
		echo "Zapret2 обновлён до $target."
	else
		replace_package "$work/rollback.apk" "$current" &&
			atomic_copy "$work/rollback.apk" "$state/active-zapret2.apk" 600 &&
			atomic_copy "$work/rollback.version" "$state/active-zapret2.version" 600 &&
			{ if [ -f "$work/rollback.release.sha" ]; then
				atomic_copy "$work/rollback.release.sha" "$state/active-zapret2.release.sha" 600
			else
				rm -f "$state/active-zapret2.release.sha"
			fi; } &&
			{ [ "$running" -eq 0 ] || reload_forkop; } || {
				keep_work=1
				echo "Rollback needs attention: $work" >&2
			}
		die 'Zapret2 update failed.'
	fi
)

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
