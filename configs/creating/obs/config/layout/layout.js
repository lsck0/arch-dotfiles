"use strict";
// The stream layout's pages. The bar's obs-status.nu sends the state (timer, subject, channel), obs-layout-recolor.nu the palette
// as "dot-layout" events through obs-websocket; the state is kept in localStorage, as a page may load after it was sent.

const STAGE_WIDTH = 1920;
const STAGE_HEIGHT = 1080;
const STATE_KEY = "dot-layout";
const FRAME_MS = 1000 / 30;
const TAILS = ["/::..", "/.::.", "/..::", "/:..:"];
const TAIL_MS = 400;
// a tear of the word every few seconds
const TEAR_PERIOD_MS = 5200;
const TEAR_MS = 110;
const CHAT_URL = "wss://irc-ws.chat.twitch.tv:443";
// twitch lets any justinfan<number> read a chat without an account
const CHAT_NICK = "justinfan48213";
const CHAT_LINES_MAX = 40;
const CHAT_RETRY_MS_MIN = 2000;
const CHAT_RETRY_MS_MAX = 60000;
const CHANNEL = /^[a-z0-9_]{1,25}$/;
const EMOTE_ID = /^[A-Za-z0-9_]+$/;

function timerLeftMs(timer, nowMs) {
    if (!timer) return null;
    console.assert(Number.isFinite(nowMs), "timerLeftMs: no time", nowMs);
    console.assert(timer.endMs !== null || timer.leftMs >= 0, "timerLeftMs: paused with no time left", timer);
    return Math.max(0, timer.endMs === null ? timer.leftMs : timer.endMs - nowMs);
}

function timerText(leftMs) {
    console.assert(leftMs >= 0, "timerText: a negative time", leftMs);
    const seconds = Math.ceil(leftMs / 1000);
    console.assert(Number.isSafeInteger(seconds), "timerText: no whole seconds", leftMs);
    const pad = (n) => String(n).padStart(2, "0");
    const hours = Math.floor(seconds / 3600);
    const rest = `${pad(Math.floor(seconds / 60) % 60)}:${pad(seconds % 60)}`;
    return hours > 0 ? `${hours}:${rest}` : rest;
}

// One irc line with twitch's tags: {tags, nick, command, target, text}, null for a line of another shape.
function ircParse(line) {
    console.assert(!/[\r\n]/.test(line), "ircParse: more than one line");
    const match = /^(?:@(\S+) )?(?::(\S+) )?([A-Z]+|\d{3})(?: ([^: ]\S*))?(?: [^:]\S*)*(?: :(.*))?$/.exec(line);
    if (!match) return null;
    const tags = {};
    for (const tag of (match[1] || "").split(";")) {
        const at = tag.indexOf("=");
        if (at > 0) tags[tag.slice(0, at)] = tag.slice(at + 1);
    }
    console.assert(match[3], "ircParse: a match without a command", line);
    const nick = (match[2] || "").split("!")[0];
    return { tags, nick, command: match[3], target: match[4] || "", text: match[5] || "" };
}

// A message as text and emote parts; the emotes tag counts code points ("25:0-4,12-16/1902:6-10").
function emoteParts(text, tag) {
    console.assert(typeof text === "string", "emoteParts: no text", text);
    const points = Array.from(text);
    const spans = [];
    for (const emote of (tag || "").split("/")) {
        const [id, places] = emote.split(":");
        if (!places || !EMOTE_ID.test(id)) continue;
        for (const place of places.split(",")) {
            const [from, to] = place.split("-").map(Number);
            if (from <= to && to < points.length) spans.push({ id, from, to });
        }
    }
    spans.sort((a, b) => a.from - b.from);

    const parts = [];
    let at = 0;
    for (const span of spans) {
        if (span.from < at) continue;
        if (span.from > at) parts.push({ text: points.slice(at, span.from).join("") });
        parts.push({ emote: span.id, text: points.slice(span.from, span.to + 1).join("") });
        at = span.to + 1;
    }
    if (at < points.length) parts.push({ text: points.slice(at).join("") });
    console.assert(parts.map((part) => part.text).join("") === text, "emoteParts: a part of the message is lost", text);
    return parts;
}

// One frame per kind of stream, as [left, top, width, height]: the screen and the model are what Layout.json puts there.
const FRAMES = {
    math: {
        screen: [24, 24, 1440, 810],
        chat: [1488, 24, 408, 520],
        model: [1488, 568, 408, 488],
        title: [24, 858, 1000, 198],
        side: [1048, 858, 416, 198],
        candy: "attractor",
    },
    programming: {
        screen: [24, 24, 1440, 810],
        chat: [1488, 24, 408, 520],
        model: [1488, 568, 408, 488],
        title: [24, 858, 1000, 198],
        side: [1048, 858, 416, 198],
        candy: "rain",
    },
    // a game needs the pixels: the screen grows, the rest shrinks around it
    gaming: {
        screen: [24, 24, 1536, 864],
        chat: [1584, 24, 312, 568],
        model: [1584, 616, 312, 440],
        title: [24, 912, 1180, 144],
        side: [1228, 912, 332, 144],
        candy: "radar",
    },
};
const SCREEN_CUT = 22;

const glyphs = "0123456789ABCDEF:./#<>[]";
const glyph = () => glyphs[Math.floor(Math.random() * glyphs.length)];

// The eye candy: each makes the draw function (context, width, height, seconds, colours) of one canvas.
const CANDY = {
    wire() {
        const gold = (1 + Math.sqrt(5)) / 2;
        const points = [];
        for (const a of [-1, 1]) for (const b of [-gold, gold]) points.push([0, a, b], [a, b, 0], [b, 0, a]);
        const edges = [];
        points.forEach((p, i) =>
            points.forEach((q, j) => {
                if (i < j && Math.hypot(p[0] - q[0], p[1] - q[1], p[2] - q[2]) < 2.01) edges.push([i, j]);
            }),
        );
        return (ctx, w, h, t, c) => {
            const size = Math.min(w, h) * 0.24;
            const [ca, sa, cb, sb] = [Math.cos(t * 0.5), Math.sin(t * 0.5), Math.cos(t * 0.31), Math.sin(t * 0.31)];
            const flat = points.map(([x, y, z]) => {
                const [x1, z1] = [x * ca - z * sa, x * sa + z * ca];
                const [y1, z2] = [y * cb - z1 * sb, y * sb + z1 * cb];
                const depth = 5 / (5 + z2);
                return [w / 2 + x1 * size * depth, h / 2 + y1 * size * depth, depth];
            });
            ctx.strokeStyle = c.accent;
            ctx.lineWidth = 2;
            for (const [i, j] of edges) {
                ctx.globalAlpha = Math.min(1, Math.max(0.15, (flat[i][2] + flat[j][2]) / 2 - 0.45));
                ctx.beginPath();
                ctx.moveTo(flat[i][0], flat[i][1]);
                ctx.lineTo(flat[j][0], flat[j][1]);
                ctx.stroke();
            }
            ctx.globalAlpha = 1;
            ctx.fillStyle = c.alt;
            for (const [x, y] of flat) ctx.fillRect(x - 3, y - 3, 6, 6);
        };
    },
    // the lorenz attractor, drawn by a few points that leave a trail
    attractor() {
        const TRAIL = 900;
        const STEP = 0.006;
        const trail = [];
        let [x, y, z] = [1, 1, 20];
        const advance = () => {
            [x, y, z] = [x + 10 * (y - x) * STEP, y + (x * (28 - z) - y) * STEP, z + (x * y - (8 / 3) * z) * STEP];
            trail.push([x, y, z]);
            if (trail.length > TRAIL) trail.shift();
        };
        for (let i = 0; i < TRAIL; i++) advance();
        return (ctx, w, h, t, c) => {
            for (let i = 0; i < 4; i++) advance();
            const scale = Math.min(w / 50, h / 50);
            const [cos, sin] = [Math.cos(t * 0.25), Math.sin(t * 0.25)];
            const place = ([px, py, pz]) => [w / 2 + (px * cos - py * sin) * scale, h - pz * scale];
            ctx.lineWidth = 1.5;
            const part = 30;
            for (let from = 0; from + 1 < trail.length; from += part) {
                ctx.globalAlpha = 0.1 + (0.9 * from) / trail.length;
                ctx.strokeStyle = c.accent;
                ctx.beginPath();
                trail.slice(from, from + part + 1).forEach((point) => ctx.lineTo(...place(point)));
                ctx.stroke();
            }
            ctx.globalAlpha = 1;
            ctx.fillStyle = c.alt;
            const [headX, headY] = place(trail[trail.length - 1]);
            ctx.fillRect(headX - 4, headY - 4, 8, 8);
        };
    },
    wave() {
        return (ctx, w, h, t, c) => {
            const step = 12;
            for (let x = 0; x < w; x += step) {
                const u = x / w;
                const swell = Math.sin(u * 9 + t * 1.7) * Math.sin(u * 23 - t * 2.9) * Math.sin(u * 4 + t * 0.6);
                const height = Math.max(3, Math.abs(swell) * h);
                ctx.globalAlpha = 0.35 + 0.65 * Math.abs(swell);
                ctx.fillStyle = Math.abs(swell) > 0.72 ? c.alt : c.accent;
                ctx.fillRect(x, (h - height) / 2, step - 5, height);
            }
            ctx.globalAlpha = 1;
        };
    },
    rain() {
        const cell = 22;
        let columns = [];
        return (ctx, w, h, t, c) => {
            const count = Math.floor(w / cell);
            const rows = Math.floor(h / cell);
            if (columns.length !== count) {
                columns = Array.from({ length: count }, () => ({
                    speed: 2 + Math.random() * 5,
                    offset: Math.random() * 60,
                    cells: Array.from({ length: rows }, glyph),
                }));
            }
            ctx.font = `16px ${c.font}`;
            columns.forEach((column, x) => {
                const head = (t * column.speed + column.offset) % (rows + 14);
                if (Math.random() < 0.2) column.cells[Math.floor(Math.random() * rows)] = glyph();
                for (let y = 0; y < rows; y++) {
                    const behind = head - y;
                    if (behind < 0 || behind > 12) continue;
                    ctx.globalAlpha = (1 - behind / 12) * 0.75;
                    ctx.fillStyle = behind < 1 ? c.fg : c.accent;
                    ctx.fillText(column.cells[y], x * cell, (y + 1) * cell);
                }
            });
            ctx.globalAlpha = 1;
        };
    },
    radar() {
        const blips = Array.from({ length: 7 }, () => ({ angle: Math.random() * Math.PI * 2, far: 0.2 + Math.random() * 0.7 }));
        return (ctx, w, h, t, c) => {
            const r = Math.min(w, h) / 2 - 4;
            const turn = (t * 0.9) % (Math.PI * 2);
            ctx.save();
            ctx.translate(w / 2, h / 2);
            ctx.strokeStyle = c.accent;
            ctx.lineWidth = 2;
            ctx.globalAlpha = 0.45;
            for (const ring of [1, 0.66, 0.33]) {
                ctx.beginPath();
                ctx.arc(0, 0, r * ring, 0, Math.PI * 2);
                ctx.stroke();
            }
            for (let i = 0; i < 24; i++) {
                ctx.globalAlpha = 0.6 * (1 - i / 24);
                ctx.beginPath();
                ctx.moveTo(0, 0);
                ctx.lineTo(Math.cos(turn - i * 0.03) * r, Math.sin(turn - i * 0.03) * r);
                ctx.stroke();
            }
            ctx.fillStyle = c.alt;
            for (const blip of blips) {
                const since = (turn - blip.angle + Math.PI * 4) % (Math.PI * 2);
                ctx.globalAlpha = Math.max(0, 1 - since / 4);
                ctx.fillRect(Math.cos(blip.angle) * r * blip.far - 4, Math.sin(blip.angle) * r * blip.far - 4, 8, 8);
            }
            ctx.restore();
            ctx.globalAlpha = 1;
        };
    },
};

const SCREEN = `
    <div class="wall"></div>
    <div class="loose" style="right: 90px; top: 70px; width: 470px; height: 470px"><canvas data-candy="wire"></canvas></div>
    <div class="loose" style="left: 110px; top: 80px; width: 660px; height: 400px"><canvas data-candy="rain"></canvas></div>
    <div class="loose" style="left: 860px; top: 150px; width: 260px; height: 260px"><canvas data-candy="radar"></canvas></div>
    <div class="word"><span class="name"></span><span class="tail"></span></div>
    <div class="timer" data-timer></div>
    <div class="track" data-track><div></div></div>
    <div class="subject" data-subject></div>
    <div class="loose" style="left: 110px; right: 110px; bottom: 70px; height: 96px"><canvas data-candy="wave"></canvas></div>
    <div class="loose clock" style="right: 110px; bottom: 210px; font-size: 30px" data-clock></div>`;

function frameHtml({ screen, chat, model, title, side, candy }) {
    const place = ([x, y, w, h]) => `left: ${x}px; top: ${y}px; width: ${w}px; height: ${h}px`;
    const card = (box, body) => `
        <div class="card" style="${place(box)}">
            <div class="glass"></div>
            <div class="body">${body}</div>
            <div class="brackets"></div>
        </div>`;
    const [x, y, w, h] = screen;
    const hole = `M${x} ${y}H${x + w - SCREEN_CUT}L${x + w} ${y + SCREEN_CUT}V${y + h}H${x}Z`;
    console.assert(Math.abs((w * 9) / (h * 16) - 1) < 0.01, "frameHtml: the screen is no 16:9", screen);
    console.assert(CANDY[candy], "frameHtml: no such candy", candy);
    const size = Math.round(title[3] * 0.19);
    return `
        <div class="wall" style="clip-path: path(evenodd, 'M0 0H${STAGE_WIDTH}V${STAGE_HEIGHT}H0Z ${hole}')"></div>
        <div class="frame" style="${place(screen)}"><div class="brackets"></div></div>
        ${card(chat, '<div class="head">Chat</div><div class="chat"></div>')}
        ${card(model, '<canvas class="behind" data-candy="wire"></canvas>')}
        ${card(
            title,
            `<div class="subject" style="font-size: ${size}px" data-subject></div>
            <div class="loose" style="left: 0; right: 0; bottom: 0; height: 44%"><canvas data-candy="wave"></canvas></div>`,
        )}
        ${card(
            side,
            `<div class="loose" style="inset: 0 50% 0 0"><canvas data-candy="${candy}"></canvas></div>
            <div class="loose clock" style="right: 0; bottom: 0; font-size: 28px" data-clock></div>`,
        )}`;
}

function chatStart(list) {
    console.assert(list.children.length === 0, "chatStart: a list in use");
    console.assert(CHAT_RETRY_MS_MIN < CHAT_RETRY_MS_MAX, "chatStart: the wait for a new try never grows");
    let socket = null;
    let channel = "";
    let retryMs = CHAT_RETRY_MS_MIN;
    let retry = 0;

    const add = (message) => {
        const line = document.createElement("p");
        line.dataset.id = message.tags.id || "";
        line.dataset.user = message.nick;
        const name = document.createElement("b");
        name.textContent = message.tags["display-name"] || message.nick;
        name.className = message.nick.length % 2 ? "other" : "";
        line.append(name, " ");
        const text = message.text.replace(/^\x01ACTION (.*)\x01$/, "$1");
        // an action's emote places count from its text, past the marker
        for (const part of emoteParts(text, message.tags.emotes)) {
            if (!part.emote) {
                line.append(part.text);
                continue;
            }
            const image = document.createElement("img");
            image.alt = part.text;
            image.src = `https://static-cdn.jtvnw.net/emoticons/v2/${part.emote}/default/dark/2.0`;
            line.append(image);
        }
        list.append(line);
        while (list.children.length > CHAT_LINES_MAX) list.firstChild.remove();
    };
    // what a moderator takes down leaves the stream too
    const drop = (keep) => Array.from(list.children).forEach((line) => keep(line) || line.remove());

    const handle = (line) => {
        const message = ircParse(line);
        if (!message) return;
        if (message.command === "PING") socket.send(`PONG :${message.text}`);
        else if (message.command === "RECONNECT") socket.close();
        else if (message.command === "PRIVMSG") add(message);
        else if (message.command === "CLEARMSG") drop((p) => p.dataset.id !== message.tags["target-msg-id"]);
        else if (message.command === "CLEARCHAT") drop((p) => message.text !== "" && p.dataset.user !== message.text);
    };

    const connect = () => {
        clearTimeout(retry);
        const own = new WebSocket(CHAT_URL);
        socket = own;
        own.onopen = () => {
            own.send("CAP REQ :twitch.tv/tags twitch.tv/commands");
            own.send(`NICK ${CHAT_NICK}`);
            own.send(`JOIN #${channel}`);
        };
        own.onmessage = (event) => {
            retryMs = CHAT_RETRY_MS_MIN;
            String(event.data).split("\r\n").filter(Boolean).forEach(handle);
        };
        own.onclose = () => {
            if (socket !== own) return;
            retry = setTimeout(connect, retryMs);
            retryMs = Math.min(retryMs * 2, CHAT_RETRY_MS_MAX);
        };
    };

    return (wanted) => {
        const next = CHANNEL.test(wanted) ? wanted : "";
        if (next === channel) return;
        channel = next;
        list.replaceChildren();
        clearTimeout(retry);
        const old = socket;
        socket = null;
        if (old) old.close();
        if (channel) connect();
    };
}

function pageStart() {
    const stage = document.getElementById("stage");
    console.assert(stage, "pageStart: no stage");
    const word = document.body.dataset.word;
    if (word) {
        stage.className = "screen";
        stage.innerHTML = SCREEN;
        stage.querySelector(".name").textContent = word;
    }
    const frameName = document.body.dataset.frame;
    console.assert(!word !== !frameName, "pageStart: a page is a word or a frame", word, frameName);
    if (frameName) stage.innerHTML = frameHtml(FRAMES[frameName]);
    const fit = () => {
        stage.style.transform = `scale(${innerWidth / STAGE_WIDTH}, ${innerHeight / STAGE_HEIGHT})`;
    };
    addEventListener("resize", fit);
    fit();

    const find = (name) => stage.querySelector(name);
    const [timer, track, subject, clock] = ["[data-timer]", "[data-track]", "[data-subject]", "[data-clock]"].map(find);
    const chat = find(".chat") ? chatStart(find(".chat")) : null;
    let state = {};
    const stateApply = (next) => {
        state = next || {};
        subject.textContent = state.subject || "";
        if (chat) chat(state.channel || "");
    };
    try {
        stateApply(JSON.parse(localStorage.getItem(STATE_KEY)));
    } catch {
        stateApply({});
    }

    const style = document.documentElement.style;
    let colours = {};
    const coloursRead = () => {
        const got = getComputedStyle(document.documentElement);
        const value = (name) => got.getPropertyValue(`--${name}`).trim();
        colours = { fg: value("fg"), accent: value("accent"), alt: value("alt"), font: value("font") };
    };
    coloursRead();

    let shown = true;
    addEventListener("obsSourceVisibleChanged", (event) => (shown = event.detail.visible));
    addEventListener("dot-layout", (event) => {
        if (event.detail.state) {
            localStorage.setItem(STATE_KEY, JSON.stringify(event.detail.state));
            stateApply(event.detail.state);
        }
        if (event.detail.palette) {
            for (const [name, value] of Object.entries(event.detail.palette)) style.setProperty(`--${name}`, value);
            coloursRead();
        }
    });

    const canvases = Array.from(stage.querySelectorAll("canvas"), (canvas) => ({
        canvas,
        context: canvas.getContext("2d"),
        draw: CANDY[canvas.dataset.candy](),
    }));
    let drawnMs = 0;
    const frame = (ms) => {
        requestAnimationFrame(frame);
        if (!shown || ms - drawnMs < FRAME_MS - 2) return;
        drawnMs = ms;
        const scale = innerWidth / STAGE_WIDTH;
        for (const { canvas, context, draw } of canvases) {
            const [w, h] = [canvas.clientWidth, canvas.clientHeight];
            const [pixelsW, pixelsH] = [Math.round(w * scale), Math.round(h * scale)];
            if (canvas.width !== pixelsW || canvas.height !== pixelsH) Object.assign(canvas, { width: pixelsW, height: pixelsH });
            context.setTransform(scale, 0, 0, scale, 0, 0);
            context.clearRect(0, 0, w, h);
            draw(context, w, h, ms / 1000, colours);
        }

        const now = new Date();
        clock.textContent = now.toTimeString().slice(0, 8);
        if (!word) return;
        find(".tail").textContent = TAILS[Math.floor(ms / TAIL_MS) % TAILS.length];
        find(".word").classList.toggle("torn", ms % TEAR_PERIOD_MS > TEAR_PERIOD_MS - TEAR_MS);
        const left = timerLeftMs(state.timer, now.getTime());
        timer.hidden = track.hidden = left === null;
        if (left === null) return;
        timer.textContent = timerText(left);
        track.firstChild.style.transform = `scaleX(${state.timer.totalMs > 0 ? 1 - Math.min(1, left / state.timer.totalMs) : 1})`;
    };
    requestAnimationFrame(frame);
}

if (typeof module === "undefined") pageStart();
else module.exports = { FRAMES, timerLeftMs, timerText, ircParse, emoteParts };
