-- 1.0.9
local home = os.getenv("HOME")
local name_file_path = home .. "/.yradio/tmp/nowplay"
local conf_file_path = home .. "/.config/streamrip.conf"

local station_name = "Recordings"
local output_dir = ""

local track_counter = 1
local last_safe_title = ""
local last_recorded_path = nil
local log_timer = nil
local initialized = false

-- Bestanden kleiner dan 25 KB (ca. 1-2 sec audio) zijn dubbele metadata-updates en worden vervangen
local MIN_VALID_BYTES = 25 * 1024

-- Apply libcurl buffer limit on mpv 0.42+ (safely ignored on 0.41)
if mp.get_property("options/curl-buffer-size") ~= nil then
    mp.set_property("options/curl-buffer-size", "32KiB")
end

mp.set_property("term-status-msg", "")

local function get_file_size(path)
    if not path then return 0 end
    local f = io.open(path, "rb")
    if not f then return 0 end
    local size = f:seek("end")
    f:close()
    return size or 0
end

function on_metadata_change(name, title)
    if not title or title == "" then return end

    local final_filename = title
    local lower_title = title:lower()
    local icy_name = (mp.get_property("metadata/by-key/icy-name") or ""):lower()

    local is_generic =
        lower_title == "stream" or
        lower_title == "live" or
        lower_title == "unknown" or
        lower_title:find("^https?://") or                      -- elke directe stream-URL
        lower_title:find("%.[a-z0-9]+$") or                    -- bestandsnamen zoals .mp3, .aac, .m3u8, .pls
        lower_title:find("radiobrowser") or
        lower_title:find("icecast") or
        lower_title:find("shoutcast") or
        (icy_name ~= "" and lower_title == icy_name)           -- station zendt alleen zijn eigen naam uit

    if is_generic then
        final_filename = station_name
    end

    -- Maak de titel schoon (inclusief backticks ` en dubbele underscores)
    local safe_title = final_filename:gsub("[%c%?%*\\/<>|\"':]", "_"):gsub("_+", "_"):gsub("^[%s_]+", ""):gsub("[%.%s_]+$", "")

    if safe_title == "" or safe_title == last_safe_title then return end
    last_safe_title = safe_title

    -- Vervang het vorige bestand stilzwijgend als het onder de 25 KB is gebleven
    if last_recorded_path and track_counter > 1 then
        mp.set_property("stream-record", "")
        local prev_size = get_file_size(last_recorded_path)

        if prev_size < MIN_VALID_BYTES then
            os.remove(last_recorded_path)
            track_counter = track_counter - 1
        end
    end

local ext = mp.get_property("file-format")
local codec = mp.get_property("audio-codec-name") or mp.get_property("audio-params/codec")

if ext == "hls" or ext == "lavf" or not ext or ext == "" then
    if codec == "aac" then
        ext = "aac"
    elseif codec == "mp3" then
        ext = "mp3"
    elseif codec == "vorbis" or codec == "opus" then
        ext = "ogg"
    elseif codec == "flac" then
        ext = "flac"
    else
        ext = "ts"
    end
end

    local current_num = track_counter
    local numbered_title = string.format("%03d - %s", current_num, safe_title)
    local full_path = output_dir .. numbered_title .. "." .. ext

    if not mp.set_property("stream-record", full_path) then
        mp.set_property("record-file", full_path)
    end

    last_recorded_path = full_path
    track_counter = track_counter + 1

    -- Annuleer eventuele vorige log-timer en print pas als dit bestand definitief doorloopt
    if log_timer then
        log_timer:kill()
    end

    log_timer = mp.add_timeout(2.5, function()
        if last_recorded_path == full_path then
            print(" Recording [" .. string.format("%03d", current_num) .. "] (" .. ext .. ") -> " .. full_path)
        end
    end)
end

local function start_ripping_after_delay()
    if initialized then return end
    initialized = true

    print(" Initialising... ")

    local file = io.open(name_file_path, "r")
    if file then
        local first_line = file:read("*l")
        file:close()
        if first_line and first_line ~= "" then
            station_name = first_line:gsub("^%s*(.-)%s*$", "%1"):gsub("[%c%?%*\\/<>|\"':]", "_")
        end
    end

    local base_dir = home
    local conf_file = io.open(conf_file_path, "r")
    if conf_file then
        local conf_line = conf_file:read("*l")
        conf_file:close()
        if conf_line and conf_line ~= "" then
            local cleaned_path = conf_line:gsub("^%s*(.-)%s*$", "%1"):gsub("/+$", "")
            if cleaned_path ~= "" then
                base_dir = cleaned_path
            end
        end
    end

    output_dir = base_dir .. "/" .. station_name .. "/"

    mp.command_native({
        name = "subprocess",
        args = { "mkdir", "-p", output_dir },
        playback_only = false
    })

    -- Luister naar filtered-metadata (ICY-tags)
    mp.observe_property("filtered-metadata", "native", function(_, meta)
        if meta then
            local title = meta["icy-title"] or meta["title"] or meta["StreamTitle"]
            if title then
                on_metadata_change("metadata", title)
            end
        end
    end)

    -- Veilige fallback voor streams die alleen media-title gebruiken (bijv. HLS)
    mp.observe_property("media-title", "string", on_metadata_change)

    -- Vangnet: als een stream na 2 seconden helemaal geen metadata of titel heeft gestuurd,
    -- start dan alsnog de opname onder de stationsnaam.
    mp.add_timeout(2.0, function()
        if not last_recorded_path then
            on_metadata_change("fallback", station_name)
        end
    end)
end

print(" Waiting... ")
mp.register_event("file-loaded", function()
    mp.add_timeout(0.5, start_ripping_after_delay)
end)

