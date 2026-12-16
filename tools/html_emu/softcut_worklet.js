// SOFTCUT (emulation) + analyse d'entree du moteur Teammate, dans un AudioWorklet.
// Reecrit pour l'emulateur TEAMMATE.POTO (aucun code norns d'origine) :
//   6 voix lecture/ecriture sur un buffer mono de 350 s (comme softcut), 2 tetes par voix
//   avec fondu croise (positions, boucles), niveaux lisses, pan, entree micro, retour voix->voix.
//   + analyse : suiveur d'amplitude (Amplitude.kr) et chroma (12 classes x 2 octaves de BPF),
//   comme Engine_Teammate.sc.
class TeammateSoftcut extends AudioWorkletProcessor {
  constructor () {
    super()
    const sr = sampleRate
    this.sr = sr
    this.len = Math.floor(350 * sr)
    this.bufs = [new Float32Array(this.len), null]
    this.v = []
    for (let i = 0; i < 6; i++) {
      this.v.push({
        en: 1, buf: 0, play: 0, rec: 0, loop: 0, ls: 0, le: sr, rate: 1,
        fade: 0.02, lvl: 0, lvlCur: 0, lvlSlew: 0, pan: 0, recLvl: 1, preLvl: 0,
        inL: 0, inR: 0, cut: new Float32Array(6), recG: 0,
        h: [{ ph: 0, g: 0, st: 0 }, { ph: 0, g: 0, st: 0 }], cur: 0, out: 0,
        gl: 0.7071, gr: 0.7071
      })
    }
    this.levelCut = 1
    // analyse
    const att = Math.exp(Math.log(0.01) / (0.005 * sr)), rel = Math.exp(Math.log(0.01) / (0.12 * sr))
    this.amp = 0; this.ampAtt = att; this.ampRel = rel
    this.chAtt = Math.exp(Math.log(0.01) / (0.01 * sr)); this.chRel = Math.exp(Math.log(0.01) / (0.1 * sr))
    this.bp = []
    for (let pc = 0; pc < 12; pc++) for (const base of [48, 60]) {
      const f = 440 * Math.pow(2, (base + pc - 69) / 12), w0 = 2 * Math.PI * f / sr, Q = 20
      const al = Math.sin(w0) / (2 * Q), a0 = 1 + al
      this.bp.push({ pc, b0: al / a0, b2: -al / a0, a1: -2 * Math.cos(w0) / a0, a2: (1 - al) / a0, x1: 0, x2: 0, y1: 0, y2: 0, env: 0 })
    }
    this.chroma = new Float32Array(12)
    this.sendEvery = Math.floor(sr / 60); this.sendCnt = 0
    this.port.onmessage = e => this.msg(e.data)
  }

  bufOf (b) {
    if (b === 1) { if (!this.bufs[1]) this.bufs[1] = new Float32Array(this.len); return this.bufs[1] }
    return this.bufs[0]
  }

  setPos (v, sec) {
    const sr = this.sr
    const p = Math.max(0, Math.min(this.len - 2, sec * sr))
    const a = v.h[v.cur]
    if (a.st === 1 || a.st === 2) a.st = 3 // l'ancienne tete s'eteint en fondu
    v.cur ^= 1
    const n = v.h[v.cur]
    n.ph = p; n.g = 0; n.st = 2 // la nouvelle tete monte en fondu
  }

  msg (d) {
    if (d.t === 'c') { for (const c of d.a) this.cmd(c); return }
    if (d.t === 'read') {
      const b = this.bufOf((d.ch || 1) - 1), dst = Math.floor(d.dst * this.sr), src = d.data
      const n = Math.min(src.length, b.length - dst, d.n == null ? src.length : d.n)
      if (d.preserve) { const m = d.mix == null ? 1 : d.mix; for (let i = 0; i < n; i++) b[dst + i] += src[i] * m }
      else for (let i = 0; i < n; i++) b[dst + i] = src[i]
      return
    }
    if (d.t === 'write') {
      const b = this.bufOf((d.ch || 1) - 1), s = Math.floor(d.start * this.sr)
      const n = Math.max(0, Math.min(Math.floor(d.dur * this.sr), b.length - s))
      const out = b.slice(s, s + n)
      this.port.postMessage({ t: 'wdata', id: d.id, data: out }, [out.buffer])
    }
  }

  cmd (c) {
    const op = c[0], sr = this.sr
    if (op === 'buffer_clear') { this.bufs[0].fill(0); if (this.bufs[1]) this.bufs[1].fill(0); return }
    if (op === 'buffer_clear_channel') { this.bufOf(c[1] - 1).fill(0); return }
    if (op === 'buffer_clear_region') {
      const s = Math.max(0, Math.floor(c[1] * sr)), e = Math.min(this.len, s + Math.floor(c[2] * sr))
      this.bufs[0].fill(0, s, e); if (this.bufs[1]) this.bufs[1].fill(0, s, e); return
    }
    if (op === 'level_cut') { this.levelCut = c[1]; return }
    if (op === 'level_input_cut') { const v = this.v[c[2] - 1]; if (!v) return; if (c[1] === 1) v.inL = c[3]; else v.inR = c[3]; return }
    if (op === 'level_cut_cut') { const v = this.v[c[2] - 1]; if (v && c[1] >= 1 && c[1] <= 6) v.cut[c[1] - 1] = c[3]; return }
    const v = this.v[c[1] - 1]; if (!v) return
    const x = c[2]
    switch (op) {
      case 'enable': v.en = x; break
      case 'buffer': v.buf = x - 1; break
      case 'play': v.play = x ? 1 : 0; if (x && v.h[0].st === 0 && v.h[1].st === 0) this.setPos(v, v.h[v.cur].ph / sr); break
      case 'rec': v.rec = x ? 1 : 0; break
      case 'loop': v.loop = x ? 1 : 0; break
      case 'loop_start': v.ls = Math.max(0, x * sr); break
      case 'loop_end': v.le = Math.max(1, x * sr); break
      case 'rate': v.rate = x; break
      case 'fade_time': v.fade = Math.max(0.0005, x); break
      case 'level': v.lvl = x; break
      case 'level_slew_time': v.lvlSlew = Math.max(0, x); break
      case 'pan': {
        v.pan = Math.max(-1, Math.min(1, x))
        const a = (v.pan + 1) * Math.PI / 4
        v.gl = Math.cos(a); v.gr = Math.sin(a); break
      }
      case 'rec_level': v.recLvl = x; break
      case 'pre_level': v.preLvl = x; break
      case 'position': this.setPos(v, x); break
    }
  }

  process (inputs, outputs) {
    const inp = inputs[0], out = outputs[0]
    const L = out[0], R = out[1] || out[0], N = L.length
    const iL = inp && inp[0] ? inp[0] : null, iR = inp && inp[1] ? inp[1] : iL
    const sr = this.sr, vs = this.v, lc = this.levelCut
    for (let i = 0; i < N; i++) {
      const xl = iL ? iL[i] : 0, xr = iR ? iR[i] : 0
      // ---- analyse (entree mono, comme tm_input : (G+D)/2)
      const m = (xl + xr) * 0.5, am = Math.abs(m)
      this.amp = am > this.amp ? am + (this.amp - am) * this.ampAtt : am + (this.amp - am) * this.ampRel
      for (let k = 0; k < 24; k++) {
        const f = this.bp[k]
        const y = f.b0 * m + f.b2 * f.x2 - f.a1 * f.y1 - f.a2 * f.y2
        f.x2 = f.x1; f.x1 = m; f.y2 = f.y1; f.y1 = y
        const ay = Math.abs(y)
        f.env = ay > f.env ? ay + (f.env - ay) * this.chAtt : ay + (f.env - ay) * this.chRel
      }
      // ---- softcut
      let oL = 0, oR = 0
      for (let j = 0; j < 6; j++) {
        const v = vs[j]
        if (!v.en || !v.play) { v.out = 0; continue }
        const b = v.buf === 1 ? this.bufOf(1) : this.bufs[0]
        const fstep = 1 / (v.fade * sr)
        // niveau lisse (rampe lineaire sur level_slew_time)
        if (v.lvlCur !== v.lvl) {
          if (v.lvlSlew <= 0) v.lvlCur = v.lvl
          else { const st = 1 / (v.lvlSlew * sr); v.lvlCur += Math.max(-st, Math.min(st, v.lvl - v.lvlCur)) }
        }
        // gain d'ecriture lisse (evite les clics a l'armement)
        v.recG += Math.max(-fstep, Math.min(fstep, v.rec - v.recG))
        let inS = 0
        if (v.recG > 0) {
          inS = xl * v.inL + xr * v.inR
          for (let s = 0; s < 6; s++) if (v.cut[s]) inS += vs[s].out * v.cut[s]
        }
        let acc = 0
        for (let hh = 0; hh < 2; hh++) {
          const h = v.h[hh]
          if (h.st === 0) continue
          if (h.st === 2) { h.g += fstep; if (h.g >= 1) { h.g = 1; h.st = 1 } }
          else if (h.st === 3) { h.g -= fstep; if (h.g <= 0) { h.g = 0; h.st = 0; continue } }
          const p = h.ph, i0 = p | 0
          if (i0 >= 0 && i0 < this.len - 1) {
            const fr = p - i0
            acc += (b[i0] + (b[i0 + 1] - b[i0]) * fr) * h.g
            if (v.recG > 0) {
              const w = h.g * v.recG
              b[i0] = b[i0] * (v.preLvl * w + (1 - w)) + inS * v.recLvl * w
            }
          }
          h.ph = p + v.rate
          if (hh === v.cur && h.st !== 3) {
            if (v.rate >= 0 ? h.ph >= v.le : h.ph < v.ls) {
              if (v.loop) {
                const span = Math.max(1, v.le - v.ls)
                const np = v.rate >= 0 ? v.ls + ((h.ph - v.le) % span) : v.le - ((v.ls - h.ph) % span)
                h.st = 3; v.cur ^= 1
                const n2 = v.h[v.cur]; n2.ph = np; n2.g = 0; n2.st = 2
              } else h.st = 3 // pas de boucle : la tete s'eteint en fondu au bout
            }
          }
        }
        const o = acc * v.lvlCur
        v.out = o
        oL += o * v.gl; oR += o * v.gr
      }
      L[i] = oL * lc; if (R !== L) R[i] = oR * lc
    }
    if (++this.sendCnt * N >= this.sendEvery) {
      this.sendCnt = 0
      const ch = this.chroma; ch.fill(0)
      for (const f of this.bp) ch[f.pc] += f.env
      this.port.postMessage({ t: 'an', amp: this.amp, chroma: Array.from(ch) })
    }
    return true
  }
}
registerProcessor('teammate-softcut', TeammateSoftcut)
