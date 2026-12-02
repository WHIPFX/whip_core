import { NuiRouter } from './router.js';
import { nuiCallback } from './utils.js';

// ========================================
// SKILL CHECKS — whip's own three: the sweet spot, pins and the wire
// ========================================
//
// One drawing in the middle of the screen with a clock under it (a line shrinking to its middle, red
// for the last of it). Lua sends the game and its numbers as `level` (shared/skillcheck.lua reads them
// from config.lua: Config.SweetSpotDifficulty, Config.PinsDifficulty, Config.WireDifficulty):
//   sweetspot  part of a bar is lit blue, with a spot hidden in it. Slide the pick along the bar: the
//              nearer the spot, the brighter it glows and the faster it ticks. Held on the spot it
//              fills (holdMs); then the next, narrower spot is hidden in blue somewhere else. Moving
//              faster than SS_SNAP inside the blue strains the pick, and a full strain snaps it: a miss.
//   pins       a row of lock pins. The live pin's band lights up: lift the pin into it and hold it there
//              while it fills (holdMs), then the next pin, each band narrower. A pin lifted past the top
//              of its band is a miss.
//   wire       a lit wire from a pad on the left to one on the right: steer the dot along it to the end,
//              then the next wire. The edges are solid, but rubbing them heats the wire (amber, then
//              red; it cools while the dot keeps clear), and a wire that gets too hot shorts: a miss.
// The clock running out is a miss in every game. Every check answers Lua once: true (passed: the last
// round flashes and the "you did it" plays), false (missed: it shakes and the failure plays) or null
// (cancelled: by Lua, or B on a pad).
//
// TWO HANDS, ONE PIECE — mouse and pad; no keyboard. Neither reaches this page itself: the check takes
// no NUI focus (there is no cursor, nothing to click), so client/ui.lua reads both through the game while
// the check is up and posts them here.
//   mouse  just move it, no button (uiSkillMouse). Each move moves the piece by how far the mouse went,
//          the same distance on screen in every game (SK_MOUSE_UNITS), and it stays where it is left.
//   pad    the right stick (uiSkillStick). The sweet spot's pick and the wire's dot go as fast as the
//          stick is pushed and stop when it is let go; a pin rises as far as the stick is pushed up.
// Whichever was used last drives the piece, and the hint under the drawing says how.
//
// EACH GAME IS A TABLE (SK_GAMES, below): its hint, and five functions this shell calls —
//   plan(level)        read the level (anything missing or out of range gets a fair default) and lay out the
//                      drawing: { view, markup, rounds, clock, pips? }
//   start(st, plan)    find its parts in the drawing, set up the first round
//   mouse(st, dx, dy)  a mouse move, in the drawing's units, while the check is played
//   frame(st, dt, now) a frame of play: the pad, the rules (a game ends a round with skScored, a miss
//                      with skMiss)
//   draw(st)           write what changed this frame, and nothing else
// The shell keeps the clock, the dots over the drawing (one a round), the hands, the sounds, and the ends.
//
// A FILL STARTS SLOW AND ENDS QUICK: the time is holdMs whatever, and only the drawing is eased (skEase).
// The swoosh follows the same curve — see skSound below.

const skillEl = document.getElementById('ui-skillcheck');
let _skillId = null;
let _skill   = null;   // the running check's state, or null

const SVG_NS = 'http://www.w3.org/2000/svg';

// The shell's timing.
const SK_FLASH_MS = 250;    // the last round's glow before the check answers
const SK_MISS_MS  = 450;    // a miss shown before the answer
const SK_LATE     = 0.3;    // the clock turns red with this much of it left
const SK_SUCCESS_AFTER_MS = 110;   // the "you did it", after the last click

// THE MOUSE'S SPEED: drawing units (a pixel at 1440p) per unit of the game's mouse look
// (GetDisabledControlNormal 1/2, the same numbers the cameras turn by — client/camera.lua), times
// Config.SkillCheckMouseSpeed. It also follows the player's own GTA mouse sensitivity.
const SK_MOUSE_UNITS = 108;
const SK_MOUSE_WAKE  = 0.02;   // less than this is a hand resting on the mouse, not taking the piece from the pad
const SK_PAD_REST    = 0.15;   // less than this is the stick's resting wobble

/** How much of a fill is DRAWN when `t` of its time has passed: slow, then quick (a cubic ease-in).
 *  The time itself is never eased — it still fills in exactly holdMs. */
function skEase(t) {
    return t * t * t;
}

function skClamp(v, lo, hi) {
    return v < lo ? lo : v > hi ? hi : v;
}

/** A number from the level, or `def` when it is missing or not one, held to lo..hi. */
function skNum(v, def, lo, hi) {
    const n = Number(v);
    return skClamp(Number.isFinite(n) ? n : def, lo, hi);
}

/** One of the stick's axes as a speed, -1..1: nothing inside its resting wobble, and small pushes kept
 *  slow, for careful work. */
function skStick(v) {
    const a = Math.abs(v);
    if (!(a > SK_PAD_REST)) return 0;
    const t = Math.min(1, (a - SK_PAD_REST) / (1 - SK_PAD_REST));
    return (v < 0 ? -1 : 1) * t * (0.35 + 0.65 * t);
}

/** The whole stick as a speed in two directions, [x, y]: as skStick, measured on how far it is pushed
 *  in any direction, so a diagonal is not faster than straight. */
function skStick2(x, y) {
    const m = Math.hypot(x, y);
    if (!(m > SK_PAD_REST)) return [0, 0];
    const s = Math.abs(skStick(Math.min(1, m))) / m;
    return [x * s, y * s];
}

/** A token's colour as [r, g, b] — #rgb, #rrggbb, rgb() or rgba(), the forms base.css and a theme
 *  write — or null for anything else. */
function skRGB(text) {
    const s = String(text || '').trim();
    let m = s.match(/^#([0-9a-f]{3})$/i);
    if (m) return m[1].split('').map((h) => parseInt(h + h, 16));
    m = s.match(/^#([0-9a-f]{6})$/i);
    if (m) return [0, 2, 4].map((i) => parseInt(m[1].slice(i, i + 2), 16));
    m = s.match(/^rgba?\(\s*([\d.]+)[\s,]+([\d.]+)[\s,]+([\d.]+)/i);
    if (m) return [Number(m[1]), Number(m[2]), Number(m[3])];
    return null;
}

/** A fill `shown` (0-1) of the way: --sk-fill for the stylesheet, and --sk-fill-colour turning from the
 *  fill colour to the full one (white) as it goes. (ui.css reads both. CEF 103 cannot mix colours in CSS.) */
function skFillColour(st, shown) {
    st.box.style.setProperty('--sk-fill', shown.toFixed(3));
    if (st.fromRGB && st.toRGB) {
        const c = st.fromRGB.map((v, i) => Math.round(v + (st.toRGB[i] - v) * shown));
        st.box.style.setProperty('--sk-fill-colour', 'rgb(' + c.join(',') + ')');
    }
}

/** An element of the drawing by its class. */
function skPart(st, cls) {
    return st.box.querySelector('.' + cls);
}

// ---- The sound ----
//
// While a spot or a pin fills, a swoosh of filtered noise rises with it (the same skEase curve); when a
// round is done, a click lands, higher each round; after the last, the "you did it" (skSound.success).
// The sweet spot's pick ticks as it nears the spot (tick), faster and higher the nearer. A failure is
// skSound.fail, with what broke in front of it: the pick snapping or a pin overset (snap), the wire
// shorting (zap). The wire's dot rubbing an edge crackles (crackle).
//
// THE CLICKS CLIMB ONE OCTAVE IN ALL, however many rounds there are: the first round's click is the
// lowest, the last an octave above it, and the rest spread evenly between.
//
// MADE HERE, NOT PLAYED FROM FILES: Web Audio builds them all, so there is nothing to ship or
// load. SOUND NEVER COSTS THE CHECK — every call is in a try, and a page with no audio just plays
// the check silently. The context is made on first use and woken if the browser had it asleep.
const SK_VOLUME = 0.5;
const SK_CLIMB  = 12;   // semitones from the first round's click to the last's: one octave

const skSound = (function () {
    let ac = null, out = null, noise = null;

    function ctx() {
        if (!ac) {
            const AC = window.AudioContext || window.webkitAudioContext;
            if (!AC) return null;
            ac = new AC();
            out = ac.createGain();
            out.gain.value = SK_VOLUME;
            out.connect(ac.destination);
            // Half a second of white noise, looped: the swoosh's breath and the click's snap.
            const len = Math.floor(ac.sampleRate * 0.5);
            noise = ac.createBuffer(1, len, ac.sampleRate);
            const ch = noise.getChannelData(0);
            for (let i = 0; i < len; i++) ch[i] = Math.random() * 2 - 1;
        }
        if (ac.state === 'suspended' && ac.resume) ac.resume();
        return ac;
    }

    /** Round `part` (0-based) of `of`'s pitch, as a multiple of the first round's. */
    function pitch(part, of) {
        const semis = of > 1 ? SK_CLIMB * Math.min(part, of - 1) / (of - 1) : 0;
        return Math.pow(2, semis / 12);
    }

    /** A burst of noise through a high-pass at `hz`, from `vol` to nothing over `len` seconds, at `t`. */
    function burst(a, t, len, vol, hz) {
        const n = a.createBufferSource();
        n.buffer = noise;
        const hp = a.createBiquadFilter();
        hp.type = 'highpass';
        hp.frequency.value = hz;
        const g = a.createGain();
        g.gain.setValueAtTime(vol, t);
        g.gain.exponentialRampToValueAtTime(0.0001, t + len);
        n.connect(hp); hp.connect(g); g.connect(out);
        n.start(t); n.stop(t + len + 0.01);
    }

    /** The swoosh for round `part` of `of`, from `fromT` of the way through to the end, over `ms`.
     *  Answers a stop() for when the fill is left before it is done — or null. */
    function swoosh(part, of, fromT, ms) {
        try {
            const a = ctx();
            if (!a || !(ms > 0)) return null;
            const t0 = a.currentTime, dur = ms / 1000;
            const src = a.createBufferSource();
            src.buffer = noise;
            src.loop = true;
            const band = a.createBiquadFilter();
            band.type = 'bandpass';
            band.Q.value = 0.9;
            const swell = a.createGain();
            const kill = a.createGain();    // only stop() touches this, so it never fights the curves
            const N = 24, f = new Float32Array(N), g = new Float32Array(N);
            const top = 2600 * pitch(part, of);
            for (let i = 0; i < N; i++) {
                const e = skEase(fromT + (1 - fromT) * i / (N - 1));
                f[i] = 260 + (top - 260) * e;   // low to high
                // Nearly level: the band widens as it rises, and that is the swell. (A narrow low
                // band passes little of the noise — at a gain of 0.04 the swoosh measured 1/30th of
                // the click.) The first point fades it in, rather than starting on a tick.
                g[i] = i === 0 ? 0 : 0.3 + 0.1 * e;
            }
            band.frequency.setValueCurveAtTime(f, t0, dur);
            swell.gain.setValueCurveAtTime(g, t0, dur);
            src.connect(band); band.connect(swell); swell.connect(kill); kill.connect(out);
            src.start(t0);
            src.stop(t0 + dur + 0.05);
            return {
                stop: function () {
                    try {
                        const now = a.currentTime;
                        kill.gain.setTargetAtTime(0, now, 0.012);
                        src.stop(now + 0.08);
                    } catch (_) { /* already over */ }
                },
            };
        } catch (_) { return null; }
    }

    /** The click that lands when round `part` of `of` is done: a bright blip with a snap on top. */
    function click(part, of) {
        try {
            const a = ctx();
            if (!a) return;
            const t = a.currentTime, p = pitch(part, of);
            const o = a.createOscillator();
            o.type = 'triangle';
            o.frequency.setValueAtTime(1500 * p, t);
            o.frequency.exponentialRampToValueAtTime(1150 * p, t + 0.05);
            const og = a.createGain();
            og.gain.setValueAtTime(0.0001, t);
            og.gain.exponentialRampToValueAtTime(0.8, t + 0.003);
            og.gain.exponentialRampToValueAtTime(0.0001, t + 0.075);
            o.connect(og); og.connect(out);
            o.start(t); o.stop(t + 0.09);
            burst(a, t, 0.018, 0.45, 3500);
        } catch (_) { /* silent */ }
    }

    /** One bell-ish note at `t`: a sine with a quiet octave on top, struck and left to ring. */
    function note(a, freq, t, gain, ringS) {
        const o = a.createOscillator();
        o.type = 'sine';
        o.frequency.value = freq;
        const o2 = a.createOscillator();    // the octave: what makes it a chime, not a beep
        o2.type = 'triangle';
        o2.frequency.value = freq * 2;
        const g = a.createGain();
        g.gain.setValueAtTime(0.0001, t);
        g.gain.exponentialRampToValueAtTime(gain, t + 0.004);
        g.gain.exponentialRampToValueAtTime(0.0001, t + ringS);
        const g2 = a.createGain();
        g2.gain.value = 0.25;
        o.connect(g); o2.connect(g2); g2.connect(g); g.connect(out);
        o.start(t); o2.start(t);
        o.stop(t + ringS + 0.02); o2.stop(t + ringS + 0.02);
    }

    /** "YOU DID IT" after the last round, rising (falling is how a game says no). A warm hit, a
     *  quick run UP a major chord, and the chord ringing out together: the "ta-da". F# major, whose top note is the
     *  first click's pitch, so it belongs with them. */
    function success(delayMs) {
        try {
            const a = ctx();
            if (!a) return;
            const t = a.currentTime + (delayMs || 0) / 1000;

            // The hit underneath: a low sine that rises a touch rather than falls, and a soft knock.
            const o = a.createOscillator();
            o.type = 'sine';
            o.frequency.setValueAtTime(140, t);
            o.frequency.exponentialRampToValueAtTime(175, t + 0.06);
            const og = a.createGain();
            og.gain.setValueAtTime(0.0001, t);
            og.gain.exponentialRampToValueAtTime(0.35, t + 0.005);
            og.gain.exponentialRampToValueAtTime(0.0001, t + 0.2);
            o.connect(og); og.connect(out);
            o.start(t); o.stop(t + 0.22);
            const n = a.createBufferSource();
            n.buffer = noise;
            const lp = a.createBiquadFilter();
            lp.type = 'lowpass';
            lp.frequency.value = 1400;
            const ng = a.createGain();
            ng.gain.setValueAtTime(0.2, t);
            ng.gain.exponentialRampToValueAtTime(0.0001, t + 0.03);
            n.connect(lp); lp.connect(ng); ng.connect(out);
            n.start(t); n.stop(t + 0.04);

            // The run up the chord, then all four together, left to ring.
            const chord = [740, 932, 1109, 1480];   // F#5 A#5 C#6 F#6
            for (let i = 0; i < chord.length; i++) note(a, chord[i], t + i * 0.05, 0.18, 0.3);
            const held = t + chord.length * 0.05 + 0.02;
            for (let i = 0; i < chord.length; i++) note(a, chord[i], held, 0.09, 0.7);
        } catch (_) { /* silent */ }
    }

    /** THE FAILURE, for a miss and for the clock running out. Everything the success is not: low,
     *  dull and FALLING — a thud dropping away under two buzzy notes stepping down a tritone
     *  ("bwah-bwahh"). */
    function fail() {
        try {
            const a = ctx();
            if (!a) return;
            const t = a.currentTime;

            const o = a.createOscillator();
            o.type = 'sine';
            o.frequency.setValueAtTime(170, t);
            o.frequency.exponentialRampToValueAtTime(70, t + 0.25);
            const og = a.createGain();
            og.gain.setValueAtTime(0.0001, t);
            og.gain.exponentialRampToValueAtTime(0.45, t + 0.006);
            og.gain.exponentialRampToValueAtTime(0.0001, t + 0.32);
            o.connect(og); og.connect(out);
            o.start(t); o.stop(t + 0.34);

            // The two notes: a sawtooth under a low-pass, so it buzzes without being harsh.
            const notes = [[294, 0.02, 0.13], [208, 0.16, 0.34]];   // D4, then G#3: [Hz, start, length]
            for (let i = 0; i < notes.length; i++) {
                const f = notes[i][0], s = t + notes[i][1], len = notes[i][2];
                const b = a.createOscillator();
                b.type = 'sawtooth';
                b.frequency.setValueAtTime(f, s);
                b.frequency.exponentialRampToValueAtTime(f * 0.94, s + len);   // sagging, not held
                const lp = a.createBiquadFilter();
                lp.type = 'lowpass';
                lp.frequency.value = 900;
                const bg = a.createGain();
                bg.gain.setValueAtTime(0.0001, s);
                bg.gain.exponentialRampToValueAtTime(0.16, s + 0.01);
                bg.gain.setValueAtTime(0.16, s + len * 0.6);
                bg.gain.exponentialRampToValueAtTime(0.0001, s + len);
                b.connect(lp); lp.connect(bg); bg.connect(out);
                b.start(s); b.stop(s + len + 0.02);
            }
        } catch (_) { /* silent */ }
    }

    /** A tick of the sweet spot's pick nearing the spot: higher and louder the warmer it is (`warm`, 0-1). */
    function tick(warm) {
        try {
            const a = ctx();
            if (!a) return;
            const t = a.currentTime;
            const o = a.createOscillator();
            o.type = 'sine';
            o.frequency.setValueAtTime(1300 + 900 * warm, t);
            const g = a.createGain();
            g.gain.setValueAtTime(0.0001, t);
            g.gain.exponentialRampToValueAtTime(0.05 + 0.2 * warm, t + 0.003);
            g.gain.exponentialRampToValueAtTime(0.0001, t + 0.03);
            o.connect(g); g.connect(out);
            o.start(t); o.stop(t + 0.04);
        } catch (_) { /* silent */ }
    }

    /** Something breaking (the pick snapping, a pin overset): a dry crack of noise, then the failure. */
    function snap() {
        try {
            const a = ctx();
            if (a) burst(a, a.currentTime, 0.07, 0.6, 1800);
        } catch (_) { /* silent */ }
        fail();
    }

    /** A spark of the wire's dot rubbing an edge: louder the hotter the wire (`heat`, 0-1). */
    function crackle(heat) {
        try {
            const a = ctx();
            if (a) burst(a, a.currentTime, 0.035, 0.05 + 0.15 * heat, 2200 + Math.random() * 1500);
        } catch (_) { /* silent */ }
    }

    /** The wire shorting: a hiss with a low buzz falling under it, then the failure. */
    function zap() {
        try {
            const a = ctx();
            if (a) {
                const t = a.currentTime;
                burst(a, t, 0.14, 0.3, 900);
                const o = a.createOscillator();
                o.type = 'sawtooth';
                o.frequency.setValueAtTime(92, t);
                o.frequency.exponentialRampToValueAtTime(60, t + 0.28);
                const g = a.createGain();
                g.gain.setValueAtTime(0.0001, t);
                g.gain.exponentialRampToValueAtTime(0.14, t + 0.006);
                g.gain.exponentialRampToValueAtTime(0.0001, t + 0.28);
                o.connect(g); g.connect(out);
                o.start(t); o.stop(t + 0.3);
            }
        } catch (_) { /* silent */ }
        fail();
    }

    return { swoosh: swoosh, click: click, success: success, fail: fail, tick: tick, snap: snap, crackle: crackle, zap: zap };
})();

// ========================================
// THE SWEET SPOT
// ========================================
//
// In the drawing's own units (a unit is a pixel at 1440p, like everything under --ui-scale): the bar
// runs 0 to SS_BAR along y = 0, the scale above it, the dots above that, the clock under it. The pick's
// place is a share of the bar, 0 (left end) to 1 (right end); speeds are bar lengths a second.
//
// THE NEXT SPOT IS LIVE THE MOMENT ONE FILLS: the found spot's glow fades on its own while the next
// blue is already lit, always clear of the pick (SS_CLEAR), so it has somewhere to go.
const SS_BAR         = 270;    // the bar's length
const SS_PICK_H      = 36;     // the pick's height (it is 8 wide), centred on the bar
const SS_SNAP        = 0.7;    // faster than this inside the blue strains the pick
const SS_STRAIN_GAIN = 7;      // how quickly too much speed strains it: a full strain (1) snaps it
const SS_STRAIN_EASE = 1.6;    // how much strain goes a second, moving gently or outside the blue
const SS_SPEED_MS    = 35;     // the pick's speed is smoothed over about this long: one big mouse report is not a rush
const SS_GLOW_REACH  = 0.9;    // the glow starts this many widths of the blue away from the spot
const SS_CLEAR       = 0.08;   // the next blue starts at least this far (bar lengths) past the pick
const SS_PAD_SPEED   = 0.9;    // the stick pushed all the way

// The scale above the bar: a tick every twentieth of it, a longer one every quarter.
const SS_TICKS = (function () {
    let minor = '', major = '';
    for (let i = 0; i <= 20; i++) {
        const x = (i * SS_BAR / 20).toFixed(1);
        if (i % 5 === 0) major += 'M' + x + ' -19V-9';
        else minor += 'M' + x + ' -15V-9';
    }
    return { minor: minor, major: major };
})();

const SWEET_SPOT = {
    hint: { mouse: 'Move the mouse, slowly in the blue', pad: 'Slide the stick, gently in the blue' },

    plan(lv) {
        const area = skNum(lv.area, 0.27, 0.05, 0.6);
        const spots = (Array.isArray(lv.spots) && lv.spots.length ? lv.spots : [0.07, 0.06, 0.05])
            .slice(0, 20).map((w) => skNum(w, 0.06, 0.005, area));
        return {
            spots: spots, area: area,
            rounds: spots.length,
            view: [-12, -44, SS_BAR + 24, 92],
            pips: { cx: SS_BAR / 2, y: -34 },
            clock: { x0: 0, x1: SS_BAR, y: 32 },
            markup:
                // The glow round the pick: white in the middle, the blue at its edge (ui.css colours the stops).
                '<defs><radialGradient id="ui-skill-warm">' +
                    '<stop offset="0" class="sk-warm-core"/>' +
                    '<stop offset="0.35" class="sk-warm-mid"/>' +
                    '<stop offset="1" class="sk-warm-edge"/>' +
                '</radialGradient></defs>' +
                '<path class="sk-scale-rim" d="' + SS_TICKS.minor + SS_TICKS.major + '"/>' +
                '<path class="sk-scale" d="' + SS_TICKS.minor + '"/>' +
                '<path class="sk-scale sk-scale-major" d="' + SS_TICKS.major + '"/>' +
                '<rect class="sk-track-rim" x="0" y="-6" width="' + SS_BAR + '" height="12" rx="6"/>' +
                '<rect class="sk-track" x="0" y="-6" width="' + SS_BAR + '" height="12" rx="6"/>' +
                '<rect class="sk-zone" y="-4" width="0" height="8" rx="4"/>' +
                // The spot just found, glowing where it was while the next blue is already lit.
                '<rect class="sk-done-spot" y="-6" width="0" height="12" rx="3"/>' +
                // The spot under the pick, showing as it fills.
                '<rect class="sk-spot" y="-4" width="0" height="8" rx="3"/>' +
                '<circle class="sk-warm" cx="0" cy="0" r="6"/>' +
                '<g class="sk-pick">' +
                    '<rect class="sk-pick-body" x="-4" y="' + (-SS_PICK_H / 2) + '" width="8" height="' + SS_PICK_H + '" rx="4"/>' +
                    '<rect class="sk-pick-tint" x="-4" y="' + (SS_PICK_H / 2) + '" width="8" height="0" rx="4"/>' +
                '</g>' +
                '<path class="sk-crack" d="M-8 -5L2 -1L-3 2L8 6"/>',
        };
    },

    start(st, p) {
        st.zoneEl = skPart(st, 'sk-zone');
        st.spotEl = skPart(st, 'sk-spot');
        st.doneEl = skPart(st, 'sk-done-spot');
        st.warmEl = skPart(st, 'sk-warm');
        st.pickEl = skPart(st, 'sk-pick');
        st.tintEl = skPart(st, 'sk-pick-tint');
        st.crackEl = skPart(st, 'sk-crack');
        st.spots = p.spots;
        st.area = p.area;
        st.x = 0.5; st.lastX = 0.5;                       // the pick: 0 (left end) to 1 (right end)
        st.speed = 0; st.strain = 0; st.warmth = 0;       // how fast it goes (smoothed), and what that does
        st.lastTick = 0; st.fill = 0; st.zone = null;
        st.drawnPick = ''; st.drawnStrain = -1; st.drawnWarm = ''; st.drawnFill = -1;
        ssRound(st);
    },

    mouse(st, dx) {
        st.x = skClamp(st.x + dx / SS_BAR, 0, 1);
    },

    frame(st, dt, now) {
        // The pad's stick is a speed: it slides the pick every frame it is pushed.
        if (st.device === 'pad') st.x = skClamp(st.x + skStick(st.stickX) * SS_PAD_SPEED * dt / 1000, 0, 1);

        // How fast the pick goes, smoothed (SS_SPEED_MS): the mouse reports in bursts.
        const moved = Math.abs(st.x - st.lastX) * 1000 / Math.max(dt, 4);
        st.lastX = st.x;
        st.speed += (moved - st.speed) * (1 - Math.exp(-dt / SS_SPEED_MS));

        const z = st.zone;
        const inBlue = st.x >= z.z0 - 0.01 && st.x <= z.z1 + 0.01;
        if (inBlue && st.speed > SS_SNAP) st.strain += (st.speed / SS_SNAP - 1) * SS_STRAIN_GAIN * dt / 1000;
        else st.strain = Math.max(0, st.strain - SS_STRAIN_EASE * dt / 1000);

        if (st.strain >= 1) {
            st.crackEl.setAttribute('transform', 'translate(' + (st.x * SS_BAR).toFixed(2) + ' 0)');
            skMiss(st, 'sk-snap', skSound.snap);
            return;
        }
        const centre = (z.s0 + z.s1) / 2;
        st.warmth = Math.pow(Math.max(0, 1 - Math.abs(st.x - centre) / ((z.z1 - z.z0) * SS_GLOW_REACH)), 1.5);
        let filling = false;
        if (st.x >= z.s0 && st.x <= z.s1) {
            filling = true;
            // The swoosh starts with the fill — from wherever the fill is, if it drained part way.
            if (!st.swoosh) st.swoosh = skSound.swoosh(st.round, st.rounds, st.fill, (1 - st.fill) * st.holdMs);
            st.fill = Math.min(1, st.fill + dt / st.holdMs);
            if (st.fill >= 1) { ssFound(st); return; }
        } else if (st.fill > 0) {
            // Slid off before it filled: it drains, three times as fast as it fills.
            st.fill = Math.max(0, st.fill - 3 * dt / st.holdMs);
        }
        if (!filling) skHush(st);
        // The ticks, closer together the warmer it is; quiet while the swoosh plays.
        if (!filling && st.warmth > 0.04 && now - st.lastTick > 280 - 230 * st.warmth) {
            st.lastTick = now;
            skSound.tick(st.warmth);
        }
    },

    draw(st) {
        const px = st.x * SS_BAR;
        // A strained pick shakes where it is, harder the nearer it is to snapping.
        const shake = st.phase === 'play' && st.strain > 0.3 ? (Math.random() - 0.5) * 3 * st.strain : 0;
        const pick = 'translate(' + (px + shake).toFixed(2) + ' 0)';
        if (pick !== st.drawnPick) { st.pickEl.setAttribute('transform', pick); st.drawnPick = pick; }

        const strain = st.strain < 0.3 ? 0 : st.strain < 0.65 ? 1 : 2;
        if (strain !== st.drawnStrain) {
            st.box.classList.toggle('sk-strain', strain === 1);
            st.box.classList.toggle('sk-strain-hard', strain === 2);
            st.drawnStrain = strain;
        }

        // The glow round the pick: bigger and brighter the nearer the spot.
        const warmth = st.phase === 'play' ? st.warmth : 0;
        const warm = px.toFixed(1) + ' ' + warmth.toFixed(3);
        if (warm !== st.drawnWarm) {
            st.warmEl.setAttribute('cx', px.toFixed(1));
            st.warmEl.setAttribute('r', (6 + 28 * warmth).toFixed(2));
            st.warmEl.style.opacity = warmth.toFixed(3);
            st.drawnWarm = warm;
        }

        if (st.fill !== st.drawnFill) {
            // The spot shows as it fills, slow then quick (skEase), and the pick fills from the bottom with it.
            const shown = skEase(st.fill);
            st.box.classList.toggle('sk-filling', st.fill > 0);
            st.tintEl.setAttribute('y', (SS_PICK_H / 2 - SS_PICK_H * shown).toFixed(2));
            st.tintEl.setAttribute('height', (SS_PICK_H * shown).toFixed(2));
            skFillColour(st, shown);
            st.drawnFill = st.fill;
        }
    },
};

/** Hide this round's spot: its blue somewhere along the bar, clear of the pick (SS_CLEAR), and the
 *  spot somewhere inside the blue. */
function ssRound(st) {
    const half = st.area / 2, w = st.spots[st.round];
    const from = half + 0.02, span = Math.max(0, 1 - st.area - 0.04);
    let c = from + Math.random() * span;
    for (let tries = 0; tries < 60 && Math.abs(c - st.x) < half + SS_CLEAR; tries++) c = from + Math.random() * span;
    // None clear (a blue too wide for the bar): the end farther from the pick.
    if (Math.abs(c - st.x) < half + SS_CLEAR) c = st.x < 0.5 ? 1 - from : from;
    const s = c - half + w / 2 + Math.random() * (st.area - w);
    st.zone = { z0: c - half, z1: c + half, s0: s - w / 2, s1: s + w / 2 };
    st.fill = 0;
    st.strain = 0;
    st.zoneEl.setAttribute('x', (st.zone.z0 * SS_BAR).toFixed(2));
    st.zoneEl.setAttribute('width', (st.area * SS_BAR).toFixed(2));
    st.spotEl.setAttribute('x', (st.zone.s0 * SS_BAR).toFixed(2));
    st.spotEl.setAttribute('width', (w * SS_BAR).toFixed(2));
    st.drawnFill = -1;
}

/** The spot filled. More to come: THE NEXT AT ONCE — the one just found glows where it was and fades on
 *  its own (ui.css, .sk-done-spot), restarted by taking the class off and putting it back. */
function ssFound(st) {
    const z = st.zone;
    skHush(st);
    if (skScored(st)) return;
    st.doneEl.setAttribute('x', (z.s0 * SS_BAR - 2).toFixed(2));
    st.doneEl.setAttribute('width', ((z.s1 - z.s0) * SS_BAR + 4).toFixed(2));
    st.doneEl.classList.remove('sk-glow');
    st.doneEl.getBoundingClientRect();
    st.doneEl.classList.add('sk-glow');
    ssRound(st);
}

// ========================================
// PINS
// ========================================
//
// A row of chambers, each a tall slot with a pin resting at its foot on a spring. A pin's height is a
// share of how far it can rise, 0 (resting) to 1 (top). Each pin has a band (its share of the rise,
// lo..hi), lit while that pin is live; the pins go left to right. A band is somewhere in the upper part
// of the rise (PN_LOW up), and at least PN_CLEAR away from the last one's, so the hand has to move.
const PN_W      = 26;     // a chamber's width
const PN_GAP    = 14;     // between two chambers
const PN_H      = 132;    // a chamber's height
const PN_PIN_W  = 16;
const PN_PIN_H  = 26;
const PN_INSET  = 5;      // the pin's room above and below inside its chamber
const PN_NOTCH  = 6;      // how far a band reaches out past its chamber on each side
const PN_TRAVEL = PN_H - 2 * PN_INSET - PN_PIN_H;   // how far a pin's top rises
const PN_LOW    = 0.32;   // a band starts no lower than this
const PN_HIGH   = 0.95;   // ...and ends no higher than this
const PN_CLEAR  = 0.18;   // a band's middle at least this far from the last one's
const PN_DRAIN  = 2;      // a pin dropped out of its band drains this many times as fast as it fills
const PN_ARM    = 0.2;    // on a pad, the next pin waits until the stick comes back under this

/** The top of a pin at height `h`, in the drawing (y grows downwards). */
function pnTop(h) {
    return PN_H - PN_INSET - PN_PIN_H - h * PN_TRAVEL;
}

/** The spring under a pin: a zigzag up the chamber's middle, from its foot (`b`, y) to the pin's base (`a`). */
function pnSpring(a, b) {
    const n = 8, cx = PN_W / 2, len = Math.max(0, b - a), pts = [cx + ',' + b.toFixed(1)];
    for (let k = 1; k < n; k++) pts.push((cx + (k % 2 ? 4 : -4)) + ',' + (b - len * k / n).toFixed(1));
    pts.push(cx + ',' + a.toFixed(1));
    return pts.join(' ');
}

const PINS = {
    hint: { mouse: 'Move the mouse up, hold each pin in the blue', pad: 'Push the stick up, hold each pin in the blue' },

    plan(lv) {
        const widths = (Array.isArray(lv.pins) && lv.pins.length ? lv.pins : [0.24, 0.18, 0.12])
            .slice(0, 8).map((w) => skNum(w, 0.18, 0.03, 0.5));
        const n = widths.length, row = n * PN_W + (n - 1) * PN_GAP, side = PN_NOTCH + 10;
        // The bands, each at least PN_CLEAR from the last.
        const bands = [];
        let prev = -1;
        for (let i = 0; i < n; i++) {
            const w = widths[i], lo = PN_LOW + w / 2, hi = Math.max(lo, PN_HIGH - w / 2);
            let c = lo + Math.random() * (hi - lo);
            for (let tries = 0; tries < 30 && prev >= 0 && Math.abs(c - prev) < PN_CLEAR; tries++) c = lo + Math.random() * (hi - lo);
            prev = c;
            bands.push([c - w / 2, c + w / 2]);
        }
        let markup = '';
        for (let i = 0; i < n; i++) {
            const by = pnTop(bands[i][1]), bh = pnTop(bands[i][0]) - by, px = (PN_W - PN_PIN_W) / 2;
            markup +=
                '<g class="sk-pn sk-pn-wait" transform="translate(' + (i * (PN_W + PN_GAP)) + ' 0)">' +
                    '<rect class="sk-pn-rim" x="0" y="0" width="' + PN_W + '" height="' + PN_H + '" rx="' + (PN_W / 2) + '"/>' +
                    '<rect class="sk-pn-body" x="0" y="0" width="' + PN_W + '" height="' + PN_H + '" rx="' + (PN_W / 2) + '"/>' +
                    '<polyline class="sk-pn-spring" points=""/>' +
                    '<rect class="sk-pn-band" x="' + (-PN_NOTCH) + '" y="' + by.toFixed(2) + '" width="' + (PN_W + 2 * PN_NOTCH) +
                        '" height="' + bh.toFixed(2) + '" rx="2.5"/>' +
                    // The band filling, from the middle out, while the pin is held in it.
                    '<rect class="sk-pn-fill" x="' + (PN_W / 2) + '" y="' + by.toFixed(2) + '" width="0" height="' + bh.toFixed(2) + '" rx="2"/>' +
                    // A pin past its band: red from the band's top to the pin's.
                    '<rect class="sk-pn-over" x="' + (-PN_NOTCH) + '" y="0" width="' + (PN_W + 2 * PN_NOTCH) + '" height="0" rx="2"/>' +
                    '<g class="sk-pn-pin">' +
                        '<rect class="sk-pn-head" x="' + px + '" y="0" width="' + PN_PIN_W + '" height="' + PN_PIN_H + '" rx="5"/>' +
                        '<rect class="sk-pn-tint" x="' + px + '" y="0" width="' + PN_PIN_W + '" height="' + PN_PIN_H + '" rx="5"/>' +
                        '<path class="sk-pn-groove" d="M' + (px + 4) + ' ' + (PN_PIN_H - 7) + 'H' + (px + PN_PIN_W - 4) +
                            'M' + (px + 4) + ' ' + (PN_PIN_H - 11) + 'H' + (px + PN_PIN_W - 4) + '"/>' +
                    '</g>' +
                '</g>';
        }
        return {
            bands: bands,
            rounds: n,
            view: [-side, -12, row + 2 * side, PN_H + 12 + 30],
            pips: null,   // the pins themselves show how far along it is
            clock: { x0: 0, x1: row, y: PN_H + 18 },
            markup: markup,
        };
    },

    start(st, p) {
        st.bands = p.bands;
        st.pins = Array.prototype.slice.call(st.box.querySelectorAll('.sk-pn')).map((g) => ({
            g: g,
            pin: g.querySelector('.sk-pn-pin'),
            spring: g.querySelector('.sk-pn-spring'),
            fill: g.querySelector('.sk-pn-fill'),
            over: g.querySelector('.sk-pn-over'),
            drawn: '',
        }));
        st.h = st.bands.map(() => 0);   // each pin's height
        st.overset = -1;                // the pin lifted past its band, once one is
        st.fill = 0;
        st.armed = true;                // a pad's stick has come back to rest since the last pin
        st.drawnFill = -1;
        st.drawnRound = -1;
    },

    mouse(st, dx, dy) {
        const i = st.round;
        st.h[i] = skClamp(st.h[i] - dy / PN_TRAVEL, 0, 1);
        st.armed = true;
        pnOverset(st);
    },

    frame(st, dt) {
        const i = st.round;
        if (st.device === 'pad') {
            // The stick is the pick under the pin: the pin rises as far as it is pushed up, and drops when it
            // is let go. After a pin sets, the next waits for the stick to come back down.
            const want = skClamp(-st.stickY, 0, 1);
            if (!st.armed) {
                if (want < PN_ARM) st.armed = true;
                st.h[i] = 0;
            } else {
                st.h[i] = want;
            }
            if (pnOverset(st)) return;
        }
        const b = st.bands[i];
        if (st.h[i] >= b[0]) {
            if (!st.swoosh) st.swoosh = skSound.swoosh(st.round, st.rounds, st.fill, (1 - st.fill) * st.holdMs);
            st.fill = Math.min(1, st.fill + dt / st.holdMs);
            if (st.fill >= 1) {
                skHush(st);
                st.fill = 0;
                st.drawnFill = -1;
                if (skScored(st)) return;
                st.armed = st.device !== 'pad';
            }
        } else {
            skHush(st);
            if (st.fill > 0) st.fill = Math.max(0, st.fill - PN_DRAIN * dt / st.holdMs);
        }
    },

    draw(st) {
        for (let i = 0; i < st.pins.length; i++) {
            const p = st.pins[i], h = st.h[i];
            const state = i < st.round ? 'set' : i === st.round ? 'live' : 'wait';
            const over = st.overset === i;
            const key = state + ' ' + h.toFixed(4) + (over ? ' over' : '');
            if (key === p.drawn) continue;
            p.drawn = key;
            p.g.setAttribute('class', 'sk-pn sk-pn-' + state + (over ? ' sk-pn-overset' : ''));
            const top = pnTop(h);
            p.pin.setAttribute('transform', 'translate(0 ' + top.toFixed(2) + ')');
            p.spring.setAttribute('points', pnSpring(top + PN_PIN_H + 1, PN_H - PN_INSET + 1));
        }
        // The live band fills from the middle out, slow then quick (skEase), and the pin turns white with it.
        if (st.round < st.pins.length && st.fill !== st.drawnFill) {
            const p = st.pins[st.round], shown = skEase(st.fill), w = (PN_W + 2 * PN_NOTCH) * shown;
            p.fill.setAttribute('x', (PN_W / 2 - w / 2).toFixed(2));
            p.fill.setAttribute('width', w.toFixed(2));
            st.box.classList.toggle('sk-filling', st.fill > 0);
            skFillColour(st, shown);
            st.drawnFill = st.fill;
        }
    },
};

/** The live pin lifted past the top of its band: a miss, shown red from the band to the pin. */
function pnOverset(st) {
    const i = st.round, h = st.h[i], b = st.bands[i];
    if (!(h > b[1])) return false;
    const p = st.pins[i], by = pnTop(b[1]), top = pnTop(h);
    p.over.setAttribute('y', top.toFixed(2));
    p.over.setAttribute('height', Math.max(1, by - top).toFixed(2));
    st.overset = i;
    skMiss(st, 'sk-overset', skSound.snap);
    return true;
}

// ========================================
// THE WIRE
// ========================================
//
// The board is WR_W by WR_H. Each wire is a smooth curve from a pad on the left to one on the right,
// made to the level's length and width: the fewest bends that reach the length, swinging as high as
// they need to (found by halving), never leaving the board and never running into itself. The dot
// (WR_DOT) cannot leave the wire: a move that would take it past an edge stops it against the edge.
//
// HEAT — the dot's edge on the wire's (pushing into it or resting on it) heats the wire: WR_BUMP for each
// new touch, and a full heat after the level's touchMs of rubbing. It cools at WR_COOL a second while the
// dot keeps clear. A full heat shorts the wire: a miss. The wire turns amber, then red, as it heats.
const WR_W        = 260;
const WR_H        = 150;
const WR_DOT      = 4;      // the dot's radius
const WR_BUMP     = 0.08;   // heat a new touch adds
const WR_COOL     = 0.25;   // heat lost a second while the dot keeps clear
const WR_PAD_SPEED = 200;   // the stick pushed all the way, in drawing units a second
const WR_CRACKLE_MS = 70;   // a spark's sound, this often while the dot rubs

/** A Catmull-Rom curve through the control points, as a polyline: { pts, len (distance along it), total }. */
function wrCurve(ctrl) {
    const k = ctrl.length, pts = [];
    const cr = (a, b, c, d, t) => {
        const t2 = t * t, t3 = t2 * t;
        return 0.5 * (2 * b + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3);
    };
    for (let i = 0; i < k - 1; i++) {
        const p0 = ctrl[Math.max(0, i - 1)], p1 = ctrl[i], p2 = ctrl[i + 1], p3 = ctrl[Math.min(k - 1, i + 2)];
        for (let s = 0; s < 24; s++) {
            const t = s / 24;
            pts.push({ x: cr(p0.x, p1.x, p2.x, p3.x, t), y: cr(p0.y, p1.y, p2.y, p3.y, t) });
        }
    }
    pts.push({ x: ctrl[k - 1].x, y: ctrl[k - 1].y });
    const len = [0];
    for (let i = 1; i < pts.length; i++) len.push(len[i - 1] + Math.hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y));
    return { pts: pts, len: len, total: len[len.length - 1] };
}

/** Inside the board, and no two parts of the wire closer than its own width (no channel runs into another). */
function wrFits(c, w) {
    const r = w / 2, pts = c.pts, n = pts.length;
    for (let i = 0; i < n; i++) if (pts[i].y < r + 2 || pts[i].y > WR_H - r - 2) return false;
    for (let i = 0; i < n; i += 2) {
        for (let j = i + 2; j < n; j += 2) {
            if (c.len[j] - c.len[i] < w * 2.2) continue;
            if (Math.hypot(pts[i].x - pts[j].x, pts[i].y - pts[j].y) < w + 5) return false;
        }
    }
    return true;
}

/** A wire `length` long and `w` wide — or, when the board cannot hold one that long, the longest it can. */
function wrMake(length, w) {
    const r = w / 2, padR = r + 3, x0 = padR + 1, x1 = WR_W - padR - 1, mid = WR_H / 2, amp = WR_H / 2 - r - 3;
    let best = null;
    for (let bends = 1; bends <= 10; bends++) {
        for (let tries = 0; tries < 14; tries++) {
            const k = bends + 2, gap = (x1 - x0) / (k - 1), shape = [];
            let sign = Math.random() < 0.5 ? 1 : -1;
            for (let i = 0; i < k; i++) {
                const end = i === 0 || i === k - 1;
                shape.push({
                    x: x0 + gap * i + (end ? 0 : (Math.random() - 0.5) * 0.3 * gap),
                    f: end ? (Math.random() - 0.5) * 0.6 : sign * (0.6 + Math.random() * 0.4),
                });
                if (!end) sign = -sign;
            }
            const at = (a) => wrCurve(shape.map((c) => ({ x: c.x, y: mid + c.f * a })));
            let c = at(amp);
            if (c.total >= length) {
                let lo = 0, hi = amp;
                for (let it = 0; it < 22; it++) { const m = (lo + hi) / 2; if (at(m).total < length) lo = m; else hi = m; }
                c = at(hi);
            }
            if (!wrFits(c, w)) continue;
            if (c.total >= length - 1) return wrFinish(c, w, padR);
            if (!best || c.total > best.total) best = c;
        }
    }
    return wrFinish(best || wrCurve([{ x: x0, y: mid }, { x: x1, y: mid }]), w, padR);
}

function wrFinish(c, w, padR) {
    c.w = w;
    c.padR = padR;
    c.d = 'M' + c.pts.map((q) => q.x.toFixed(1) + ' ' + q.y.toFixed(1)).join(' L');
    c.start = c.pts[0];
    c.end = c.pts[c.pts.length - 1];
    return c;
}

/** The point of the wire nearest (x, y): how far away, how far along the wire, and where. */
function wrNearest(c, x, y) {
    const pts = c.pts;
    let best = Infinity, s = 0, cx = 0, cy = 0;
    for (let i = 0; i < pts.length - 1; i++) {
        const a = pts[i], b = pts[i + 1], vx = b.x - a.x, vy = b.y - a.y, l2 = vx * vx + vy * vy;
        const t = l2 > 0 ? skClamp(((x - a.x) * vx + (y - a.y) * vy) / l2, 0, 1) : 0;
        const px = a.x + t * vx, py = a.y + t * vy, d = (x - px) * (x - px) + (y - py) * (y - py);
        if (d < best) { best = d; s = c.len[i] + t * (c.len[i + 1] - c.len[i]); cx = px; cy = py; }
    }
    return { d: Math.sqrt(best), s: s, cx: cx, cy: cy };
}

const WIRE = {
    hint: { mouse: 'Move the mouse along the wire, off its edges', pad: 'Steer with the stick, off the edges' },

    plan(lv) {
        const n = Math.round(skNum(lv.wires, 2, 1, 6));
        const width = skNum(lv.width, 27, 14, 50), length = skNum(lv.length, 380, 230, 800);
        // Made now, before the clock starts.
        const wires = [];
        for (let i = 0; i < n; i++) wires.push(wrMake(length, width));
        return {
            wires: wires,
            touchMs: skNum(lv.touchMs, 900, 100, 10000),
            rounds: n,
            view: [-10, -24, WR_W + 20, WR_H + 24 + 30],
            pips: { cx: WR_W / 2, y: -14 },
            clock: { x0: 0, x1: WR_W, y: WR_H + 16 },
            markup:
                '<path class="sk-wr-rim" d=""/>' +
                '<path class="sk-wr-lit" d=""/>' +
                // How far along the dot has got: the wire's middle, filling.
                '<path class="sk-wr-trace" pathLength="1" d=""/>' +
                '<circle class="sk-wr-start" r="0"/>' +
                '<circle class="sk-wr-end-pulse" r="0"/>' +
                '<circle class="sk-wr-end" r="0"/>' +
                '<path class="sk-wr-spark" d="M-5 0H5M0 -5V5M-3.5 -3.5L3.5 3.5M-3.5 3.5L3.5 -3.5"/>' +
                '<circle class="sk-wr-dot" r="' + WR_DOT + '"/>',
        };
    },

    start(st, p) {
        st.wires = p.wires;
        st.touchMs = p.touchMs;
        st.rimEl = skPart(st, 'sk-wr-rim');
        st.litEl = skPart(st, 'sk-wr-lit');
        st.traceEl = skPart(st, 'sk-wr-trace');
        st.startEl = skPart(st, 'sk-wr-start');
        st.endEl = skPart(st, 'sk-wr-end');
        st.pulseEl = skPart(st, 'sk-wr-end-pulse');
        st.sparkEl = skPart(st, 'sk-wr-spark');
        st.dotEl = skPart(st, 'sk-wr-dot');
        st.heat = 0;
        st.touching = false;
        st.spark = null;         // where the dot touches the edge, while it does
        st.lastCrackle = 0;
        st.drawnWire = null; st.drawnTrace = -1; st.drawnHeat = -1; st.drawnDot = '';
        wrRound(st);
    },

    mouse(st, dx, dy) {
        wrMove(st, dx, dy);
    },

    frame(st, dt, now) {
        if (st.device === 'pad') {
            const v = skStick2(st.stickX, st.stickY);
            if (v[0] || v[1]) {
                wrMove(st, v[0] * WR_PAD_SPEED * dt / 1000, v[1] * WR_PAD_SPEED * dt / 1000);
                if (st.phase !== 'play') return;
            }
        }
        // Touching: the dot's edge on the wire's, pushed into it or resting on it.
        const c = st.wires[st.round], room = c.w / 2 - WR_DOT;
        const n = wrNearest(c, st.x, st.y), touch = n.d >= room - 0.25;
        if (touch) {
            if (!st.touching) {
                st.heat += WR_BUMP;
                skSound.crackle(0.6);
                st.lastCrackle = now;
            }
            st.heat += dt / st.touchMs;
            const ux = n.d > 0.01 ? (st.x - n.cx) / n.d : 0, uy = n.d > 0.01 ? (st.y - n.cy) / n.d : 0;
            st.spark = { x: n.cx + ux * c.w / 2, y: n.cy + uy * c.w / 2 };
            if (now - st.lastCrackle > WR_CRACKLE_MS) { st.lastCrackle = now; skSound.crackle(0.25 + 0.5 * st.heat); }
        } else {
            st.heat = Math.max(0, st.heat - WR_COOL * dt / 1000);
            st.spark = null;
        }
        st.touching = touch;
        if (st.heat >= 1) {
            st.heat = 1;
            skMiss(st, 'sk-short', skSound.zap);
        }
    },

    draw(st) {
        const c = st.wires[Math.min(st.round, st.wires.length - 1)];
        if (st.drawnWire !== c) {
            st.drawnWire = c;
            st.rimEl.setAttribute('d', c.d);
            st.rimEl.setAttribute('stroke-width', c.w + 4);
            st.litEl.setAttribute('d', c.d);
            st.litEl.setAttribute('stroke-width', c.w);
            st.traceEl.setAttribute('d', c.d);
            st.traceEl.setAttribute('stroke-width', Math.max(3, c.w - 10));
            for (const [el, at] of [[st.startEl, c.start], [st.endEl, c.end], [st.pulseEl, c.end]]) {
                el.setAttribute('cx', at.x.toFixed(1));
                el.setAttribute('cy', at.y.toFixed(1));
                el.setAttribute('r', c.padR);
            }
            st.drawnTrace = -1;
        }
        // How far along: the wire's middle fills, turning white as it nears the end.
        const f = st.round >= st.wires.length ? 1 : skClamp(st.prog / c.total, 0, 1);
        if (Math.abs(f - st.drawnTrace) > 0.002) {
            st.traceEl.style.strokeDasharray = f.toFixed(4) + ' 1';
            st.traceEl.style.visibility = f > 0.005 ? '' : 'hidden';
            skFillColour(st, f);
            st.drawnTrace = f;
        }
        const heat = st.heat < 0.3 ? 0 : st.heat < 0.65 ? 1 : 2;
        if (heat !== st.drawnHeat) {
            st.box.classList.toggle('sk-heat', heat === 1);
            st.box.classList.toggle('sk-heat-hard', heat === 2);
            st.drawnHeat = heat;
        }
        // A hot wire shakes the dot, harder the nearer it is to shorting.
        const j = st.phase === 'play' && heat === 2 ? (Math.random() - 0.5) * 2 * st.heat : 0;
        const dot = (st.x + j).toFixed(2) + ' ' + (st.y + j).toFixed(2);
        if (dot !== st.drawnDot) {
            st.dotEl.setAttribute('cx', (st.x + j).toFixed(2));
            st.dotEl.setAttribute('cy', (st.y + j).toFixed(2));
            st.drawnDot = dot;
        }
        st.sparkEl.style.display = st.spark && st.phase === 'play' ? 'inline' : '';
        if (st.spark) {
            st.sparkEl.setAttribute('transform', 'translate(' + st.spark.x.toFixed(1) + ' ' + st.spark.y.toFixed(1) +
                ') rotate(' + Math.floor(Math.random() * 90) + ')');
        }
    },
};

/** The dot to the start of this round's wire. */
function wrRound(st) {
    const c = st.wires[st.round];
    st.x = c.start.x;
    st.y = c.start.y;
    st.prog = 0;            // how far along the wire the dot has got
    st.touching = false;
    st.spark = null;
}

/** Move the dot by (dx, dy), a unit at a time: against an edge it stops there; at the end of the wire, the
 *  round is done (and the next wire starts, the dot on its start). */
function wrMove(st, dx, dy) {
    const steps = Math.max(1, Math.ceil(Math.hypot(dx, dy)));
    for (let k = 0; k < steps; k++) {
        const c = st.wires[st.round], room = c.w / 2 - WR_DOT;
        let x = st.x + dx / steps, y = st.y + dy / steps;
        const n = wrNearest(c, x, y);
        if (n.d > room) {
            const f = room / n.d;
            x = n.cx + (x - n.cx) * f;
            y = n.cy + (y - n.cy) * f;
        }
        st.x = x;
        st.y = y;
        if (n.s > st.prog) st.prog = n.s;
        if (st.prog >= c.total - WR_DOT) {
            st.prog = c.total;
            if (!skScored(st)) wrRound(st);
            return;
        }
    }
}

const SK_GAMES = { sweetspot: SWEET_SPOT, pins: PINS, wire: WIRE };

// ========================================
// THE SHELL
// ========================================

export function uiSkillCheck(data) {
    // Lua holds one blocking slot, so a check never arrives over a running one; a loop left over
    // from a page that missed its cancel is stopped rather than left running beside this one.
    if (_skill) { cancelAnimationFrame(_skill.raf); clearTimeout(_skill.timer); skHush(_skill); _skill = null; }

    const lv = (data && data.level) || {};
    const gameId = SK_GAMES[lv.game] ? lv.game : 'sweetspot';
    const game = SK_GAMES[gameId];
    const plan = game.plan(lv);
    const holdMs = skNum(lv.holdMs, 300, 50, 5000);
    const limitMs = skNum(lv.timeLimitMs, 5800, 500, 120000);
    const mouseSpeed = skNum(lv.mouseSpeed, 1, 0.05, 20);

    const v = plan.view, c = plan.clock;
    _skillId = data.id;
    skillEl.innerHTML =
        '<div class="ui-skill-box sk-game-' + gameId + '">' +
            '<div class="ui-skill-in">' +
                // Drawn at its own size in units, one a pixel, so the box's scale is the page's.
                '<svg class="ui-skill-svg" viewBox="' + v.join(' ') + '" style="width:' + v[2] + 'px;height:' + v[3] + 'px">' +
                    '<defs>' +
                        // In the drawing's own units, as big as the drawing: a flat shape (a line, the
                        // blue) has no height for a box measured off itself, and would lose its glow.
                        '<filter id="ui-skill-glow" filterUnits="userSpaceOnUse" x="' + (v[0] - 60) + '" y="' + (v[1] - 60) +
                            '" width="' + (v[2] + 120) + '" height="' + (v[3] + 120) + '">' +
                            '<feGaussianBlur stdDeviation="3.5" result="blur"/>' +
                            '<feMerge><feMergeNode in="blur"/><feMergeNode in="SourceGraphic"/></feMerge>' +
                        '</filter>' +
                    '</defs>' +
                    // A dot for each round: done, the one now, the ones to come (skDrawPips).
                    '<g class="sk-pips"></g>' +
                    plan.markup +
                    // THE CLOCK (the level's timeLimitMs): it shrinks to its middle as time goes, over a dark
                    // rim that stays whole.
                    '<line class="sk-clock-rim" x1="' + c.x0 + '" y1="' + c.y + '" x2="' + c.x1 + '" y2="' + c.y + '"/>' +
                    '<line class="sk-timer" x1="' + c.x0 + '" y1="' + c.y + '" x2="' + c.x1 + '" y2="' + c.y + '"/>' +
                '</svg>' +
                '<div class="ui-skill-hint">' +
                    '<span class="sk-hint-mouse">' + game.hint.mouse + '</span>' +
                    '<span class="sk-hint-pad"><span class="sk-hint-key">R</span>' + game.hint.pad + '</span>' +
                '</div>' +
            '</div>' +
        '</div>';

    const box = skillEl.firstElementChild;
    const now = performance.now();
    const st = {
        game: game, box: box,
        clockEl: box.querySelector('.sk-timer'),
        clock: c,
        pipEls: [],
        round: 0, rounds: plan.rounds,
        holdMs: holdMs,
        phase: 'play', timer: null, raf: 0, last: now,
        limitMs: limitMs, deadline: now + limitMs,
        left: 1,                                       // how much of the clock is left, 0-1
        device: '',
        stickX: 0, stickY: 0,                          // pad
        mouseGain: SK_MOUSE_UNITS * mouseSpeed,        // mouse
        swoosh: null,                                  // the sound of a fill, while it fills
        // The fill's colour as it starts and as it completes (base.css tokens, so a theme's own):
        // skFillColour blends between them. null when a token is not a colour this can read — the
        // stylesheet's plain fill colour then stands.
        fromRGB: skRGB(getComputedStyle(document.documentElement).getPropertyValue('--ui-skill-fill')),
        toRGB: skRGB(getComputedStyle(document.documentElement).getPropertyValue('--ui-skill-full')),
        drawnClock: '', drawnLate: null,
    };
    st.frame = function (t) { skFrame(st, t); };
    _skill = st;

    if (plan.pips) skPips(st, plan.pips);
    skUse(st, document.documentElement.dataset.input === 'pad' ? 'pad' : 'mouse');
    game.start(st, plan);
    skDrawPips(st);
    game.draw(st);
    skillEl.style.display = 'flex';
    st.raf = requestAnimationFrame(st.frame);
}

/** A dot over the drawing for each round, made once; skDrawPips lights them as rounds are done. */
function skPips(st, at) {
    const g = st.box.querySelector('.sk-pips');
    const n = st.rounds, gap = 12, x0 = at.cx - (n - 1) * gap / 2;
    for (let i = 0; i < n; i++) {
        const c = document.createElementNS(SVG_NS, 'circle');
        c.setAttribute('cx', (x0 + i * gap).toFixed(1));
        c.setAttribute('cy', String(at.y));
        c.setAttribute('r', '3.4');
        g.appendChild(c);
        st.pipEls.push(c);
    }
}

function skDrawPips(st) {
    for (let i = 0; i < st.pipEls.length; i++) {
        st.pipEls[i].setAttribute('class', 'sk-pip' + (i < st.round ? ' sk-pip-got' : i === st.round ? ' sk-pip-now' : ''));
    }
}

/** Which hand drives the piece now. The piece stays where it is; the new hand takes it from there. */
function skUse(st, device) {
    if (st.device === device) return;
    if (st.device) st.box.classList.remove('sk-dev-' + st.device);
    st.box.classList.add('sk-dev-' + device);
    st.device = device;
}

/** A fill stopped (or never will now): its sound stops with it. */
function skHush(st) {
    if (st.swoosh) { st.swoosh.stop(); st.swoosh = null; }
}

function skFrame(st, now) {
    if (st !== _skill) return;
    const dt = Math.min(50, Math.max(0, now - st.last));   // a stalled frame is not a leap
    st.last = now;

    if (st.phase === 'play') {
        // THE CLOCK runs while the check is played, and stops when the last round is done.
        st.left = Math.max(0, (st.deadline - now) / st.limitMs);
        if (st.left <= 0) skMiss(st, null, skSound.fail);
        else st.game.frame(st, dt, now);
    }
    if (st.phase !== 'play') skHush(st);

    st.game.draw(st);
    skDrawClock(st);
    st.raf = requestAnimationFrame(st.frame);
}

function skDrawClock(st) {
    const c = st.clock, mid = (c.x0 + c.x1) / 2, half = (c.x1 - c.x0) * st.left / 2;
    const clock = half.toFixed(2);
    if (clock !== st.drawnClock) {
        st.clockEl.setAttribute('x1', (mid - half).toFixed(2));
        st.clockEl.setAttribute('x2', (mid + half).toFixed(2));
        st.clockEl.style.visibility = st.left > 0.003 ? '' : 'hidden';
        st.drawnClock = clock;
    }
    const late = st.left < SK_LATE;
    if (late !== st.drawnLate) { st.box.classList.toggle('sk-late', late); st.drawnLate = late; }
}

// The timers act only on THEIR check: a cancel and a new check inside the window
// must not let the old timer pass or fail the new one.

/** A round done: its click, and on to the next. Answers true when it was the last, and the check has passed. */
function skScored(st) {
    skSound.click(st.round, st.rounds);
    st.round++;
    skDrawPips(st);
    if (st.round < st.rounds) return false;
    // The last: the drawing flashes, the "you did it" plays, and then it answers.
    st.phase = 'flash';
    st.box.classList.add('sk-done');
    skSound.success(SK_SUCCESS_AFTER_MS);
    st.timer = setTimeout(function () {
        if (st !== _skill) return;
        finishSkillCheck(true);
    }, SK_FLASH_MS);
    return true;
}

/** A miss: the game's own (`cls` marks what broke, `sound` says it), or the clock running out. It shakes,
 *  and then it answers. */
function skMiss(st, cls, sound) {
    st.phase = 'miss';
    if (cls === null) st.left = 0;
    skHush(st);
    sound();
    st.box.classList.add('sk-miss');
    if (cls) st.box.classList.add(cls);
    st.timer = setTimeout(function () {
        if (st !== _skill) return;
        finishSkillCheck(false);
    }, SK_MISS_MS);
}

/** true = passed, false = missed, null = cancelled (Lua reads the last as 'cancelled'). */
function finishSkillCheck(passed) {
    const st = _skill;
    if (st) { cancelAnimationFrame(st.raf); clearTimeout(st.timer); skHush(st); }
    _skill = null;
    skillEl.style.display = 'none';
    skillEl.innerHTML = '';
    if (_skillId != null) {
        const id = _skillId;
        _skillId = null;
        // As ui.js's sendResult: the answer, and the pad scope told at once.
        nuiCallback('uiResult', { id: id, result: passed });
        NuiRouter.syncNavScope(true);
    }
}

/** The pad's right stick, from client/ui.lua: read each frame by the game. A push past the stick's
 *  resting wobble hands the piece to the pad. */
export function uiSkillStick(d) {
    const st = _skill;
    if (!st || !d || d.id !== _skillId) return;
    st.stickX = Number(d.x) || 0;
    st.stickY = Number(d.y) || 0;
    if (st.device !== 'pad' && Math.hypot(st.stickX, st.stickY) > 0.25) skUse(st, 'pad');
}

/** How far the mouse moved this frame, from client/ui.lua (the game's mouse look, 1/2). THE MOUSE
 *  NEEDS NO BUTTON: every move moves the piece by how far it went, and it stays where it is left. */
export function uiSkillMouse(d) {
    const st = _skill;
    if (!st || !d || d.id !== _skillId) return;
    const dx = Number(d.x) || 0;
    const dy = Number(d.y) || 0;
    if (st.device !== 'mouse') {
        if (Math.abs(dx) + Math.abs(dy) < SK_MOUSE_WAKE) return;
        skUse(st, 'mouse');
    }
    if (st.phase !== 'play') return;
    st.game.mouse(st, dx * st.mouseGain, dy * st.mouseGain);
}

/** Is a skill check up? (ui.js's dialog key scope.) */
export function skillCheckOpen() {
    return _skillId != null;
}

/** Take check `id` down, cancelled (UI.Cancel; B on a pad, with no id). Nothing when it is not the one up. */
export function cancelSkillCheck(id) {
    if (_skillId != null && (id === undefined || _skillId === id)) finishSkillCheck(null);
}

NuiRouter.register('uiSkillCheck', (d) => uiSkillCheck(d));
NuiRouter.register('uiSkillStick', (d) => uiSkillStick(d));
NuiRouter.register('uiSkillMouse', (d) => uiSkillMouse(d));
