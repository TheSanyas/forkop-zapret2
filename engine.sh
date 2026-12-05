#!/bin/sh

engine_tag=v1.0.8
engine_hash=b3bda750758816f3d31147cdda3226321e5caf8d8ec7e23ae06c5ea96db4e43b
engine_files='nfq2/nfqws2 lua/zapret-lib.lua lua/zapret-antidpi.lua lua/zapret-auto.lua lua/zapret-obfs.lua lua/zapret-pcap.lua lua/zapret-tests.lua'

engine_arch() {
	case "$(sed -n "s/^DISTRIB_ARCH='\([A-Za-z0-9_-]*\)'$/\1/p" "$mod_root/etc/openwrt_release")" in
		aarch64_*) echo arm64 ;;
		x86_64) echo x86_64 ;;
		i386_*) echo x86 ;;
		arm_*) echo arm ;;
		mipsel_*) echo mipsel ;;
		mips64_*) echo mips64 ;;
		mips_*) echo mips ;;
		powerpc_*) echo ppc ;;
		riscv64_*) echo riscv64 ;;
		*) return 1 ;;
	esac
}

fetch_official_engine() {
	local archive="$1" tag="$2" digest="$3"
	if [ -n "${FORKOP_ZAPRET2_ENGINE_ARCHIVE:-}" ]; then
		cp "$FORKOP_ZAPRET2_ENGINE_ARCHIVE" "$archive"
	else
		curl -qfsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 180 \
			--max-filesize 33554432 --output "$archive" \
			"https://github.com/bol-van/zapret2/releases/download/$tag/zapret2-$tag-openwrt-embedded.tar.gz"
	fi
	[ "$(sha "$archive")" = "$digest" ] || die 'Контрольная сумма SHA-256 архива Zapret2 не совпала.'
}

engine_latest() {
	curl -qfsS --proto '=https' --connect-timeout 10 --max-time 25 --max-filesize 1048576 \
		'https://api.github.com/repos/bol-van/zapret2/releases/latest' | ucode -e '
		let release = json(require("fs").stdin.read("all"));
		let tag = release?.tag_name ?? "";
		if (release?.prerelease !== false || release?.draft !== false ||
			!match(tag, /^v[0-9]+(\.[0-9]+)+$/))
			die("Expected a stable bol-van release.");
		let name = "zapret2-" + tag + "-openwrt-embedded.tar.gz";
		let assets = filter(release.assets ?? [], (a) => a.name == name);
		let asset = assets[0];
		if (length(assets) != 1 || asset.state != "uploaded" ||
			asset.browser_download_url != "https://github.com/bol-van/zapret2/releases/download/" + tag + "/" + name ||
			!match(asset.digest ?? "", /^sha256:[0-9a-f]{64}$/))
			die("No verified OpenWrt Embedded asset in the stable release.");
		print(tag, " ", substr(asset.digest, 7), "\n");
	'
}

engine_apply() (
	mode=$1
	tag=$2
	digest=$3
	baseline=${4:-}
	[ "$(id -u)" -eq 0 ] || die 'Запустите команду от имени root на роутере с OpenWrt.'
	arch=$(engine_arch) || die 'Для архитектуры этого роутера нет подходящей сборки nfqws2.'
	work=$(mktemp -d /tmp/forkop-engine.XXXXXX)
	private="$work/private"
	candidate="$work/opt/zapret2"
	mkdir -p "$private/previous" "$candidate/nfq2" "$candidate/lua"
	changed=0
	running=0
	recover() {
		result=$?
		trap - EXIT
		if [ "$result" -ne 0 ] && [ "$changed" -eq 1 ]; then
			restore_engine || { echo "Файлы для ручного восстановления находятся в $work." >&2; exit "$result"; }
		fi
		rm -rf -- "$work"
		exit "$result"
	}
	trap recover EXIT
	trap 'exit 1' INT TERM
	archive="$private/engine.tar.gz"
	fetch_official_engine "$archive" "$tag" "$digest"
	folder="zapret2-$tag"
	tar -xOzf "$archive" "$folder/binaries/linux-$arch/nfqws2" > "$candidate/nfq2/nfqws2"
	for path in $engine_files; do
		case "$path" in
			lua/*)
				tar -xOzf "$archive" "$folder/$path.gz" > "$private/lua.gz"
				gzip -dc "$private/lua.gz" > "$candidate/$path"
				chmod 644 "$candidate/$path"
				;;
		esac
		[ -s "$candidate/$path" ] || die "В официальном архиве отсутствует файл $path."
	done
	chmod 755 "$candidate/nfq2/nfqws2"
	chmod 711 "$work"
	chmod 755 "$work/opt" "$candidate" "$candidate/nfq2" "$candidate/lua"
	case "$("$candidate/nfq2/nfqws2" --version)" in
		*"version $tag "*) ;;
		*) die "Версия скачанного nfqws2 не совпадает с $tag." ;;
	esac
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
				if (exec.run([ARGV[1] + "/opt/zapret2/nfq2/nfqws2", "--dry-run", ...args]) != 0)
					die("Эта версия Zapret2 не поддерживает одну из настроенных стратегий Forkop.");
			}
	' "$mod_root" "$work"
	cp -p "$state/installed" "$private/installed"
	if [ -f "$state/engine.release" ]; then cp -p "$state/engine.release" "$private/engine.release"; fi
	: > "$private/rows"
	for path in $engine_files; do
		rel="opt/zapret2/$path"
		live="$mod_root/$rel"
		replacement_mode=keep-mode
		if [ "$mode" = provision ]; then
			[ "$(fingerprint "$live")" = absent ] || die "Файл движка уже существует: $rel."
			original=absent
			replacement_mode=644
			if [ "$path" = nfq2/nfqws2 ]; then replacement_mode=755; fi
		else
			[ -f "$live" ] && [ ! -L "$live" ] || die "Отсутствует файл интеграции $rel."
			mkdir -p "$private/previous/$(dirname "$path")"
			cp -p "$live" "$private/previous/$path"
		fi
		if [ "$mode" = update ]; then
			record=$(awk -v path="$rel" '$4==path {print $1, $2}' "$private/installed")
			read -r original previous <<EOF
$record
EOF
			[ "$(fingerprint "$live")" = "$previous" ] && [ "$(fingerprint "$state/original/$rel")" = "$original" ] ||
				die "Файл $rel изменился после установки."
		elif [ "$mode" != provision ]; then
			! awk -v path="$rel" '$4==path {found=1} END{exit !found}' "$private/installed" ||
				die "Файлы движка уже зарегистрированы в этой установке."
			source="$live"
			if [ "$mode" = adopt ]; then
				cmp -s "$live" "$candidate/$path" || die "Бинарник или Lua-файлы отличаются от проверенного официального релиза."
				source="$baseline/files/$rel"
			fi
			[ -f "$source" ] && [ ! -L "$source" ] || die "Исходный файл $rel отсутствует в резервной копии."
			original=$(sha "$source")
			atomic_copy "$source" "$state/original/$rel" preserve
		fi
		printf '%s %s %s %s\n' "$original" "$(sha "$candidate/$path")" "$replacement_mode" "$rel" >> "$private/rows"
	done
	awk 'NR==FNR { rows[$4]=$0; order[++n]=$4; next } $4 in rows {print rows[$4]; delete rows[$4]; next} {print} END {for(i=1;i<=n;i++) if(order[i] in rows) print rows[order[i]]}' \
		"$private/rows" "$private/installed" > "$private/next"
	printf '%s %s\n' "$tag" "$digest" > "$private/release"
	control=/usr/libexec/forkop-zapret2-control
	start_engine() {
		[ "$running" -eq 0 ] || { "$control" sync && [ "$("$control" status)" = running ]; }
	}
	restore_engine() {
		if [ "$running" -eq 1 ]; then "$control" stop || return 1; fi
		for restore in $engine_files; do
			if [ "$mode" = provision ]; then
				rm -f "$mod_root/opt/zapret2/$restore" || return 1
			else
				atomic_copy "$private/previous/$restore" "$mod_root/opt/zapret2/$restore" preserve || return 1
			fi
		done
		atomic_copy "$private/installed" "$state/installed" preserve || return 1
		if [ -f "$private/engine.release" ]; then
			atomic_copy "$private/engine.release" "$state/engine.release" preserve || return 1
		else
			rm -f "$state/engine.release"
		fi
		start_engine
	}
	changed=1
	if [ "$mode" = update ] && [ -z "$mod_root" ] && [ "$("$control" status)" = running ]; then
		running=1
		"$control" stop
	fi
	atomic_copy "$private/next" "$state/installed" 600
	if [ "$mode" != adopt ]; then
		while read -r original patched replacement_mode rel; do
			atomic_copy "$candidate/${rel#opt/zapret2/}" "$mod_root/$rel" "$replacement_mode"
		done < "$private/rows"
	fi
	start_engine
	atomic_copy "$private/release" "$state/engine.release" 600
	changed=0
	echo "Официальный Zapret2 bol-van $tag готов."
)

engine_update() {
	[ -s "$state/engine.release" ] || die 'Официальный движок Zapret2 не установлен.'
	read -r current current_digest < "$state/engine.release"
	for path in $engine_files; do
		expected=$(awk -v path="opt/zapret2/$path" '$4==path {print $2}' "$state/installed")
		[ "$(fingerprint "$mod_root/opt/zapret2/$path")" = "$expected" ] ||
			die "Файл движка $path изменился после установки."
	done
	choice=$(engine_latest) || die 'Не удалось проверить последний стабильный релиз bol-van.'
	read -r latest digest <<EOF
$choice
EOF
	if [ "$latest" = "$current" ]; then
		[ "$digest" = "$current_digest" ] || die 'Издатель изменил контрольную сумму уже установленного релиза.'
		echo "Уже установлен последний стабильный Zapret2 bol-van ($current)."
	else
		[ "$(apk version -t "${current#v}" "${latest#v}")" = '<' ] || die 'Последний стабильный релиз старее установленной версии.'
		engine_apply update "$latest" "$digest"
	fi
}
