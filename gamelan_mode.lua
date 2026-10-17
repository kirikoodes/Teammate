-- gamelan_mode.lua
-- Mode Gamelan autonome pour Monome Norns.
-- Prototype : cycles rythmiques imbriques (polyrythmie gamelan) + gammes
-- non temperees (slendro / pelog, approximees en cents) + un "gong ageng"
-- qui marque le cycle long.
--
-- AUTONOME : n'a besoin de rien d'autre que le Norns lui-meme.
--   - Synthese : moteur interne "PolyPerc" (fourni avec tous les Norns,
--     aucune install ni SuperCollider custom requis).
--   - Pas de connexion a Teammate, systema8os ou au robot : ce script est
--     volontairement independant (demande explicite de Koo), et peut
--     tourner seul sur le Norns.
--
-- Installation : copier ce fichier dans dust/code/gamelan_mode/gamelan_mode.lua
-- sur la carte SD du Norns (ou via maiden), puis le lancer comme un script
-- normal depuis le menu SELECT.
--
-- Controles :
--   K2            : start/stop
--   K3            : change de gamme (SLENDRO <-> PELOG)
--   E1            : tempo (bpm du pulse de base)
--   E2            : densite des couches rythmiques (bonang/saron)
--   E3            : transposition (octave)

engine.name = "PolyPerc"

-- ---------------------------------------------------------------------
-- Gammes non temperees, en cents relatifs a la tonique (0 = tonique).
-- Valeurs approximatives usuelles pour slendro (5 notes quasi equidistantes,
-- ~240 cents d'ecart) et pelog (7 notes, intervalles inegaux, ici le sous-
-- ensemble pentatonique pelog bem le plus repandu en demonstration).
-- Converties ensuite en ratio de frequence : 2^(cents/1200).
-- ---------------------------------------------------------------------
local SCALES = {
  SLENDRO = { name = "slendro", cents = {0, 231, 474, 702, 933} },        -- 5 notes, quasi-equidistant
  PELOG   = { name = "pelog",   cents = {0, 120, 316, 540, 702, 785, 1010} }, -- 7 notes, intervalles inegaux
}
local scale_order = {"SLENDRO", "PELOG"}
local scale_idx = 1

local BASE_FREQ = 130.81 -- C3, tonique de reference (reglable via E3 -> octave)
local octave_shift = 0

-- ---------------------------------------------------------------------
-- Structure cyclique gamelan : plusieurs couches ("instruments") jouent
-- des subdivisions differentes du MEME cycle, imbriquees (polyrythmie),
-- et le "gong ageng" ferme le cycle long. C'est l'equivalent du colotomic
-- structure gamelan : les instruments les plus graves jouent le moins
-- souvent, les plus aigus le plus souvent.
-- cycle_len = nombre de pulses de base dans un cycle complet (ici 16).
-- Chaque couche ne sonne que sur les pulses multiples de son "div".
-- ---------------------------------------------------------------------
local CYCLE_LEN = 16

local layers = {
  { name = "gong",   div = 16, degree_fn = function() return 1 end,                 amp = 1.0, rel = 2.2, cut = 400 },  -- gong ageng : marque le debut du cycle
  { name = "kenong", div = 8,  degree_fn = function(i) return (i % 2 == 0) and 3 or 1 end, amp = 0.75, rel = 1.2, cut = 900 },
  { name = "saron",  div = 2,  degree_fn = function(i) return (i * 2) % 5 + 1 end,   amp = 0.5,  rel = 0.25, cut = 2200 },
  { name = "bonang", div = 1,  degree_fn = function(i) return (i * 3) % 5 + 1 end,   amp = 0.3,  rel = 0.12, cut = 4200 },
}

local running = false
local pulse_count = 0
local bpm = 100
local density = 1.0 -- 0..1 : probabilite de jeu des couches rapides (saron/bonang), le gong et le kenong restent fixes (structure colotomique)
local clock_id = nil

local function current_scale()
  return SCALES[scale_order[scale_idx]]
end

-- degree (1-based) -> frequence, avec repliement d'octave si le degre
-- depasse la taille de la gamme.
local function freq_of_degree(degree)
  local sc = current_scale()
  local n = #sc.cents
  local oct = math.floor((degree - 1) / n)
  local idx = ((degree - 1) % n) + 1
  local cents = sc.cents[idx] + (oct + octave_shift) * 1200
  return BASE_FREQ * (2 ^ (cents / 1200))
end

local function hit(layer, i)
  local f = freq_of_degree(layer.degree_fn(i))
  engine.hz(f)
  engine.amp(layer.amp)
  engine.release(layer.rel)
  engine.cutoff(layer.cut)
  -- PolyPerc declenche sur tout changement de hz ; on force une nouvelle
  -- note en re-poussant hz juste apres pour garantir le retrigger.
  engine.hz(f)
end

local function tick()
  for _, layer in ipairs(layers) do
    if pulse_count % layer.div == 0 then
      local fire = true
      if layer.div <= 2 then
        -- couches rapides (saron/bonang) : la densite reglee a E2 decide si
        -- ce coup particulier sonne, pour varier la texture sans casser le
        -- cycle colotomique (gong/kenong toujours stables).
        fire = math.random() < density
      end
      if fire then
        hit(layer, math.floor(pulse_count / layer.div))
      end
    end
  end
  pulse_count = (pulse_count + 1) % CYCLE_LEN
end

local function start()
  if running then return end
  running = true
  pulse_count = 0
  clock_id = clock.run(function()
    while running do
      clock.sync(1 / 4) -- pulse de base = double-croche au tempo du clock Norns
      tick()
    end
  end)
end

local function stop()
  running = false
  if clock_id then
    clock.cancel(clock_id)
    clock_id = nil
  end
end

function init()
  params:add_separator("GAMELAN MODE")
  params:add_control("gamelan_bpm", "tempo", controlspec.new(40, 220, "lin", 1, bpm, "bpm"))
  params:set_action("gamelan_bpm", function(v)
    bpm = v
    clock.tempo = v
  end)
  clock.tempo = bpm
end

function key(n, z)
  if z == 1 then
    if n == 2 then
      if running then stop() else start() end
    elseif n == 3 then
      scale_idx = (scale_idx % #scale_order) + 1
    end
  end
  redraw()
end

function enc(n, d)
  if n == 1 then
    bpm = util.clamp(bpm + d, 40, 220)
    clock.tempo = bpm
  elseif n == 2 then
    density = util.clamp(density + d * 0.05, 0, 1)
  elseif n == 3 then
    octave_shift = util.clamp(octave_shift + d, -2, 2)
  end
  redraw()
end

function redraw()
  screen.clear()
  screen.move(0, 10)
  screen.text("GAMELAN MODE")
  screen.move(0, 24)
  screen.text("gamme: " .. current_scale().name)
  screen.move(0, 34)
  screen.text("bpm: " .. bpm .. "  oct: " .. octave_shift)
  screen.move(0, 44)
  screen.text("densite: " .. string.format("%.2f", density))
  screen.move(0, 54)
  screen.text(running and "> EN COURS (K2 stop)" or "> ARRETE (K2 start)")
  screen.move(0, 63)
  screen.text("pulse: " .. pulse_count .. "/" .. CYCLE_LEN)
  screen.update()
end

function cleanup()
  stop()
end
