-- app -> app.<key> -> app.<key>.out -> device: obs captures the app at full level, .out carries volume and route

PREFIX = "app."
OUT_SUFFIX = ".out"
-- every loopback's .out, as a node.name glob
OUT_PATTERN = PREFIX .. "*" .. OUT_SUFFIX
STATE_NAME = "app-loopback"
STATE_LISTEN = "listen."
STATE_OWN = "own."
STATE_SEEN = "seen."
-- dotted, like every other bookkeeping key: the start loop treats a dotless key as an app
STATE_EPOCH = "state.epoch"
-- own-level records unclaimed for this many starts are dropped
OWN_EPOCHS_KEPT = 2
-- apps silent for this many starts lose their loopback
APP_EPOCHS_KEPT = 20
LISTEN_KEY = "dot.obs-listen"
OBS_BINARY = "obs"
-- a browser source that does not route its audio through obs (the "... For Me" alerts) plays from cef's own process
OBS_BROWSER_BINARY = "obs-browser-page"
SETTLE_MS = 300
RETRY_MS = 100
RETRY_COUNT_MAX = 20
VOLUME_FULL = 1.0
RELEASE_TIMEOUT_MS = 3000

-- the start loop takes every key without a dot as an app's
for _, mark in ipairs({ STATE_LISTEN, STATE_OWN, STATE_SEEN, STATE_EPOCH }) do
    assert(mark:find(".", 1, true), "app-loopback: a loopback would be made for the bookkeeping key " .. mark)
    assert(mark:sub(1, #PREFIX) ~= PREFIX, "app-loopback: the bookkeeping key " .. mark .. " reads as a node's name")
end
assert(OWN_EPOCHS_KEPT < APP_EPOCHS_KEPT, "app-loopback: an app is forgotten before its streams' levels")
assert(OWN_EPOCHS_KEPT > 0, "app-loopback: the levels a stop recorded are dropped by the next start")
assert(RETRY_COUNT_MAX > 0, "app-loopback: a loopback that takes a moment is never attached to")
assert(SETTLE_MS < RELEASE_TIMEOUT_MS, "app-loopback: the stop is over before a stream settles")
assert(OBS_BINARY ~= OBS_BROWSER_BINARY, "app-loopback: obs's browser sources would pass as obs listening")

args = ...
release = args ~= nil and args:parse().release == true
state = State(STATE_NAME)
known = state:load()
loopbacks = {}
installed = false

nodes_om = ObjectManager({ Interest({ type = "node" }) })
metadata_om = ObjectManager({ Interest({ type = "metadata", Constraint({ "metadata.name", "=", "default" }) }) })
links_om = ObjectManager({ Interest({ type = "link" }) })
clients_om = ObjectManager({
    Interest({ type = "client", Constraint({ "application.process.binary", "=", OBS_BINARY, type = "pw" }) }),
})

-- The loopback key of a stream, nil for one that keeps its route: its own target, a notification, a filter or loopback.
function stream_key(props)
    assert(props, "stream_key: a node without properties")
    -- obs's monitoring and its browser sources' own playback are for the streamer's ears: never muted with loopbacks
    local binary = props["application.process.binary"]

    if
        props["node.link-group"]
        or props["stream.monitor"] == "true"
        or props["target.object"]
        or props["node.target"]
        or props["media.role"] == "Notification"
        or binary == OBS_BINARY
        or binary == OBS_BROWSER_BINARY
    then
        return nil
    end

    local name = props["application.name"] or binary or props["node.name"]
    if not name then
        return nil
    end

    local key = name:lower():gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
    if key == "" then
        return nil
    end

    assert(not key:find(".", 1, true), "stream_key: " .. key .. " would pass as a bookkeeping key")
    assert(not key:find("%s"), "stream_key: a blank in " .. key .. " splits its record")
    assert(key == key:lower(), "stream_key: one app has two loopbacks by " .. key)
    return key, name
end

function out_key(node)
    local name = node.properties["node.name"] or ""

    if name:sub(1, #PREFIX) ~= PREFIX or name:sub(-#OUT_SUFFIX) ~= OUT_SUFFIX then
        return nil
    end

    return name:sub(#PREFIX + 1, -#OUT_SUFFIX - 1)
end

assert(
    out_key({ properties = { ["node.name"] = PREFIX .. "x" .. OUT_SUFFIX } }) == "x",
    "out_key: does not read back the name loopback_create gives"
)
assert(not out_key({ properties = { ["node.name"] = PREFIX .. "x" } }), "out_key: takes an app's sink as its output")
assert(not out_key({ properties = {} }), "out_key: takes a node without a name")

function loopback_create(key, name)
    if loopbacks[key] then
        return
    end
    assert(key ~= "", "loopback_create: " .. PREFIX .. " and " .. OUT_SUFFIX .. " without an app between them")
    assert(not key:find(".", 1, true), "loopback_create: " .. key .. " is no app's key")
    assert(name, "loopback_create: no name for " .. key)
    local channels = Json.Array({ "FL", "FR" })

    local args = Json.Object({
        -- distinct from the app: port aliases are "<description>:<port>", and pw-link resolves those
        ["node.description"] = name .. " (system)",
        ["audio.position"] = channels,
        ["capture.props"] = Json.Object({
            ["node.name"] = PREFIX .. key,
            ["media.name"] = PREFIX .. key,
            ["media.class"] = "Audio/Sink",
            ["audio.position"] = channels,
        }),
        -- passive like the eq's output, so an idle loopback lets the device suspend
        ["playback.props"] = Json.Object({
            ["node.name"] = PREFIX .. key .. OUT_SUFFIX,
            ["media.name"] = PREFIX .. key .. OUT_SUFFIX,
            ["node.passive"] = true,
            ["audio.position"] = channels,
        }),
    })

    loopbacks[key] = LocalModule("libpipewire-module-loopback", args:get_data(), {})

    if known[key] ~= name then
        known[key] = name
        state:save_after_timeout(known)
    end

    Log.info("loopback " .. PREFIX .. key .. " for " .. name)
end

function node_find(name)
    assert(name, "node_find: without a name every node matches")
    return nodes_om:lookup({ Constraint({ "node.name", "=", name }) })
end

function node_get(id)
    assert(id, "node_get: without an id every node matches")
    return nodes_om:lookup({ Constraint({ "bound-id", "=", id, type = "gobject" }) })
end

-- A target.object value, an object.serial or a node.name, as the node it names; nil for a node gone since.
function target_node(value)
    if not value or value == "-1" then
        return nil
    end
    return nodes_om:lookup({ Constraint({ "object.serial", "=", value, type = "pw-global" }) }) or node_find(value)
end

function link_contains(output_id, input_id)
    assert(output_id, "link_contains: any output would do")
    assert(input_id, "link_contains: any input would do")
    assert(output_id ~= input_id, "link_contains: node " .. output_id .. " linked to itself")
    return links_om:lookup({
        Constraint({ "link.output.node", "=", output_id, type = "pw-global" }),
        Constraint({ "link.input.node", "=", input_id, type = "pw-global" }),
    }) ~= nil
end

function retry(fn, retries, label)
    assert(retries >= 0, "retry: " .. label .. " counts from " .. retries)
    assert(retries <= RETRY_COUNT_MAX, "retry: " .. label .. " went on after giving up")
    if retries >= RETRY_COUNT_MAX then
        Log.warning("gave up " .. label .. " after " .. RETRY_COUNT_MAX .. " retries")
        return
    end

    Core.timeout_add(RETRY_MS, function()
        fn(retries + 1)
        return false
    end)
end

-- A node's Props as { levels = per channel volume times the master volume, mute = bool }.
function level_get(node, fn)
    assert(node, "level_get: no node to read")
    assert(fn, "level_get: nobody takes the level")
    node:enum_params("Props", function(it, err)
        if err then
            Log.warning(
                "reading the Props of " .. (node.properties["node.name"] or "?") .. " failed: " .. tostring(err)
            )
            return
        end

        for p in it:iterate() do
            local props = p:parse().properties
            if props and props.channelVolumes then
                local levels = {}
                for i, v in ipairs(props.channelVolumes) do
                    levels[i] = v * (props.volume or VOLUME_FULL)
                end
                fn({ levels = levels, mute = props.mute == true })
                return
            end
        end
    end)
end

function level_set(node, levels, mute)
    assert(type(mute) == "boolean", "level_set: mute is " .. tostring(mute) .. ", the Props would keep the old one")
    local list = { "Spa:Float" }

    for _, v in ipairs(levels) do
        assert(v >= 0, "level_set: a volume of " .. v)
        table.insert(list, v)
    end
    assert(#list == #levels + 1, "level_set: " .. #list - 1 .. " volumes for " .. #levels .. " channels")

    node:set_param(
        "Props",
        Pod.Object({
            "Spa:Pod:Object:Param:Props",
            "Props",
            volume = VOLUME_FULL,
            mute = mute,
            channelVolumes = Pod.Array(list),
        })
    )
end

function level_mean(levels)
    local sum = 0

    for _, v in ipairs(levels) do
        sum = sum + v
    end

    local mean = #levels > 0 and sum / #levels or VOLUME_FULL
    assert(mean >= 0, "level_mean: " .. mean .. " cannot be set back")
    return mean
end

function level_scale(levels, factor)
    assert(factor >= 0, "level_scale: by " .. factor .. " turns a volume negative")
    local scaled = {}

    for i, v in ipairs(levels) do
        scaled[i] = v * factor
    end

    assert(#scaled == #levels, "level_scale: a channel got lost")
    return scaled
end

function level_fill(levels, value)
    assert(value, "level_fill: no level for the channels, a stream would keep the loopback's")
    local filled = {}

    for i in ipairs(levels) do
        filled[i] = value
    end

    assert(#filled == #levels, "level_fill: a channel got lost")
    return filled
end

function mute_set(node, mute)
    assert(type(mute) == "boolean", "mute_set: mute is " .. tostring(mute) .. ", the node would keep its own")
    node:set_param("Props", Pod.Object({ "Spa:Pod:Object:Param:Props", "Props", mute = mute }))
end

-- "<key> <epoch> <loopback level> <own level>..." per key and node name; not media.name, a player sets it per track.
function own_mark(props, key)
    assert(not key:find(".", 1, true), "own_mark: " .. key .. " runs into the node's name")
    return STATE_OWN .. key .. "." .. (props["node.name"] or "")
end

function own_parse(record)
    local fields = {}

    for field in (record or ""):gmatch("%S+") do
        fields[#fields + 1] = field
    end

    if #fields < 4 then
        return nil
    end

    local owns = {}
    for i = 4, #fields do
        owns[#owns + 1] = tonumber(fields[i])
    end
    -- a damaged record: the state file is the user's
    if #owns == 0 then
        return nil
    end
    assert(#owns <= #fields - 3, "own_parse: more levels than the record has")

    return { key = fields[1], epoch = tonumber(fields[2]) or 0, loop = tonumber(fields[3]) or VOLUME_FULL, owns = owns }
end

function own_format(record)
    assert(#record.owns > 0, "own_format: own_parse drops a record without a level")
    assert(not record.key:find("%s"), "own_format: own_parse splits the key " .. record.key)
    local owns = {}

    for i, own in ipairs(record.owns) do
        owns[i] = tostring(own)
    end

    local text = record.key .. " " .. record.epoch .. " " .. record.loop .. " " .. table.concat(owns, " ")
    local back = own_parse(text)
    assert(back, "own_format: own_parse cannot read " .. text)
    assert(#back.owns == #record.owns, "own_format: a stream's level is missing in " .. text)
    return text
end

function epoch_current()
    return tonumber(known[STATE_EPOCH]) or 0
end

-- each start is a new epoch; records older than OWN_EPOCHS_KEPT starts go
function epoch_advance()
    local epoch = epoch_current() + 1
    local changes = {}

    for mark, value in pairs(known) do
        if mark:sub(1, #STATE_OWN) == STATE_OWN then
            local record = own_parse(value)
            if not record or record.epoch < epoch - OWN_EPOCHS_KEPT then
                changes[mark] = false
            end
        elseif not mark:find(".", 1, true) then
            local seen = tonumber(known[STATE_SEEN .. mark])
            if seen == nil then
                changes[STATE_SEEN .. mark] = tostring(epoch)
            elseif seen < epoch - APP_EPOCHS_KEPT then
                changes[mark] = false
                changes[STATE_SEEN .. mark] = false
            end
        end
    end

    -- applied after the walk: a table must not grow while pairs() walks it
    assert(changes[STATE_EPOCH] == nil, "epoch_advance: the epoch aged like a record")
    for mark, value in pairs(changes) do
        known[mark] = value or nil
    end

    known[STATE_EPOCH] = tostring(epoch)
    assert(epoch_current() == epoch, "epoch_advance: " .. epoch .. " reads back as " .. epoch_current())
    state:save_after_timeout(known)
end

-- A recorded stream hands its level back to the loopback once it plays; others keep their own.
function level_reclaim(stream_id, sink_id, out_id, retries)
    assert(stream_id ~= out_id, "level_reclaim: the loopback handed its level to itself")
    assert(sink_id ~= out_id, "level_reclaim: one node for both ends of the loopback")
    local stream, out = node_get(stream_id), node_get(out_id)
    if not (stream and out) then
        return
    end

    local key = stream_key(stream.properties)
    if not key then
        return
    end

    local mark = own_mark(stream.properties, key)
    local record = own_parse(known[mark])
    if not record or record.key ~= key then
        return
    end

    if not link_contains(stream_id, sink_id) then
        retry(function(r)
            level_reclaim(stream_id, sink_id, out_id, r)
        end, retries, "reclaiming the level of " .. stream.properties["node.name"])
        return
    end

    -- each stream of that name takes one own level; the loopback gets the level the stop recorded, the same for all
    local own = table.remove(record.owns, 1)
    assert(own, "level_reclaim: a record without a level for " .. mark)
    known[mark] = #record.owns > 0 and own_format(record) or nil
    state:save_after_timeout(known)

    level_get(stream, function(handed)
        level_get(out, function(loop)
            level_set(out, level_fill(loop.levels, record.loop), handed.mute)
            level_set(stream, level_fill(handed.levels, own), false)
            Log.info("gave the level of " .. stream.properties["node.name"] .. " back to its loopback")
        end)
    end)
end

function stream_attach(id, retries, reclaim)
    assert(type(reclaim) == "boolean", "stream_attach: reclaim is " .. tostring(reclaim))
    local stream = node_get(id)
    if not stream then
        return
    end

    local key = stream_key(stream.properties)
    if not key then
        return
    end

    local sink = node_find(PREFIX .. key)
    local out = node_find(PREFIX .. key .. OUT_SUFFIX)
    local metadata = metadata_om:lookup()

    if not (sink and out and metadata) then
        retry(function(r)
            stream_attach(id, r, reclaim)
        end, retries, "attaching " .. (stream.properties["node.name"] or key) .. " to " .. PREFIX .. key)
        return
    end

    assert(sink["bound-id"] ~= id, "stream_attach: " .. key .. "'s sink attached to itself")
    local serial = sink.properties["object.serial"]
    local current = metadata:find(id, "target.object")

    if current ~= serial and current ~= sink.properties["node.name"] then
        local target = target_node(current)
        local target_name = target and target.properties["node.name"] or ""
        if target and target_name:sub(1, #PREFIX) ~= PREFIX then
            metadata:set(out["bound-id"], "target.object", "Spa:Id", target.properties["object.serial"])
        end
        metadata:set(id, "target.object", "Spa:Id", serial)
    end

    if reclaim then
        level_reclaim(id, sink["bound-id"], out["bound-id"], 0)
    end
end

-- A recording stream never captures from an app's loopback: wireplumber can save one as an alsa mic client's target.
function input_unloop(id)
    assert(id ~= 0, "input_unloop: subject 0 holds the metadata of the core")
    local metadata = metadata_om:lookup()
    if not metadata then
        return
    end

    local target = target_node(metadata:find(id, "target.object"))
    local name = target and target.properties["node.name"] or ""

    if name:sub(1, #PREFIX) == PREFIX then
        metadata:set(id, "target.object", nil, nil)
    end
end

function listen_active()
    local metadata = metadata_om:lookup()
    return metadata ~= nil and metadata:find(0, LISTEN_KEY) ~= nil and clients_om:lookup() ~= nil
end

-- Mutes every loopback while obs listens; only the ones muted here are recorded, so a user's own mute stays.
function listen_apply()
    assert(not release, "listen_apply: a stop unmutes the loopbacks, muting one would outlive it")
    local active = listen_active()

    for node in nodes_om:iterate({ Constraint({ "node.name", "matches", OUT_PATTERN }) }) do
        local mark = STATE_LISTEN .. out_key(node)

        if not active and known[mark] then
            mute_set(node, false)
            known[mark] = nil
            state:save_after_timeout(known)
        elseif active and not known[mark] then
            level_get(node, function(loop)
                if not loop.mute and listen_active() and not known[mark] then
                    mute_set(node, true)
                    known[mark] = "true"
                    state:save_after_timeout(known)
                end
            end)
        end
    end
end

-- Stop: streams take loopback level times their own, loopbacks go to full, own levels recorded.
function release_all()
    local pending = 0

    local function done()
        assert(pending > 0, "release_all: a node answered after the state was saved")
        pending = pending - 1
        if pending == 0 then
            state:save(known)
            Core.sync(function()
                Core.quit()
            end)
        end
    end

    assert(release, "release_all: the running script would hand every level away")
    pending = 1

    for out in nodes_om:iterate({ Constraint({ "node.name", "matches", OUT_PATTERN }) }) do
        local key = out_key(out)
        local sink = node_find(PREFIX .. key)
        if sink then
            pending = pending + 1
            level_get(out, function(loop)
                local listened = known[STATE_LISTEN .. key] ~= nil
                local mute = loop.mute and not listened
                local level = level_mean(loop.levels)
                local handed = false

                local into_sink = {
                    Constraint({ "link.input.node", "=", sink["bound-id"], type = "pw-global" }),
                }

                -- one link per channel: each stream once
                local seen = {}

                for link in links_om:iterate(into_sink) do
                    local stream_id = tonumber(link.properties["link.output.node"])
                    local stream = not seen[stream_id] and node_get(stream_id) or nil
                    seen[stream_id] = true

                    -- only the app's own streams: another loopback's .out or the eq's output can be linked in too
                    if stream and not stream.properties["node.link-group"] then
                        handed = true
                        pending = pending + 1
                        level_get(stream, function(own)
                            local mark = own_mark(stream.properties, key)
                            local record = own_parse(known[mark])

                            if not record or record.epoch ~= epoch_current() then
                                record = { key = key, epoch = epoch_current(), loop = level, owns = {} }
                            end

                            record.owns[#record.owns + 1] = level_mean(own.levels)
                            known[mark] = own_format(record)
                            level_set(stream, level_scale(own.levels, level), mute)
                            done()
                        end)
                    end
                end

                if handed then
                    level_set(out, level_fill(loop.levels, VOLUME_FULL), false)
                elseif listened then
                    mute_set(out, false)
                end

                known[STATE_LISTEN .. key] = nil
                done()
            end)
        end
    end

    done()
end

if release then
    nodes_om:connect("installed", function()
        Core.sync(release_all)
    end)

    Core.timeout_add(RELEASE_TIMEOUT_MS, function()
        -- an unreadable node keeps pending above 0, so done() never saves; save here or the next start cannot reclaim
        state:save(known)
        Core.quit()
        return false
    end)

    links_om:activate()
    nodes_om:activate()

    return
end

metadata_om:connect("object-added", function(_, metadata)
    metadata:connect("changed", function(_, subject, key)
        if subject == 0 and key == LISTEN_KEY then
            listen_apply()
            return
        end

        if key ~= "target.object" or not installed then
            return
        end

        local node = node_get(subject)
        if node and node.properties["media.class"] == "Stream/Input/Audio" then
            input_unloop(subject)
            return
        end

        if node and node.properties["media.class"] == "Stream/Output/Audio" and stream_key(node.properties) then
            stream_attach(subject, 0, false)
        end
    end)

    listen_apply()
end)
clients_om:connect("object-added", listen_apply)
clients_om:connect("object-removed", listen_apply)

nodes_om:connect("object-added", function(_, node)
    if out_key(node) then
        listen_apply()
        return
    end

    if node.properties["media.class"] == "Stream/Input/Audio" then
        local id = node["bound-id"]
        Core.timeout_add(SETTLE_MS, function()
            input_unloop(id)
            return false
        end)
        return
    end

    if node.properties["media.class"] ~= "Stream/Output/Audio" then
        return
    end

    local key, name = stream_key(node.properties)
    if not key then
        return
    end

    loopback_create(key, name)
    local epoch = tostring(epoch_current())

    if known[STATE_SEEN .. key] ~= epoch then
        known[STATE_SEEN .. key] = epoch
        state:save_after_timeout(known)
    end

    local id = node["bound-id"]
    if not installed then
        stream_attach(id, 0, true)
        return
    end

    -- state-stream restores the target at node-added; act after it
    Core.timeout_add(SETTLE_MS, function()
        stream_attach(id, 0, true)
        return false
    end)
end)

nodes_om:connect("installed", function()
    installed = true
    listen_apply()
end)

epoch_advance()

for key, name in pairs(known) do
    if not key:find(".", 1, true) then
        loopback_create(key, name)
    end
end

links_om:activate()
clients_om:activate()
metadata_om:activate()
nodes_om:activate()
