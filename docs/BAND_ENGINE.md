# MagicBand+ E9 light engine — behavioural specification

Implementation: `ios/MagicMaker/Core/BandEngine.swift` (`BandEngine.render(body:)`).
Checker: `ios/BandFrameCheck` (8,241 vectors, CI). Everything here was confirmed against the emulated
firmware (the oracle); the model is an independent re-implementation of the behaviour.

## 1. Packet header and builders

`body[0]`: pre-delay `(b0&0x3F)*20` ms (no effect on the frames), hold `head = {0,500,1000,2000}[b0>>6]`.
`body[1]`: `step = {50,100,250,500}[b1>>6]` (100 when `b1==0`), clamped 20…1000;
`fadeMs = {0,500,1000,2000}[(b1>>4)&3]` (0 when `b1==0`). Low nibble (repeats) does not change frames.
Program = `body[2:]`; empty → band ignores the packet (`None`).

**Load.** The program is written to the program slot (`[len&0x1F] + bytes`; the slot is 22 bytes,
so bytes 21–24 of a long program land in the *load-time* word and later bytes in the output frame).
Clock `now := loadTime` (0, or the overwritten value for long programs). Engine reset (§4), then the
program runs once from pc 0. If the run returns −2 or −3 (see §5) the band ignores the packet.

**Main** = 30 frames, frame k: `now := k*step`, *tick* (§6), emit `[step, OUT]`.

**Fade** (t starts at `30*step`):
* `fadeMs==0 && head==0` → head:=20, all fade frames black.
* `fadeMs==0` → first frame = OUT×1.0, others ×0.0.
* `n = head ? 9 : 10`; `unit = trunc(fadeMs/n)`.
* frame k: if head==0: `now := t`, tick (motion continues). `ramp = 1.0 − k/(n−1)` (double);
  byte = `trunc(OUT[i]*ramp)`. Duration: `head` if k==0 and 1≤head≤4999, else 200 for the last frame,
  else `unit`. `t += duration`.

## 2. State (one byte workspace + extras)

Named cells (see `Layout` in BandEngine.swift; addresses are the band's own so that stored pointers work):

| name | size | meaning |
|---|---|---|
| `P[0..0x66]` | 103 | parameter file. P0 step counter, P1 step period ms (100), P2 P0/10, P3 seed byte, P4 random byte, P6–9 sequence bases, P0a–0d sequence ctl (bit7 one-shot, low 7 = length), P0e/0f gradient selectors, P10–14 LED source ids, P15–19 indirect sources, P1a–23 gradient data, P31 mask operand, P32/34/35 distance params, P36 arrangement hold, P37 brightness, P38/39 scale for sources 5/6–9, P3a–3c arithmetic, P3d–4a three oscillators, P4b duty, P4c, P4d–50 gradient base/step, P51–54 sequence period multipliers, P55–63 five RGB slots (stored halved), P64/65/66 source params |
| `ARGS[8]` | 8 | macro argument bytes (reset to 0x0C) |
| `USERMAC` | 15×20 | user macro slots (0xFF = empty) |
| `STAGE[15]`, `PRE[15]`, `OUT[15]` | | working frame, pre-arrangement copy, corrected output |
| `SHUF[5]`, `ARRANGE`, `ROT_POS` | | arrangement table/mode/rotation index |
| `FLAGS` | 1 | b0 resume-now, b1 parameter recursion overflow, b2 colour recursion overflow, b3 error frame |
| `WAIT_CNT`, `CONT[20]`, `CONT_PC` | | pending continuation: tick count, or 0xFE/0xFF = wait for condition |
| `T_STEP`, `T_GEN`, `T_ROT`, `TAP_TIME` | u32 | step clock, oscillator/sequence time base, arrangement timer, tap tempo |
| `TWK_ST[5]`, `TWK_LVL[5]` (float) | | twinkle/shimmer per-LED state |
| `osc[3]` (float) | | last oscillator outputs (random-walk memory) |
| gradient descriptors A/B/C | {count, data ptr, kind} | A: 5 palette indices @P1a, B: 5 indices @P1f, C: 3 RGB triples @P1f (shares B’s data) |

Out-of-range indexing is reproduced: e.g. `0x5_` writes `P[x]` for any byte x (reaches the macro slots).

## 3. PRNG

newlib `rand`: `s = s*0x5851F42D4C957F2D + 1 (mod 2^64)`, returns `(s>>32)&0x7FFFFFFF`; `srand(x)`: `s=x`.
`rmod(m) = rand() % m` (m==0 → rand()). Boot: `s=1; srand(rand()); P3 = rand()%256`.
Every motion step consumes one `rand()%256` (→P4). Other consumers are listed per feature.

## 4. Boot / reset helpers

* **engine init** (boot, op `27 06 04 86`): macro slots 0xFF, P cleared, P1=100, `srand(rand())`,
  P3=rand()%256, P1a..30=0, descriptors A/B/C as above (data 0x1D), then **reset**.
* **reset** (program load, ops 0x24, 0x25, 0x7C): osc=[.5,.5,.5], twinkle state 0, WAIT_CNT=0,
  FLAGS&=~5, depths 0, `restart_clock(0)`, ARGS=0x0C×8, P36=0x20, P4e=P50=0, P66=3, P65=P32=P4c=0, **defaults**.
* **defaults**: **colours reset** + constants (see `load_defaults`).
* **colours reset**: ARRANGE=0, SHUF=0..4, P31=0xFC (mask = 0xFF), P10..14=5, P15..19=0..4, slots black.
* `restart_clock(x)`: P0=x; `T = now − P1*x` if that is positive else now; T_STEP=T_GEN=T; T_ROT=now; ROT_POS=0.

## 5. Interpreter

Program = `[len] + bytes`, `pc` indexes the bytes. Loop while `pc < len&0x1F`: execute op at `pc`,
handler returns size (advance), −1/0 (stop: pc:=len → returns 0), −2 (restart at pc 0; with a null
program pointer the run returns −2), −3 (abort run, returns −3). The workspace word "current handler"
(4 bytes after `CONT_PC`) holds the handler identity of the current op (`handler_tag`); only matters
when a continuation runs past its 20-byte copy: the dispatch stores the handler identity first, so
an instruction located in that cell is decoded by its handler from the *new* bytes (the model
dispatches by handler family and lets the handler re-read the opcode byte).

Operand encoding `opnd(x)`: bit7 set → `param(x&0x7F)`, else literal `(x*2)&0xFE`.
`set_param(i,v)`: i≤0x30 → P[i]=v; 0x31..0x66 → P[i] = (v==1?0xFB : v==0xFF?0xFC : v>>1); else ignored.

| op | operands | effect | size |
|---|---|---|---|
| 00, 34, 70, 7D–7F | – | nop | 1 |
| 01, 36, 37 | x | x==0: srand(rand()); x==FF: srand(device word = 0); else srand(opnd x). Then P3=rand()%255 | 2 |
| 02 | a b | set_param(a, param(b)) | 3 |
| 06 | a b | if a≤0x67: set_param(a, (param(a)+b)>>1) | 3 |
| 09 | – | restart_clock(0) | 1 |
| 0A | a c v… | n=min(c&15,8); if a≤0x66 && n: k = c&0x80 ? P3%n : c&0x40 ? param(0x32)%n : rand()%n; set_param(a, v[k]) | n+3 |
| 0B | x | restart_clock(x) | 2 |
| 0C / Ax | x / x=op&15 | P1=100, restart_clock(x) | 2 / 1 |
| 0D | – | random clock: v=rand()%255; P1=100; restart_clock(v); T_STEP=T_GEN=T_STEP−rand()%5000 | 1 |
| 0E | x | f=x>>5, c=x&31. f==7: P17=5, slot0←colour c; else i=f%5: P[10+i]=i+5, slot i←colour c | 2 |
| 0F | x … | f=x>>5; for i<5: P[10+i] = (f==2 ? (i?6:5) : i+5); if i<f: slot i←colour(byte[1+i]&31) | f+1 |
| 10 | 5 bytes | SHUF[i]=byte%5 | 6 |
| 11, Bx | … | haptics only | 2 / 1 |
| 12 | n c… | n=low nibble; 1≤n≤3: gradient C = palette colours c (≤0x1D) as RGB, count n | n+2 |
| 13 | 5 bytes | colours reset; slot i = (b>>4&3, b>>2&3, b&3)×85 | 6 |
| 14 | … | defines a user macro, aborts run (−3) | – |
| 20 / 21 | – | FLAGS\|=1 (resume continuation now) / WAIT_CNT=0 (cancel) | 1 |
| 22, 23 | a lo hi [m] | if a≤0x66: v=(lo+rmod(hi+1−lo))&255; 23 with m≠0: v=v/m*m; set_param(a,v) | 4 / 5 |
| 24 | – | reset; P10=5; slot0 black | 1 |
| 25 | – | mask=param(31); reset; slot i ← STAGE[i] (halved); P[10+i] = mask bit(i+1) ? i : 0x11 | 1 |
| 26 | – | defaults; P10=5; slot0 black | 1 |
| 27 | 06 04 86 | engine init (only with that signature) | 1 |
| 28 | n data… | 3≤n≤9: gradient C count n/3, data ← n bytes | n+2 |
| 29 | n data… | 1≤n≤5: gradient (n&0x10 ? B : A) count n, data ← n bytes (palette indices) | n+2 |
| 2A, 2B | x | tap tempo: P2e+=1; if x==P2e and dt=now−TAP_TIME ≤255: P1=dt (2A also restart_clock(x)); P2e=x; TAP_TIME=now | 2 |
| 2C / 2D | – | save STAGE into P23..31 / colours reset then restore slots+STAGE from it | 1 |
| 2E, 2F | a d | v = param(a)+int8(d); 2F saturates 0..255, 2E wraps; set_param(a,v) | 3 |
| 30 / 31 | – | ARRANGE = 1 (rotate) / 2 (shuffle) | 1 |
| 32 / 33 | 4 / 2 bytes | continue only if device word (0) equals the big-endian operand, else stop | 5 / 3 |
| 44 / 45 | x | wait opnd(x) motion steps, then resume at pc+2 / at 0 (see continuation) | stop |
| 46 / 47 | cond… | if next op is 8x: wait until it holds, resume at it / at 0; else stop | stop |
| 48 / 4A | id [arg] | call macro id (user slots, then ROM table). Tail position → jump into it. id FD → abort (−2). Unknown → −3. Odd 49/4B/4D/4F → stop | 2 / 3 |
| 5x | … | n=op&7, k = n+1 bytes (max 8): bit3 set: ARGS[j]=byte; clear: P[byte]=ARGS[j] | k+1 |
| 6x | – | colours reset; slot (op>>3&1) = R:bit2, G:bit1, B:bit0 of op (each 0x7F stored = 0xFE effective) | 1 |
| 71–76 | – | P37/P38/P39 = 0x7F or 0 (71:37=7F, 72:37=0, 73/74: P38, 75/76: P39) | 1 |
| 77 / 78 / 79 | – | P10..14 = 5,6,7,8,9 / 5,6,6,6,6 / 11,6,5,5,6; P38=P39=0x7F | 1 |
| 7A / 7B | x | P31=x (mask operand) / P36=x | 2 |
| 7C | – | reset + random clock | 1 |
| 8x | a b [c] | kind=op&7: 0 a==b, 1 a<b, 2 a&b≠0, 3 a\|b≠0, 4 a≤b≤c (reads c first), else false; operands opnd(). bit3: continue if true else stop; no bit3: continue if false | 3 (4 for kind 4) |
| Cx / Dx | i v0..vn | n=op&15; only if i+n+1≤0x67. Dx: P[i+j]=v_j. Cx: P[P[i+j]]=v_j, stops at first pointer >0x66 | n+3 |
| Fx | – | wait x steps then resume at pc+1 (F0 = never) | stop |
| others (03–05,07,08,15–1F,35–43,9x,Ex) | – | stop | – |

**Palette colour** (ops 0E/0F) `c`: 0x1E per-device colour (unavailable → nothing), 0x1F → `rand()%28`,
>0x1D nothing, else palette RGB; slots store each channel `>>1`, and are read back through `opnd`, so
the effective colour is `(v>>1)*2`.

**Macros**: ROM table of 58 entries `[id][len][bytes…]` (ids 0x80–0xB9, data in `MACROS_HEX`).
A non-tail call runs the macro as a nested program from 0 and returns size (nested −2 → abort).

**Continuation**: a wait copies the first 20 bytes of the current program into `CONT`, stores
`CONT_PC`, clears FLAGS.b0, stops the run. On every motion step (§6): if WAIT_CNT≠0: if FLAGS.b0 →
resume now (0xFF → pc 0); elif WAIT_CNT>0xFD → evaluate the 8x op at `CONT_PC` (as op 8x) and resume
if it does not stop (0xFF → pc 0); else decrement, resume on reaching 0. Resume = FLAGS.b0=0,
WAIT_CNT=0, run CONT from CONT_PC.

## 6. Tick (one output frame)

1. FLAGS.b3=0. `steps = P1 ? ((now−T_STEP)/P1)&0xFF : 1`; repeat `min(steps,10)` times:
   `T_STEP=now`; P0+=1 (sub-counter: every 10th step P2+=1); `P4=rand()%256`; service continuation.
2. `mask=param(0x31)`; `bright=opnd(P37)`.
3. For LED i=0..4: `STAGE[i] = source(P[10+i], pos)`; `pos` counts LEDs before i whose mask bit (i+1) is set.
4. If FLAGS.b3: STAGE[0]=(FF,0,0); output; done.
5. Arrangement: `hold = param(36) > 0x40 ? 2*param(36) : 0x80` (param read twice); PRE=STAGE.
   Mode 1: if now−T_ROT>hold: T_ROT=now, ROT_POS=(ROT_POS+1)%5. Mode 2: if now==0 or now−T_ROT>hold:
   T_ROT=now, SHUF[i]=rand()%5. `STAGE[i] = PRE[SHUF[(i+off)%5]%5]` (off=ROT_POS in mode 1, else 0).
6. `m=param(0x31)>>1`; LED i scaled `x*s>>8` with s = bright if bit i of m else 0.
7. Output: PRE=STAGE; OUT = PRE with bytes >0xF9 → 0xFF and green (≠0xFF) through `GREEN_CURVE[g>>3]`.

`param(i)` guards recursion (depth>8 sets FLAGS b1+b3; while b1 set every param reads 0).
`source()` guards recursion (depth>9 sets b2+b3; while b2 set sources return red).

### Colour sources `source(s, pos)`
* 0–4: slot s = (opnd P[55+3s], opnd P[56+3s], opnd P[57+3s]).
* 5–9: `source(P[s+10], pos)` scaled by opnd(P38) (s=5) or opnd(P39).
* 0A/0B: lerp(source 5, source 6, t/255), `t=(opnd P64 + opnd P65*pos)&255` (0B: ~t).
* 0C/0D (P4d base, P4e step, selector P0e), 0E/0F (P4f, P50, P0f): `x=(step*pos+base)&255`;
  descriptor by selector: 0x7F→C, 0xFF→A, 0xFE→B, bit7→ROM gradient `sel&0x7F` (≥0x24→0), else the
  30-colour palette. Even: entry `(count*x)>>8 % count`. Odd (smooth): `s=count*x/256` (float),
  i=int(s)%count, j=(i+1)%count, lerp by frac(s).
* 10 chase: g=opnd(P66)||1; `ph=frac((now−T_GEN)/(P1*g))`; lit when `int(g*ph)&255 == (((opnd P65>>4)*pos + P3)&255)%g` → source 5, else source 6.
* 11 black; ≥0x14 red.
* 12 twinkle (per pos): decay = min(1,(g/255+1)/2); chance=opnd(P65)||1; if level<0.05 and state==0:
  if rand()%128<chance: state=FF, level=1; else state-- unless 0/FF. Colour = source(pos+5).
  If level>0.05: t=level, level*=decay (state=5 when <0.05); else t=0. Result lerp(black, colour, t).
* 13 shimmer: amp=(255−g)/255*0.1; dir = rand()%255 < (opnd P65||1) ? −1 : 1; first use:
  level=(rand()%50−25+opnd P65)/255 (unsigned!), state=1; level = clamp((1+dir*amp)*level); lerp(source 6, source 5, level).

`lerp(a,b,t)`: t clamped to [0,1] (NaN kept), channel = u32(a + (b−a)*t) with a fused multiply-add.

### Computed parameters (ids 0x68–0x7D)
* 0x68–0x6F sequences (k=(i−0x68)/2): per = P1*opnd(P[51+k]); ctl=P[0A+k], len=ctl&0x7F (0 → 0);
  phase = dt%per (one-shot ctl.b7: min(dt, per−1)); f=phase/per*len (float), pos=int(f).
  0x68–6B: bit pos of the bit-string at P[P[6+k]] (MSB first) → 0xFF/0; 0x6C–6F: byte P[P[6+k]+pos].
  Odd ids interpolate towards element (pos+1)%len by frac(f) (not past the end when one-shot).
* 0x70–0x75 oscillators g=0,1,2 (bases 0,4,9: mode P[3D+b], period mult P[3E+b], lo P[3F+b],
  hi P[40+b], phase P[41+b] (g≥1)): per = opnd(mult)*(mode.b5 ? 1 : P1); ph = (now−T_GEN)/per (+phase/255);
  one-shot (b7) clamps to 1 else frac; duty (b4, d=(opnd P4b+1)/257) maps ph piecewise; b6 inverts.
  Odd 71/73 return trunc(ph*255). Otherwise shape = mode&15: 2 sine (0.5+0.5·sin), 4 half sine,
  5 cosine, 6 saw, 7 square, 8 random-slot pulse, 9 triangle, 10 smooth noise (reseeds PRNG with
  P3+cycle!), 11 random walk (rand()%100 ≤69 → down; step (255−raw P[3E+b])/255·0.05), other 0.
  Output `u32(lo + (hi−lo)*ph)`, ph remembered.
  The sine is the band's rational approximation over a 4096-step circle (`Engine.sine`).
* 0x76 rand()%256 (also P4); 0x77/0x7D distance falloff of opnd P32 vs opnd P34 with width opnd P35
  (linear / sine shaped ×255); 0x78 arithmetic on opnd P3B, opnd P3C by P3A (×, ÷, +, −, %, ×>>8, max, min);
  0x79 opnd(P4C)==0 ? FF : 0; 0x7A ~opnd(P4C); 0x7B 1; 0x7C FF. ≤0x30 raw P[i]; 0x31–0x66 opnd(P[i]); other 0.

Several sources read an operand as `opnd(P[i]) || 1` by evaluating it, and when non-zero
evaluating it *again* (matters only for random-valued operands): P66 in 10/12/13, P65 in 12/13,
P[3E+b] in shape 8; `param(0x36)` in the arrangement step likewise.

## 7. Float rules (needed for exactness)
float32 for all `vfp` work, fused multiply-add where noted (`fma32`), float→int truncation with
saturation (negative → 0 for unsigned), double for fade ramp, phase offsets, duty, twinkle/shimmer
constants, and the library double→uint conversion. Division by zero follows IEEE (inf/NaN).

## 8. Data tables
Palette (30 RGB), green curve (32), ROM macros (58), ROM gradients (36 index lists), handler identity
tags (for the overflow case), and the ROM bytes after the palette (`PALETTE_TAIL`, reached only by
out-of-range user palette indices). Device word and per-device colour are 0 / unavailable in the reference.
