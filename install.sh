#!/bin/sh
set -eu
umask 077
base=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$base/mod-lib.sh"
. "$base/bootstrap.sh"
case "${1:-}" in
	'') check_only=0 ;;
	--check) check_only=1 ;;
	*) die 'Usage: sh install.sh [--check]' ;;
esac

[ ! -e "$state" ] && [ ! -L "$state" ] || die "An installation or backup already exists at $state."
if [ -z "$mod_root" ]; then
	[ "$(id -u)" = 0 ] || die 'Run on OpenWrt as root.'
	[ -x /etc/init.d/forkop ] || die 'Install stock Forkop 2.0.0 first.'
	[ -z "$(uci changes forkop)" ] || die 'Apply or discard pending Forkop changes first.'
	[ -z "$(uci changes zapret2)" ] || die 'Apply or discard pending Zapret2 changes first.'
	if pidof nfqws2 >/dev/null || { [ -x /etc/init.d/zapret2 ] && /etc/init.d/zapret2 enabled; }; then
		die 'Stop Zapret2 and turn off its independent autostart before installing this mod.'
	fi
fi
config="$mod_root/opt/zapret2/config"
fresh=0
if [ ! -f "$config" ]; then
	fresh=1
	check_fresh_package
elif [ -z "$mod_root" ]; then
	[ -x /etc/init.d/zapret2 ] && [ -x /opt/zapret2/nfq2/nfqws2 ] ||
		die 'Zapret2 is incomplete; restore its package before installing the mod.'
fi

cd "$base"
sha256sum -c payload.sha256 >/dev/null || die 'Payload verification failed.'
check_stock() {
	local pending="$1" expected mode path current key
	while read -r expected mode path; do
		case "$path:$pending" in opt/zapret2/*:1) continue ;; esac
		current=$(fingerprint "$mod_root/$path")
		[ "$expected" = "$current" ] ||
			die "Incompatible or already modified file: /$path. Expected stock Forkop 2.0.0 / Zapret2 $zapret_version."
	done < files.manifest
	if [ "$pending" -eq 0 ]; then
		[ -f "$config" ] && [ ! -L "$config" ] || die 'Zapret2 config file is missing.'
		for key in FWTYPE POSTNAT FLOWOFFLOAD INIT_APPLY_FW DISABLE_IPV4 DISABLE_IPV6 NFQWS2_ENABLE DISABLE_CUSTOM FILTER_MARK FILTER_TTL_EXPIRED_ICMP; do
			[ "$(grep -c "^$key=" "$config")" -eq 1 ] || die "Unsupported Zapret2 config format ($key)."
		done
	fi
}
check_stock "$fresh"
if [ "$check_only" -eq 1 ]; then
	echo 'Compatible stock files and verified payload.'
	[ "$fresh" -eq 0 ] || echo "Will install verified Zapret2 $zapret_version for $arch."
	exit 0
fi

was_running=0
if forkop_running; then was_running=1; fi
final_state="$state"
state=$(mktemp -d "$final_state.preparing.XXXXXX")
mkdir -m 700 "$state/original"
cp "$mod_root/etc/config/forkop" "$state/forkop-before.uci"
cp "$base/mod-lib.sh" "$state/mod-lib.sh"
cp "$base/uninstall.sh" "$state/uninstall.sh"
mv "$state" "$final_state"
state="$final_state"

rollback_failure() {
	local rc=$?
	trap - EXIT
	if [ "$rc" -ne 0 ]; then
		echo 'Installation failed. Restoring the previous files and packages.' >&2
		sh "$state/uninstall.sh" --repair-install || echo "Recovery data is in $state." >&2
	fi
	exit "$rc"
}
trap rollback_failure EXIT

if [ "$fresh" -eq 1 ]; then
	printf '%s\n' "$asset_name" > "$state/bootstrap-owned"
	install_zapret_package
	check_stock 0
fi

while read -r expected mode path; do
	if [ "$expected" != absent ]; then
		mkdir -p "$state/original/$(dirname "$path")"
		cp -p "$mod_root/$path" "$state/original/$path"
	fi
	printf '%s %s %s %s\n' "$expected" "$(sha "$base/payload/$path")" "$mode" "$path"
done < files.manifest > "$state/installed.tmp"
cp -p "$config" "$state/original/opt/zapret2/config"
sed -e 's/^FWTYPE=.*/FWTYPE=nftables/' -e 's/^POSTNAT=.*/POSTNAT=1/' \
	-e 's/^FLOWOFFLOAD=.*/FLOWOFFLOAD=none/' -e 's/^INIT_APPLY_FW=.*/INIT_APPLY_FW=1/' \
	-e 's/^DISABLE_IPV4=.*/DISABLE_IPV4=0/' -e 's/^DISABLE_IPV6=.*/DISABLE_IPV6=1/' \
	-e 's/^NFQWS2_ENABLE=.*/NFQWS2_ENABLE=1/' -e 's/^DISABLE_CUSTOM=.*/DISABLE_CUSTOM=1/' \
	-e 's/^FILTER_MARK=.*/FILTER_MARK=""/' \
	-e 's/^FILTER_TTL_EXPIRED_ICMP=.*/FILTER_TTL_EXPIRED_ICMP=0/' "$config" > "$state/zapret2-config.new"
sh -n "$state/zapret2-config.new"
printf '%s %s %s %s\n' "$(sha "$config")" "$(sha "$state/zapret2-config.new")" keep-mode opt/zapret2/config >> "$state/installed.tmp"
mv "$state/installed.tmp" "$state/installed"

while read -r previous digest mode path; do
	src="$base/payload/$path"
	[ "$path" != opt/zapret2/config ] || src="$state/zapret2-config.new"
	atomic_copy "$src" "$mod_root/$path" "$mode"
done < "$state/installed"
[ "$was_running" -eq 0 ] || reload_forkop
restart_forkop_state
reload_luci
if [ -z "$mod_root" ]; then
	/etc/init.d/forkop-xray-groups enable
	/etc/init.d/forkop-xray-groups start
fi
trap - EXIT
echo "Installed. To uninstall: sh $state/uninstall.sh"
