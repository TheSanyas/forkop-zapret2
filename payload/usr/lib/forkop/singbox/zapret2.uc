let common = require("core.common");
let exec = require("core.exec");

const binary = "/opt/zapret2/nfq2/nfqws2";
const common_args = [
    "--user=daemon", "--fwmark=0x40000000",
    "--lua-init=@/opt/zapret2/lua/zapret-lib.lua",
    "--lua-init=@/opt/zapret2/lua/zapret-antidpi.lua",
    "--lua-init=@/opt/zapret2/lua/zapret-auto.lua"
];
const default_strategy =
    "--filter-tcp=80 --filter-l7=http --payload=http_req " +
    "--lua-desync=fake:blob=fake_default_http:tcp_md5 --lua-desync=multisplit:pos=method+2 --new " +
    "--filter-tcp=443 --filter-l7=tls --payload=tls_client_hello " +
    "--lua-desync=fake:blob=fake_default_tls:tcp_md5:tcp_seq=-10000 --lua-desync=multidisorder:pos=1,midsld --new " +
    "--filter-udp=443 --filter-l7=quic --payload=quic_initial --lua-desync=fake:blob=fake_default_quic:repeats=6";

function normalize(value) {
    let text = trim(common.as_string(value));
    if (text == "")
        return default_strategy;
    if (length(text) > 8192)
        die("Zapret2 strategy is too long.");
    text = replace(text, /\\\r?\n/g, " ");
    text = replace(text, /(^|\n)[ \t]*#[^\n]*/g, "\n");
    text = replace(text, /="([^"\s]+)"/g, "=$1");
    text = replace(text, /='([^'\s]+)'/g, "=$1");
    return join(" ", split(trim(text), /\s+/));
}

function allows(token) {
    if (token == "--new")
        return true;
    if (match(token, /^--(filter-(l3|l7|tcp|udp|ipp)|payload|in-range|out-range|hostlist-domains|hostlist-exclude-domains|comment)=[a-zA-Z0-9_.,:+*!~<>=#-]+$/))
        return true;
    if (match(token, /^--blob=[a-zA-Z0-9_]+:(0x[0-9a-fA-F]+|@\/opt\/zapret2\/files\/fake\/[a-zA-Z0-9_-]+\.bin)$/))
        return true;
    return !!match(token, /^--lua-desync=(drop|send|pktmod|http_domcase|http_hostcase|http_methodeol|http_unixeol|synack_split|synack|wsize|wssize|tls_client_hello_clone|syndata|rst|fake|multisplit|multidisorder|multidisorder_legacy|hostfakesplit|fakedsplit|fakeddisorder|tcpseg|oob|udplen|dht_dn)(:[a-zA-Z0-9_.,:+*!~<>=#-]+)?$/);
}

function profiles(sections) {
    let active = filter(sections, (s) =>
        common.bool_option(s, "enabled", true) && common.option(s, "action", "") == "zapret2");
    if (length(active) > 16)
        die("Too many active Zapret2 sections. This installation supports up to 16.");
    sort(active, (a, b) => a[".name"] < b[".name"] ? -1 : a[".name"] > b[".name"] ? 1 : 0);
    let used = {};
    let result = {};
    for (let section in active) {
        let name = section[".name"];
        let hash = 0;
        for (let i = 0; i < length(name); i++)
            hash = (hash * 33 + ord(name, i)) % 255;
        let slot = hash + 1;
        while (used[slot])
            slot = slot % 255 + 1;
        used[slot] = true;
        result[name] = {
            mark: 0x02000000 | slot,
            queue: 300 + slot,
            text: normalize(common.option(section, "zapret2_strategy", ""))
        };
    }
    return result;
}

function argv(profile) {
    let args = split(profile.text, " ");
    for (let i = 0; i < length(args); i++)
        if (!allows(args[i]))
            die("Unsupported Zapret2 strategy parameter #" + (i + 1) + ".");
    return [ ...common_args, "--qnum=" + profile.queue, ...args ];
}

function check(profile) {
    if (exec.status([ binary, "--dry-run", ...argv(profile) ]) != 0)
        die("The installed nfqws2 rejected the Zapret2 strategy. Check the option values and syntax.");
}

return { profiles, argv, check };
