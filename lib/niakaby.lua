-- lib/niakaby.lua
-- NIAKABY — harmoniseur + PROGRESSION D'ACCORDS. 6 modes (K1) :
--   NOTE   : harmonise en direct la note entendue (comportement d'origine).
--   FOLLOW : DEDUIT l'accord de ce qu'il entend (memoire harmonique/chroma), cale sur la gamme MGEN,
--            change a chaque mesure. Nourri par toutes les sources activees (INPUT/METABO/COMP/MGEN/SNOT).
--   AUTO   : joue une PROGRESSION programmee (presets), calee sur l'horloge (1 accord/mesure).
--   BLEND  : trame AUTO, corrigee par ce qu'il entend quand l'oreille est nette.
--   ARP    : arpege l'accord deduit (direction + rythme), ou accords en gait CHORD.
--   GAMLN  : gamelan indonesien autonome (colotomique + balungan + interlock).
-- Accords TRIAD/7e/9e/sus + basse, couleur METABO. Sort via la matrice (stream 7).
--
-- COUCHES (layers) : chaque mode est une COUCHE independante (M.L[1..6]) avec SES PROPRES
-- reglages ET son propre etat moteur. Plusieurs couches peuvent jouer EN MEME TEMPS, chacune
-- routee vers son/ses device(s) via la page ROUTE (une couche joue des qu'elle a >=1 device coche).
-- K1 choisit la couche qu'on EDITE (M.mode) ; le script principal pilote chaque couche active.
-- M.cur = couche en cours de TRAITEMENT (pointeur courant) ; M.L[M.mode] = couche editee.

local M = {}

M.scale_names = {"MAJOR","MINOR","DORIC","PHRYG","HIJAZ","PENMIN","PENMAJ",
  "HIRA","INSEN","KUMOI","IWATO","PELOG","SLENDRO","SABA","NAHAW","BYZANT"}
M.scales = {
  MAJOR = {0,2,4,5,7,9,11}, MINOR = {0,2,3,5,7,8,10}, DORIC = {0,2,3,5,7,9,10},
  PHRYG = {0,1,3,5,7,8,10}, HIJAZ = {0,1,4,5,7,8,11},
  PENMIN = {0,3,5,7,10}, PENMAJ = {0,2,4,7,9}, HIRA = {0,2,3,7,8}, INSEN = {0,1,5,7,10},
  KUMOI   = {0,2,3,7,9},            -- japon (kumoi)
  IWATO   = {0,1,5,6,10},           -- japon (iwato)
  PELOG   = {0,1,3,7,8},            -- gamelan (pelog, approx. en temperament egal)
  SLENDRO = {0,2,5,7,9},            -- gamelan (slendro, approx.)
  SABA    = {0,2,3,5,6,8,10},       -- arabo (maqam saba, approx. sans quarts de ton)
  NAHAW   = {0,2,3,5,7,8,11},       -- arabo (maqam nahawand)
  BYZANT  = {0,1,4,5,7,8,11},       -- byzantin / double harmonique (arabo-andalou)
}

M.chord_names = {"TRIAD","7TH","9TH","SUS"}
M.CHORD_STEPS = {
  TRIAD   = {0,2,4},
  ["7TH"] = {0,2,4,6},
  ["9TH"] = {0,2,4,6,8},
  SUS     = {0,3,4},
}

-- ===== MODES =====
M.mode_names = { "NOTE", "FOLLOW", "AUTO", "BLEND", "ARP", "GAMLN" }
M.ARP_DIR_NAMES  = { "UP", "DOWN", "UP-DN", "RAND", "CHORD" }
M.ARP_RATE_NAMES = { "1/2", "1/4", "1/8", "1/8T", "1/16", "1/16T", "1/32" }
M.ARP_RATE       = { 2, 1, 0.5, 1/3, 0.25, 1/6, 0.125 }
M.SEQ_VAL_NAMES  = { "\xc2\xb7", "x", "xx", "xxx" }   -- rest / joue / double / triple

M.KEY_FROM_NAMES = { "AUTO", "MGEN", "NIAKA", "INPUT", "IMPRO" }

-- progressions (AUTO/BLEND/ARP-CHORD) : suites de degres (1 = tonique de la gamme active).
M.progs = {
  {1,4,5,1}, {1,5,6,4}, {1,6,4,5}, {1,4,1,5}, {4,1,4,5}, {2,5,1}, {1,6,2,5},
  {3,6,2,5,1}, {1,4,3,6,2,5,1}, {1,2,3,6}, {1,1,1,1,4,4,1,1,5,4,1,5}, {1,4,1,5,4,1},
  {1,3,4,5}, {1,7,6,5}, {1,6,3,7}, {1,4,7,3}, {1,6,7,3}, {6,7,1}, {1,7,4,6},
  {1,5,4,7}, {1,2,5,1}, {6,2,5,1}, {1,4,2,5,3,6}, {1,4}, {1,7}, {2,5,2,5},
  {1,1,4,7}, {1,5,6,3,4,1,4,5}, {1,4,7,3,6,2,5,1}, {1,2,3,4,5,6,7,1}, {7,6,5,4,3,2,1}, {1,3,5,7},
}
M.prog_names = {
  "AUTH","POP","DOOWOP","GOSPEL","PLAGAL","251","TURN","36251","JAZZ7","STEPvi",
  "BLUES12","BLUES6","SOUL","ANDAL","EPIC","AEOL","MINDRK","LIFT","DARK","DORIAN",
  "BOSSA","BOSSAm","SAMBA","VAMP","VAMPb7","PUMP","FUNK","CANON","CIRCLE","CLIMB",
  "FALL","STACK",
}
M.HARM_RATE_NAMES = { "2 mes", "1 mes", "1/2", "1 tps", "1/8", "1/8T", "1/16", "1/32" }
M.HARM_RATE       = { 8, 4, 2, 1, 0.5, 1/3, 0.25, 0.125 }

M.GAM_SCALES      = { "SLENDRO", "PELOG" }
-- IRAMA : niveaux de densite, du plus depouille (meditatif) au plus foisonnant (orage).
-- Chaque niveau = un preset d'ensemble : b=bonang, pk=peking, gd=gender (notes/temps : 0/2/4/8),
-- su=suling (0/1), kf=remplissage kendang (0..3). Plus le niveau monte, plus l'ensemble s'ouvre.
M.GAM_IRAMA_NAMES = { "LANCAR", "TANGGUNG", "DADI", "WILED", "WILED2", "RANGKEP", "RANGKEP2", "UDAN" }
M.GAM_IRAMA = {
  { b = 0, pk = 0, gd = 0, su = 0, kf = 0 },   -- LANCAR   : gong + saron, grand calme
  { b = 2, pk = 0, gd = 2, su = 0, kf = 0 },   -- TANGGUNG : gender entre, bonang leger
  { b = 2, pk = 2, gd = 2, su = 0, kf = 1 },   -- DADI     : peking double, kendang marque
  { b = 4, pk = 2, gd = 2, su = 0, kf = 1 },   -- WILED    : bonang s'active
  { b = 4, pk = 2, gd = 4, su = 1, kf = 2 },   -- WILED2   : gender dense, suling chante
  { b = 8, pk = 4, gd = 4, su = 1, kf = 2 },   -- RANGKEP  : kotekan plein (scintillement continu)
  { b = 8, pk = 4, gd = 4, su = 1, kf = 3 },   -- RANGKEP2 : kendang en roulement
  { b = 8, pk = 4, gd = 4, su = 1, kf = 3 },   -- UDAN     : "pluie" - tout au maximum
}
local GAM_SUB = 4        -- subdivisions par temps de balungan (4 = charge MIDI raisonnable ; at() plafonne les densites)

-- ce que NIAKABY ecoute (combinable) -> PARTAGE par toutes les couches
M.src        = { input = true, metabo = false, comp = false, mgen = true, snot = false }
M.src_keys   = { "input", "metabo", "comp", "mgen", "snot" }
M.src_labels = { "INPUT", "METABO", "COMP", "MGEN", "SNOT" }
M.src_cursor = 1

-- ===== etat PARTAGE (tout le reste est PAR COUCHE, cf new_layer) =====
M.on        = false
M.thr       = 0.01       -- seuil de detection (mode NOTE)
M.hold      = false      -- HOLD : ignore l'input, les couches continuent seules
M.root      = 48         -- C3 : tonique de reference
M.transpose = 0          -- transposition globale (pilotee par METABO)
M.release_t = 0.28       -- chevauchement/release des notes sortantes
M.sil_rel   = 0.45       -- silence avant de relacher l'accord en NOTE
M.gam_tune_all = false   -- quand GAMLN joue : accorde MGEN + METABO + autres couches sur la gamme gamelan
-- energie PAR SECTION du gamelan (0..1, pulse a chaque frappe, decroit cote main) -> sources CC/OSC
M.gam_sect = { gong = 0, colo = 0, saron = 0, bonang = 0, suling = 0, gender = 0, kendang = 0 }
-- ROUTING PAR SECTION : chaque section du gamelan peut sortir sur SON canal MIDI (0 = canal par
-- defaut de la couche). Permet d'envoyer chaque instrument vers un synthe/une voix differente.
M.GAM_SECTIONS   = { "gong", "colo", "saron", "bonang", "gender", "suling", "kendang" }
M.GAM_SECT_NAMES = { "GONG", "COLOTOM", "SARON", "BONANG", "GENDER", "SULING", "KENDANG" }
M.gam_ch      = { gong = 0, colo = 0, saron = 0, bonang = 0, gender = 0, suling = 0, kendang = 0 }  -- canal (0 = defaut couche)
M.gam_dev     = { gong = 0, colo = 0, saron = 0, bonang = 0, gender = 0, suling = 0, kendang = 0 }  -- device 1-4 (0 = defaut couche = tous les devices coches)
M.gam_note_ov = { gong = -1, colo = -1, saron = -1, bonang = -1, gender = -1, suling = -1, kendang = -1 }  -- note imposee (-1 = melodique naturel)
M.gam_xpose   = { gong = 0, colo = 0, saron = 0, bonang = 0, gender = 0, suling = 0, kendang = 0 }  -- PITCH par section (demi-tons) : monte/descend le registre en mode melo
M.gam_ch_cur  = 1     -- curseur section (sous-menu routing)
M.gam_fld     = 1     -- champ edite : 1=DEVICE, 2=CANAL, 3=NOTE, 4=PITCH

-- callbacks fournis par le script principal
M.note_on  = nil    -- function(note, vel) : route via M.active_route (couche courante)
M.note_off = nil    -- function(note)
M.metabo   = nil    -- reference table metabolik (lecture, pour le link)
M.feed     = nil
M.mgen_key = nil    -- function() return root, scale_table (cale FOLLOW/AUTO/BLEND sur MGEN)

-- ===== COUCHES =====
M.NLAYERS = 6
local function new_layer(m)
  local L = {
    mode = m,
    scale_idx = 1, octave = 0, chord_idx = 1,
    xpose = 0,                                -- transpose PAR COUCHE (demi-tons) : registre propre, pour harmoniser les couches entre elles (survit au TUNE ALL)
    prog_idx = 1, prog_pos = 1,
    arp_dir = 1, arp_rate_idx = 3, arp_oct = 2, arp_bounce = 1,
    arp_i = 1, arp_deg = nil, arp_octd = nil, arp_notes = nil,
    arp_playing = nil, arp_block = nil, arp_ci = 0,
    harm_rate_idx = 2,
    gam_scale = 1, gam_irama = 2, gam_oct = 0, gam_cycle = 16,
    gam_var = 0.35, gam_irama_eff = nil,      -- VAR = quantite de "vie" (humanisation + arcs d'intensite)
    gam_int = 0.5, gam_intv = 0,              -- intensite courante (0..1) + sa vitesse (marche aleatoire a inertie)
    gam_uni = false,                          -- PASSAGE UNISSON MELODIQUE (kebyar) : intention (toggle)
    gam_uni_active = false,                   -- unisson REELLEMENT en train de sonner (apres quantisation)
    gam_uni_run = false,                      -- une coroutine player tourne deja
    gam_burst = false, gam_burst_active = false, gam_burst_run = false,  -- MODE BURSTS (intro : attaques + silences)
    gam_balung = nil, gam_seleh = nil, gpulse = 0,
    arp_gate = 0.8, key_from = 1,
    seq_on = false, seq_len = 16, seq_pat = {}, seq_swing = 0.0,
    seq_i = 0, seq_cur = 1, seq_chord = nil,
    -- etat moteur
    cur_notes = {}, cur_deg = nil, cur_root = nil, last_root = nil,
    sounding = false, sil_t = 0, since = 0,
    pend_deg = nil, pend_oct = 0, pend_cnt = 0,
    chroma = {}, heard_new = false, last_heard = {}, det_scale = "MAJOR",
  }
  for i = 0, 11 do L.chroma[i] = 0 end
  return L
end
M.L = {}
for m = 1, M.NLAYERS do M.L[m] = new_layer(m) end
M.mode         = 2             -- couche EDITEE (K1) ; FOLLOW par defaut
M.cur          = M.L[2]        -- couche en cours de TRAITEMENT (pointeur)
M.active_route = 2             -- mode dont les notes sortent en ce moment (routing)
M.layer_active = {}            -- maintenu par le script principal (couche a >=1 device)
for m = 1, M.NLAYERS do M.layer_active[m] = false end

-- shim de compatibilite : les champs PAR COUCHE lus/ecrits via niakaby.<champ> (script principal,
-- sauvegarde, HUD, METABO) visent AUTOMATIQUEMENT la couche EDITEE. Le moteur interne, lui,
-- utilise toujours `local L = M.cur` (couche en cours de traitement).
local LAYER_FIELDS = {
  scale_idx = true, octave = true, chord_idx = true, prog_idx = true,
  arp_dir = true, arp_rate_idx = true, harm_rate_idx = true, arp_gate = true,
  key_from = true, seq_on = true, seq_len = true, seq_pat = true, seq_swing = true,
  gam_scale = true, gam_irama = true,
}
setmetatable(M, {
  __index = function(t, k)
    if LAYER_FIELDS[k] then
      local LL = rawget(t, "L") ; local md = rawget(t, "mode")
      local lay = LL and LL[md] ; if lay then return lay[k] end
    end
    return nil
  end,
  __newindex = function(t, k, v)
    if LAYER_FIELDS[k] then
      local LL = rawget(t, "L") ; local md = rawget(t, "mode")
      local lay = LL and LL[md] ; if lay then lay[k] = v end
    else
      rawset(t, k, v)
    end
  end,
})

function M.use(m) M.cur = M.L[m] or M.cur ; M.active_route = m end
function M.edited() return M.L[M.mode] end

local function scale() return M.scales[M.scale_names[M.cur.scale_idx]] or M.scales.MAJOR end

-- detecte MAJEUR/MINEUR a partir du chroma de la couche courante (hysteresis)
local function detect_scale(pc)
  local L = M.cur
  local maj = (L.chroma[(pc + 4) % 12] or 0) + (L.chroma[(pc + 9) % 12] or 0) * 0.5
  local min = (L.chroma[(pc + 3) % 12] or 0) + (L.chroma[(pc + 8) % 12] or 0) * 0.5
  if maj + min > 0.3 then
    if      min > maj * 1.2 then L.det_scale = "MINOR"
    elseif  maj > min * 1.2 then L.det_scale = "MAJOR" end
  end
  return M.scales[L.det_scale] or M.scales.MAJOR
end

local function key_from_heard(ln)
  local root = M.root + ((ln - M.root) % 12)
  return root, detect_scale(root % 12)
end

local function key_now()
  local L = M.cur
  local kf = L.key_from or 1
  if kf == 1 then
    local s = M.src or {}
    if s.mgen and M.mgen_key then
      local r, sc = M.mgen_key()
      if r and type(sc) == "table" and #sc > 0 then return r, sc end
    end
    if s.input and L.last_heard.input then return key_from_heard(L.last_heard.input) end
    if s.comp  and L.last_heard.comp  then return key_from_heard(L.last_heard.comp)  end
    return M.root, scale()
  elseif kf == 2 and M.mgen_key then
    local r, sc = M.mgen_key()
    if r and type(sc) == "table" and #sc > 0 then return r, sc end
  elseif kf == 4 or kf == 5 then
    local ln = L.last_heard[(kf == 4) and "input" or "comp"]
    if ln then return key_from_heard(ln) end
  end
  return M.root, scale()
end

-- clef JOUEE de la couche EDITEE (tonique MIDI + gamme), transposition incluse
function M.cur_key()
  local save = M.cur ; M.cur = M.L[M.mode]
  local r, sc = key_now()
  M.cur = save
  return (r or M.root) + (M.transpose or 0), sc
end

local function freq_to_midi(f)
  if not f or f < 30 then return nil end
  return math.floor(69 + 12 * math.log(f / 440) / math.log(2) + 0.5)
end

local function nearest_degree(note, root, sc)
  root = root or M.root ; sc = sc or scale() ; local L = #sc
  local best, bestd, bestoct = 1, 999, 0
  for o = -3, 4 do
    for i = 1, L do
      local cand = root + o * 12 + sc[i]
      local dd = math.abs(cand - note)
      if dd < bestd then bestd = dd ; best = i ; bestoct = o end
    end
  end
  return best, bestoct
end

-- construit l'accord (notes MIDI) pour un degre, dans (root, sc), avec couleur METABO
local function build_chord(deg, oct, root, sc)
  local L = M.cur
  root = root or M.root ; sc = sc or scale()
  local n_sc = #sc
  local shape = M.CHORD_STEPS[M.chord_names[L.chord_idx]]
  local notes = {}
  local function add_step(st)
    local d   = (deg - 1) + st
    local o   = math.floor(d / n_sc)
    local idx = (d % n_sc) + 1
    local n   = root + (L.octave + oct + o) * 12 + sc[idx] + (M.transpose or 0) + (L.xpose or 0)
    while n < 24  do n = n + 12 end
    while n > 100 do n = n - 12 end
    notes[#notes + 1] = n
  end
  for _, st in ipairs(shape) do add_step(st) end
  local bass = root + (L.octave + oct - 1) * 12 + sc[((deg - 1) % n_sc) + 1] + (M.transpose or 0) + (L.xpose or 0)
  while bass < 24 do bass = bass + 12 end
  notes[#notes + 1] = bass
  if M.metabo and M.metabo.on then
    local st = M.metabo.stressFx or 0
    local gr = (M.metabo.ch and M.metabo.ch.growth) or 0
    if st > 0.5  and #shape < 4 then add_step(6) end
    if st > 0.75 then add_step(8) end
    if gr > 0.5  then add_step(7) end
  end
  return notes
end

local function build_arp(deg, oct, root, sc)
  local L = M.cur
  root = root or M.root ; sc = sc or scale()
  local n_sc = #sc
  local shape = M.CHORD_STEPS[M.chord_names[L.chord_idx]]
  local seen, notes = {}, {}
  for o = 0, (L.arp_oct or 2) - 1 do
    for _, st in ipairs(shape) do
      local d   = (deg - 1) + st
      local idx = (d % n_sc) + 1
      local oo  = math.floor(d / n_sc) + o + (oct or 0)
      local n   = root + (L.octave + oo) * 12 + sc[idx] + (M.transpose or 0) + (L.xpose or 0)
      while n < 24 do n = n + 12 end ; while n > 100 do n = n - 12 end
      if not seen[n] then seen[n] = true ; notes[#notes + 1] = n end
    end
  end
  table.sort(notes)
  return notes
end

local function arp_step_sec()
  local L = M.cur
  local beats = (M.ARP_RATE and M.ARP_RATE[L.arp_rate_idx or 3]) or 0.5
  local tempo = (clock and clock.tempo) or 120
  if not tempo or tempo <= 0 then tempo = 120 end
  return beats * 60 / tempo
end

local function gate_dur(g)
  if g <= 0.12 then return 0.03 end
  return arp_step_sec() * g
end

local function chord_gate_dur(g)
  if g <= 0.12 then return 0.03 end
  local L = M.cur
  local beats = (M.HARM_RATE and M.HARM_RATE[L.harm_rate_idx or 2]) or 4
  local tempo = (clock and clock.tempo) or 120
  if not tempo or tempo <= 0 then tempo = 120 end
  return math.min(2.0, beats * 60 / tempo * g)
end

local function arp_fire(note, vel)
  local L = M.cur
  if M.note_on then M.note_on(note, vel or 92) end
  L.arp_playing = note
  local g = L.arp_gate or 0.8
  if g < 1.0 and M.note_off and clock and clock.run then
    local held = note ; local dur = gate_dur(g)
    clock.run(function()
      clock.sleep(dur)
      if L.arp_playing == held and M.note_off then M.note_off(held) ; L.arp_playing = nil end
    end)
  end
end

local function arp_fire_block(notes, vel)
  local L = M.cur
  L.arp_block = {}
  if M.note_on then
    for _, n in ipairs(notes) do M.note_on(n, vel or 92) ; L.arp_block[#L.arp_block + 1] = n end
  end
  local g = L.arp_gate or 0.8
  if g < 1.0 and M.note_off and clock and clock.run then
    local blk = L.arp_block ; local dur = gate_dur(g)
    clock.run(function()
      clock.sleep(dur)
      if L.arp_block == blk and M.note_off then
        for _, n in ipairs(blk) do M.note_off(n) end ; L.arp_block = nil
      end
    end)
  end
end

function M.enc_gate(d)
  M.cur = M.L[M.mode]
  M.cur.arp_gate = util.clamp((M.cur.arp_gate or 0.8) + d * 0.05, 0.05, 1.3)
end

-- GAMLN : quantite de variation vivante (K2 maintenu + E3 sur la page gamelan)
function M.enc_gamvar(d)
  local L = M.L[M.mode]
  L.gam_var = util.clamp((L.gam_var or 0.3) + d * 0.05, 0, 1)
end

-- TRANSPOSE PAR COUCHE (K1 maintenu : E3 = octave, E2 = demi-ton) -> registre propre de la couche editee
function M.enc_xpose(n, d)
  local L = M.L[M.mode]
  local step = (n == 3) and 12 or 1
  L.xpose = util.clamp((L.xpose or 0) + d * step, -36, 36)
end

local function release(L)
  L = L or M.cur
  if L.sounding and M.note_off then
    for _, n in ipairs(L.cur_notes) do M.note_off(n) end
  end
  if L.arp_playing and M.note_off then M.note_off(L.arp_playing) end
  if L.arp_block and M.note_off then
    for _, n in ipairs(L.arp_block) do M.note_off(n) end
  end
  L.arp_playing = nil ; L.arp_block = nil
  L.cur_notes = {} ; L.sounding = false ; L.cur_deg = nil
end
function M.release() for m = 1, M.NLAYERS do release(M.L[m]) end ; if M.gam_flush then M.gam_flush() end end

local function play_chord(deg, oct, vel, root, sc)
  local L = M.cur
  local newn = build_chord(deg, oct, root, sc)
  local g = L.arp_gate or 0.8
  if g < 1.0 then
    if L.sounding and M.note_off then for _, n in ipairs(L.cur_notes) do M.note_off(n) end end
    if M.note_on then for _, n in ipairs(newn) do M.note_on(n, vel) end end
    L.cur_notes = newn ; L.sounding = true ; L.cur_deg = deg ; L.cur_root = root
    if M.note_off and clock and clock.run then
      local blk = newn ; local dur = chord_gate_dur(g)
      clock.run(function()
        clock.sleep(dur)
        if L.cur_notes == blk and M.note_off then
          for _, n in ipairs(blk) do M.note_off(n) end
          L.cur_notes = {} ; L.sounding = false ; L.cur_deg = nil
        end
      end)
    end
    return
  end
  -- LEG (gate >= 1) : pad tenu, voice leading
  local newset = {} ; for _, n in ipairs(newn) do newset[n] = true end
  local oldset = {} ; for _, n in ipairs(L.cur_notes) do oldset[n] = true end
  if L.sounding and M.note_off then
    for _, n in ipairs(L.cur_notes) do
      if not newset[n] then
        local off = n
        clock.run(function()
          clock.sleep(M.release_t or 0.28)
          for _, cn in ipairs(L.cur_notes) do if cn == off then return end end
          if M.note_off then M.note_off(off) end
        end)
      end
    end
  end
  if M.note_on then
    for _, n in ipairs(newn) do
      if not (L.sounding and oldset[n]) then M.note_on(n, vel) end
    end
  end
  L.cur_notes = newn ; L.sounding = true ; L.cur_deg = deg ; L.cur_root = root
end

local function chord_score(root, sc, d)
  local L = M.cur
  local n_sc = #sc ; local s = 0
  for _, off in ipairs({0, 2, 4}) do
    local idx = ((d - 1 + off) % n_sc) + 1
    s = s + (L.chroma[(root + sc[idx]) % 12] or 0)
  end
  return s
end

-- une source genere une note -> nourrit TOUTES les couches actives qui ECOUTENT
function M.hear(key, note)
  if type(note) ~= "number" then return end
  if M.hold or not M.on then return end
  if not key or (M.src and not M.src[key]) then return end
  for m = 1, M.NLAYERS do
    if M.layer_active[m] then
      local L = M.L[m]
      if m == 5 then                           -- ARP : construit l'arpege sur la note entendue
        L.last_heard[key] = note
        if L.arp_dir ~= 5 then
          M.cur = L
          local r, sc = key_now()
          local deg, oct = nearest_degree(note, r, sc)
          if deg ~= L.arp_deg or oct ~= L.arp_octd then
            L.arp_notes = build_arp(deg, oct, r, sc)
            L.arp_i = 1 ; L.arp_deg = deg ; L.arp_octd = oct
            L.last_root = r + oct * 12 + sc[deg]
          end
        end
      elseif m == 2 or m == 4 then             -- FOLLOW / BLEND : memoire harmonique
        L.last_heard[key] = note
        L.chroma[note % 12] = (L.chroma[note % 12] or 0) + 1
        L.heard_new = true
      end
    end
  end
end

-- pas harmonique (par mesure, cale sur l'horloge) ; m = couche a traiter
function M.harmonic_step(vel, m)
  if m then M.use(m) end
  local L = M.cur
  if not M.on or L.mode == 1 or L.mode == 5 or L.mode == 6 then return end
  vel = vel or 78
  local root, sc = key_now() ; local n_sc = #sc
  local tot = 0 ; for i = 0, 11 do tot = tot + (L.chroma[i] or 0) end
  local newd = L.heard_new ; L.heard_new = false
  local direct = (L.key_from == 4 or L.key_from == 5)

  local deg
  local restrike = true
  if L.mode == 3 then                           -- AUTO
    local pr = M.progs[L.prog_idx]
    local pi = ((L.prog_pos - 1) % #pr) + 1
    deg = ((pr[pi] - 1) % n_sc) + 1
    L.prog_pos = (pi % #pr) + 1
  elseif L.mode == 2 then                        -- FOLLOW
    restrike = false
    if direct then
      deg = 1
    elseif (not newd) or tot < 0.3 then
      deg = L.cur_deg or 1
    else
      local best, bs = L.cur_deg or 1, -1
      for d = 1, n_sc do local s = chord_score(root, sc, d) ; if s > bs then bs = s ; best = d end end
      local cs = L.cur_deg and chord_score(root, sc, L.cur_deg) or -1
      deg = (not L.cur_deg or bs > cs * 1.25) and best or L.cur_deg
    end
  else                                           -- BLEND
    local pr = M.progs[L.prog_idx]
    local pi = ((L.prog_pos - 1) % #pr) + 1
    local auto_deg = ((pr[pi] - 1) % n_sc) + 1
    L.prog_pos = (pi % #pr) + 1
    if tot < 0.75 then
      deg = auto_deg
    else
      local best, bs = auto_deg, -1
      for d = 1, n_sc do local s = chord_score(root, sc, d) ; if s > bs then bs = s ; best = d end end
      local as = chord_score(root, sc, auto_deg)
      deg = (bs > math.max(as * 1.4, 1.5)) and best or auto_deg
    end
  end
  L.seq_chord = build_chord(deg, 0, root, sc)
  if L.seq_on then
    L.cur_deg = deg ; L.cur_root = root            -- SEQ : c'est le sequenceur qui frappe
  else
    if restrike or deg ~= L.cur_deg or root ~= (L.cur_root or -999) or not L.sounding then
      play_chord(deg, 0, vel, root, sc)
    end
  end
  L.last_root = root + sc[((deg - 1) % n_sc) + 1]
  for i = 0, 11 do L.chroma[i] = (L.chroma[i] or 0) * 0.35 end
end

-- un pas d'arpege ; m = couche a traiter
function M.arp_tick(vel, m)
  if m then M.use(m) end
  local L = M.cur
  if not M.on or L.mode ~= 5 then return end
  if L.arp_dir == 5 then                          -- CHORD : accords de la progression
    if L.arp_block and M.note_off then
      for _, n in ipairs(L.arp_block) do M.note_off(n) end
    end
    local root, sc = key_now() ; local n_sc = #sc
    local pr = M.progs[L.prog_idx]
    L.arp_ci = ((L.arp_ci or 0) % #pr) + 1
    local deg = ((pr[L.arp_ci] - 1) % n_sc) + 1
    local notes = build_chord(deg, 0, root, sc)
    arp_fire_block(notes, vel)
    L.last_root = root + sc[((deg - 1) % n_sc) + 1]
    return
  end
  if L.arp_block and M.note_off then
    for _, n in ipairs(L.arp_block) do M.note_off(n) end ; L.arp_block = nil
  end
  local notes = L.arp_notes
  if not notes or #notes == 0 then return end
  if L.arp_playing and M.note_off then M.note_off(L.arp_playing) ; L.arp_playing = nil end
  local n   = #notes
  local dir = L.arp_dir or 1
  local idx = (dir == 4) and math.random(n) or math.max(1, math.min(n, L.arp_i or 1))
  local note = notes[idx]
  arp_fire(note, vel)
  if dir == 1 then
    L.arp_i = (idx % n) + 1
  elseif dir == 2 then
    local ni = idx - 1 ; L.arp_i = (ni < 1) and n or ni
  elseif dir == 3 then
    if n <= 1 then L.arp_i = 1
    else
      local step = L.arp_bounce or 1 ; local ni = idx + step
      if ni > n then ni = n - 1 ; step = -1 elseif ni < 1 then ni = 2 ; step = 1 end
      L.arp_bounce = step ; L.arp_i = ni
    end
  end
end

-- SEQUENCEUR de groove ; m = couche a traiter
function M.seq_step(vel, m)
  if m then M.use(m) end
  local L = M.cur
  if not M.on or L.mode == 1 then return end
  local n = L.seq_len or 16 ; if n < 1 then n = 1 end
  L.seq_i = (L.seq_i % n) + 1
  local v = L.seq_pat[L.seq_i] ; if v == nil then v = 1 end
  if v <= 0 then return end
  local step = arp_step_sec()
  local function hit()
    if L.mode == 5 then M.arp_tick(vel or 96)
    else arp_fire_block(L.seq_chord or {}, vel or 96) end
  end
  local function fire()
    hit()
    if v >= 2 and clock and clock.run then
      clock.run(function()
        local hits = (v >= 3) and 2 or 1
        local gap  = step / (v >= 3 and 3 or 2)
        for _ = 1, hits do clock.sleep(gap) ; hit() end
      end)
    end
  end
  local sw = L.seq_swing or 0
  if sw > 0 and (L.seq_i % 2) == 0 and clock and clock.run then
    clock.run(function() clock.sleep(step * sw) ; fire() end)
  else
    fire()
  end
end

-- ===== page SEQUENCEUR : edition de la grille (couche editee) =====
function M.seq_enc(n, d, shift)
  local L = M.L[M.mode]
  if shift then
    if n == 2 then L.seq_len = util.clamp((L.seq_len or 16) + d, 1, 32)
    elseif n == 3 then L.seq_swing = util.clamp((L.seq_swing or 0) + d * 0.02, 0, 0.6) end
    return
  end
  if n == 2 then
    L.seq_cur = util.clamp((L.seq_cur or 1) + d, 1, L.seq_len or 16)
  elseif n == 3 then
    local cur = L.seq_cur or 1
    local v = L.seq_pat[cur] ; if v == nil then v = 1 end
    L.seq_pat[cur] = util.clamp(v + d, 0, 3)
  end
end

function M.seq_key(n, shift)
  local L = M.L[M.mode]
  if n == 3 then
    L.seq_on = not L.seq_on ; L.seq_i = 0
    if not L.seq_on then release(L) end
  elseif n == 2 then
    local cur = L.seq_cur or 1
    local v = L.seq_pat[cur] ; if v == nil then v = 1 end
    L.seq_pat[cur] = (v + 1) % 4
  end
end

-- =====================================================================
-- MODE GAMELAN (6) : gamelan indonesien autonome (cf en-tete).
-- =====================================================================
local function gam_scale_tbl(L)
  L = L or M.cur
  return M.scales[M.GAM_SCALES[L.gam_scale]] or M.scales.SLENDRO
end

local function gam_note(deg, r)
  local L = M.cur
  local sc = gam_scale_tbl(L) ; local n_sc = #sc
  local d = (deg or 1) - 1
  local o = math.floor(d / n_sc) ; local idx = (d % n_sc) + 1
  local n = (M.root or 48) + (L.gam_oct + (r or 0) + o) * 12 + sc[idx] + (M.transpose or 0) + (L.xpose or 0)
  while n < 12 do n = n + 12 end ; while n > 108 do n = n - 12 end
  return n
end

-- dynamique + micro-timing courants, poses par gamelan_tick a chaque pas (humanisation)
local gam_dyn_cur = 1.0   -- swell global (0..~1.2)
local gam_jit_cur = 0.004 -- micro-decalage temporel max (s)
-- joue une frappe gamelan : note + extinction apres 'ring' s. section = cle de routing (canal propre).
-- HUMANISE : la velocite recoit le swell + une petite variation par frappe, et la note part avec un
-- micro-decalage aleatoire (pas dead-on la grille) -> jeu plus organique. Une coroutine par frappe
-- (jitter -> note_on -> ring -> note_off). Le PITCH par section decale en mode melo (note imposee prime cote main).
local function gam_fire(note, vel, ring, section)
  if section and M.gam_xpose then
    local xp = M.gam_xpose[section] or 0
    if xp ~= 0 then note = math.max(0, math.min(127, note + xp)) end
  end
  local v = (vel or 80) * (gam_dyn_cur or 1) * (0.92 + math.random() * 0.16)   -- swell + humanisation +-8%
  v = math.max(1, math.min(127, math.floor(v + 0.5)))
  local jit = (gam_jit_cur or 0) > 0 and (math.random() * gam_jit_cur) or 0
  local held = note ; local dur = ring or 0.3 ; local sec = section
  if clock and clock.run then
    clock.run(function()
      if jit > 0 then clock.sleep(jit) end
      if M.note_on then M.note_on(held, v, sec) end
      if M.note_off then clock.sleep(dur) ; M.note_off(held, sec) end
    end)
  elseif M.note_on then
    M.note_on(held, v, sec)
  end
end

function M.gamelan_regen()
  local L = M.cur
  local sc = gam_scale_tbl(L) ; local n_sc = #sc
  local n = L.gam_cycle or 16
  local goals = {} ; local g = math.random(n_sc)
  for k = 1, 4 do
    goals[k] = g
    local dir = (math.random(2) == 1) and 1 or -1
    g = ((g - 1 + dir) % n_sc) + 1
  end
  local b = {} ; local cur = goals[4]
  local per = math.max(1, math.floor(n / 4))
  for k = 1, 4 do
    local goal = goals[k]
    for j = 1, per do
      local idx = (k - 1) * per + j
      if j == per then cur = goal
      elseif cur < goal then cur = cur + 1
      elseif cur > goal then cur = cur - 1
      else cur = ((cur - 1 + ((math.random(2) == 1) and 1 or -1)) % n_sc) + 1 end
      b[idx] = cur
    end
  end
  for i = 1, n do if b[i] == nil then b[i] = goals[((i - 1) % 4) + 1] end end
  -- on GARDE la tete de lecture (L.gpulse) : la nouvelle balungan enchaine depuis le pas courant,
  -- sans remettre le cycle a zero -> pas de coupure. (gpulse vaut deja 0 sur une couche neuve.)
  L.gam_balung = b ; L.gam_seleh = goals
end

-- CREW : jouer A LA DEMANDE une frappe caracteristique d'UNE section (declenchement
-- reseau depuis une autre unite). Reutilise gam_fire/gam_note -> routage par section.
function M.gam_fire_section(section, vel)
  local L = M.cur ; if not L then return end
  local bv = vel or 96
  local sc = gam_scale_tbl(L) ; local nsc = #sc
  local a
  if L.gam_balung and #L.gam_balung > 0 then a = L.gam_balung[math.random(#L.gam_balung)] or 1
  else a = math.random(nsc) end
  local nb = (a % nsc) + 1
  local g  = M.gam_sect or {}
  if section == "gong" then
    gam_fire(gam_note(1, -2), bv * 0.95, 3.2, "gong") ; g.gong = 1
  elseif section == "colo" or section == "kenong" or section == "kempul" then
    gam_fire(gam_note(a, -1), bv * 0.8, 1.4, "colo") ; g.colo = 1
  elseif section == "saron" then
    gam_fire(gam_note(a, 0),  bv * 0.72, 0.5, "saron")
    gam_fire(gam_note(a, -1), bv * 0.55, 0.7, "saron") ; g.saron = 1
  elseif section == "bonang" then
    gam_fire(gam_note(a, 1),  bv * 0.5,  0.18, "bonang")
    gam_fire(gam_note(nb, 2), bv * 0.42, 0.14, "bonang") ; g.bonang = 1
  elseif section == "gender" then
    gam_fire(gam_note(a, 0),     bv * 0.45, 0.55, "gender")
    gam_fire(gam_note(a + 2, 1), bv * 0.36, 0.55, "gender") ; g.gender = 1
  elseif section == "suling" then
    gam_fire(gam_note(a, 2), bv * 0.33, 1.0, "suling") ; g.suling = 1
  elseif section == "kendang" then
    gam_fire(36, bv * 0.9, 0.2, "kendang") ; g.kendang = 1
  else
    gam_fire(gam_note(a, 0), bv * 0.7, 0.4, section or "saron")
  end
end

-- CREW : commande NIAKABY a distance (declenchement reseau depuis une autre unite)
function M.crew_cmd(cmd, arg)
  local L = M.cur ; if not L then return end
  if cmd == "chord" then
    play_chord(1, 0, 94)                       -- accord courant (forme chord_idx) sur la tonique
  elseif cmd == "note" then
    if M.note_on then M.note_on(tonumber(arg) or 60, 96) end
  elseif cmd == "mode" then
    L.mode = (L.mode % #M.mode_names) + 1
  end
end

function M.gamelan_tick(vel, m)
  if m then M.use(m) end
  local L = M.cur
  if not M.on or L.mode ~= 6 then return end
  if not L.gam_balung then M.gamelan_regen() end
  local b = L.gam_balung ; local n = L.gam_cycle or 16
  local total = n * GAM_SUB
  local p = L.gpulse % total
  local beat = math.floor(p / GAM_SUB)
  local sub  = p % GAM_SUB
  local nong = math.max(1, math.floor(n / 4))
  local bv   = vel or 96

  -- ===== JEU ORGANIQUE (dose par VAR = gam_var ; 0 = mecanique/fige) =====
  -- INTENSITE : marche aleatoire a inertie, mise a jour a chaque gongan -> grands ARCS doux
  -- (ca enfle, culmine, retombe) au lieu d'etre constant. Pilote la DENSITE (irama) ET la DYNAMIQUE.
  local var = L.gam_var or 0
  if sub == 0 and beat == 0 then
    -- inertie + poussee aleatoire + leger rappel vers le centre (ebb & flow : ca redescend apres un pic)
    L.gam_intv = (L.gam_intv or 0) * 0.72 + (math.random() - 0.5) * var * 0.5 + (0.5 - (L.gam_int or 0.5)) * 0.06
    L.gam_int  = util.clamp((L.gam_int or 0.5) + (L.gam_intv or 0), 0.05, 1)
    -- a VAR eleve, une nouvelle phrase (balungan) peut emerger sur le gong (evolution lente)
    if var > 0.5 and math.random() < 0.08 then M.gamelan_regen() end
  end
  local intens = L.gam_int or 0.5
  -- irama effectif = niveau de base (E3) + balancement de l'intensite (amplitude = VAR)
  local base = L.gam_irama or 2
  local ir = util.clamp(math.floor(base + (intens - 0.5) * (var * 6) + 0.5), 1, #M.GAM_IRAMA_NAMES)
  if var > 0 and beat >= (n - nong) then ir = util.clamp(ir + 1, 1, #M.GAM_IRAMA_NAMES) end          -- accelerando vers le gong
  L.gam_irama_eff = ir
  local P = M.GAM_IRAMA[ir] or M.GAM_IRAMA[2]                -- preset d'ensemble pour cet irama
  -- DYNAMIQUE (swell) + MICRO-TIMING : nuances douces<->fortes selon l'intensite, accent sur l'appui
  -- de chaque sous-phrase et montee vers le gong ; micro-decalage humain croissant avec VAR.
  local dyn = 0.62 + intens * 0.5
  if beat >= (n - nong) then dyn = dyn + 0.1 end                          -- enfle vers le gong
  if sub == 0 and (beat % nong == 0) then dyn = dyn + 0.08 end            -- accent sur l'appui
  gam_dyn_cur = dyn
  gam_jit_cur = 0.004 + var * 0.013                                       -- ~4ms (toujours) -> ~17ms (VAR max)

  local a    = b[beat + 1]
  local nb   = b[((beat + 1) % n) + 1]
  local nsc  = #(gam_scale_tbl(L))
  local gs   = M.gam_sect                                    -- energie par section (sources CC/OSC)
  local half = math.floor(GAM_SUB / 2)
  -- un pas de densite D (notes/temps) tombe-t-il sur cette subdivision ? renvoie l'index k (0..D-1) ou nil
  local function at(D)
    if D <= 0 then return nil end
    local step = math.max(1, math.floor(GAM_SUB / D))
    if sub % step == 0 then return math.floor(sub / step) end
    return nil
  end

  -- ================= KENDANG (tambour) : CHEF D'ORCHESTRE / metronome =================
  do
    local KD_DONG, KD_TAK, KD_TUK = 36, 40, 43
    if p == 0 then gam_fire(KD_DONG, bv * 0.9, 0.2, "kendang") ; gs.kendang = 1
    elseif sub == 0 then
      local strong = (beat % nong == nong - 1) or (beat % nong == math.floor(nong / 2))
      gam_fire(strong and KD_DONG or KD_TAK, bv * (strong and 0.7 or 0.5), 0.15, "kendang")
      gs.kendang = math.max(gs.kendang, 0.6)
    end
    local kf = P.kf or 0
    if not (L.gam_uni_active or L.gam_burst_active) then                                                  -- (pendant unisson/bursts, le kendang se tait : la coroutine mene)
      if kf >= 1 and sub == half then gam_fire(KD_TAK, bv * 0.4, 0.1, "kendang") end                      -- contretemps
      if kf >= 2 and (sub == math.floor(GAM_SUB/4) or sub == math.floor(3*GAM_SUB/4)) then gam_fire(KD_TUK, bv * 0.33, 0.08, "kendang") end
      if kf >= 3 and (sub % 2 == 1) then gam_fire(KD_TUK, bv * 0.26, 0.06, "kendang") end                 -- roulement
    end
  end

  -- ================= STRUCTURE COLOTOMIQUE =================
  if p == 0 then gam_fire(gam_note(1, -2), bv * 0.95, 3.2, "gong") ; gs.gong = 1 end
  if p == math.floor(total / 2) then gam_fire(gam_note(5 % nsc + 1, -2), bv * 0.7, 2.6, "gong") ; gs.gong = math.max(gs.gong, 0.8) end
  if sub == 0 and (beat % nong == nong - 1) then
    local gi = math.floor(beat / nong) + 1
    gam_fire(gam_note((L.gam_seleh and L.gam_seleh[gi]) or a, -1), bv * 0.8, 1.5, "colo") ; gs.colo = 1
  end
  if sub == 0 and beat > 0 and (beat % nong == math.floor(nong / 2)) then
    gam_fire(gam_note(a, -1), bv * 0.58, 1.1, "colo") ; gs.colo = math.max(gs.colo, 0.7)
  end
  if sub == half and (beat % 2 == 0) then gam_fire(gam_note(a, 0), bv * 0.3, 0.1, "colo") ; gs.colo = math.max(gs.colo, 0.35) end  -- KETHUK

  if L.gam_uni_active or L.gam_burst_active then
    -- UNISSON ou BURSTS actifs : joues par leur coroutine. Le flot interlocking est suspendu
    -- (le colotomique continue de poser l'appui). Pendant la quantisation d'entree les flags
    -- *_active sont encore faux -> le flot continue normalement jusqu'au basculement.
  else
    -- ================= FAMILLE SARON =================
    if sub == 0 then
      gam_fire(gam_note(a, 0),  bv * 0.72, 0.45, "saron")                                 -- SARON BARUNG
      gam_fire(gam_note(a, -1), bv * 0.55, 0.7,  "saron")                                 -- DEMUNG
      gs.saron = 1
    end
    do local k = at(P.pk or 0) ; if k then                                                -- PEKING (octave au-dessus)
      gam_fire(gam_note((k % 2 == 0) and a or nb, 1), bv * 0.5, 0.2, "saron") ; gs.saron = math.max(gs.saron, 0.7)
    end end

    -- ================= GENDER : coeur du balungan (sustain, 2 mains kempyung) =================
    do local k = at(P.gd or 0) ; if k then
      local gn = (k % 2 == 0) and a or nb
      gam_fire(gam_note(gn, 0),     bv * 0.4,  0.55, "gender")
      gam_fire(gam_note(gn + 2, 1), bv * 0.32, 0.55, "gender")                            -- kempyung
      gs.gender = 1
    end end

    -- ================= ELABORATION bonang : mipil -> KOTEKAN interlock =================
    do local k = at(P.b or 0) ; if k then
      if (P.b or 0) >= 4 then                                                             -- KOTEKAN 2 parties (polos/sangsih)
        if k % 2 == 0 then gam_fire(gam_note(a, 1),  bv * 0.42, 0.14, "bonang")           -- polos, octave +1
        else               gam_fire(gam_note(nb, 2), bv * 0.36, 0.12, "bonang") end       -- sangsih, octave +2
      else                                                                                -- MIPIL simple
        gam_fire(gam_note((k % 2 == 0) and a or nb, 1), bv * 0.42, 0.18, "bonang")
      end
      gs.bonang = 1
    end end

    -- ================= VOIX CHANTANTE suling =================
    if (P.su or 0) > 0 and sub == 0 and (beat % 2 == 0) then
      gam_fire(gam_note(a, 2), bv * 0.3, 0.9, "suling") ; gs.suling = 1
    end
  end
  L.gpulse = (L.gpulse + 1) % total
end

-- ===== PASSAGE UNISSON MELODIQUE (kebyar) : toute la couche joue UNE ligne florissante a =====
-- l'unisson (octaves), avec un rythme VARIE (croches, doubles, TRIOLETS, traits rapides) joue
-- avec son propre timing (clock.sync a des fractions, triolets inclus) -> independant de la grille.
-- Tourne dans sa coroutine tant que L.gam_uni ; toggle live. Le flot normal est suspendu pendant ce temps.
local GAM_UNI_CELLS = {
  { 0.5, 0.5 },                                        -- 2 croches
  { 0.25, 0.25, 0.25, 0.25 },                          -- 4 doubles
  { 1/3, 1/3, 1/3 },                                   -- triolet de croches
  { 1/6, 1/6, 1/6, 1/6, 1/6, 1/6 },                    -- sextolet (trait rapide)
  { 0.5, 0.25, 0.25 },                                 -- croche + 2 doubles
  { 0.25, 0.25, 1/6, 1/6, 1/6 },                       -- mix droit + triolet
}
-- borne un degre dans ~2 octaves en le "repliant" (contour qui rebondit aux extremes)
local function gam_reflect(deg, nsc)
  if deg < 1 then deg = 2 - deg end
  if deg > 2 * nsc then deg = 4 * nsc - deg end
  return math.max(1, math.min(2 * nsc, deg))
end
-- UNE frappe a l'unisson : toutes les sections sur le meme degre, etale en octaves (M.cur = L requis)
local function gam_uni_strike(deg, v, ring)
  gam_fire(gam_note(deg, 0),  v * 0.9,  ring,        "saron")
  gam_fire(gam_note(deg, 1),  v * 0.72, ring * 0.8,  "bonang")
  gam_fire(gam_note(deg, 0),  v * 0.55, ring * 1.1,  "gender")
  gam_fire(gam_note(deg, 2),  v * 0.5,  ring * 0.8,  "suling")
  if M.gam_sect then local g = M.gam_sect ; g.saron=1 ; g.bonang=1 ; g.gender=1 ; g.suling=1 end
end

local function gam_unison_player(L)
  L.gam_uni_run = true
  if clock and clock.sync then clock.sync(4) end            -- QUANTISATION D'ENTREE : au prochain debut de mesure
  if not (L.gam_uni and M.on and L.mode == 6) then L.gam_uni_run = false ; return end
  L.gam_uni_active = true
  local deg = (L.gam_seleh and L.gam_seleh[1]) or 1
  local cells = 0
  while M.on and L.mode == 6 do
    local cell = GAM_UNI_CELLS[math.random(#GAM_UNI_CELLS)]   -- chaque cellule = 1 temps pile
    for ci, dur in ipairs(cell) do
      if not (M.on and L.mode == 6) then L.gam_uni_active=false ; L.gam_uni_run=false ; return end
      local nsc = #gam_scale_tbl(L)
      local r = math.random()
      local step = (r < 0.7) and (math.random(2) == 1 and 1 or -1)
                 or (r < 0.9) and (math.random(2) == 1 and 2 or -2)
                 or (math.random(2) == 1 and 3 or -3)
      deg = gam_reflect(deg + step, nsc)
      M.cur = L
      gam_uni_strike(deg, 98, dur * 0.7)
      if ci == 1 then gam_fire(36, 98 * 0.8, 0.1, "kendang") end
      if clock and clock.sync then clock.sync(dur) else break end
    end
    cells = cells + 1
    if cells % 4 == 0 and not L.gam_uni then break end       -- QUANTISATION DE SORTIE : a la mesure
  end
  L.gam_uni_active = false ; L.gam_uni_run = false
end

-- MODE BURSTS (intro de gamelan) : attaques breves/rapides (stabs harmoniques ou traits) separees
-- par de GRANDS SILENCES. Entree quantisee (debut de mesure) ; sortie a la fin d'un cycle burst+silence.
local function gam_burst_player(L)
  L.gam_burst_run = true
  if clock and clock.sync then clock.sync(4) end
  if not (L.gam_burst and M.on and L.mode == 6) then L.gam_burst_run = false ; return end
  L.gam_burst_active = true
  local deg = (L.gam_seleh and L.gam_seleh[1]) or 1
  while L.gam_burst and M.on and L.mode == 6 do
    local nsc = #gam_scale_tbl(L) ; M.cur = L
    if math.random(3) == 1 then
      -- STAB HARMONIQUE : degre + kempyung + octave frappes ensemble, court et fort
      gam_fire(36, 108 * 0.85, 0.1, "kendang")
      gam_fire(gam_note(deg, 0),     104 * 0.9,  0.2,  "saron")
      gam_fire(gam_note(deg, -1),    104 * 0.72, 0.26, "saron")
      gam_fire(gam_note(deg + 2, 1), 104 * 0.7,  0.18, "bonang")   -- kempyung
      gam_fire(gam_note(deg + 4, 2), 104 * 0.6,  0.18, "suling")
      gam_fire(gam_note(deg, 0),     104 * 0.5,  0.3,  "gender")
      if M.gam_sect then local g=M.gam_sect ; g.saron=1 ; g.bonang=1 ; g.gender=1 ; g.suling=1 ; g.kendang=1 end
      if clock and clock.sync then clock.sync(0.25) end
    else
      -- TRAIT RAPIDE : petit run serre a l'unisson
      local len = math.random(3, 6)
      local dir = (math.random(2) == 1) and 1 or -1
      local sp  = (math.random(2) == 1) and (1/6) or 0.25
      gam_fire(36, 108 * 0.8, 0.1, "kendang")
      for i = 1, len do
        if not (L.gam_burst and M.on and L.mode == 6) then break end
        deg = gam_reflect(deg + dir, nsc) ; M.cur = L
        gam_uni_strike(deg, 102, sp * 0.7)
        if clock and clock.sync then clock.sync(sp) else break end
      end
    end
    -- GRAND SILENCE (1 a 4 temps)
    local restb = ({ 1, 2, 2, 3, 3, 4 })[math.random(6)]
    if clock and clock.sync then clock.sync(restb) end
    deg = gam_reflect(deg + (math.random(5) - 3), #gam_scale_tbl(L))   -- deplace le depart du prochain burst
  end
  L.gam_burst_active = false ; L.gam_burst_run = false
end

-- bascules live (exclusives). ON : entre au prochain debut de mesure. OFF : l'utilisateur coupe,
-- la coroutine sort proprement (unisson = a la mesure ; bursts = apres le silence courant).
function M.gam_toggle_unison()
  local L = M.L[6]
  L.gam_uni = not L.gam_uni
  if L.gam_uni then L.gam_burst = false end                 -- exclusif avec les bursts
  if L.gam_uni and not L.gam_uni_run and clock and clock.run then
    clock.run(function() gam_unison_player(L) end)
  end
  if M.on_gam_change and not M._sync_applying then pcall(M.on_gam_change, "unison", L.gam_uni and 1 or 0) end  -- CREW : propage
end
function M.gam_toggle_burst()
  local L = M.L[6]
  L.gam_burst = not L.gam_burst
  if L.gam_burst then L.gam_uni = false end                 -- exclusif avec l'unisson
  if L.gam_burst and not L.gam_burst_run and clock and clock.run then
    clock.run(function() gam_burst_player(L) end)
  end
  if M.on_gam_change and not M._sync_applying then pcall(M.on_gam_change, "burst", L.gam_burst and 1 or 0) end  -- CREW : propage
end

-- ===== CREW : synchro d'etat d'ensemble du gamelan =====
-- Un geste local (toggle/enc irama/gamme) appelle M.on_gam_change(key,val) -> le main diffuse.
-- Une valeur RECUE s'applique via gam_sync_set -> setters (qui NE rappellent PAS le hook) -> pas de boucle.
M.on_gam_change = nil
M._sync_applying = false
function M.gam_set_unison(on)
  local L = M.L[6] ; on = on and true or false
  if (L.gam_uni and true or false) == on then return end
  L.gam_uni = on
  if on then L.gam_burst = false
    if not L.gam_uni_run and clock and clock.run then clock.run(function() gam_unison_player(L) end) end
  end
end
function M.gam_set_burst(on)
  local L = M.L[6] ; on = on and true or false
  if (L.gam_burst and true or false) == on then return end
  L.gam_burst = on
  if on then L.gam_uni = false
    if not L.gam_burst_run and clock and clock.run then clock.run(function() gam_burst_player(L) end) end
  end
end
function M.gam_set_irama(v) local L = M.L[6] ; L.gam_irama = util.clamp(math.floor((v or 2) + 0.5), 1, #M.GAM_IRAMA_NAMES) end
function M.gam_set_scale(v) local L = M.L[6] ; L.gam_scale = ((math.floor((v or 1) + 0.5) - 1) % #M.GAM_SCALES) + 1 end
function M.gam_sync_set(key, val)   -- applique une valeur recue du reseau (sans re-diffuser)
  M._sync_applying = true
  if     key == "scale"  then M.gam_set_scale(val)
  elseif key == "irama"  then M.gam_set_irama(val)
  elseif key == "unison" then M.gam_set_unison((tonumber(val) or 0) ~= 0)
  elseif key == "burst"  then M.gam_set_burst((tonumber(val) or 0) ~= 0)
  elseif key == "regen"  then M.gamelan_regen() end
  M._sync_applying = false
end

-- mise a jour ~30 Hz (mode NOTE) ; m = couche a traiter
function M.update(rms, freq, centroid, flatness, dt, m)
  if m then M.use(m) end
  local L = M.cur
  dt = dt or (1/30)
  L.since = L.since + dt
  if not M.on then if L.sounding then release(L) end ; return end
  if M.hold then return end
  if L.mode ~= 1 then return end
  local active = (rms or 0) > M.thr and (freq or 0) > 30
  if active then
    L.sil_t = 0
    local mm = freq_to_midi(freq)
    if mm then
      local deg, oct = nearest_degree(mm)
      L.last_root = M.root + oct * 12 + scale()[deg]
      if deg == L.pend_deg then L.pend_cnt = L.pend_cnt + 1
      else L.pend_deg, L.pend_oct, L.pend_cnt = deg, oct, 1 end
      local same   = (deg == L.cur_deg)
      local stable = (not L.sounding) or same or (L.pend_cnt >= 3)
      if ((deg ~= L.cur_deg) or not L.sounding) and stable and L.since > 0.08 then
        local vel = math.max(20, math.min(127, math.floor((rms or 0) * 600 + 25)))
        play_chord(deg, L.pend_oct, vel)
        L.since = 0
      end
    end
  else
    L.sil_t = L.sil_t + dt
    if L.sounding and L.sil_t > (M.sil_rel or 0.45) then release(L) end
  end
end

-- ===== ecrans =====
local NOTE_NM = { "C","C#","D","D#","E","F","F#","G","G#","A","A#","B" }
local function note_name(n) return NOTE_NM[(n % 12) + 1] .. tostring(math.floor(n / 12) - 1) end

function M.redraw_seq()
  local L = M.L[M.mode]
  screen.clear() ; screen.font_size(8)
  screen.level(15) ; screen.move(0, 8) ; screen.text("NIAKABY SEQ")
  screen.level(10) ; screen.move(60, 8) ; screen.text(M.mode_names[M.mode])
  screen.level(L.seq_on and 13 or 5) ; screen.move(126, 8) ; screen.text_right(L.seq_on and "ON" or "off")
  screen.level(4) ; screen.move(0, 18) ; screen.text("LEN " .. (L.seq_len or 16))
  screen.level(4) ; screen.move(60, 18) ; screen.text("SWING " .. math.floor((L.seq_swing or 0) * 100) .. "%")
  if L.mode == 1 then screen.level(12) ; screen.move(126, 18) ; screen.text_right("pas en NOTE") end
  local n = L.seq_len or 16
  local cw = 8
  for i = 1, n do
    local col = (i - 1) % 16 ; local row = math.floor((i - 1) / 16)
    local x = col * cw ; local y = 26 + row * 16
    local v = L.seq_pat[i] ; if v == nil then v = 1 end
    local cur = (i == L.seq_cur) ; local ph = (i == L.seq_i) and L.seq_on
    if v > 0 then
      local h = 2 + v * 3
      screen.level(ph and 15 or 10) ; screen.rect(x + 1, y + 10 - h, cw - 2, h) ; screen.fill()
    else
      screen.level(3) ; screen.rect(x + 1, y + 8, cw - 2, 2) ; screen.fill()
    end
    if cur then screen.level(15) ; screen.rect(x, y - 2, cw, 14) ; screen.stroke() end
    if ph and not cur then screen.level(6) ; screen.rect(x, y - 2, cw, 14) ; screen.stroke() end
  end
  screen.level(4) ; screen.move(0, 63) ; screen.text("E2pas E3val K2cyc K3on")
  screen.update()
end

function M.redraw_gamelan()
  local L = M.L[M.mode]
  screen.clear() ; screen.font_size(8)
  screen.level(15) ; screen.move(2, 8) ; screen.text("GAMELAN")
  screen.level(M.on and 13 or 5) ; screen.move(126, 8) ; screen.text_right(M.on and "ON" or "off")
  screen.level(4)  ; screen.move(2, 20) ; screen.text("E2 gamme")
  screen.level(15) ; screen.move(126, 20) ; screen.text_right(M.GAM_SCALES[L.gam_scale] or "?")
  screen.level(4)  ; screen.move(2, 30) ; screen.text("E3 irama")
  screen.level(15) ; screen.move(74, 30) ; screen.text(M.GAM_IRAMA_NAMES[L.gam_irama] or "?")
  screen.level((L.xpose or 0) ~= 0 and 15 or 5) ; screen.move(126, 30)
  screen.text_right("REG " .. string.format("%+d", L.xpose or 0))      -- K1 maintenu + E3 octave / E2 demi-ton
  -- VAR (K2+E3) + TUNE ALL (K2+E2) : accordage global sur le gamelan
  screen.level(4)  ; screen.move(2, 40) ; screen.text("VAR " .. math.floor((L.gam_var or 0) * 100) .. "%")
  screen.level(M.gam_tune_all and 15 or 4) ; screen.move(74, 40)
  screen.text("TUNE ALL " .. (M.gam_tune_all and "ON" or "off"))
  local b = L.gam_balung
  if b then
    local n = L.gam_cycle or 16
    local beat = math.floor((L.gpulse % (n * GAM_SUB)) / GAM_SUB)
    local cw = math.max(2, math.floor(124 / n))
    local n_sc = #(gam_scale_tbl(L))
    for i = 1, n do
      local x = 2 + (i - 1) * cw
      local h = 2 + ((b[i] or 1) / math.max(1, n_sc)) * 10
      local cur = ((i - 1) == beat) and M.on
      screen.level(cur and 15 or 6)
      screen.rect(x, 56 - h, math.max(2, cw - 1), h) ; screen.fill()
    end
  end
  if     L.gam_uni_active   then screen.level(15) ; screen.move(2, 50) ; screen.text(">>> UNISSON <<<")
  elseif L.gam_uni          then screen.level(8)  ; screen.move(2, 50) ; screen.text("unisson... (se cale)")
  elseif L.gam_burst_active then screen.level(15) ; screen.move(2, 50) ; screen.text(">>> BURSTS <<<")
  elseif L.gam_burst        then screen.level(8)  ; screen.move(2, 50) ; screen.text("bursts... (se cale)") end
  screen.level(4) ; screen.move(2, 63) ; screen.text("K1+K2 unisson  K1+K3 bursts")
  screen.update()
end

function M.redraw()
  local L = M.L[M.mode]
  if M.mode == 6 then return M.redraw_gamelan() end
  screen.clear() ; screen.font_size(8)
  screen.level(15); screen.move(2, 8);  screen.text("NIAKABY")
  if M.hold then screen.level(15); screen.move(60, 8); screen.text("[HOLD]") end
  screen.level(M.on and 13 or 5); screen.move(126, 8)
  screen.text_right(M.mode_names[M.mode] .. (M.on and " ON" or " off"))

  if M.mode == 5 then
    if L.arp_dir == 5 then
      screen.level(4);  screen.move(2, 22);  screen.text("E2 PROG")
      screen.level(15); screen.move(126, 22); screen.text_right("CH " .. (M.prog_names[L.prog_idx] or "?"))
    else
      screen.level(4);  screen.move(2, 22);  screen.text("E2 DIR")
      screen.level(15); screen.move(74, 22); screen.text(M.ARP_DIR_NAMES[L.arp_dir])
    end
    screen.level(4);  screen.move(2, 32);  screen.text("E3 VITESSE")
    screen.level(15); screen.move(74, 32); screen.text(M.ARP_RATE_NAMES[L.arp_rate_idx])
  elseif M.mode == 3 or M.mode == 4 then
    screen.level(4);  screen.move(2, 22);  screen.text("E2 PROG")
    screen.level(15); screen.move(56, 22); screen.text(M.prog_names[L.prog_idx])
    screen.level(4);  screen.move(2, 32);  screen.text("E3 VITESSE")
    screen.level(15); screen.move(74, 32); screen.text(M.HARM_RATE_NAMES[L.harm_rate_idx])
  else
    screen.level(4);  screen.move(2, 22);  screen.text("E2 GAMME")
    screen.level(15); screen.move(74, 22); screen.text((M.mode == 2) and "MGEN" or M.scale_names[L.scale_idx])
    screen.level(4);  screen.move(2, 32);  screen.text("E3 OCT")
    screen.level(15); screen.move(74, 32); screen.text(string.format("%+d", L.octave))
  end
  screen.level(4);  screen.move(2, 42);  screen.text("K2")
  screen.level(15); screen.move(20, 42); screen.text(M.chord_names[L.chord_idx])
  do
    local g = L.arp_gate or 0.8
    screen.level(4);  screen.move(66, 42);  screen.text("GATE")
    screen.level(15); screen.move(126, 42)
    screen.text_right((g <= 0.12) and "TRIG" or ((g >= 1.0) and "LEG" or (math.floor(g * 100) .. "%")))
  end

  screen.level(4); screen.move(2, 54); screen.text("K1 mode")
  if M.mode == 5 then
    if L.arp_dir == 5 then
      screen.level(15); screen.move(52, 54)
      local pr = M.progs[L.prog_idx]
      screen.text((M.prog_names and M.prog_names[L.prog_idx] or "") ..
        (pr and (" " .. tostring(pr[L.arp_ci or 1] or "")) or ""))
    elseif L.arp_notes and L.arp_notes[1] then
      screen.level(15); screen.move(52, 54)
      screen.text((L.arp_playing and (note_name(L.arp_playing) .. " ") or "") .. "(" .. #L.arp_notes .. ")")
    end
  elseif L.sounding and L.cur_notes[1] then
    local s = ""
    for i, n in ipairs(L.cur_notes) do s = s .. note_name(n) .. " " end
    if #s > 20 then s = string.sub(s, 1, 20) end
    screen.level(15); screen.move(52, 54); screen.text(s)
  end
  local on = {}
  for i, k in ipairs(M.src_keys) do if M.src[k] then on[#on + 1] = M.src_labels[i] end end
  screen.level(8); screen.move(2, 63)
  screen.text("ecoute " .. (#on > 0 and table.concat(on, "+") or "--"))
  -- registre propre de la couche (K1 maintenu + E3 octave / E2 demi-ton)
  screen.level((L.xpose or 0) ~= 0 and 15 or 5) ; screen.move(126, 63)
  screen.text_right("REG " .. string.format("%+d", L.xpose or 0))
  screen.update()
end

function M.enc(n, d)
  local L = M.L[M.mode]
  if n == 2 then
    if M.mode == 5 then
      local nprog = #M.progs
      local flat  = (L.arp_dir < 5) and L.arp_dir or (4 + (L.prog_idx or 1))
      flat = util.clamp(flat + d, 1, 4 + nprog)
      if flat <= 4 then L.arp_dir = flat
      else L.arp_dir = 5 ; L.prog_idx = flat - 4 ; L.arp_ci = 0 end
    elseif M.mode == 3 or M.mode == 4 then
      L.prog_idx = ((L.prog_idx - 1 + d) % #M.progs) + 1
      L.prog_pos = 1
    elseif M.mode == 6 then
      -- changement de gamme SANS saut : on garde le CONTOUR de la balungan en remappant les
      -- degres proportionnellement a la nouvelle gamme -> le jeu continue, fluide (pas de reset).
      local oldsc = M.scales[M.GAM_SCALES[L.gam_scale]] ; local oldL = (oldsc and #oldsc) or 5
      L.gam_scale = ((L.gam_scale - 1 + d) % #M.GAM_SCALES) + 1
      local newsc = M.scales[M.GAM_SCALES[L.gam_scale]] ; local newL = (newsc and #newsc) or 5
      local function remap(deg)
        if oldL <= 1 then return 1 end
        local r = ((deg or 1) - 1) / (oldL - 1)
        return math.max(1, math.min(newL, math.floor(r * (newL - 1) + 0.5) + 1))
      end
      if type(L.gam_balung) == "table" then for i = 1, #L.gam_balung do L.gam_balung[i] = remap(L.gam_balung[i]) end end
      if type(L.gam_seleh)  == "table" then for i = 1, #L.gam_seleh  do L.gam_seleh[i]  = remap(L.gam_seleh[i])  end end
      if M.on_gam_change and not M._sync_applying then pcall(M.on_gam_change, "scale", L.gam_scale) end  -- CREW : propage la gamme
    else
      L.scale_idx = ((L.scale_idx - 1 + d) % #M.scale_names) + 1
    end
  elseif n == 3 then
    if M.mode == 5 then
      L.arp_rate_idx = util.clamp(L.arp_rate_idx + d, 1, #M.ARP_RATE)
    elseif M.mode == 3 or M.mode == 4 then
      L.harm_rate_idx = util.clamp(L.harm_rate_idx + d, 1, #M.HARM_RATE)
    elseif M.mode == 6 then
      L.gam_irama = util.clamp(L.gam_irama + d, 1, #M.GAM_IRAMA_NAMES)
      if M.on_gam_change and not M._sync_applying then pcall(M.on_gam_change, "irama", L.gam_irama) end  -- CREW : propage l'irama
    else
      L.octave = util.clamp(L.octave + d, -2, 2)
    end
  end
end

function M.key(n)
  if n == 3 then
    M.on = not M.on
    if not M.on then M.release() end
  elseif n == 2 then
    M.cur = M.L[M.mode]
    if M.mode == 6 then M.gamelan_regen()
    else M.cur.chord_idx = (M.cur.chord_idx % #M.chord_names) + 1 end
  elseif n == 1 then
    M.mode = (M.mode % #M.mode_names) + 1        -- K1 : change la couche EDITEE (ne stoppe rien)
    M.cur  = M.L[M.mode]
  end
end

-- ===== page SRC : 5 sources (partagees) + TONALITE (par couche editee) =====
function M.enc_src(n, d)
  local L = M.L[M.mode]
  if n == 2 then
    M.src_cursor = ((M.src_cursor - 1 + d) % #M.src_keys) + 1
  elseif n == 3 then
    L.key_from = ((L.key_from - 1 + d) % #M.KEY_FROM_NAMES) + 1
  end
end

function M.key_src(n)
  if n == 3 then
    local k = M.src_keys[M.src_cursor]
    M.src[k] = not M.src[k]
  elseif n == 2 then
    M.hold = not M.hold
  end
end

function M.redraw_src()
  local L = M.L[M.mode]
  screen.clear() ; screen.font_size(8)
  screen.level(15); screen.move(2, 8); screen.text("NIAKABY SRC")
  screen.move(126, 8); screen.text_right(M.on and "ON" or "off")
  local ys = { 18, 26, 34, 42, 50 }
  for i = 1, #M.src_keys do
    local k   = M.src_keys[i]
    local sel = (i == M.src_cursor)
    screen.level(sel and 15 or (M.src[k] and 10 or 4))
    screen.move(sel and 2 or 10, ys[i])
    screen.text((sel and "> " or "") .. M.src_labels[i])
    screen.level(M.src[k] and 15 or 3)
    screen.move(86, ys[i]); screen.text(M.src[k] and "[X]" or "[ ]")
  end
  screen.level(4);  screen.move(2, 58);  screen.text("E3 TONALITE")
  local kftxt = M.KEY_FROM_NAMES[L.key_from]
  if L.key_from == 4 or L.key_from == 5 then kftxt = kftxt .. " " .. (L.det_scale == "MINOR" and "min" or "MAJ") end
  screen.level(15); screen.move(126, 58); screen.text_right(kftxt)
  screen.level(4);  screen.move(2, 64);  screen.text("E2 sel  K3 src")
  screen.level(M.hold and 15 or 5);  screen.move(126, 64);  screen.text_right("K2 HOLD " .. (M.hold and "ON" or "off"))
  screen.update()
end

-- ===== SOUS-MENU ROUTING DES SECTIONS GAMELAN : DEVICE + CANAL + NOTE par instrument =====
function M.gam_route_enc(n, d)
  if n == 2 then
    M.gam_ch_cur = ((M.gam_ch_cur - 1 + d) % #M.GAM_SECTIONS) + 1
  elseif n == 3 then
    local k = M.GAM_SECTIONS[M.gam_ch_cur]
    if     M.gam_fld == 1 then M.gam_dev[k]     = util.clamp((M.gam_dev[k] or 0) + d, 0, 4)         -- 0 = tous les devices de la couche
    elseif M.gam_fld == 2 then M.gam_ch[k]      = util.clamp((M.gam_ch[k] or 0) + d, 0, 16)         -- 0 = canal par defaut
    elseif M.gam_fld == 3 then M.gam_note_ov[k] = util.clamp((M.gam_note_ov[k] or -1) + d, -1, 127) -- -1 = melodique naturel
    else                       M.gam_xpose[k]   = util.clamp((M.gam_xpose[k] or 0) + d, -36, 36)    -- PITCH (demi-tons) en mode melo
    end
    if M.gam_flush then M.gam_flush() end                     -- coupe ce qui sonnait sur l'ancien routing (anti-note bloquee)
  end
end

function M.gam_route_key(n)
  if n == 3 then                                              -- K3 : champ edite (DEVICE -> CANAL -> NOTE -> PITCH)
    M.gam_fld = (M.gam_fld % 4) + 1
  elseif n == 2 then                                          -- K2 : remet le champ courant au defaut
    local k = M.GAM_SECTIONS[M.gam_ch_cur]
    if     M.gam_fld == 1 then M.gam_dev[k] = 0
    elseif M.gam_fld == 2 then M.gam_ch[k] = 0
    elseif M.gam_fld == 3 then M.gam_note_ov[k] = -1
    else                       M.gam_xpose[k] = 0 end
    if M.gam_flush then M.gam_flush() end                     -- remise a zero : coupe tout ce qui sonnait
  end
end

function M.redraw_gam_route()
  screen.clear() ; screen.font_size(8)
  screen.level(15) ; screen.move(2, 8) ; screen.text("GAMELAN ROUTE")
  local FN  = { "DEVICE", "CANAL", "NOTE", "PITCH" }
  local SHORT = { "GONG", "COLO", "SARON", "BONG", "GEND", "SUL", "KEND" }
  screen.level(10) ; screen.move(126, 8) ; screen.text_right("E3=" .. FN[M.gam_fld])
  screen.level(3)  ; screen.move(0, 11) ; screen.line(127, 11) ; screen.stroke()
  local ys = { 19, 25, 31, 37, 43, 49, 55 }
  for i = 1, #M.GAM_SECTIONS do
    local k   = M.GAM_SECTIONS[i]
    local sel = (i == M.gam_ch_cur)
    local dv  = M.gam_dev[k] or 0 ; local ch = M.gam_ch[k] or 0
    local nt  = M.gam_note_ov[k] or -1 ; local xp = M.gam_xpose[k] or 0
    screen.level(sel and 15 or 4) ; screen.move(0, ys[i])
    screen.text((sel and ">" or " ") .. (SHORT[i] or k))
    -- 4 colonnes : device / canal / note / pitch (colonne editee en surbrillance sur la ligne selectionnee)
    screen.level((sel and M.gam_fld == 1) and 15 or (dv > 0 and 9 or 3)) ; screen.move(38, ys[i])
    screen.text(dv > 0 and ("d" .. dv) or "d-")
    screen.level((sel and M.gam_fld == 2) and 15 or (ch > 0 and 9 or 3)) ; screen.move(56, ys[i])
    screen.text(ch > 0 and ("c" .. ch) or "c-")
    screen.level((sel and M.gam_fld == 3) and 15 or (nt >= 0 and 9 or 3)) ; screen.move(78, ys[i])
    screen.text(nt >= 0 and ("n" .. nt) or "melo")
    screen.level((sel and M.gam_fld == 4) and 15 or (xp ~= 0 and 9 or 3)) ; screen.move(104, ys[i])
    screen.text(string.format("%+d", xp))
  end
  screen.level(4) ; screen.move(126, 63) ; screen.text_right("E2sel E3val K3champ K2def")
  screen.update()
end

-- gamme + tonique ACTUELLES du gamelan (pour accorder MGEN/METABO/autres couches dessus)
function M.gamelan_tuning()
  local L = M.L[6]
  local name = M.GAM_SCALES[L.gam_scale]
  return M.scales[name], (M.root or 48) + (M.transpose or 0), name
end

-- ===== persistance des couches =====
function M.save_state()
  local out = {}
  for m = 1, M.NLAYERS do
    local L = M.L[m]
    out[m] = { scale_idx=L.scale_idx, octave=L.octave, chord_idx=L.chord_idx, xpose=L.xpose,
      prog_idx=L.prog_idx, arp_dir=L.arp_dir, arp_rate_idx=L.arp_rate_idx,
      harm_rate_idx=L.harm_rate_idx, arp_gate=L.arp_gate, key_from=L.key_from,
      seq_on=L.seq_on, seq_len=L.seq_len, seq_pat=L.seq_pat, seq_swing=L.seq_swing,
      gam_scale=L.gam_scale, gam_irama=L.gam_irama, gam_var=L.gam_var }
  end
  return out
end
function M.restore_state(st)
  if type(st) ~= "table" then return end
  for m = 1, M.NLAYERS do
    local s = st[m] ; local L = M.L[m]
    if type(s) == "table" then
      for k, v in pairs(s) do if v ~= nil then L[k] = v end end
      L.prog_idx = util.clamp(L.prog_idx or 1, 1, #M.progs)
      if type(L.seq_pat) ~= "table" then L.seq_pat = {} end
    end
  end
end

return M
