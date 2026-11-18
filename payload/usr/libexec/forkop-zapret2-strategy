#!/usr/bin/ucode

unshift(REQUIRE_SEARCH_PATH, "/usr/lib/forkop/*.uc");
let profile = require("singbox.zapret2");
let fs = require("fs");
let cursor = require("uci").cursor();
let sections = [];
cursor.foreach("forkop", "section", (item) => push(sections, item));
let profiles = profile.profiles(sections);
let dir = ARGV[0];
let entries = [];

for (let name in keys(profiles)) {
    let item = profiles[name];
    profile.check(item);
    let file = dir + "/" + item.queue + ".args";
    if (!fs.writefile(file, join("\n", profile.argv(item)) + "\n"))
        die("Could not write the Zapret2 arguments.");
    push(entries, sprintf("%d 0x%08x %d", item.queue, item.mark, 0x08000000 | item.mark));
}
if (!fs.writefile(dir + "/manifest", join("\n", entries) + "\n"))
    die("Could not write the Zapret2 queue manifest.");
