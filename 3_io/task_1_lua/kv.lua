#!/usr/bin/env lua

-- KV Store with journaling and coroutines
-- Lua 5.3+ required for string.pack/unpack

local MAGIC = "KVL1"
local OP_PUT = 1
local OP_DEL = 2

-- CRC32 implementation (polynomial 0xEDB88320)
local crc32_table = {}

local function init_crc32_table()
    for i = 0, 255 do
        local crc = i
        for j = 1, 8 do
            if crc & 1 == 1 then
                crc = (crc >> 1) ~ 0xEDB88320
            else
                crc = crc >> 1
            end
        end
        crc32_table[i] = crc
    end
end

local function crc32(data)
    local crc = 0xFFFFFFFF
    for i = 1, #data do
        local byte = string.byte(data, i)
        local index = (crc ~ byte) & 0xFF
        crc = (crc >> 8) ~ crc32_table[index]
    end
    return crc ~ 0xFFFFFFFF
end

-- Initialize CRC32 table
init_crc32_table()

-- KV Store
local KVStore = {}
KVStore.__index = KVStore

local function shell_path(path)
    return "'" .. path:gsub("'", "'\\''") .. "'"
end

function KVStore.new(data_dir)
    local self = setmetatable({}, KVStore)
    self.data_dir = data_dir
    self.log_path = data_dir .. "/store.log"
    self.store = {}  -- in-memory hash table for O(1) access

    -- Create data directory if not exists
    assert(os.execute("mkdir -p -- " .. shell_path(data_dir)), "cannot create data directory")

    -- Recover from log
    self:recover()

    return self
end

function KVStore:read_record(f)
    local magic = f:read(4)
    if not magic then
        return nil
    end
    if #magic < 4 then
        return nil, "truncated"
    end

    if magic ~= MAGIC then
        return nil, "invalid magic"
    end

    local op_byte = f:read(1)
    if not op_byte then
        return nil, "truncated"
    end
    local op = string.byte(op_byte)

    local lens = f:read(8)
    if not lens or #lens < 8 then
        return nil, "truncated"
    end

    local key_len, val_len = string.unpack(">I4>I4", lens)

    local key = f:read(key_len)
    if not key or #key < key_len then
        return nil, "truncated"
    end

    local value = ""
    if val_len > 0 then
        value = f:read(val_len)
        if not value or #value < val_len then
            return nil, "truncated"
        end
    end

    local crc_bytes = f:read(4)
    if not crc_bytes or #crc_bytes < 4 then
        return nil, "truncated"
    end

    local stored_crc = string.unpack(">I4", crc_bytes)

    -- Verify CRC
    local record_data = magic .. op_byte .. lens .. key .. value
    local computed_crc = crc32(record_data)

    if stored_crc ~= computed_crc then
        return nil, "crc mismatch"
    end

    return {op = op, key = key, value = value}
end

-- Coroutine-based log iterator
function KVStore:log_iterator()
    return coroutine.wrap(function()
        local f = io.open(self.log_path, "rb")
        if not f then
            return
        end

        while true do
            local record, err = self:read_record(f)
            if not record then
                break
            end
            coroutine.yield(record)
        end

        f:close()
    end)
end

function KVStore:recover()
    local f = io.open(self.log_path, "rb")
    if not f then
        return
    end

    local valid_size = 0
    while true do
        local record, err = self:read_record(f)

        if not record then
            -- Truncate file to last valid position
            f:close()
            if err then
                local truncate_cmd = string.format("truncate -s %d -- %s", valid_size, shell_path(self.log_path))
                assert(os.execute(truncate_cmd), "cannot recover log")
            end
            break
        end

        -- Update in-memory store
        if record.op == OP_PUT then
            self.store[record.key] = record.value
        elseif record.op == OP_DEL then
            self.store[record.key] = nil
        end

        valid_size = f:seek()
    end
end

function KVStore:append_record(op, key, value)
    value = value or ""

    local op_byte = string.char(op)
    local lens = string.pack(">I4>I4", #key, #value)
    local record_data = MAGIC .. op_byte .. lens .. key .. value
    local crc = crc32(record_data)
    local crc_bytes = string.pack(">I4", crc)

    local f = io.open(self.log_path, "ab")
    if not f then
        return false, "cannot open log"
    end

    f:write(record_data)
    f:write(crc_bytes)
    f:close()

    return true
end

function KVStore:put(key, value)
    self:append_record(OP_PUT, key, value)
    self.store[key] = value
end

function KVStore:get(key)
    return self.store[key]
end

function KVStore:delete(key)
    self:append_record(OP_DEL, key, "")
    self.store[key] = nil
end

function KVStore:list()
    local keys = {}
    for k, _ in pairs(self.store) do
        table.insert(keys, k)
    end
    table.sort(keys)
    return keys
end

function KVStore:compact()
    local temp_path = self.log_path .. ".tmp"
    local old_count = 0
    local new_count = 0

    -- Count old records
    for _ in self:log_iterator() do
        old_count = old_count + 1
    end

    -- Write only current state
    local f = io.open(temp_path, "wb")
    if not f then
        return false, "cannot create temp file"
    end

    -- Write current keys
    for key, value in pairs(self.store) do
        local op_byte = string.char(OP_PUT)
        local lens = string.pack(">I4>I4", #key, #value)
        local record_data = MAGIC .. op_byte .. lens .. key .. value
        local crc = crc32(record_data)
        local crc_bytes = string.pack(">I4", crc)

        f:write(record_data)
        f:write(crc_bytes)

        new_count = new_count + 1
    end

    f:close()

    -- Replace old log
    if not os.rename(temp_path, self.log_path) then
        return false, "cannot replace log"
    end

    return true, old_count, new_count
end

function KVStore:check()
    local total = 0
    local valid = 0
    local errors = {}

    for record in self:log_iterator() do
        total = total + 1
        if record then
            valid = valid + 1
        end
    end

    return {total = total, valid = valid, errors = errors}
end

-- CLI
local function parse_args(args)
    local config = {
        data_dir = "./data",
        script = nil,
        trace = nil
    }

    local i = 1
    while i <= #args do
        if args[i] == "--data" then
            config.data_dir = args[i + 1]
            i = i + 2
        elseif args[i] == "--script" then
            config.script = args[i + 1]
            i = i + 2
        elseif args[i] == "--trace" then
            config.trace = args[i + 1]
            i = i + 2
        else
            i = i + 1
        end
    end

    return config
end

local function execute_command(store, line)
    local parts = {}
    for part in line:gmatch("%S+") do
        table.insert(parts, part)
    end

    if #parts == 0 then
        return true
    end

    local cmd = parts[1]:upper()

    if cmd == "PUT" then
        if #parts < 3 then
            print("Error: PUT requires key and value")
            return true
        end
        local key = parts[2]
        local value = table.concat(parts, " ", 3)
        store:put(key, value)
        print("OK")

    elseif cmd == "GET" then
        if #parts < 2 then
            print("Error: GET requires key")
            return true
        end
        local key = parts[2]
        local value = store:get(key)
        if value then
            print(value)
        else
            print("nil")
        end

    elseif cmd == "DEL" then
        if #parts < 2 then
            print("Error: DEL requires key")
            return true
        end
        local key = parts[2]
        store:delete(key)
        print("OK")

    elseif cmd == "LIST" then
        local keys = store:list()
        for _, key in ipairs(keys) do
            print(key)
        end

    elseif cmd == "COMPACT" then
        local ok, old_count, new_count = store:compact()
        if ok then
            print(string.format("Compacted: %d -> %d records", old_count, new_count))
        else
            print("Error: compaction failed")
        end

    elseif cmd == "CHECK" then
        local result = store:check()
        print(string.format("Total: %d, Valid: %d", result.total, result.valid))

    elseif cmd == "QUIT" then
        return false

    else
        print("Unknown command: " .. cmd)
    end

    return true
end

local function main()
    local config = parse_args(arg)
    local store = KVStore.new(config.data_dir)

    if config.script then
        -- Script mode
        local f = io.open(config.script, "r")
        if not f then
            print("Error: cannot open script file")
            return 1
        end

        for raw_line in f:lines() do
            local line = raw_line:match("^%s*(.-)%s*$")
            if #line > 0 and not line:match("^#") then
                print("> " .. line)
                if not execute_command(store, line) then
                    break
                end
            end
        end
        f:close()
    else
        -- Interactive mode
        while true do
            io.write("> ")
            io.flush()
            local line = io.read()
            if not line then
                break
            end

            if not execute_command(store, line) then
                break
            end
        end
    end

    return 0
end

-- Run
os.exit(main())
