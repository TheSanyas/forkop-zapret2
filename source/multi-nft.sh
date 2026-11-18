forkop_zapret_queue()
{
	local chain="$1" direction="$2" rule="$3" setmark="$4" connection="$5" extra="$6"
	local queue mark outbound
	[ -s /var/run/forkop-zapret2-profiles/manifest ] || return 0
	while read -r queue mark outbound; do
		[ -n "$queue" ] || continue
		if [ "$direction" = out ]; then
			nft_insert_rule "$chain" $rule meta mark and 0x020000ff == "$mark" \
				ct mark set ct mark and 0xfdffff00 or "$mark" counter \
				$setmark $connection $extra queue num "$queue" bypass
		else
			nft_insert_rule "$chain" $rule ct mark and 0x020000ff == "$mark" \
				counter $connection $extra queue num "$queue" bypass
		fi || return 1
	done < /var/run/forkop-zapret2-profiles/manifest
}
