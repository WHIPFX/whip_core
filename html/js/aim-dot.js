import { NuiRouter } from './router.js';

// ========================================
// THE AIM DOT: whip's crosshair (client/aim_dot.lua)
// ========================================
//
// One dot, made on first use. Lua sends where it goes (x, y: fractions of the screen) and `blocked` (the
// muzzle is against something: red), and only when one of them changes.
//
// A resource's own crosshair (RegisterCrosshair) comes as `cross`, its name, with `r`: how far its parts stand out
// from the aim point, as a share of the screen's height. Its parts come once, as `def`, and are kept by name. They are
// drawn in one SVG round the point, the lines in one path and the dots in another: angles from straight up, clockwise;
// sizes in px at 1440p, scaled with the screen as the rest of whip is. A new spread is eased to, never jumped to.

const SVG = 'http://www.w3.org/2000/svg';

let dot = null;
let cross = null;              // { svg, lines, dots }: the crosshair's drawing, made on first use
const defs = {};               // [name] = { parts, min, width }

function make() {
    dot = document.createElement('div');
    dot.id = 'aim-dot';
    document.body.appendChild(dot);
    const svg = document.createElementNS(SVG, 'svg');
    svg.id = 'aim-cross';
    svg.setAttribute('width', '1');
    svg.setAttribute('height', '1');
    const lines = document.createElementNS(SVG, 'path');
    lines.setAttribute('class', 'aim-cross-lines');
    const dots = document.createElementNS(SVG, 'path');
    dots.setAttribute('class', 'aim-cross-dots');
    svg.append(lines, dots);
    document.body.appendChild(svg);
    cross = { svg, lines, dots };
}

/** The point `r` px out from the middle, at `deg` from straight up, clockwise. */
function at(r, deg) {
    const a = deg * Math.PI / 180;
    return [r * Math.sin(a), -r * Math.cos(a)];
}

const f = (n) => Math.round(n * 100) / 100;

// The page's own scale (utils.js sets --ui-scale), read again when the window changes size.
let scale = null;
function uiScale() {
    if (scale === null) scale = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--ui-scale')) || 1;
    return scale;
}
window.addEventListener('resize', () => { scale = null; });

/** A whole circle of radius s round 0,0, as two half arcs. */
function circle(s) {
    return `M${f(s)} 0A${f(s)} ${f(s)} 0 1 1 ${f(-s)} 0A${f(s)} ${f(s)} 0 1 1 ${f(s)} 0`;
}

/** One crosshair opened to r px, k the screen's scale: { lines, dots } as SVG path data round 0,0. */
function pathsOf(def, r, k) {
    const R = Math.max(r, def.min * k);
    let lines = '', dots = '';
    for (const p of def.parts) {
        if (p.kind === 'ring') {
            lines += circle(R);
        } else if (p.kind === 'arc') {
            const [x0, y0] = at(R, p.from), [x1, y1] = at(R, p.to);
            const big = p.to - p.from > 180 ? 1 : 0;
            lines += `M${f(x0)} ${f(y0)}A${f(R)} ${f(R)} 0 ${big} 1 ${f(x1)} ${f(y1)}`;
        } else if (p.kind === 'tick') {
            const [x0, y0] = at(R, p.at), [x1, y1] = at(R + p.length * k, p.at);
            lines += `M${f(x0)} ${f(y0)}L${f(x1)} ${f(y1)}`;
        } else if (p.kind === 'dot') {
            dots += circle(Math.max(0.5, p.size * k / 2));
        }
    }
    return { lines, dots };
}

// The crosshair never jumps to a new spread: it eases there, so the player watches it open and close. Each frame
// takes the same share of the way left (EASE_MS to go most of it), until it is within a fraction of a pixel.
const EASE_MS = 90;
const ease = { name: null, def: null, r: 0, to: 0, frame: 0, at: 0 };

function drawCross() {
    const k = uiScale();
    const paths = pathsOf(ease.def, ease.r, k);
    cross.lines.setAttribute('d', paths.lines);
    cross.dots.setAttribute('d', paths.dots);
    cross.lines.style.strokeWidth = Math.max(1, ease.def.width * k) + 'px';
}

function easeFrame(now) {
    const dt = Math.min(100, now - ease.at);
    ease.at = now;
    ease.r += (ease.to - ease.r) * (1 - Math.exp(-dt / EASE_MS));
    if (Math.abs(ease.to - ease.r) < 0.2) ease.r = ease.to;
    drawCross();
    ease.frame = ease.r === ease.to ? 0 : requestAnimationFrame(easeFrame);
}

function stopEase() {
    if (ease.frame) cancelAnimationFrame(ease.frame);
    ease.frame = 0;
    ease.name = null;
}

function aimDot(d) {
    if (!dot) make();
    if (d.def && d.cross) defs[d.cross] = d.def;
    if (!d.on) {
        dot.classList.remove('on', 'blocked');
        cross.svg.classList.remove('on', 'blocked');
        dot.style.left = '50%';
        dot.style.top = '50%';
        stopEase();
        return;
    }
    const def = d.cross ? defs[d.cross] : null;
    const el = def ? cross.svg : dot;
    (def ? dot : cross.svg).classList.remove('on', 'blocked');
    el.style.left = (d.x * 100) + '%';
    el.style.top = (d.y * 100) + '%';
    if (!def) {
        stopEase();
    } else {
        const to = (d.r || 0) * window.innerHeight;
        if (ease.name !== d.cross || ease.def !== def) {
            // Newly up, or another crosshair: drawn where it is at once; only what follows eases.
            stopEase();
            Object.assign(ease, { name: d.cross, def, r: to, to });
            drawCross();
        } else if (to !== ease.to) {
            ease.to = to;
            if (!ease.frame) {
                ease.at = performance.now();
                ease.frame = requestAnimationFrame(easeFrame);
            }
        }
    }
    el.classList.add('on');
    el.classList.toggle('blocked', d.blocked === true);
}

NuiRouter.register('aimDot', aimDot);
