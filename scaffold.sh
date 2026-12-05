#!/bin/sh

check_local_scaffold() {
	command -v apk >/dev/null || die 'Для автоматической установки нужен OpenWrt с пакетным менеджером apk.'
	! apk_cmd info -e zapret2 >/dev/null 2>&1 || die 'Сначала восстановите или удалите отдельно установленный пакет Zapret2.'
	! apk_cmd info -e "$deps_group" >/dev/null 2>&1 || die 'В системе осталась группа зависимостей от прошлой установки Zapret2.'
	for path in /opt/zapret2 /etc/init.d/zapret2 /etc/config/zapret2; do
		[ "$(fingerprint "$mod_root$path")" = absent ] || die "От прежней установки Zapret2 остались файлы в $path."
	done
}

prepare_local_scaffold() {
	work="$state/scaffold.preparing"
	tree="$work/tree"
	root="$tree/opt/zapret2"
	mkdir -p "$root/init.d/openwrt" "$tree/etc/init.d"
	fetch_official_engine "$work/upstream.tar.gz" "$engine_tag" "$engine_hash"
	folder="zapret2-$engine_tag"
	tar -xzf "$work/upstream.tar.gz" -C "$work" "$folder/common" "$folder/ipset" "$folder/files" \
		"$folder/config.default" "$folder/init.d/openwrt/functions"
	for dir in common ipset files; do cp -R "$work/$folder/$dir" "$root/"; done
	rm -f "$root/common/nft.sh"
	cp "$work/$folder/init.d/openwrt/functions" "$root/init.d/openwrt/functions"
	cp "$base/scaffold/zapret2.init" "$tree/etc/init.d/zapret2"
	arch=$(engine_arch)
	for command in ip2net mdig; do
		mkdir "$root/$command"
		tar -xOzf "$work/upstream.tar.gz" "$folder/binaries/linux-$arch/$command" > "$root/$command/$command"
		[ -s "$root/$command/$command" ] || die "В официальном архиве отсутствует файл $command для этой архитектуры."
		chmod 755 "$root/$command/$command"
	done
	chmod 755 "$tree/etc/init.d/zapret2"
	printf '%s\n' "$deps_group" > "$state/scaffold-owned"
	apk_cmd add --force-non-repository --virtual "$deps_group" \
		coreutils coreutils-sleep coreutils-sort curl gzip kmod-nft-nat kmod-nft-offload \
		kmod-nft-queue libc libcap libmnl0 libnetfilter-queue1 nftables zlib
}

scaffold_rows() {
	(
		cd "$state/scaffold.preparing/tree"
		find etc opt -type f | sort | while read -r path; do
			mode=644
			if [ -x "$path" ]; then mode=755; fi
			printf 'absent %s %s %s\n' "$(sha "$path")" "$mode" "$path"
		done
	)
}
