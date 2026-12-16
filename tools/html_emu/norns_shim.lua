-- NORNS VIRTUEL : environnement minimal dans lequel tourne le VRAI script TEAMMATE.POTO, dans le navigateur.
-- Reecrit pour l'emulateur (aucun code norns d'origine). Les fonctions materielles (_JS) sont fournies par la page :
-- ecran -> canvas, softcut -> AudioWorklet, polls -> analyse micro, MIDI -> WebMIDI, fichiers -> IndexedDB.
local J = _JS
_JS = nil

-- ---------------------------------------------------------------- compat Lua 5.3 du norns (mathlib 5.2)
math.pow   = math.pow   or function(a, b) return a ^ b end
math.log10 = math.log10 or function(x) return math.log(x, 10) end
math.tanh  = math.tanh  or function(x)
  if x > 20 then return 1.0 elseif x < -20 then return -1.0 end
  local e = math.exp(2 * x) ; return (e - 1) / (e + 1)
end
math.cosh  = math.cosh  or function(x) return (math.exp(x) + math.exp(-x)) / 2 end
math.sinh  = math.sinh  or function(x) return (math.exp(x) - math.exp(-x)) / 2 end
math.ldexp = math.ldexp or function(m, e) return m * 2.0 ^ e end
unpack     = unpack     or table.unpack

-- ---------------------------------------------------------------- console (maiden)
print = function(...)
  local t = table.pack(...)
  for i = 1, t.n do t[i] = tostring(t[i]) end
  J.log(table.concat(t, "\t"))
end

-- ---------------------------------------------------------------- fichiers (disque virtuel du navigateur)
local function mkfile(path, mode, content)
  local f = { _p = path, _m = mode, _s = content or "", _i = 1, _w = {} }
  function f:read(fmt)
    fmt = fmt or "l"
    if type(fmt) == "string" then fmt = fmt:gsub("^%*", "") end
    if fmt == "a" then local r = self._s:sub(self._i) ; self._i = #self._s + 1 ; return r end
    if type(fmt) == "number" then
      if self._i > #self._s then return nil end
      local r = self._s:sub(self._i, self._i + fmt - 1) ; self._i = self._i + fmt ; return r
    end
    if self._i > #self._s then return nil end
    if fmt == "n" then
      local s, e = self._s:find("^%s*[-+]?%d*%.?%d+[eE]?[-+]?%d*", self._i)
      if not s then return nil end
      local r = tonumber(self._s:sub(s, e)) ; self._i = e + 1 ; return r
    end
    local nl = self._s:find("\n", self._i, true)
    local line
    if nl then line = self._s:sub(self._i, (fmt == "L") and nl or nl - 1) ; self._i = nl + 1
    else line = self._s:sub(self._i) ; self._i = #self._s + 1 end
    return line
  end
  function f:lines() return function() return self:read("l") end end
  function f:write(...)
    for _, x in ipairs({ ... }) do self._w[#self._w + 1] = tostring(x) end
    return self
  end
  function f:seek() return self._i - 1 end
  function f:flush() end
  function f:setvbuf() end
  function f:close()
    if self._m:find("[wa+]") then
      local base = self._m:find("a") and (J.fs_read(self._p) or "") or ""
      J.fs_write(self._p, base .. table.concat(self._w))
    end
    return true
  end
  return f
end

io = io or {}
io.open = function(path, mode)
  mode = mode or "r"
  if mode:find("r") and not mode:find("[wa+]") then
    local s = J.fs_read(path)
    if not s then return nil, path .. ": No such file or directory", 2 end
    return mkfile(path, mode, s)
  end
  return mkfile(path, mode)
end
io.popen  = function() return nil end      -- pas de shell dans le navigateur
io.write  = function(...) local t = {} ; for _, x in ipairs({ ... }) do t[#t + 1] = tostring(x) end ; J.log(table.concat(t)) end
io.lines  = function(path) local f = io.open(path) ; if not f then error(path .. ": No such file") end ; return f:lines() end
os.execute = function() return nil end      -- idem (scan WiFi, mkdir...)
os.remove  = function(path) return J.fs_remove(path) end
os.rename  = function() return nil end
os.getenv  = function() return nil end
os.exit    = function() end

-- ---------------------------------------------------------------- util
util = {}
function util.time() return J.time() end
function util.clamp(n, mn, mx) return math.min(mx, math.max(n, mn)) end
function util.file_exists(p) return J.fs_exists(p) end
function util.make_dir() end
function util.round(n, q) q = q or 1 ; return math.floor(n / q + 0.5) * q end
function util.round_up(n, q) q = q or 1 ; return math.ceil(n / q) * q end
function util.linlin(a, b, c, d, x) if x <= a then return c elseif x >= b then return d end ; return (x - a) / (b - a) * (d - c) + c end
function util.linexp(a, b, c, d, x) if x <= a then return c elseif x >= b then return d end ; return math.exp(math.log(d / c) * (x - a) / (b - a)) * c end
function util.explin(a, b, c, d, x) if x <= a then return c elseif x >= b then return d end ; return math.log(x / a) / math.log(b / a) * (d - c) + c end
function util.wrap(n, mn, mx) local y = mx - mn + 1 ; return ((n - mn) % y) + mn end
function util.trim_string_to_width(s) return s end
function util.dbamp(db) return 10.0 ^ (db / 20) end
function util.ampdb(a) return 20 * math.log(a, 10) end
function util.scandir() return {} end
function util.os_capture() return "" end
function util.acronym(s) return s end
function util.s_to_hms(s) local h = math.floor(s / 3600) ; local m = math.floor(s / 60) % 60 ; return string.format("%d:%02d:%02d", h, m, math.floor(s % 60)) end

-- ---------------------------------------------------------------- tab (sauvegarde de tables)
tab = {}
local function ser(v, ind, seen)
  local t = type(v)
  if t == "number" then
    if v ~= v then return "0/0" elseif v == math.huge then return "1/0" elseif v == -math.huge then return "-1/0" end
    if math.type(v) == "integer" then return tostring(v) end
    return string.format("%.17g", v)
  elseif t == "string" then return string.format("%q", v)
  elseif t == "boolean" then return tostring(v)
  elseif t == "table" then
    if seen[v] then return "nil" end
    seen[v] = true
    local parts = {}
    for k, x in pairs(v) do
      local tk, tx = type(k), type(x)
      if (tk == "number" or tk == "string" or tk == "boolean") and (tx == "number" or tx == "string" or tx == "boolean" or tx == "table") then
        parts[#parts + 1] = ind .. "  [" .. ser(k, "", seen) .. "] = " .. ser(x, ind .. "  ", seen)
      end
    end
    seen[v] = nil
    if #parts == 0 then return "{}" end
    return "{\n" .. table.concat(parts, ",\n") .. "\n" .. ind .. "}"
  end
  return "nil"
end
function tab.save(t, path) J.fs_write(path, "return " .. ser(t, "", {}) .. "\n") end
function tab.load(path)
  local s = J.fs_read(path) ; if not s then return nil end
  local f = load(s, "@" .. path, "t", {})
  if not f then return nil end
  local ok, r = pcall(f) ; if ok then return r end
end
function tab.print(t) for k, v in pairs(t) do print(k, v) end end
function tab.count(t) local n = 0 ; for _ in pairs(t) do n = n + 1 end ; return n end
function tab.contains(t, x) for _, v in pairs(t) do if v == x then return true end end ; return false end
function tab.key(t, x) for k, v in pairs(t) do if v == x then return k end end end

-- ---------------------------------------------------------------- clock (coroutines)
clock = { tempo = 120 }
local threads, nid, beat0, tbeat0 = {}, 0, 0, 0
local function beats_at(t) return beat0 + (t - tbeat0) * clock.tempo / 60 end
local function set_tempo(bpm)
  bpm = tonumber(bpm) ; if not bpm or bpm <= 0 then return end
  local now = J.time() ; beat0 = beats_at(now) ; tbeat0 = now
  clock.tempo = bpm ; J.tempo(bpm)
end
local function resume(id, ...)
  local th = threads[id] ; if not th then return end
  local ok, a, b, c = coroutine.resume(th.co, ...)
  if not ok then
    J.err("clock : " .. tostring(a) .. "\n" .. debug.traceback(th.co))
    threads[id] = nil ; return
  end
  if coroutine.status(th.co) == "dead" then threads[id] = nil ; return end
  th.wake, th.wbeat = nil, nil
  local now = J.time()
  if a == "sleep" then th.wake = now + (tonumber(b) or 0)
  elseif a == "sync" then
    local q = tonumber(b) or 1 ; if q <= 0 then q = 1 end
    local off = tonumber(c) or 0
    local cur = beats_at(now)
    local nb = math.floor((cur - off) / q + 1e-9) * q + off + q
    th.wbeat = nb
  else th.wake = now end
end
function clock.run(f, ...)
  nid = nid + 1
  local id = nid
  threads[id] = { co = coroutine.create(f) }
  resume(id, ...)
  return id
end
function clock.sleep(s) return coroutine.yield("sleep", s) end
function clock.sync(b, o) return coroutine.yield("sync", b, o) end
function clock.cancel(id) if id then threads[id] = nil end end
function clock.get_beats() return beats_at(J.time()) end
function clock.get_tempo() return clock.tempo end
function clock.get_beat_sec() return 60 / clock.tempo end
clock.internal = { set_tempo = set_tempo, start = function() end, stop = function() end }
clock.transport = {}

-- ---------------------------------------------------------------- params (le script n'utilise que :set)
params = { _v = { clock_tempo = 120, clock_source = 1, clock_midi_in = 1 } }
function params:set(id, v) self._v[id] = v ; if id == "clock_tempo" then set_tempo(v) end end
function params:get(id) return self._v[id] end
function params:delta(id, d) local v = self._v[id] ; if type(v) == "number" then self:set(id, v + d) end end
function params:string(id) return tostring(self._v[id]) end
setmetatable(params, { __index = function(t, k) return function() end end })

-- ---------------------------------------------------------------- polls (analyse de l'entree)
poll = {}
local polls = {}
function poll.set(name, cb)
  local p = polls[name]
  if not p then
    p = { name = name, time = 0.1, _run = false, _next = 0 }
    function p:start() self._run = true ; self._next = 0 end
    function p:stop() self._run = false end
    function p:update() if self.callback then self.callback(J.poll(self.name)) end end
    polls[name] = p
  end
  p.callback = cb
  return p
end
function poll.list_names() local t = {} ; for k in pairs(polls) do t[#t + 1] = k end ; return t end

-- ---------------------------------------------------------------- metro (via clock)
metro = {}
function metro.init(f, time, count)
  if type(f) == "table" then time, count, f = f.time, f.count, f.event end
  local m = { event = f, time = time or 1, count = count or -1, _id = nil }
  function m:start(t, c)
    if t then self.time = t end ; if c then self.count = c end
    if self._id then clock.cancel(self._id) end
    self._id = clock.run(function()
      local stage = 1
      while self.count < 0 or stage <= self.count do
        clock.sleep(self.time)
        if self.event then self.event(stage) end
        stage = stage + 1
      end
    end)
  end
  function m:stop() if self._id then clock.cancel(self._id) ; self._id = nil end end
  return m
end
metro.free = function() end
metro.free_all = function() end

-- ---------------------------------------------------------------- MIDI (WebMIDI)
midi = { vports = {}, devices = {} }
for i = 1, 16 do midi.vports[i] = { name = "none", connected = false } end
local mconn = {}
local function mdev(port)
  local d = { port = port }
  local function snd(a, b, c) J.midi_send(port, a, b or 0, c or 0) end
  function d:note_on(n, v, ch) snd(0x90 + ((ch or 1) - 1) % 16, math.floor(n or 60) % 128, math.floor(v or 100) % 128) end
  function d:note_off(n, v, ch) snd(0x80 + ((ch or 1) - 1) % 16, math.floor(n or 60) % 128, math.floor(v or 0) % 128) end
  function d:cc(cc, v, ch) snd(0xB0 + ((ch or 1) - 1) % 16, math.floor(cc or 0) % 128, math.floor(v or 0) % 128) end
  function d:pitchbend(v, ch) v = math.floor(v or 8192) ; snd(0xE0 + ((ch or 1) - 1) % 16, v % 128, (v // 128) % 128) end
  function d:program_change(v, ch) J.midi_send(port, 0xC0 + ((ch or 1) - 1) % 16, math.floor(v or 0) % 128, -1) end
  function d:clock() J.midi_send(port, 0xF8, -1, -1) end
  function d:start() J.midi_send(port, 0xFA, -1, -1) end
  function d:stop() J.midi_send(port, 0xFC, -1, -1) end
  function d:continue() J.midi_send(port, 0xFB, -1, -1) end
  function d:send(t) if type(t) == "table" then J.midi_send(port, t[1] or 0, t[2] or -1, t[3] or -1) end end
  return d
end
function midi.connect(n)
  n = n or 1
  if not mconn[n] then mconn[n] = mdev(n) end
  return mconn[n]
end
function midi.to_msg(data)
  local b = data[1] or 0 ; local ch = (b & 15) + 1 ; local t = b & 0xF0
  if t == 0x90 then return { type = (data[3] or 0) > 0 and "note_on" or "note_off", note = data[2], vel = data[3], ch = ch }
  elseif t == 0x80 then return { type = "note_off", note = data[2], vel = data[3], ch = ch }
  elseif t == 0xB0 then return { type = "cc", cc = data[2], val = data[3], ch = ch }
  elseif b == 0xF8 then return { type = "clock" } elseif b == 0xFA then return { type = "start" }
  elseif b == 0xFC then return { type = "stop" } elseif b == 0xFB then return { type = "continue" } end
  return { type = "other" }
end
-- appele par la page : noms des ports, et messages entrants
function __midi_ports(names)
  for i = 1, 16 do
    local nm = names[i]
    midi.vports[i].name = nm or "none" ; midi.vports[i].connected = nm ~= nil
  end
end
function __midi_in(port, a, b, c)
  local d = mconn[port]
  if d and d.event then
    local data = { a }
    if b >= 0 then data[2] = b end
    if c >= 0 then data[3] = c end
    local ok, e = pcall(d.event, data)
    if not ok then J.err("midi : " .. tostring(e)) end
  end
end

-- ---------------------------------------------------------------- OSC, moteur, audio, softcut
osc = { send = function() end, event = nil }
engine = setmetatable({ name = nil }, { __index = function() return function() end end })
audio = setmetatable({}, { __index = function(t, k)
  local f = function(a, b) J.audio(k, tonumber(a) or 0, tonumber(b) or 0) end
  rawset(t, k, f) ; return f
end })
softcut = setmetatable({}, { __index = function(t, k)
  local f = function(a, b, c) J.sc(k, tonumber(a) or 0, tonumber(b) or 0, tonumber(c) or 0) end
  rawset(t, k, f) ; return f
end })
function softcut.buffer_read_mono(file, ss, sd, dur, chs, chd, pre, mix)
  J.sc_read(tostring(file), ss or 0, sd or 0, dur or -1, chd or 1, pre or 0, mix or 1)
end
function softcut.buffer_read_stereo(file, ss, sd, dur, pre, mix) J.sc_read(tostring(file), ss or 0, sd or 0, dur or -1, 1, pre or 0, mix or 1) end
function softcut.buffer_write_mono(file, start, dur, ch) J.sc_write(tostring(file), start or 0, dur or -1, ch or 1) end
function softcut.buffer_write_stereo(file, start, dur) J.sc_write(tostring(file), start or 0, dur or -1, 1) end
function softcut.event_phase() end
function softcut.event_render() end
function softcut.event_position() end
function softcut.poll_start_phase() end
function softcut.poll_stop_phase() end
function softcut.phase_quant() end
function softcut.reset() J.sc("buffer_clear", 0, 0, 0) end

-- ---------------------------------------------------------------- norns
_path = { home = "/home/we/", dust = "/home/we/dust/", code = "/home/we/dust/code/",
          audio = "/home/we/dust/audio/", data = "/home/we/dust/data/" }
paths = _path
norns = {
  state = { name = "TEAMMATE.POTO", shortname = "TEAMMATE.POTO",
            path = "/home/we/dust/code/TEAMMATE.POTO/", lib = "/home/we/dust/code/TEAMMATE.POTO/lib/",
            data = "/home/we/dust/data/TEAMMATE.POTO/" },
  version = { update = "emu" }, is_norns = false, is_emulator = true,
  script = { load = function() end, clear = function() end },
}
function norns.platform() return 0 end
grid  = { connect = function() return setmetatable({}, { __index = function() return function() end end }) end }
arc   = grid
hid   = { connect = function() return {} end, vports = {} }
crow  = setmetatable({}, { __index = function() return function() end end })
wifi_sys = nil

-- textentry : la boite de saisie du navigateur remplace le clavier a l'ecran
local textentry = { enter = function(cb, default, heading)
  clock.run(function()
    clock.sleep(0.01)
    local r = J.prompt(heading or "", default or "")
    if cb then cb(r) end
    if redraw then redraw() end
  end)
end }
local _require = require
require = function(name)
  if name == "textentry" then return textentry end
  local s = J.src(name)
  if s then return include(name) end
  return _require(name)
end
function include(name)
  local s = J.src(name)
  if not s then error("include : " .. tostring(name) .. " introuvable") end
  local f, e = load(s, "@" .. name .. ".lua")
  if not f then error(e) end
  return f()
end

-- ---------------------------------------------------------------- boucle (appelee par la page ~200 fois/s)
local tick_list = {}
function __norns_tick()
  local now = J.time()
  local bnow = beats_at(now)
  local n = 0
  for id, th in pairs(threads) do
    if (th.wake and th.wake <= now) or (th.wbeat and th.wbeat <= bnow) then n = n + 1 ; tick_list[n] = id end
  end
  for i = 1, n do local id = tick_list[i] ; tick_list[i] = nil ; resume(id) end
  for _, p in pairs(polls) do
    if p._run and p.callback and now >= p._next then
      p._next = now + math.max(0.005, p.time or 0.1)
      local ok, e = pcall(p.callback, J.poll(p.name))
      if not ok then J.err("poll " .. p.name .. " : " .. tostring(e)) end
    end
  end
end
function __norns_call(fname, a, b)
  local f = _G[fname]
  if type(f) ~= "function" then return end
  local ok, e = xpcall(f, debug.traceback, a, b)
  if not ok then J.err(fname .. " : " .. tostring(e)) end
end
function __norns_set_tempo(bpm) set_tempo(bpm) end

-- demarrage : charge le script (comme SELECT sur le norns) puis init()
function __norns_boot(main)
  local s = J.src(main)
  if not s then J.err("script introuvable : " .. tostring(main)) ; return end
  local f, e = load(s, "@" .. main .. ".lua")
  if not f then J.err(e) ; return end
  local ok, e2 = xpcall(f, debug.traceback)
  if not ok then J.err(e2) ; return end
  if init then
    local ok3, e3 = xpcall(init, debug.traceback)
    if not ok3 then J.err("init : " .. tostring(e3)) end
  end
end
