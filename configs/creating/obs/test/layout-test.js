"use strict";
// The layout's pure parts: the timer's text and the irc messages strangers write. Run by obs.test.nu.
const assert = require("node:assert/strict");
const collection = require("../config/scenes/Layout.json");
const { FRAMES, timerLeftMs, timerText, ircParse, emoteParts } = require("../config/layout/layout.js");

// what obs draws lies where the page leaves room for it
for (const [kind, frame] of Object.entries(FRAMES)) {
    const scene = collection.sources.find((source) => source.id === "scene" && source.name.toLowerCase() === kind);
    const places = (name) => {
        const item = scene.settings.items.find((entry) => entry.name === name);
        return [item.pos.x, item.pos.y, item.bounds.x, item.bounds.y];
    };
    assert.deepEqual(places("Screen Capture"), frame.screen, `${kind}: the screen`);
    assert.deepEqual(places("Model"), frame.model, `${kind}: the model`);
    const order = scene.settings.items.map((entry) => entry.name);
    assert.ok(order.indexOf("Model") > order.findIndex((name) => name.endsWith(" Page")), `${kind}: the page hides the model`);
}

assert.equal(timerLeftMs(null, 5), null);
assert.equal(timerLeftMs({ endMs: 9000, leftMs: 1 }, 5000), 4000);
assert.equal(timerLeftMs({ endMs: 1000, leftMs: 1 }, 5000), 0);
assert.equal(timerLeftMs({ endMs: null, leftMs: 700 }, 5000), 700, "a paused timer stands still");
assert.deepEqual([0, 1, 299000, 3600000, 3661000].map(timerText), ["00:00", "00:01", "04:59", "1:00:00", "1:01:01"]);

const said = ircParse("@id=a-1;display-name=Kbd;emotes= :kbd!kbd@kbd.tmi.twitch.tv PRIVMSG #chan :<b>hi</b> : there");
assert.deepEqual([said.command, said.nick, said.text], ["PRIVMSG", "kbd", "<b>hi</b> : there"]);
assert.deepEqual([said.tags.id, said.tags["display-name"], said.target], ["a-1", "Kbd", "#chan"]);
assert.equal(ircParse("PING :tmi.twitch.tv").text, "tmi.twitch.tv");
assert.equal(ircParse("@target-msg-id=a-1 :tmi.twitch.tv CLEARMSG #chan :gone").tags["target-msg-id"], "a-1");
assert.deepEqual([ircParse(":tmi.twitch.tv CLEARCHAT #chan").text, ircParse(":tmi.twitch.tv 001 justinfan1 :Welcome").command], ["", "001"]);
assert.equal(ircParse(""), null);

// places count code points, not utf-16 units
assert.deepEqual(emoteParts("\u{1F600} Kappa x", "25:2-6"), [{ text: "\u{1F600} " }, { emote: "25", text: "Kappa" }, { text: " x" }]);
assert.deepEqual(emoteParts("plain", ""), [{ text: "plain" }]);
assert.deepEqual(emoteParts("ab", "25:0-9/..%2Fx:0-1/26:1-0"), [{ text: "ab" }], "a place outside the text, an id that is a path");
