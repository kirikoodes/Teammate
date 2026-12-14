-- lib/mind.lua
-- Couche d'ECOUTE PARTAGEE de TEAMMATE.
-- Transforme les features audio instantanees (rms/freq/centroide/gate) en une
-- IMAGE MUSICALE DANS LE TEMPS : enveloppe d'energie, montee/chute, densite de
-- jeu, tension lente (arc), registre, etat de phrase (parle / respire / silence)
-- et une "humeur" lisible.
--
-- Pour l'instant : OBSERVATION PURE. Aucun effet sur le son. Le but est de
-- donner une conscience commune que les autres modules pourront consulter plus
-- tard (un seul "musicien" au lieu de plusieurs reacteurs en parallele), et de
-- RENDRE VISIBLE ce que TEAMMATE entend (page MIND).

local M = {}

M.on        = false -- influence DYNAMIQUE sur le compagnon (opt-in, K3) ; observation toujours active
M.energy    = 0     -- enveloppe rapide (0..1)
M.energy_sl = 0     -- enveloppe lente (contexte, 0..1)
M.build     = 0     -- -1 (chute) .. +1 (montee)
M.density   = 0     -- evenements de jeu / fenetre (0..1)
M.tension   = 0     -- arc lent (0..1) : monte vite, redescend lentement
M.bright    = 0     -- brillance (centroide normalise, 0..1)
M.register  = 0     -- grave 0 .. aigu 1
M.phrase    = "--"  -- SPEAKING / GAP / QUIET
M.phrase_len= 0     -- duree de la phrase en cours (s)
M.gap_len   = 0     -- duree du silence en cours (s)
M.mood      = "--"  -- humeur lisible

M.energy_long = 0   -- enveloppe tres lente (~30 s) de ton energie : "as-tu chargé récemment"
M.arc       = 0     -- ARC MACRO 0..1 : dramaturgie autonome sur des minutes
M.arc_phase = "CALM"-- CALM / BUILD / PEAK / RELEASE
M.drive     = 0     -- intensite globale pour le comportement (tension immediate + arc)
M.pattern   = 0     -- MOTIF RECONNU 0..1 : ce qu'il entend revient (boucle, riff, phrase repetee)
M.pat_period= 0     -- periode du motif reconnu (s)

local spk     = false
local onset_t = {}  -- horodatages recents (pour la densite)
local last_midi, last_on_t = nil, 0   -- changement de note = attaque (un synthe qui enchaine sans silence)

-- ===== RECONNAISSANCE DE MOTIFS =====
-- 12 s de memoire a 15 Hz : hauteur (octaves), centroide (kHz), niveau, attaque.
-- Toutes les 0,4 s, les 2,4 dernieres secondes sont comparees a ce qui a ete entendu 0,3 a 6 s plus tot
-- (auto-similarite / matrice de recurrence : Foote 2000). Un motif qui revient, meme fait de notes
-- differentes, donne une distance faible -> motif reconnu (Huron 2006 : l'attente comblee = plaisir).
local PAT_HZ, PAT_N, PAT_W, PAT_MAXLAG = 15, 180, 36, 90
local pb, pres = {}, {}
for i = 1, PAT_N * 4 do pb[i] = 0 end
for i = 1, PAT_N do pres[i] = 0 end
local pn, pacc, pat_at, p_lf, p_lv = 0, 0, 0, 7, 0
local FLOOR = { 0.08, 0.12, 0.03, 0.03 }
local pat_stab = 0

local function pat_push(lf, c, lv, present)
  local k = pn % PAT_N
  pb[k * 4 + 1] = lf ; pb[k * 4 + 2] = c ; pb[k * 4 + 3] = lv ; pb[k * 4 + 4] = math.max(0, lv - p_lv) * 4
  pres[k + 1] = present and 1 or 0
  p_lv = lv ; pn = pn + 1
end

local function pat_eval()
  local L = math.min(PAT_N, pn)
  if L < PAT_W + 10 then return end
  local base = pn - L
  local function idx(i) return (base + i) % PAT_N end            -- i = 0 : le plus ancien
  -- present assez recemment ?
  local recent = 0
  for i = L - PAT_W, L - 1 do recent = recent + pres[idx(i) + 1] end
  if recent < PAT_W * 0.6 then M.pattern = M.pattern * 0.8 ; return end
  -- echelle de chaque dimension = son ecart-type (une dimension constante ne compte pas)
  local mu, sd, w = { 0, 0, 0, 0 }, { 0, 0, 0, 0 }, {}
  for i = 0, L - 1 do local o = idx(i) * 4 ; for d = 1, 4 do mu[d] = mu[d] + pb[o + d] / L end end
  for i = 0, L - 1 do local o = idx(i) * 4 ; for d = 1, 4 do sd[d] = sd[d] + (pb[o + d] - mu[d]) ^ 2 / L end end
  for d = 1, 4 do w[d] = 1 / math.max(FLOOR[d], math.sqrt(sd[d])) end
  local dist, best, mean, cnt = {}, math.huge, 0, 0
  for lag = 5, PAT_MAXLAG do
    if lag + PAT_W > L then break end
    local s = 0
    for i = L - PAT_W, L - 1 do
      local a, b = idx(i) * 4, idx(i - lag) * 4
      for d = 1, 4 do local e = (pb[a + d] - pb[b + d]) * w[d] ; s = s + math.min(4, e * e) end
    end
    dist[lag] = s / (PAT_W * 4)
    if dist[lag] < best then best = dist[lag] end
    mean = mean + dist[lag] ; cnt = cnt + 1
  end
  if cnt == 0 then return end
  mean = mean / cnt
  -- on ne cherche la periode qu'APRES la decorrelation : une note tenue ressemble a elle-meme 0,3 s plus tard,
  -- ce n'est pas un motif (principe de la detection de periode : premier creux apres la montee)
  local L0 = nil
  for lag = 5, PAT_MAXLAG do if dist[lag] and dist[lag] >= mean then L0 = lag ; break end end
  if not L0 then M.pattern = M.pattern * 0.8 ; return end            -- son qui ne change pas : pas un motif
  best = math.huge
  for lag = L0, PAT_MAXLAG do if dist[lag] and dist[lag] < best then best = dist[lag] end end
  if best == math.huge then M.pattern = M.pattern * 0.8 ; return end
  local bestL = L0
  for lag = L0, PAT_MAXLAG do                                       -- la periode, pas un multiple
    if dist[lag] and dist[lag] <= best * 1.15 + 0.02 then bestL = lag ; break end
  end
  local contrast = mean > 0 and (1 - best / mean) or 0
  local absolute = math.max(0, math.min(1, (0.9 - best) / 0.7))
  local target = absolute * math.min(1, math.max(0, (contrast - 0.25) * 2.5))   -- nettement mieux que les autres decalages
  -- un vrai motif revient toujours avec la MEME periode ; une coincidence change de periode a chaque fois
  local same = (M.pat_period > 0 and math.abs(bestL / PAT_HZ - M.pat_period) <= 0.2) and 1 or 0
  pat_stab = pat_stab + (same - pat_stab) * 0.35
  target = target * math.max(0, math.min(1, (pat_stab - 0.35) / 0.4))
  M.pattern = M.pattern + (math.min(1, target) - M.pattern) * 0.45
  M.pat_period = bestL / PAT_HZ
end
local arc_target = 0
local arc_next_t = 0  -- prochaine decision de l'arc (horloge)

local function clampU(x) return x < 0 and 0 or (x > 1 and 1 or x) end

-- now = horloge en secondes (util.time), fournie par l'appelant
function M.update(rms, freq, centroid, flatness, gate, dt, now)
  dt  = dt or (1/30)
  now = now or 0
  local lvl = clampU((rms or 0) * 6)

  -- enveloppes : rapide (geste) et lente (contexte)
  M.energy    = M.energy    + (lvl - M.energy) * 0.25
  M.energy_sl = M.energy_sl + (M.energy - M.energy_sl) * 0.02
  M.build     = math.max(-1, math.min(1, (M.energy - M.energy_sl) * 4))

  -- timbre / registre
  M.bright = clampU((centroid or 0) / 5000)
  if freq and freq > 30 then
    local midi = 69 + 12 * math.log(freq / 440) / math.log(2)
    M.register = clampU((midi - 36) / 60)   -- ~C2..C7
  end

  -- densite : fronts montants de jeu sur une fenetre de 2 s
  local speaking = (gate or 0) > 0.5 or M.energy > 0.08
  if speaking and not spk then onset_t[#onset_t + 1] = now ; last_on_t = now end
  -- un synthe qui enchaine les notes sans silence : chaque changement de note (> ~1 demi-ton) est une attaque
  if speaking and freq and freq > 30 then
    local midi = 69 + 12 * math.log(freq / 440) / math.log(2)
    if last_midi and math.abs(midi - last_midi) > 0.8 and (now - last_on_t) > 0.08 then
      onset_t[#onset_t + 1] = now ; last_on_t = now
    end
    last_midi = midi
  elseif not speaking then last_midi = nil end
  spk = speaking
  -- memoire des motifs (15 Hz)
  if freq and freq > 30 then p_lf = math.log(freq) / math.log(2) end
  pacc = pacc + dt
  while pacc >= 1 / PAT_HZ do
    pacc = pacc - 1 / PAT_HZ
    pat_push(p_lf, (centroid or 0) / 1000, lvl, speaking)
  end
  pat_at = pat_at + dt
  if pat_at >= 0.4 then pat_at = 0 ; pat_eval() end
  while onset_t[1] and (now - onset_t[1]) > 2.0 do table.remove(onset_t, 1) end
  M.density = clampU(#onset_t / 8)

  -- machine de phrase : parle -> respire (court silence apres une phrase) -> silence
  if speaking then
    M.phrase = "SPEAKING" ; M.phrase_len = M.phrase_len + dt ; M.gap_len = 0
  else
    M.gap_len = M.gap_len + dt
    if M.phrase_len > 0.15 and M.gap_len < 0.6 then
      M.phrase = "GAP"
    else
      M.phrase = "QUIET" ; M.phrase_len = 0
    end
  end

  -- tension : pousse avec densite + montee + brillance ; redescend lentement
  local push = clampU(M.density * 0.5 + math.max(0, M.build) * 0.3 + M.bright * 0.2) * (1 - 0.5 * M.pattern)   -- motif reconnu : on se detend
  M.tension = M.tension + (push - M.tension) * (push > M.tension and 0.05 or 0.012)

  -- humeur lisible (resume de l'intention d'ecoute)
  if M.energy < 0.05 then        M.mood = "ECOUTE"
  elseif M.phrase == "GAP" then  M.mood = "REPONDRE"
  elseif M.build > 0.4 then      M.mood = "MONTE AVEC TOI"
  elseif M.build < -0.4 then     M.mood = "REDESCEND"
  elseif M.density > 0.6 then    M.mood = "DENSE"
  else                           M.mood = "AVEC TOI"
  end

  -- ===== ARC MACRO : dramaturgie sur des minutes =====
  -- enveloppe tres lente de ton energie (cadre l'amplitude des montees)
  M.energy_long = M.energy_long + (M.energy - M.energy_long) * 0.0015
  -- decisions espacees (20-70 s) : monter, relacher, ou se poser. Autonome mais
  -- borne par ton energie longue : tu te tais longtemps -> l'arc retombe.
  if now >= arc_next_t then
    local el = M.energy_long
    if M.arc < 0.30 then
      arc_target  = 0.55 + el * 0.4 + math.random() * 0.1   -- construire
      M.arc_phase = "BUILD"
      arc_next_t  = now + 25 + math.random() * 45
    elseif M.arc > 0.70 then
      arc_target  = 0.05 + el * 0.15                          -- relacher
      M.arc_phase = "RELEASE"
      arc_next_t  = now + 15 + math.random() * 30
    else
      if math.random() < 0.5 then
        arc_target = 0.05 + el * 0.15 ; M.arc_phase = "RELEASE"
      else
        arc_target = 0.60 + el * 0.4  ; M.arc_phase = "BUILD"
      end
      arc_next_t = now + 20 + math.random() * 40
    end
  end
  -- glisse lentement vers la cible (~25 s) ; bornee par l'energie longue + marge
  local ceil = clampU(0.35 + M.energy_long * 0.8)
  arc_target = math.min(arc_target, ceil)
  M.arc = M.arc + (arc_target - M.arc) * 0.004
  if     M.arc > 0.72 then M.arc_phase = "PEAK"
  elseif M.arc < 0.15 then M.arc_phase = "CALM" end

  -- intensite globale pour le comportement : geste immediat + souffle de l'arc
  M.drive = clampU(M.tension * 0.55 + M.arc * 0.6)
end

-- une fenetre d'opportunite pour repondre : juste apres ta phrase, dans le trou
function M.answer_window()
  return M.phrase == "GAP"
end

-- ===== page MIND : ce que TEAMMATE entend =====
local function bar(y, label, v)
  screen.level(4)  ; screen.move(2, y) ; screen.text(label)
  screen.level(2)  ; screen.rect(46, y - 5, 78, 4) ; screen.stroke()
  screen.level(13) ; screen.rect(46, y - 5, 78 * clampU(v), 4) ; screen.fill()
end

function M.redraw()
  screen.clear() ; screen.font_size(8)
  screen.level(15) ; screen.move(2, 8) ; screen.text("MIND")
  screen.level(12) ; screen.move(126, 8) ; screen.text_right(M.mood)
  bar(19, "energie", M.energy)
  bar(27, "densite", M.density)
  bar(35, "tension", M.tension)
  bar(43, "arc",     M.arc)
  screen.level(4)  ; screen.move(2, 54)  ; screen.text("phrase")
  screen.level(10) ; screen.move(46, 54) ; screen.text(M.phrase .. string.format("  %.1fs", M.phrase_len))
  if M.pattern > 0.35 then screen.level(15) ; screen.move(126, 54) ; screen.text_right(string.format("MOTIF %.1fs", M.pat_period)) end
  screen.level(M.on and 12 or 3) ; screen.move(2, 63)
  screen.text(M.on and "K3 SUIT" or "K3 suit")
  screen.level(M.on and 12 or 6) ; screen.move(126, 63) ; screen.text_right(M.arc_phase)
  screen.update()
end

return M
