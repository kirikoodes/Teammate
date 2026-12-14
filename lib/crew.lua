-- lib/crew.lua
-- ============================================================================
--  CREW : plusieurs Norns en ENSEMBLE sur le reseau (concert a 2/3/4 unites).
--  Deux couches complementaires :
--    1. Ableton Link  -> horloge COMMUNE (tempo + grille/mesures) : tout tombe
--       dans le meme temps. (couche "temps")                     [M.apply_link]
--    2. Bus OSC CREW  -> depuis n'importe quelle unite, declencher un truc
--       PRECIS sur une autre (ou sur toutes) : note, section gamelan, MGEN,
--       NIAKABY. (couche "commandes")                            [M.fire / handle_osc]
--
--  Transport : OSC sur le port d'ecoute natif du norns (10111). Envoi par
--  BROADCAST sur le sous-reseau (zero config, robuste au DHCP) ou vers des
--  hotes explicites. Chaque unite ignore ses propres messages (numero d'unite).
--
--  Le main injecte les CALLBACKS d'execution (jouer une note sur SON synthe,
--  lancer une section gamelan locale, piloter MGEN/NIAKABY) via M.setup().
-- ============================================================================

local M = {}

M.OSC_PORT   = 10111        -- port d'ecoute OSC du norns (fixe, ou osc.event recoit)
M.on         = false        -- bus CREW actif (envoi + execution des entrants)
M.id         = 1            -- numero de CETTE unite (1..4)
M.NUNITS     = 4
M.link       = false        -- horloge Ableton Link epinglee
M.quant      = 1            -- 0 = immediat | 1 = au prochain temps | 2 = a la mesure
M.QNAMES     = { "NOW", "BEAT", "BAR" }

M.peers_mode = 1            -- 1 = broadcast (auto) | 2 = hotes manuels
M.PMNAMES    = { "BCAST", "HOSTS" }
M.bcast      = nil          -- adresse broadcast calculee (x.y.z.255)
M.ip         = nil          -- IP locale apprise
M.hosts      = { "", "", "" } -- hotes/IP manuels (si peers_mode = 2)

M.seen       = {}           -- [id] = { ip=, t= }  : unites entendues (presence)
M.last_rx    = nil          -- derniere commande recue (pour l'affichage) {from=, txt=, t=}

-- selection courante dans la page CREW
M.target     = 0            -- 0 = TOUTES | 1..4 = unite precise
M.sel        = 1            -- index dans M.ACTIONS

-- actions declenchables depuis la page (envoi)
M.ACTIONS = {
  { k = "gsync", a = "regen",  label = "REGEN tous"  },   -- re-randomise MGEN+gamelan de tout le monde
  { k = "gsync", a = "unison", label = "UNISSON tous"},   -- tutti unisson ensemble
  { k = "gsync", a = "burst",  label = "BURST tous"  },
  { k = "note", a = 60,       label = "NOTE do"   },
  { k = "mgen", a = "start",  label = "MGEN >"     },
  { k = "mgen", a = "stop",   label = "MGEN []"    },
  { k = "mgen", a = "regen",  label = "MGEN regen" },
  { k = "gam",  a = "gong",   label = "GAM gong"   },
  { k = "gam",  a = "kenong", label = "GAM kenong" },
  { k = "gam",  a = "saron",  label = "GAM saron"  },
  { k = "gam",  a = "bonang", label = "GAM bonang" },
  { k = "gam",  a = "gender", label = "GAM gender" },
  { k = "gam",  a = "kendang",label = "GAM kendang"},
  { k = "niak", a = "chord",  label = "NIAK accord"},
}

local _send = nil           -- osc.send injecte par le main
M.cb = { note = nil, gam = nil, mgen = nil, niak = nil, transport = nil, gsync = nil }

-- ---- adressage -------------------------------------------------------------
function M.compute_bcast()
  local ok, f = pcall(io.popen, "hostname -I 2>/dev/null")
  if ok and f then
    local s = f:read("*a") or "" ; pcall(function() f:close() end)
    for ipa in s:gmatch("%d+%.%d+%.%d+%.%d+") do
      if not ipa:match("^127%.") then
        M.ip = ipa
        M.bcast = ipa:gsub("%.%d+$", ".255")
        return M.bcast
      end
    end
  end
  return nil
end

local function dests()
  if M.peers_mode == 2 then
    local t = {}
    for _, h in ipairs(M.hosts) do if h and h ~= "" then t[#t + 1] = { h, M.OSC_PORT } end end
    return t
  end
  if M.bcast then return { { M.bcast, M.OSC_PORT } } end
  return {}
end

local function raw_send(path, a)
  if not _send then return end
  for _, d in ipairs(dests()) do pcall(_send, d, path, a) end
end

-- ---- envoi (depuis cette unite) -------------------------------------------
function M.hello()           raw_send("/crew/hello", { M.id }) end
function M.send_note(target, note, vel, dur, q)
  raw_send("/crew/note", { M.id, target or 0, note or 60, vel or 100, dur or 0.25, q or M.quant })
end
function M.send_gam(target, section, q)
  raw_send("/crew/gam", { M.id, target or 0, tostring(section or "gong"), q or M.quant })
end
function M.send_mgen(target, cmd, q)
  raw_send("/crew/mgen", { M.id, target or 0, tostring(cmd or "start"), q or M.quant })
end
function M.send_niak(target, cmd, q)
  raw_send("/crew/niak", { M.id, target or 0, tostring(cmd or "chord"), q or M.quant })
end
function M.send_transport(cmd) raw_send("/crew/transport", { M.id, 0, tostring(cmd or "start") }) end
-- synchro d'etat d'ensemble du gamelan (irama / gamme / unisson / burst / regen) -> TOUTES les unites
function M.send_gsync(key, val)
  local v = (type(val) == "boolean") and (val and 1 or 0) or (tonumber(val) or 0)
  raw_send("/crew/gsync", { M.id, 0, tostring(key or "regen"), v })
end

-- declenche l'action selectionnee (page CREW, touche FIRE)
function M.fire()
  local act = M.ACTIONS[M.sel]; if not act then return end
  if     act.k == "note"  then M.send_note(M.target, act.a, 100, 0.25)
  elseif act.k == "mgen"  then M.send_mgen(M.target, act.a)
  elseif act.k == "gam"   then M.send_gam(M.target, act.a)
  elseif act.k == "niak"  then M.send_niak(M.target, act.a)
  elseif act.k == "gsync" then M.send_gsync(act.a, 1) end     -- synchro d'ensemble : toujours vers TOUTES
end

-- ---- reception (appele depuis osc.event ; true = c'etait un msg CREW) ------
local function for_me(from_id, target)
  if from_id == M.id then return false end        -- jamais ses propres messages
  return target == 0 or target == M.id
end

local function run_q(q, fn)
  q = tonumber(q) or 0
  if q <= 0 or not (clock and clock.run) then pcall(fn); return end
  local beats = (q >= 2) and 4 or 1               -- 1 = prochain temps | 2 = prochaine mesure
  clock.run(function() if clock.sync then clock.sync(beats) end ; pcall(fn) end)
end

function M.handle_osc(path, args, from)
  if type(path) ~= "string" or path:sub(1, 6) ~= "/crew/" then return false end
  local sub, a = path:sub(7), args or {}
  if sub == "hello" then
    local id = tonumber(a[1]); if id and from then M.seen[id] = { ip = from[1], t = util.time() } end
    return true
  end
  local from_id = tonumber(a[1]) or 0
  local target  = tonumber(a[2]) or 0
  if from and from_id > 0 then M.seen[from_id] = { ip = from[1], t = util.time() } end
  if not M.on then return true end
  if not for_me(from_id, target) then return true end
  if sub == "note" then
    local note, vel, dur, q = tonumber(a[3]), tonumber(a[4]), tonumber(a[5]), a[6]
    if M.cb.note and note then run_q(q, function() M.cb.note(note, vel or 100, dur or 0.25) end) end
    M.last_rx = { from = from_id, txt = "note " .. tostring(note), t = util.time() }
  elseif sub == "gam" then
    local section, q = a[3], a[4]
    if M.cb.gam then run_q(q, function() M.cb.gam(tostring(section)) end) end
    M.last_rx = { from = from_id, txt = "gam " .. tostring(section), t = util.time() }
  elseif sub == "mgen" then
    local cmd, q = a[3], a[4]
    if M.cb.mgen then run_q(q, function() M.cb.mgen(tostring(cmd)) end) end
    M.last_rx = { from = from_id, txt = "mgen " .. tostring(cmd), t = util.time() }
  elseif sub == "niak" then
    local cmd, q = a[3], a[4]
    if M.cb.niak then run_q(q, function() M.cb.niak(tostring(cmd)) end) end
    M.last_rx = { from = from_id, txt = "niak " .. tostring(cmd), t = util.time() }
  elseif sub == "transport" then
    local cmd = a[3]
    if M.cb.transport then pcall(M.cb.transport, tostring(cmd)) end
    M.last_rx = { from = from_id, txt = "tr " .. tostring(cmd), t = util.time() }
  elseif sub == "gsync" then                      -- synchro d'etat d'ensemble du gamelan
    local key, val = a[3], a[4]
    if M.cb.gsync then pcall(M.cb.gsync, tostring(key), val) end
    M.last_rx = { from = from_id, txt = "sync " .. tostring(key), t = util.time() }
  end
  return true
end

-- liste des unites entendues recemment (<8 s), hors soi
function M.active_peers()
  local t, now = {}, util.time()
  for id, s in pairs(M.seen) do
    if id ~= M.id and (now - (s.t or 0)) < 8 then t[#t + 1] = id end
  end
  table.sort(t)
  return t
end

-- ---- horloge Link ----------------------------------------------------------
-- 3 = link dans l'ordre des sources d'horloge du norns {internal,midi,link,crow}
function M.apply_link(on)
  M.link = on and true or false
  pcall(function() params:set("clock_source", M.link and 3 or 1) end)
end

-- ---- init ------------------------------------------------------------------
function M.setup(send_fn, cb)
  _send = send_fn
  if cb then for k, v in pairs(cb) do M.cb[k] = v end end
  M.compute_bcast()
end

return M
