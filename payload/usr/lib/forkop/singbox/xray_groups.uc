let fs = require("fs");
let digest = require("digest");

const DIR = "/tmp/forkop-xray-groups";
const CACHE_VERSION = 2;
const PROTOCOLS = [ "vless", "vmess", "trojan", "shadowsocks", "socks", "http", "hysteria", "hysteria2", "wireguard" ];

function source_variants(url) {
    if (type(url) != "string" || !match(url, /^https:\/\/[^\/ ?#]+\/[^ ?#]+(\?[^ #]*)?$/))
        return null;
    let parts = split(url, "?", 2);
    let path = replace(parts[0], /\/$/, "");
    let query = length(parts) > 1 ? "?" + parts[1] : "";
    if (match(path, /\/(json|v2ray-json)$/))
        return { json: path + query, base: replace(path, /\/(json|v2ray-json)$/, "") + query };
    if (match(path, /\/(singbox|mihomo|clash|stash)$/))
        return null;
    return { json: path + "/json" + query, base: url };
}

function eligible(provider) {
    return provider.type == "remote" && !provider.download_detour &&
        !provider.override && provider.update_interval && source_variants(provider.url) != null;
}

function request_key(provider) {
    return sprintf("%J", [
        provider.url, provider.headers, provider.include, provider.exclude, provider.exclude_types
    ]);
}

function cache_path(tag) {
    return DIR + "/" + replace(replace(replace(b64enc(tag), /\+/g, "-"), /\//g, "_"), /=+$/, "") + ".json";
}

function subscription_cache_path(provider) {
    return cache_path(provider.tag) + "." + digest.sha256(request_key(provider)) + ".subscription";
}

function selected_outbounds(profile) {
    let proxy = filter(profile.outbounds, (outbound) => type(outbound) == "object" &&
        index(PROTOCOLS, lc(outbound.protocol ?? "")) >= 0);
    if (length(proxy) < 2)
        return [];

    // Alternate connections are the members of a balancer used by routing.
    // A second outbound used only as a transport hop is not an alternative.
    let referenced = {};
    for (let rule in profile.routing?.rules ?? [])
        if (rule.balancerTag)
            referenced[rule.balancerTag] = true;
    let balancers = filter(profile.routing?.balancers ?? [], (balancer) => referenced[balancer.tag]);
    if (length(balancers) != 1)
        return [];
    let prefixes = filter(balancers[0].selector ?? [], (prefix) => type(prefix) == "string" && length(prefix) > 0);
    let members = filter(proxy, (outbound) =>
        length(filter(prefixes, (prefix) => index(outbound.tag ?? "", prefix) == 0)) > 0);
    // The usual import calls the first proxy by the profile's name. Only
    // group documents whose first proxy belongs to this same balancer.
    return length(members) > 1 && members[0] == proxy[0] ? members : [];
}

function expand(profiles) {
    if (type(profiles) == "object")
        profiles = [ profiles ];
    if (type(profiles) != "array")
        return { groups: [], documents: [] };
    let documents = [];
    let groups = [];
    let names = {};
    profiles = filter(profiles, (profile) => type(profile) == "object" && type(profile.outbounds) == "array");
    for (let profile in profiles) {
        let name = trim(profile.remarks ?? "");
        if (name == "")
            continue;
        names[name] = (names[name] ?? 0) + 1;
    }

    for (let profile in profiles) {
        let name = trim(profile.remarks ?? "");
        if (name == "" || names[name] != 1)
            continue;
        let members = selected_outbounds(profile);
        if (length(members) < 2)
            continue;
        let prefix = name + " [Xray member ";
        push(groups, { name, prefix });
        for (let i, member in members) {
            // The core imports the first outbound and the detours reachable
            // from it. Leave the other outbounds available as chain hops.
            push(documents, {
                remarks: prefix + (i + 1) + "]",
                outbounds: [ member, ...filter(profile.outbounds, (item) => item != member) ]
            });
        }
    }
    return { groups, documents };
}

function read_cache(provider) {
    let path = cache_path(provider.tag);
    try {
        let data = json(fs.readfile(path) ?? "");
        // The metadata lives in the same file the core watches.
        let meta = data[0]?.forkop_xray_groups;
        if (meta?.version != CACHE_VERSION || meta.request != request_key(provider))
            return null;
        let variants = source_variants(provider.url);
        if (variants == null || (meta.chosen != variants.json && meta.chosen != variants.base))
            return null;
        let body = meta.local_subscription ? subscription_cache_path(provider) : null;
        return { path, groups: meta.groups, marker: meta.marker, first: meta.first,
            chosen: meta.chosen, checked: meta.checked,
            local_path: body && fs.stat(body)?.size > 0 ? body : null };
    } catch (e) {
        return null;
    }
}

return { DIR, CACHE_VERSION, eligible, source_variants, request_key, cache_path, subscription_cache_path, expand, read_cache };
