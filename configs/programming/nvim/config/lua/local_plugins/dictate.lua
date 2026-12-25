-- <M-v> toggles continuous dictation at the cursor; <M-V> also has ollama rewrite each final piece for the buffer
local M = {}

-- programming/nvim's mod.nu fetches the model this pin names into the XDG data dir
local MODEL_PIN = vim.fn.stdpath("config") .. "/whisper-model.json"
-- whisper's language code, or auto to detect it per piece
local LANGUAGE = require("lib.dot_options").dictation_language
local OLLAMA_URL = "http://127.0.0.1:11434"
-- must match SHORT_CONTEXT in llm/ollama's ollama-ensure-models.nu; temperature 0: same speech, same latex
local OLLAMA_MODEL = "qwen3-abliterated-8k"
local OLLAMA_OPTIONS = { temperature = 0 }
-- the socket answers at once and starts ollama on demand, so only the connect is short
local OLLAMA_CONNECT_TIMEOUT_S = "1"
local OLLAMA_TIMEOUT_S = "120"
-- it leaves the vram soon after the last dictation instead of ollama's 30 min
local OLLAMA_KEEP_ALIVE = "2m"
local CONTEXT_LINES = 30
local SAMPLE_RATE = 16000
local SIGTERM = 15
-- 30 ms frames of s16 mono
local FRAME_SAMPLES = 480
local FRAME_BYTES = FRAME_SAMPLES * 2
-- noise floor: the median frame of the first half second, so a word or a stream's leading zeros do not move it
local CALIBRATION_FRAMES = 17
local NOISE_FACTOR = 3
local MIN_LEVEL = 400
local PREROLL_FRAMES = 10
-- a piece ends after 0.7 s of quiet, is dropped under 0.3 s of speech and cut at 20 s
local END_SILENCE_FRAMES = 24
local MIN_SPEECH_FRAMES = 10
local MAX_PIECE_FRAMES = 667
-- the pieces still open to correction: the newest and the one before it
local WINDOW = 2
-- the longest a stop waits for the last pieces before it drops them
local STOP_TIMEOUT_MS = 30000
-- rewrite mode: a pause this long with nothing queued finalizes the open pieces, so the last one is rewritten
local REWRITE_IDLE_MS = 1500
local PROMPT_TAIL_CHARS = 400
local SERVER_POLL_MS = 250
local SERVER_START_TIMEOUT_MS = 60000
local REQUEST_TIMEOUT_S = "60"
local SERVER_PROBE_TIMEOUT_S = "1"

-- whisper's initial prompt biases it toward the words a coder says
local WHISPER_PROMPT = "LaTeX, Neovim, Lua, Rust, Python, Nushell, function, variable, integral, theorem, lemma, "
    .. "omega, epsilon, delta, dx wedge dy, d omega, partial, manifold, tensor, sum, product."

local FRAME_MS = 1000 * FRAME_SAMPLES / SAMPLE_RATE
local SAMPLE_MAX = 32768
local WAV_HEADER_BYTES = 44
assert(FRAME_MS % 1 == 0, "dictate: the frame counts are spans of whole ms, not of " .. FRAME_MS)
assert(CALIBRATION_FRAMES % 2 == 1, "dictate: an even count of frames has no median frame")
assert(PREROLL_FRAMES < CALIBRATION_FRAMES, "dictate: the pre-roll is not full once speech is first heard")
assert(MIN_LEVEL * NOISE_FACTOR < SAMPLE_MAX, "dictate: a floor above full scale hears nothing")
assert(PREROLL_FRAMES + MIN_SPEECH_FRAMES + END_SILENCE_FRAMES < MAX_PIECE_FRAMES, "dictate: a word would be cut")
assert(REWRITE_IDLE_MS > END_SILENCE_FRAMES * FRAME_MS, "dictate: the pause that ends a piece would finalize it")
assert(WINDOW >= 1, "dictate: no piece to append to the window")
assert(SERVER_POLL_MS < SERVER_START_TIMEOUT_MS, "dictate: the server is given up at the first poll")
assert(
    tonumber(SERVER_PROBE_TIMEOUT_S) * 1000 < SERVER_START_TIMEOUT_MS,
    "dictate: one probe outlasts the wait for the server"
)
assert(
    tonumber(OLLAMA_CONNECT_TIMEOUT_S) < tonumber(OLLAMA_TIMEOUT_S),
    "dictate: curl's whole time ends before the connect's"
)
assert(STOP_TIMEOUT_MS < tonumber(REQUEST_TIMEOUT_S) * 1000, "dictate: a stop would wait out a request that hangs")
assert(
    OLLAMA_URL:match("^http://127%.0%.0%.1:%d+$"),
    "dictate: speech never leaves this machine, not to " .. OLLAMA_URL
)

local NS = vim.api.nvim_create_namespace("dictate")
local session = nil

local function model_path()
    local data = vim.env.XDG_DATA_HOME or (vim.env.HOME .. "/.local/share")
    local pin = vim.json.decode(table.concat(vim.fn.readfile(MODEL_PIN), "\n"))
    assert(pin.file, "model_path: whisper-model.json names no file")
    assert(not pin.file:find("/", 1, true), "model_path: the pin is a file name, not " .. pin.file)
    return data .. "/whisper-cpp/" .. pin.file
end

local function notify(msg, level)
    assert(msg ~= "", "notify: nothing to say")
    assert(not vim.startswith(msg, "Dictate"), "notify: adds the name itself")
    vim.notify("Dictate: " .. msg, level or vim.log.levels.INFO)
end

-- The text whisper printed, one segment per line, as one line of prose.
local function transcript(stdout)
    local parts = {}
    for line in stdout:gmatch("[^\n]+") do
        local t = vim.trim(line)
        if t ~= "" and not t:match("^%[BLANK_AUDIO%]$") then
            table.insert(parts, t)
        end
    end
    local text = table.concat(parts, " ")
    assert(not text:find("\n"), "transcript: more than one line")
    assert(text == vim.trim(text), "transcript: a space at an edge doubles the one between two pieces")
    return text
end

-- The text around the cursor, the current line split at it.
local function context(buf, row, col)
    assert(row >= 0, "context: the row is 0-based, not " .. row)
    local first = math.max(0, row - CONTEXT_LINES)
    local before = vim.api.nvim_buf_get_lines(buf, first, row + 1, false)
    assert(#before <= CONTEXT_LINES + 1, ("context: %d lines before the cursor"):format(#before))
    local line = before[#before] or ""
    assert(col <= #line, ("context: column %d in a line of %d"):format(col, #line))
    before[#before] = line:sub(1, col)
    local after = { line:sub(col + 1) }
    vim.list_extend(after, vim.api.nvim_buf_get_lines(buf, row + 1, row + 1 + CONTEXT_LINES, false))
    return table.concat(before, "\n"), table.concat(after, "\n")
end

-- One prompt per kind of buffer: an 8b without reasoning copies whatever examples it is shown, so tex sees only tex
local TEX_RULES = {
    "Rules: write LaTeX, not words. Never repeat text that is already before or after the cursor, such as an",
    "environment's \\begin or \\end. Inside display math (\\[ \\], equation, align) output bare math with no $ at all;",
    "words inside it go in \\text{}. In align, 'new line' is \\\\ and each line aligns at &=. In prose, put math in",
    "$...$ without inner spaces. Keep every part of the speech and every symbol in it. Spoken structure becomes",
    "LaTeX commands: 'begin definition' is \\begin{definition}, 'end proof' is \\end{proof}, 'section foo' is",
    "\\section{Foo}, 'new paragraph' is a blank line. Open an environment only when the speech says 'begin', and",
    "keep every word of prose the speech has, such as a leading 'Let'.",
    "",
    "Examples:",
    "cursor inside \\[ \\]: 'x squared plus one over two' -> \\frac{x^2 + 1}{2}",
    "cursor inside \\[ \\]: 'the sum from k equals one to n of k equals n times n plus one over two'"
        .. " -> \\sum_{k=1}^{n} k = \\frac{n(n+1)}{2}",
    "cursor inside \\[ \\]: 'b equals the matrix one two three four' -> B = \\begin{pmatrix} 1 & 2 \\\\ 3 & 4 \\end{pmatrix}",
    "cursor inside align: 'g of x equals x times x plus one, new line, equals x squared plus x'"
        .. " -> g(x) &= x(x + 1) \\\\ &= x^2 + x",
    "cursor inside a lemma: 'let n be a natural number' -> Let $n$ be a natural number.",
    "cursor in prose: 'for all epsilon greater than zero there is a delta' -> for all $\\varepsilon > 0$ there is a $\\delta$",
    "cursor in prose: 'f of x equals x squared' -> $f(x) = x^2$.",
    "cursor in prose: 'begin definition a group is a set g with an operation end definition'"
        .. " -> \\begin{definition}\nA group is a set $G$ with an operation.\n\\end{definition}",
    "cursor in prose: 'so the integral of g from a to b is zero' -> so $\\int_a^b g = 0$.",
}

local CODE_RULES = {
    "Rules: write code that completes the surrounding code, in its style and indentation. Never repeat text that is",
    "already before or after the cursor. Keep every part of the speech.",
    "",
    "Example, python inside a function: 'return the sum of x over all x in items' -> return sum(x for x in items)",
}

local DISPLAY_ENVS = { "equation", "align", "gather", "multline", "eqnarray", "displaymath" }

for _, env in ipairs(DISPLAY_ENVS) do
    assert(not env:find("*", 1, true), "dictate: in_display_math looks for the starred form itself, " .. env)
end

-- The last occurrence of a control sequence, skipping escaped ones: the \[ in a line break \\[2pt] is no opener.
local function last_at(text, plain)
    assert(plain ~= "", "last_at: an empty sequence is everywhere")
    local at, from = nil, 1
    while true do
        local i = text:find(plain, from, true)
        if not i then
            assert(not at or text:sub(at, at + #plain - 1) == plain, "last_at: no " .. plain .. " where it says")
            return at
        end
        assert(i >= from, "last_at: the search went backwards")
        local slashes = #text:sub(1, i - 1):match("\\*$")
        if slashes % 2 == 0 then
            at = i
        end
        from = i + 1
    end
end

-- Whether the cursor sits in display math: an \[ or a math environment opened before it and not closed since.
local function in_display_math(before)
    local open, close = last_at(before, "\\["), last_at(before, "\\]")
    if open and (not close or close < open) then
        return true
    end
    for _, env in ipairs(DISPLAY_ENVS) do
        for _, name in ipairs({ env, env .. "*" }) do
            local b, e = last_at(before, "\\begin{" .. name .. "}"), last_at(before, "\\end{" .. name .. "}")
            if b and (not e or e < b) then
                return true
            end
        end
    end
    return false
end

-- The small model sometimes wraps display math in $ $ or \[ \] once more; the cursor already sits inside one.
local function unwrap_display(text)
    local t = vim.trim(text)
    t = t:match("^\\%[%s*(.-)%s*\\%]$") or t
    t = t:match("^%$%$%s*(.-)%s*%$%$$") or t
    local inner = t:match("^%$%s*(.-)%s*%$$")
    if inner and not inner:find("$", 1, true) then
        t = inner
    end
    assert(#t <= #text, "unwrap_display: made the text longer")
    return t
end

-- Buffers whose speech becomes LaTeX: tex, and those that take $...$ math or have no type yet (a scratch buffer)
local LATEX_FILETYPES = { tex = true, plaintex = true, [""] = true, text = true, markdown = true }

local function rewrite_prompt(ft, before, after, speech)
    assert(speech ~= "", "rewrite_prompt: without speech the model invents some")
    local kind = LATEX_FILETYPES[ft] and "LaTeX" or ft
    assert(kind ~= "", "rewrite_prompt: names no kind of buffer")
    local lines = { "Turn dictated speech into the exact text to insert at <<CURSOR>> in a " .. kind .. " buffer." }
    if kind == "LaTeX" then
        table.insert(
            lines,
            in_display_math(before) and "The cursor is inside display math." or "The cursor is in prose."
        )
    end
    vim.list_extend(lines, kind == "LaTeX" and TEX_RULES or CODE_RULES)
    vim.list_extend(lines, {
        "Output only the text: no fences, no explanation.",
        "",
        "Text before the cursor:",
        before,
        "<<CURSOR>>",
        "Text after the cursor:",
        after,
        "",
        "Dictated speech:",
        speech,
    })
    return table.concat(lines, "\n")
end

-- The environment the cursor sits in: the last \begin before it with no \end after that, or nil.
local function open_env(before)
    local env, at = nil, 0
    for pos, name in before:gmatch("()\\begin{([^}]+)}") do
        env, at = name, pos
    end
    if env and not before:find("\\end{" .. env .. "}", at, true) then
        return env
    end
    return nil
end

-- The model wraps its text in the environment the cursor already sits in; the buffer has that pair.
local function strip_env(text, before)
    local env = open_env(before)
    if not env then
        return text
    end
    local t = vim.trim(text)
    local b, e = "\\begin{" .. env .. "}", "\\end{" .. env .. "}"
    if t:sub(1, #b) == b and t:sub(-#e) == e then
        assert(#t >= #b + #e, "strip_env: the \\begin and the \\end overlap")
        return vim.trim(t:sub(#b + 1, #t - #e))
    end
    return text
end

local GREEK = vim.split(
    "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi pi rho sigma tau upsilon phi chi psi omega",
    " "
)
for _, name in ipairs(GREEK) do
    assert(name:match("^%l+$"), "dictate: greek_lower capitalizes " .. name .. " itself")
end

-- Whisper capitalizes a sentence's first word, which the rewrite reads as \Omega; only "capital" keeps it upper.
local function greek_lower(speech)
    local out = speech
    for _, name in ipairs(GREEK) do
        local cap = name:sub(1, 1):upper() .. name:sub(2)
        out = out:gsub("()%f[%a]" .. cap .. "%f[%A]", function(pos)
            local prev = out:sub(1, pos - 1):match("(%a+)%W*$")
            return (prev and prev:lower() == "capital") and cap or name
        end)
    end
    assert(out:lower() == speech:lower(), "greek_lower: changed more than the case")
    assert(#out == #speech, "greek_lower: changed the length")
    return out
end

-- The rewrite, or nil and curl's exit code when ollama gave none.
local function rewrite(ft, before, after, speech, done)
    assert(done, "rewrite: nobody takes the text")
    local body = vim.json.encode({
        model = OLLAMA_MODEL,
        stream = false,
        think = false,
        keep_alive = OLLAMA_KEEP_ALIVE,
        options = OLLAMA_OPTIONS,
        messages = { { role = "user", content = rewrite_prompt(ft, before, after, greek_lower(speech)) } },
    })
    -- curl's -d drops the newlines of what it reads
    assert(not body:find("[\r\n]"), "rewrite: the json holds a raw newline")
    local curl = { "curl", "-sf", "--connect-timeout", OLLAMA_CONNECT_TIMEOUT_S, "-m", OLLAMA_TIMEOUT_S }
    vim.system(vim.list_extend(curl, { OLLAMA_URL .. "/api/chat", "-d", "@-" }), { stdin = body }, function(r)
        local ok, reply = pcall(vim.json.decode, r.stdout or "")
        local content = ok and reply.message and reply.message.content or nil
        if content and LATEX_FILETYPES[ft] then
            content = strip_env(content, before)
            if in_display_math(before) then
                content = unwrap_display(content)
            end
        end
        done(content and vim.trim(content) ~= "" and content or nil, r.code)
    end)
end

-- Root mean square of a frame of s16le samples.
local function frame_level(frame)
    assert(#frame == FRAME_BYTES, ("frame_level: a frame of %d bytes"):format(#frame))
    local sum = 0
    for i = 1, #frame - 1, 2 do
        local lo, hi = frame:byte(i, i + 1)
        local v = hi * 256 + lo
        if v >= 32768 then
            v = v - 65536
        end
        sum = sum + v * v
    end
    local level = math.sqrt(sum / (#frame / 2))
    assert(level <= SAMPLE_MAX, "frame_level: louder than a sample can be, " .. level)
    return level
end

-- An energy detector fed raw audio; on_piece gets each piece of speech, from its pre-roll to its trailing pause.
local function new_vad(on_piece)
    assert(on_piece, "new_vad: nobody takes the pieces")
    local vad = { pending = "", calibration = {}, level = nil, preroll = {}, speech = nil, voiced = 0, silent = 0 }

    local function emit()
        if vad.speech and vad.voiced >= MIN_SPEECH_FRAMES then
            assert(vad.voiced <= #vad.speech, ("emit: %d of %d frames voiced"):format(vad.voiced, #vad.speech))
            assert(vad.silent < #vad.speech, "emit: a piece of silence alone")
            on_piece(table.concat(vad.speech))
        end
        vad.speech, vad.voiced, vad.silent = nil, 0, 0
    end

    local function preroll_push(frame)
        table.insert(vad.preroll, frame)
        if #vad.preroll > PREROLL_FRAMES then
            table.remove(vad.preroll, 1)
        end
        assert(#vad.preroll <= PREROLL_FRAMES, "preroll_push: kept " .. #vad.preroll .. " frames")
    end

    local function frame_in(frame)
        local level = frame_level(frame)
        if not vad.level then
            assert(not vad.speech, "frame_in: speech before there is a level to tell it by")
            table.insert(vad.calibration, level)
            preroll_push(frame)
            if #vad.calibration >= CALIBRATION_FRAMES then
                assert(#vad.calibration == CALIBRATION_FRAMES, "frame_in: calibrated on " .. #vad.calibration)
                table.sort(vad.calibration)
                vad.level = math.max(MIN_LEVEL, vad.calibration[math.ceil(CALIBRATION_FRAMES / 2)] * NOISE_FACTOR)
            end
            return
        end
        local loud = level > vad.level
        if not vad.speech then
            preroll_push(frame)
            if loud then
                vad.speech, vad.preroll, vad.voiced, vad.silent = vad.preroll, {}, 1, 0
            end
            return
        end
        assert(#vad.preroll == 0, "frame_in: the pre-roll is part of the speech, not kept beside it")
        table.insert(vad.speech, frame)
        assert(#vad.speech <= MAX_PIECE_FRAMES, "frame_in: a piece outgrew its cut")
        if loud then
            vad.voiced, vad.silent = vad.voiced + 1, 0
        else
            vad.silent = vad.silent + 1
        end
        if vad.silent >= END_SILENCE_FRAMES or #vad.speech >= MAX_PIECE_FRAMES then
            emit()
        end
    end

    function vad.feed(data)
        vad.pending = vad.pending .. data
        local at = 1
        while #vad.pending - at + 1 >= FRAME_BYTES do
            frame_in(vad.pending:sub(at, at + FRAME_BYTES - 1))
            at = at + FRAME_BYTES
        end
        vad.pending = vad.pending:sub(at)
        assert(#vad.pending < FRAME_BYTES, "feed: a whole frame is left waiting")
    end

    vad.flush = emit

    return vad
end

-- A 16 kHz mono s16 WAV file around raw samples.
local function wav_bytes(pcm)
    local function u16(x)
        assert(x >= 0, "wav_bytes: a negative field " .. x)
        assert(x < 65536, "wav_bytes: a field of 16 bits cannot hold " .. x)
        return string.char(x % 256, math.floor(x / 256) % 256)
    end
    local function u32(x)
        assert(x < 2 ^ 32, "wav_bytes: a field of 32 bits cannot hold " .. x)
        return u16(x % 65536) .. u16(math.floor(x / 65536))
    end
    local n = #pcm
    assert(n > 0, "wav_bytes: no samples")
    assert(n % 2 == 0, "wav_bytes: half a sample in " .. n .. " bytes")
    local wav = "RIFF"
        .. u32(36 + n)
        .. "WAVEfmt "
        .. u32(16)
        .. u16(1)
        .. u16(1)
        .. u32(SAMPLE_RATE)
        .. u32(SAMPLE_RATE * 2)
        .. u16(2)
        .. u16(16)
        .. "data"
        .. u32(n)
        .. pcm
    assert(#wav == WAV_HEADER_BYTES + n, "wav_bytes: whisper reads the samples from byte 44")
    return wav
end

local function words(text)
    local all = vim.split(vim.trim(text), "%s+", { trimempty = true })
    assert(all[1] ~= "", "words: an empty word")
    return all
end

local function word_key(w)
    return ((w or ""):lower():gsub("%p", ""))
end

-- Splits the window's new text where the older piece ended; whisper gives no per-piece timestamps here.
local function split_words(text, old)
    assert(old ~= "", "split_words: the older piece never said anything")
    local all, prior = words(text), words(old)
    local n = #prior
    local best, best_score = math.min(n, #all), -math.huge
    for k = math.max(0, n - 2), math.min(#all, n + 2) do
        local score = -math.abs(k - n) * 0.5
        if k > 0 and word_key(all[k]) == word_key(prior[n]) then
            score = score + 2
        end
        if k > 0 and all[k]:match("[.!?]$") then
            score = score + 1
        end
        if score > best_score then
            best, best_score = k, score
        end
    end
    assert(best >= 0, "split_words: split at " .. best)
    assert(best <= #all, ("split_words: split at %d of %d words"):format(best, #all))
    local older, fresh = table.concat(all, " ", 1, best), table.concat(all, " ", best + 1)
    assert(vim.trim(older .. " " .. fresh) == table.concat(all, " "), "split_words: lost or doubled a word")
    return older, fresh
end

local function free_port()
    local tcp = vim.uv.new_tcp()
    tcp:bind("127.0.0.1", 0)
    local port = tcp:getsockname().port
    tcp:close()
    assert(port > 0, "free_port: the kernel gave no port")
    return port
end

local function mark_range(s, id)
    local m = vim.api.nvim_buf_get_extmark_by_id(s.buf, NS, id, { details = true })
    assert(m[3], "mark_range: no mark " .. tostring(id))
    return m[1], m[2], m[3].end_row, m[3].end_col
end

-- A piece's extmark over its text; id moves an existing one. Neither edge grows with text typed at it.
local function mark_set(s, row, col, end_row, end_col, id)
    local set = vim.api.nvim_buf_set_extmark(s.buf, NS, row, col, {
        id = id,
        end_row = end_row,
        end_col = end_col,
        right_gravity = false,
        end_right_gravity = false,
    })
    assert(not id or set == id, "mark_set: made a second mark for the piece")
    return set
end

local function tail_at(s)
    local tail = vim.api.nvim_buf_get_extmark_by_id(s.buf, NS, s.tail, {})
    assert(tail[1], "tail_at: the session's tail has no mark")
    return tail[1], tail[2]
end

local function cursor_to_tail(s)
    assert(vim.api.nvim_win_is_valid(s.win), "cursor_to_tail: no window " .. s.win)
    assert(vim.api.nvim_win_get_buf(s.win) == s.buf, "cursor_to_tail: the window shows another buffer")
    local row, col = tail_at(s)
    vim.api.nvim_win_set_cursor(s.win, { row + 1, col })
end

local function cursor_at(s, row, col)
    assert(col, "cursor_at: takes a row and a column")
    if not vim.api.nvim_win_is_valid(s.win) or vim.api.nvim_win_get_buf(s.win) ~= s.buf then
        return false
    end
    local cursor = vim.api.nvim_win_get_cursor(s.win)
    return cursor[1] - 1 == row and cursor[2] >= col - 1
end

-- Puts text over a piece's range and stretches its extmark over the new text; the cursor follows a tail it sat at.
local function set_piece(s, piece, text)
    assert(piece.id, "set_piece: a piece without its mark")
    local row, col, end_row, end_col = mark_range(s, piece.id)
    local follow = cursor_at(s, tail_at(s))
    local lines = vim.split(text, "\n", { plain = true })
    vim.api.nvim_buf_set_text(s.buf, row, col, end_row, end_col, lines)
    local last_row, last_col = row + #lines - 1, (#lines == 1 and col or 0) + #lines[#lines]
    mark_set(s, row, col, last_row, last_col, piece.id)
    local written = vim.api.nvim_buf_get_text(s.buf, row, col, last_row, last_col, {})
    assert(table.concat(written, "\n") == text, "set_piece: the mark does not span the text")
    piece.text = text
    if follow then
        cursor_to_tail(s)
    end
end

-- A new piece at the tail, a space apart from the text before it.
local function append_piece(s, text, pcm)
    assert(text ~= "", "append_piece: an empty piece holds a place in the window")
    assert(#pcm > 0, "append_piece: no sound to transcribe it with again")
    assert(vim.api.nvim_buf_is_loaded(s.buf), "append_piece: the buffer took its text along")
    local row, col = tail_at(s)
    local before = (vim.api.nvim_buf_get_lines(s.buf, row, row + 1, false)[1] or ""):sub(1, col)
    local prefix = (col > 0 and not before:match("%s$")) and " " or ""
    local follow = cursor_at(s, row, col)
    vim.api.nvim_buf_set_text(s.buf, row, col, row, col, { prefix })
    local start = col + #prefix
    local piece = { id = mark_set(s, row, start, row, start), pcm = pcm, text = "" }
    set_piece(s, piece, text)
    if follow then
        cursor_to_tail(s)
    end
    return piece
end

-- Rewrite mode holds final pieces: a formula spoken with a pause spans pieces, so flush_rewrite takes them all.
local function finalize(s, piece)
    assert(not vim.tbl_contains(s.held, piece), "finalize: the piece would be rewritten twice")
    s.final_tail = (s.final_tail .. " " .. piece.text):sub(-PROMPT_TAIL_CHARS)
    if not s.rewrite or piece.text == "" then
        vim.api.nvim_buf_del_extmark(s.buf, NS, piece.id)
        return
    end
    table.insert(s.held, piece)
end

-- Rewrites the held pieces as one span, from the first one's start to the last one's end.
local function flush_rewrite(s)
    local pieces = s.held
    s.held = {}
    if #pieces == 0 then
        return
    end
    assert(s.rewrite, "flush_rewrite: plain dictation holds nothing back")
    local row, col = mark_range(s, pieces[1].id)
    local _, _, end_row, end_col = mark_range(s, pieces[#pieces].id)
    local texts = {}
    for _, piece in ipairs(pieces) do
        table.insert(texts, piece.text)
        vim.api.nvim_buf_del_extmark(s.buf, NS, piece.id)
    end
    local span = { id = mark_set(s, row, col, end_row, end_col) }
    local before = context(s.buf, row, col)
    local _, after = context(s.buf, end_row, end_col)
    rewrite(s.ft, before, after, table.concat(texts, " "), function(text, code)
        vim.schedule(function()
            if not text and not s.rewrite_failed then
                s.rewrite_failed = true
                local msg = "ollama gave no rewrite (curl %d, %s): the transcript stays"
                notify(msg:format(code, OLLAMA_MODEL), vim.log.levels.WARN)
            end
            if s.unloaded or not vim.api.nvim_buf_is_loaded(s.buf) then
                return
            end
            if text then
                assert(text ~= "", "flush_rewrite: an empty rewrite would erase the transcript")
                set_piece(s, span, text)
            end
            vim.api.nvim_buf_del_extmark(s.buf, NS, span.id)
        end)
    end)
end

local function finalize_open(s)
    assert(not s.busy, "finalize_open: the piece still being transcribed would come after the rewrite")
    for _, piece in ipairs(s.open) do
        finalize(s, piece)
    end
    s.open = {}
    flush_rewrite(s)
    assert(#s.held == 0, "finalize_open: " .. #s.held .. " pieces are never rewritten")
end

local process_next

-- The window re-transcribed with the new piece: the older piece is corrected in place, the new one appended.
local function transcribe_piece(s, pcm, done)
    assert(s.ready, "transcribe_piece: the server is still loading its model")
    assert(s.busy, "transcribe_piece: a second request could answer first")
    assert(#pcm <= MAX_PIECE_FRAMES * FRAME_BYTES, "transcribe_piece: a piece of " .. #pcm .. " bytes")
    while #s.open > WINDOW - 1 do
        finalize(s, table.remove(s.open, 1))
    end
    local prev = s.open[#s.open]
    vim.system({
        "curl",
        "-sf",
        "-m",
        REQUEST_TIMEOUT_S,
        "-F",
        "file=@-;filename=piece.wav",
        "-F",
        "response_format=text",
        "--form-string",
        "prompt=" .. vim.trim(WHISPER_PROMPT .. " " .. s.final_tail),
        ("http://127.0.0.1:%d/inference"):format(s.port),
    }, { stdin = wav_bytes((prev and prev.pcm or "") .. pcm), text = true }, function(r)
        vim.schedule(function()
            if s.finished then
                return done()
            end
            if r.code ~= 0 then
                notify("whisper-server request failed (" .. r.code .. ")", vim.log.levels.ERROR)
                return done()
            end
            local text = transcript(r.stdout or "")
            local fresh = text
            if prev then
                local older
                older, fresh = split_words(text, prev.text)
                -- an empty window (silence, noise) is no correction: it would erase words already dictated
                if older ~= "" and older ~= prev.text then
                    set_piece(s, prev, older)
                end
            end
            if fresh ~= "" then
                table.insert(s.open, append_piece(s, fresh, pcm))
                assert(#s.open <= WINDOW, "transcribe_piece: " .. #s.open .. " pieces open to correction")
            end
            done()
        end)
    end)
end

-- Rewrite mode: once speech pauses, the pieces still in the window are final.
local function arm_idle(s)
    assert(s.rewrite, "arm_idle: only a rewrite waits for a pause")
    assert(not s.stopping, "arm_idle: the stop finalizes by itself")
    s.idle_gen = s.idle_gen + 1
    local gen = s.idle_gen
    vim.defer_fn(function()
        if session ~= s or s.idle_gen ~= gen or s.busy or #s.queue > 0 or (s.vad and s.vad.speech) then
            return
        end
        finalize_open(s)
    end, REWRITE_IDLE_MS)
end

local function stop_server(s)
    if s.server and not s.server_exited then
        s.server:kill(SIGTERM)
    end
end

local function finish_stop(s)
    if s.finished then
        return
    end
    assert(s.stopping, "finish_stop: nobody asked for the end")
    assert(not s.busy, "finish_stop: a piece is still being transcribed")
    s.finished = true
    finalize_open(s)
    stop_server(s)
    if not s.unloaded then
        vim.api.nvim_buf_del_extmark(s.buf, NS, s.tail)
    end
    if session == s then
        session = nil
    end
    notify("off")
end

process_next = function(s)
    assert(not vim.in_fast_event(), "process_next: edits the buffer, so every callback schedules it")
    if s.busy then
        return
    end

    -- the server died: what is queued is lost, the session still ends
    if s.server_exited then
        s.queue = {}
    end

    if #s.queue == 0 then
        if s.stopping then
            finish_stop(s)
        end
        return
    end

    -- a stop waits for a server still loading its model, so what was said meanwhile is kept
    if not s.ready then
        return
    end

    s.busy = true

    transcribe_piece(s, table.remove(s.queue, 1), function()
        assert(s.busy or s.finished, "process_next: a piece is answered twice")
        s.busy = false

        if s.rewrite and not s.stopping then
            arm_idle(s)
        end

        process_next(s)
    end)
end

local function wait_ready(s, started)
    assert(not s.ready, "wait_ready: the server answered already")
    assert(started <= vim.uv.now(), "wait_ready: started in the future")
    local url = ("http://127.0.0.1:%d/"):format(s.port)
    vim.system({ "curl", "-sf", "-o", "/dev/null", "-m", SERVER_PROBE_TIMEOUT_S, url }, {}, function(r)
        vim.schedule(function()
            if s.server_exited or s.finished then
                return
            end
            if r.code == 0 then
                s.ready = true
                process_next(s)
            elseif vim.uv.now() - started > SERVER_START_TIMEOUT_MS then
                notify("whisper-server did not come up", vim.log.levels.ERROR)
                M.abort()
            else
                vim.defer_fn(function()
                    wait_ready(s, started)
                end, SERVER_POLL_MS)
            end
        end)
    end)
end

-- The server or the recorder is gone: unless a stop asked for it, say why (its last stderr line) and stop.
local function process_exited(s, name)
    assert(name == "whisper-server" or name == "pw-record", "process_exited: no process of mine, " .. name)
    return function(r)
        s.server_exited = s.server_exited or name == "whisper-server"
        vim.schedule(function()
            if session == s and not s.stopping then
                local reason = vim.trim(r.stderr or ""):match("[^\n]*$")
                notify(("%s exited (%d): %s"):format(name, r.code, reason), vim.log.levels.ERROR)
                M.disable()
            end
            process_next(s)
        end)
    end
end

-- Starts continuous dictation at the cursor; rewrite_speech rewrites each final piece for the buffer.
function M.enable(rewrite_speech)
    assert(rewrite_speech ~= nil, "enable: says whether to rewrite")
    if session then
        return
    end
    if vim.fn.filereadable(model_path()) == 0 then
        notify("no model at " .. model_path() .. " (dot apply programming/nvim fetches it)", vim.log.levels.ERROR)
        return
    end
    for _, exe in ipairs({ "whisper-server", "pw-record", "curl" }) do
        if vim.fn.executable(exe) == 0 then
            notify(exe .. " is not installed (dot apply --packages)", vim.log.levels.ERROR)
            return
        end
    end
    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_get_current_buf()
    if not vim.bo[buf].modifiable then
        notify("this buffer is not modifiable", vim.log.levels.ERROR)
        return
    end
    local cursor = vim.api.nvim_win_get_cursor(win)
    local row = cursor[1] - 1
    -- in insert mode the cursor sits before the column; in normal mode text goes after the character under it
    local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
    local col = cursor[2]
    if vim.fn.mode():sub(1, 1) ~= "i" and col < #line then
        -- past the whole character: one byte on would split a multibyte one
        col = col + 1 + vim.str_utf_end(line, col + 1)
    end
    assert(col <= #line, ("enable: column %d in a line of %d"):format(col, #line))
    local s = {
        buf = buf,
        win = win,
        ft = vim.bo[buf].filetype,
        rewrite = rewrite_speech,
        tail = vim.api.nvim_buf_set_extmark(buf, NS, row, col, { right_gravity = true }),
        port = free_port(),
        queue = {},
        open = {},
        held = {},
        final_tail = "",
        idle_gen = 0,
    }
    session = s
    s.server = vim.system({
        "whisper-server",
        "-m",
        model_path(),
        "--host",
        "127.0.0.1",
        "--port",
        tostring(s.port),
        "-l",
        LANGUAGE,
        "-nt",
        "--prompt",
        WHISPER_PROMPT,
    }, {}, process_exited(s, "whisper-server"))
    wait_ready(s, vim.uv.now())
    s.vad = new_vad(function(pcm)
        vim.schedule(function()
            table.insert(s.queue, pcm)
            process_next(s)
        end)
    end)
    s.recorder = vim.system({
        "pw-record",
        "-a",
        "--rate",
        tostring(SAMPLE_RATE),
        "--channels",
        "1",
        "--format",
        "s16",
        "-",
    }, {
        stdout = function(_, data)
            if data then
                s.vad.feed(data)
            end
        end,
    }, process_exited(s, "pw-record"))
    notify(rewrite_speech and "on, rewriting each piece; <M-V> turns it off" or "on; <M-v> turns it off")
end

-- Stops listening; the pieces still queued are transcribed and finalized, then the server exits.
function M.disable()
    local s = session
    if not s or s.stopping then
        return
    end
    assert(s.recorder, "disable: no recorder to stop")
    assert(s.vad, "disable: no detector to flush")
    s.stopping = true
    s.recorder:kill(SIGTERM)
    s.vad.flush()
    notify("finishing")
    vim.schedule(function()
        process_next(s)
    end)
    -- a request that never answers must not keep the session alive
    vim.defer_fn(function()
        if session == s then
            M.abort()
        end
    end, STOP_TIMEOUT_MS)
end

-- Ends the session now, the queue and any open request dropped; the pieces already in the buffer stay.
function M.abort()
    local s = session
    if not s then
        return
    end
    assert(s.recorder, "abort: no recorder to stop")
    s.stopping = true
    s.queue = {}
    s.busy = false
    s.recorder:kill(SIGTERM)
    finish_stop(s)
    assert(session == nil, "abort: the session is still there")
end

function M.toggle(rewrite_speech)
    if session and session.stopping then
        notify("stopped without the last pieces", vim.log.levels.WARN)
        M.abort()
    elseif session then
        M.disable()
    else
        M.enable(rewrite_speech)
    end
end

function M.setup()
    assert(session == nil, "setup: runs before any session")
    vim.keymap.set({ "n", "i" }, "<M-v>", function()
        M.toggle(false)
    end, { desc = "Dictate: continuous dictation on/off" })
    vim.keymap.set({ "n", "i" }, "<M-V>", function()
        M.toggle(true)
    end, { desc = "Dictate: continuous dictation on/off, rewriting into the buffer's language" })
    local group = vim.api.nvim_create_augroup("dictate", { clear = true })
    -- an unloaded buffer takes its text along: nothing is left to finalize, and a rewrite still out has no place
    vim.api.nvim_create_autocmd("BufUnload", {
        group = group,
        callback = function(event)
            if session and session.buf == event.buf then
                session.open, session.held, session.unloaded = {}, {}, true
                M.abort()
            end
        end,
    })
    vim.api.nvim_create_autocmd("VimLeavePre", {
        group = group,
        callback = function()
            if session then
                session.recorder:kill(SIGTERM)
                stop_server(session)
            end
        end,
    })
end

return M
