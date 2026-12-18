// ========================================
// /whip SECTION — Items
//
// Every item the server knows on the left, each with its picture. On the right, with nothing picked, the items at a
// glance: what an admin has changed, and each resource's items as pictures (a click narrows the list to them). With
// one picked, its page, in the Vehicles page's order:
//
//   Info       its name, key and resource, then the item as players meet it: its slot in the pockets and the card
//              over it, beside what only an admin needs (used, cooldown, kind, how many to a slot, weight)
//   Hand out   Give to me, Give to a player, Put in a vehicle, Drop on the ground: cards with their amounts on them
//              (1, 10, a full stack) and … for another number. Give to me and Drop hand that many out at once.
//              Give to a player and Put in a vehicle open their list under the cards (who is in the game; every
//              vehicle, nearest first) with How many over it, their card the chosen one, until Escape or the same
//              amount again. Each pick in a list hands that many out, so several can be given some. … opens How many
//              (with Give to me's or Drop's button). Every item starts at one: an amount never carries to the next.
//   More       Edit hand position, Open in Item Log, as verb cards (WP.verb)
//   Settings   its name, description and weight, and the rest of config.lua's for it; then any of its own
//   Pictures   what players see
//
// HANDING IT OUT goes to the server's DevTools.giveItem / putItemIn / dropItem (server/devtools.lua): made from
// nothing, logged as gained with who did it, and said in the panel's result strip.
//
// ITS SETTINGS are server/item_settings.lua's: every item's name, description and weight (config.lua's items keep
// theirs as Config's own rows, with stacking, how many to a slot, the cooldown and its kind), then any its resource
// declared for it (`settings` in its definition: a magazine's capacity, a gun's reload time). Laid out in lines (ROWS),
// drawn, worded and checked the way the Config page does it (wp/config.js), held here until Apply, and sent through
// the same cfgApply. Reset puts the item's own value back. How it is picked up and the player's walk are the hand
// position editor's (tools/hand_edit.lua); whether it is used and its prop are config.lua's. Only a permanent admin
// may change them: the server says so (mayEdit) and refuses anyone else regardless.
//
// ITS PICTURES are its `pictures` setting, a row each ({ image, field, op, value }): Default (its own picture) first,
// then each row, the first that fits drawn. An admin changes a row's test, moves it, removes it, or adds one with a
// pasted link (Config.LorePictureLinks' sites); the server checks it all again.
//
// The Lua half is tools/panel_sections/items.lua.
// ========================================

import { WhipPanel, WP } from '../whip-panel.js';
import { ICON_PATH, uiIcon } from '../ui-icons.js';
import { nuiCallback, itemImageUrl, vehicleImageUrl, decodeTextEntities } from '../utils.js';
import { weightText } from '../weight.js';
import { settingValue, describeSetting, checkSetting, sameSetting, unitParts } from './config.js';
import { plural } from './format.js';
import { avatar } from './pickers.js';

let items = {};             // { key: { name, desc, weight, type, stack, maxStack, ..., images, imgRoot, changed, ownSettings } }
let selectedKey = null;
let search = '';
let resFilter = '';
let els = {};
let detail = null;          // the picked item's settings: { key, mayEdit, groups }, or { key, why }, or { key, loading }
let asked = 0;              // the latest ask for them: an older answer is dropped
const pending = new Map();  // 'owner|path' -> { item, value } | { item, reset: true }: edits waiting for Apply
let sending = null;         // what the Apply on its way sent (same keys), or null
let makers = null;          // the game's car makers, asked for once (ibVehicleMakes)
const probed = new Map();   // picture url -> Promise<boolean>: whether it exists

// Handing it out.
const MAX_AMOUNT = 999999;  // the server's cap (IB_MAX_AMOUNT in server/devtools.lua)
let amount = 1;             // How many the open form hands out; each item starts at 1
let form = null;            // the Hand out card whose form is open under the cards ('me' | 'player' | 'vehicle' | 'ground'), or null
let pick = null;            // the amount lit on that card: the one pressed, 'more' (…, or another number typed), or null
let people = null;          // who is in the game (ibPlayers), read each time Give to a player opens
let cars = null;            // every vehicle, nearest first (ibVehicles), read each time Put in a vehicle opens
let carSearch = '';
let formAsk = 0;            // the latest read for a form: an older answer is dropped
const CARS_SHOWN = 30;      // vehicle rows drawn at most: a search finds the rest

// A picture that is not there (not made yet): a frame with a mountain, in place of a broken image.
const NO_PICTURE = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="4" width="18" height="16" rx="2"/><circle cx="9" cy="10" r="2"/><path d="M21 17l-5-5-9 8"/></svg>';

// ---- small helpers ----

/** A weight as people write it: to four places at most ("0.2 kg", "0.0001 kg"). */
const kg = (n) => (typeof n === 'number' ? String(Math.round(n * 10000) / 10000) : '0') + ' kg';

/** How many, as a card's line starts: "One", "1,000". */
const howMany = (n) => (n === 1 ? 'One' : n.toLocaleString('en-US'));

const keyOf = (s) => s.owner + '|' + s.path;
const savedOf = (s) => settingValue(s, s.saved);
const defaultOf = (s) => settingValue(s, s.default);

function current(s) {
    const p = pending.get(keyOf(s));
    if (p && p.reset) return defaultOf(s);
    if (p) return p.value;
    return savedOf(s);
}

/** Every setting of the picked item. */
function allSettings() {
    const out = [];
    for (const g of (detail && detail.groups) || []) for (const s of g.settings || []) out.push(s);
    return out;
}

const settingAt = (k) => allSettings().find((s) => keyOf(s) === k) || null;

/** Edits waiting for one item (the list says so). */
const pendingFor = (key) => [...pending.values()].filter((p) => p.item === key).length;

/** The item's icon, with utils.js's missing-image fallback (data-item-img). No size: its box sizes it. */
function itemImg(key, size) {
    const img = document.createElement('img');
    if (size) {
        img.width = size;
        img.height = size;
    }
    img.alt = '';
    img.dataset.itemImg = '';
    img.dataset.itemKey = key;
    img.src = itemImageUrl(key, items[key] && items[key].img);
    return img;
}

/** A Lua list from the bridge: an empty one can arrive as {} rather than []. */
const listOf = (v) => (Array.isArray(v) ? v : (v && typeof v === 'object' ? Object.values(v) : []));

const nameOf = (key) => (items[key] && items[key].name) || key;

/** One of the 3D prompts' glyphs (js/glyphs.js), fixed markup. */
const atlas = (name) => ((window.WhipGlyphs && window.WhipGlyphs.glyphs) || {})[name] || '';

// ---- pictures (server/item_settings.lua: the `pictures` setting, a row per picture) ----

/** A picture row as the page edits it: every field a string. */
const picRow = (r) => ({
    image: String((r && r.image) || ''),
    field: String((r && r.field) || ''),
    op: String((r && r.op) || 'is'),
    value: r && r.value !== undefined && r.value !== null ? String(r.value) : '',
});

// The tests each kind of field takes, as the menu words them.
const PIC_OPS = {
    number: [['atLeast', 'at least'], ['atMost', 'at most'], ['above', 'over'], ['below', 'under'], ['is', 'exactly']],
    text: [['is', 'is'], ['has', 'is set'], ['empty', 'is not set']],
};
const PIC_NUMBER_OPS = new Set(['above', 'below', 'atLeast', 'atMost']);

/** What a picture can be shown by, for the item picked: { key, label, type }, or a stand-in for one not offered. */
function picField(key) {
    if (!key) return null;
    return listOf(detail && detail.pictureFields).find((f) => f.key === key) || { key, label: key, type: 'text' };
}

/** A number as people read it: 1,000. */
const picNum = (v) => (v !== '' && Number.isFinite(Number(v)) ? Number(v).toLocaleString('en-US') : v);

/** Under a picture: when it shows ("Quantity under 100", "Mustard"). */
function picCaption(row) {
    if (!row.field) {
        const parts = [...row.image.matchAll(/\{(\w+)\}/g)].map((m) => m[1]);
        return parts.length ? 'One for each ' + parts.join(' and ') : 'Always';
    }
    const f = picField(row.field);
    const label = f.label;
    switch (row.op) {
        case 'above': return label + ' over ' + picNum(row.value);
        case 'below': return label + ' under ' + picNum(row.value);
        case 'atLeast': return label + ' ' + picNum(row.value) + ' or more';
        case 'atMost': return label + ' ' + picNum(row.value) + ' or less';
        case 'has': return label + ' set';
        case 'empty': return label + ' not set';
        default:
            if (f.type === 'bool') return row.value === 'false' ? label + ': no' : label;
            return label + ' ' + picNum(row.value);
    }
}

/** Where a row's picture is: a pasted link as it is, one of the item's own in its resource; null for one made per
 *  field ({make}), or none yet. */
function picUrl(it, row) {
    if (/^https:\/\//.test(row.image)) return row.image;
    if (!row.image || /\{\w+\}/.test(row.image)) return null;
    return (it.imgRoot || '') + row.image;
}

/** What is wrong with these rows (the server's checkPictures, said first here), or null. */
function picProblem(rows, own) {
    const links = listOf(detail && detail.pictureLinks);
    for (let i = 0; i < rows.length; i++) {
        const r = rows[i];
        const at = 'Picture ' + (i + 1) + ': ';
        if (!own.has(r.image)) {
            if (!r.image) return at + 'paste a picture link';
            if (!links.length) return at + 'pictures are switched off (Config: Picture links accepted)';
            const start = links.find((s) => r.image.startsWith(s));
            if (!start) return at + 'a link starting with ' + links.join(' or ');
            const rest = r.image.slice(start.length);
            if (!rest || !/^[\w\-./]+$/.test(rest) || rest.includes('..')) return at + 'that link is not a picture\'s address';
        }
        if (!r.field) continue;
        const needsNumber = PIC_NUMBER_OPS.has(r.op) || (r.field === 'amount' && r.op === 'is');
        if (needsNumber && (r.value.trim() === '' || !Number.isFinite(Number(r.value)))) return at + 'needs a number';
    }
    return null;
}

/** Does a picture exist? Asked once per url. */
function probe(url) {
    if (!probed.has(url)) {
        probed.set(url, new Promise((resolve) => {
            const img = new Image();
            img.onload = () => resolve(true);
            img.onerror = () => resolve(false);
            img.src = url;
        }));
    }
    return probed.get(url);
}

// ---- the list ----

function filteredKeys() {
    const q = search;
    const out = Object.keys(items).filter((key) => {
        const it = items[key];
        if (resFilter && (it.resource || 'unknown') !== resFilter) return false;
        if (!q) return true;
        return (it.name || '').toLowerCase().includes(q) || key.toLowerCase().includes(q)
            || (it.resource || '').toLowerCase().includes(q);
    });
    out.sort((a, b) => nameOf(a).toLowerCase().localeCompare(nameOf(b).toLowerCase()));
    return out;
}

function renderList() {
    if (!els.list) return;
    els.list.innerHTML = '';
    const keys = filteredKeys();
    for (const key of keys) {
        const it = items[key];
        const unsaved = pendingFor(key);
        const row = WP.listItem({
            title: it.name || key,
            sub: key + ' · ' + (it.resource || 'whip_core'),
            // Amber, waiting to be sent, before blue, changed and saved.
            pill: unsaved ? unsaved + ' unsaved' : (it.changed ? it.changed + ' changed' : null),
            pillClass: unsaved ? 'wp-pill-warn' : 'wp-pill-accent',
            id: key,
            action: 'ibSelect',
        });
        row.classList.add('wp-has-icon');
        row.insertBefore(itemImg(key, 32), row.firstChild);
        if (key === selectedKey) row.classList.add('active');
        els.list.appendChild(row);
    }
    if (keys.length === 0) els.list.appendChild(WP.empty(search || resFilter ? 'No item matches' : 'No items'));
    els.count.textContent = keys.length + ' of ' + Object.keys(items).length;
}

/** The resource filter, from the catalogue; the choice is kept while its resource still has items. */
function renderResourceOptions() {
    if (!els.resFilter) return;
    const resources = [...new Set(Object.values(items).map((it) => it.resource || 'unknown'))].sort();
    els.resFilter.innerHTML = '';
    const all = WP.el('option', null, 'Every resource');
    all.value = '';
    els.resFilter.appendChild(all);
    for (const res of resources) {
        const opt = WP.el('option', null, res);
        opt.value = res;
        els.resFilter.appendChild(opt);
    }
    if (resFilter && !resources.includes(resFilter)) resFilter = '';
    els.resFilter.value = resFilter;
}

// ---- nothing picked: the items at a glance ----

const RES_PICTURES = 16;    // a resource's line shows this many of its items' pictures

function renderOverview() {
    const body = els.body;
    body.innerHTML = '';
    els.back.style.display = 'none';
    const keys = Object.keys(items);
    const byRes = {};
    for (const key of keys) {
        const r = items[key].resource || 'unknown';
        (byRes[r] = byRes[r] || []).push(key);
    }
    const resources = Object.keys(byRes).sort((a, b) => byRes[b].length - byRes[a].length || a.localeCompare(b));
    const changed = keys.filter((k) => items[k].changed > 0).sort((a, b) => nameOf(a).localeCompare(nameOf(b)));
    const own = keys.filter((k) => items[k].ownSettings > 0);

    body.appendChild(WP.el('div', 'wp-pane-title', 'Items'));
    body.appendChild(WP.el('div', 'wp-item-sub ib-facts-line', plural(keys.length, 'item') + ' from '
        + plural(resources.length, 'resource') + '  ·  ' + changed.length + ' changed here  ·  '
        + own.length + ' with settings of their own'));
    body.appendChild(WP.el('div', 'wp-hint', 'Pick one to hand some out (to you, a player, a vehicle or the ground), '
        + 'or to change its name, description, weight and pictures.'));

    body.appendChild(WP.el('div', 'wp-section-title ib-part', 'Changed here'));
    if (!changed.length) {
        body.appendChild(WP.el('div', 'wp-hint', 'Nothing yet: every item is as its resource made it.'));
    } else {
        const grid = WP.el('div', 'ib-changed');
        for (const key of changed) {
            const b = WP.el('button', 'ib-chip');
            b.type = 'button';
            b.dataset.action = 'ibSelect';
            b.dataset.arg = key;
            const pic = WP.el('span', 'ib-chip-pic');
            pic.appendChild(itemImg(key));
            b.appendChild(pic);
            const text = WP.el('span', 'ib-chip-text');
            text.appendChild(WP.el('span', 'ib-chip-name', nameOf(key)));
            text.appendChild(WP.el('span', 'ib-chip-sub', plural(items[key].changed, 'setting') + ' changed'));
            b.appendChild(text);
            grid.appendChild(b);
        }
        body.appendChild(grid);
    }

    body.appendChild(WP.el('div', 'wp-section-title ib-part', 'From each resource'));
    const list = WP.el('div', 'ib-res');
    for (const r of resources) {
        const b = WP.el('button', 'ib-res-row' + (r === resFilter ? ' active' : ''));
        b.type = 'button';
        b.dataset.action = 'ibShowResource';
        b.dataset.arg = r;
        b.title = r === resFilter ? 'Show every resource\'s items' : 'Show only ' + r + '\'s items';
        const head = WP.el('span', 'ib-res-head');
        head.appendChild(WP.el('span', 'ib-res-name', r));
        head.appendChild(WP.el('span', 'ib-res-count', plural(byRes[r].length, 'item')));
        b.appendChild(head);
        const strip = WP.el('span', 'ib-res-pics');
        const shown = byRes[r].slice().sort((x, y) => nameOf(x).localeCompare(nameOf(y)));
        for (const key of shown.slice(0, RES_PICTURES)) {
            const img = itemImg(key);
            img.title = nameOf(key);
            strip.appendChild(img);
        }
        if (shown.length > RES_PICTURES) strip.appendChild(WP.el('span', 'ib-res-more', '+' + (shown.length - RES_PICTURES)));
        b.appendChild(strip);
        list.appendChild(b);
    }
    if (!resources.length) list.appendChild(WP.empty('No items'));
    body.appendChild(list);
}

// ---- one item: what it is ----

function infoRow(grid, label, value, mono) {
    grid.appendChild(WP.el('span', 'wp-info-label', label));
    grid.appendChild(WP.el('span', 'wp-info-value' + (mono ? ' wp-info-value-mono' : ''), value));
}

/** How many fit in one slot: 1 for an item that does not stack. */
const stackOf = (it) => (it.stack ? Math.max(1, Math.min(MAX_AMOUNT, Number(it.maxStack) || 1)) : 1);

/** Money, which a slot shows as dollars and with no stack row (inventory.js slotAmountEl, showTooltipForItem). */
const isMoney = (it) => it.type === 'currency';

/** A column of the Info row: its caption over what it shows. */
function infoCol(caption, cls) {
    const col = WP.el('div', 'ib-info-col' + (cls ? ' ' + cls : ''));
    col.appendChild(WP.el('div', 'ib-cap', caption));
    return col;
}

/** Its name and where it is from, then the item as players meet it: its slot in the pockets (a full stack, for one that
 *  stacks) and the card that opens over it (inventory.js showTooltipForItem, with no copy's metadata), beside what only
 *  an admin needs to know. */
function renderInfo(body, key, it) {
    body.appendChild(WP.el('div', 'wp-pane-title ib-title', it.name || key));
    body.appendChild(WP.el('div', 'wp-item-sub ib-title-sub', key + '  ·  from ' + (it.resource || 'whip_core')));
    const row = WP.el('div', 'ib-info');
    const n = isMoney(it) ? 1 : stackOf(it);

    const pockets = infoCol('In the pockets');
    const slot = WP.el('div', 'ib-slot');
    slot.appendChild(itemImg(key));
    slot.appendChild(WP.el('span', 'ib-slot-name', it.name || key));
    if (n > 1) {
        const count = WP.el('span', 'ib-slot-amount');
        count.appendChild(WP.el('span', 'ib-slot-x', '×'));
        count.appendChild(document.createTextNode(n.toLocaleString('en-US')));
        slot.appendChild(count);
    }
    pockets.appendChild(slot);
    row.appendChild(pockets);

    const hover = infoCol('On hover');
    const tip = WP.el('div', 'ib-tip');
    tip.appendChild(WP.el('div', 'ib-tip-name', it.name || key));
    if (it.desc) tip.appendChild(WP.el('div', 'ib-tip-desc', it.desc));
    const rows = WP.el('div', 'ib-tip-rows');
    const tipRow = (label, value) => {
        const r = WP.el('div', 'ib-tip-row');
        r.appendChild(WP.el('span', '', label));
        r.appendChild(WP.el('span', '', value));
        rows.appendChild(r);
    };
    // Its own rows: only those with a fixed value show with no copy's metadata (a gun's ammo type).
    for (const f of listOf(it.metaFields)) {
        if (f && f.value !== undefined && f.value !== null && f.value !== '') tipRow(decodeTextEntities(String(f.label || f.key)), String(f.value));
    }
    const w = Number(it.weight) || 0;
    tipRow('Weight', n > 1 ? weightText(w) + ' each · ' + weightText(w * n) : weightText(w));
    if (n > 1) tipRow('Stack', n.toLocaleString('en-US') + ' of ' + n.toLocaleString('en-US'));
    tip.appendChild(rows);
    hover.appendChild(tip);
    row.appendChild(hover);

    const admin = infoCol('For admins', 'ib-info-admin');
    const grid = WP.el('div', 'wp-info-grid');
    infoRow(grid, 'Used', it.usable ? 'Yes, from the inventory' : 'No');
    const cd = Number(it.cooldown);
    infoRow(grid, 'Cooldown', cd > 0 ? cd.toLocaleString('en-US') + ' s between uses' : 'None');
    if (it.type) infoRow(grid, 'Kind', it.type.charAt(0).toUpperCase() + it.type.slice(1));
    infoRow(grid, 'In a slot', it.stack ? 'Up to ' + stackOf(it).toLocaleString('en-US') : 'One');
    infoRow(grid, 'Weight', kg(it.weight), true);
    const own = Number(it.ownSettings) || 0;
    if (own > 0) infoRow(grid, 'Own settings', own + ', under Settings');
    admin.appendChild(grid);
    row.appendChild(admin);
    body.appendChild(row);
}

// ---- one item: handing it out, and the rest ----

/* The four that hand it out, each a card with its amounts on it (amountsFor) and … for another number. `run` hands
   out that many at once, `go` and `to` its Give button's words after …; `form` opens a list under the cards to pick
   from first (who is in the game; every vehicle), each pick that many. */
const HAND = [
    { key: 'me', glyph: 'bag', name: 'Give to me', sub: 'Into your pockets', run: 'ibGiveItem', go: 'Give', to: ' to me' },
    { key: 'player', glyph: 'give', name: 'Give to a player', sub: 'To anyone in the game', form: true },
    { key: 'vehicle', glyph: 'trunk_open', name: 'Put in a vehicle', sub: 'Into a trunk or glovebox', form: true },
    { key: 'ground', glyph: 'place', name: 'Drop on the ground', sub: 'At your feet', run: 'ibDrop', go: 'Drop', to: ' at your feet' },
];
const HAND_BY_KEY = {};
for (const d of HAND) HAND_BY_KEY[d.key] = d;

/* The rest, as verb cards (WP.verb). `off()` a reason one cannot be used now: its card dimmed, the reason its line. */
const MORE = [
    { key: 'hand', glyph: 'pickup', name: 'Edit hand position', sub: 'How it is held and picked up' },
    { key: 'log', glyph: 'timer', name: 'Open in Item Log', sub: 'Every time one was made, moved or used',
      off: () => (WhipPanel.canOpen('itemlog') ? null : 'The Item Log is not open to you') },
];

/** The amounts on each card: one, ten and a full stack for an item that stacks (fewer when a stack is ten or less),
 *  one, two and five for one that does not, and money in hundreds. */
function amountsFor(it) {
    if (isMoney(it)) return [100, 1000, 10000];
    const max = stackOf(it);
    if (max === 1) return [1, 2, 5];
    return max > 10 ? [1, 10, max] : [1, max];
}

/** An amount as a button says it: "10", "1,000", "$100" for money. */
const amountText = (n) => (items[selectedKey] && isMoney(items[selectedKey]) ? '$' : '') + n.toLocaleString('en-US');

/** One of a card's amounts, or its … (`n` 'more'). */
function amountBtn(d, n) {
    const more = n === 'more';
    const b = WP.el('button', 'ib-amt', more ? '…' : amountText(n));
    b.type = 'button';
    b.dataset.action = 'ibHand';
    b.dataset.arg = d.key + ':' + n;
    b.setAttribute('aria-label', d.name + ': ' + (more ? 'another number' : amountText(n)));
    if (more) b.title = 'Another number';
    return b;
}

/** A Hand out card: the verb card's look (.wp-verb), not a button itself, its amounts the buttons. */
function handCard(d, amounts) {
    const card = WP.el('div', 'wp-verb ib-hand' + (form === d.key ? ' active' : ''));
    const disc = WP.el('span', 'wp-verb-disc');
    disc.innerHTML = atlas(d.glyph);   // fixed markup, no data
    card.appendChild(disc);
    const text = WP.el('span', 'wp-verb-text');
    text.appendChild(WP.el('span', 'wp-verb-name', d.name));
    text.appendChild(WP.el('span', 'wp-verb-sub', d.sub));
    card.appendChild(text);
    const row = WP.el('span', 'ib-amts');
    for (const n of amounts) row.appendChild(amountBtn(d, n));
    row.appendChild(amountBtn(d, 'more'));
    card.appendChild(row);
    return card;
}

/** The open form's amount lit on its card: the one pressed, or … once another number is typed. */
function litAmounts() {
    if (!els.body) return;
    for (const b of els.body.querySelectorAll('.ib-amt')) {
        const [k, n] = String(b.dataset.arg).split(':');
        b.classList.toggle('on', form === k && String(pick) === n);
    }
}

/** What a Give to me or Drop form's button does: "Give 7 to me". */
const goText = (d) => d.go + ' ' + amountText(amount) + d.to;

function renderActions(body) {
    const head = WP.el('div', 'ib-head ib-part');
    head.appendChild(WP.el('div', 'wp-section-title', 'Hand out'));
    body.appendChild(head);
    const grid = WP.el('div', 'wp-verb-grid ib-hand-grid');
    const amounts = amountsFor(items[selectedKey]);
    for (const d of HAND) grid.appendChild(handCard(d, amounts));
    body.appendChild(grid);
    if (form && HAND_BY_KEY[form]) body.appendChild(handForm(HAND_BY_KEY[form]));
    litAmounts();

    const more = WP.el('div', 'ib-head ib-part');
    more.appendChild(WP.el('div', 'wp-section-title', 'More'));
    body.appendChild(more);
    const rest = WP.el('div', 'wp-verb-grid');
    for (const d of MORE) {
        const card = WP.verb(atlas(d.glyph), d.name, 'ibVerb', false, d.key);
        const why = d.off ? d.off() : null;
        card.disabled = !!why;
        card._sub.textContent = why || d.sub;
        rest.appendChild(card);
    }
    body.appendChild(rest);
}

/** The open card's form under the cards: How many (the amount pressed, or 1 after …), then Give to me's and Drop's
 *  button, or the list to pick from. */
function handForm(d) {
    const box = WP.el('div', 'ib-form');
    const top = WP.el('div', 'ib-form-top');
    const input = WP.input({ type: 'number', value: amount, inputAction: 'ibAmount', enterAction: 'ibAmountDone' });
    input.min = 1;
    input.max = MAX_AMOUNT;
    input.step = 1;
    input.dataset.k = 'ib-amount';
    input.dataset.change = 'ibAmountDone';
    input.classList.add('wp-input-digits');
    const field = WP.field('How many', input);
    field.classList.add('wp-field-fit', 'ib-amount');
    top.appendChild(field);
    els.go = null;
    if (d.run) {
        els.go = WP.btn(goText(d), 'ibHandGo', 'primary');
        top.appendChild(els.go);
    }
    els.amountWhy = WP.el('span', 'ib-amount-why', 'A whole number, 1 to ' + MAX_AMOUNT.toLocaleString('en-US'));
    els.amountWhy.hidden = true;
    top.appendChild(els.amountWhy);
    box.appendChild(top);
    if (d.key === 'player') playerForm(box);
    else if (d.key === 'vehicle') vehicleForm(box);
    return box;
}

/** Open a card's form, `p` the amount pressed or 'more': a list is read again only when its form was not open. */
function openForm(key, p) {
    const was = form;
    form = key;
    pick = p;
    if (was !== key && HAND_BY_KEY[key].form) loadForm(key);
    renderDetailKeepingFocus();
}

function closeForm() {
    form = null;
    pick = null;
    renderDetailKeepingFocus();
}

/** Read a form's list each time its card opens it: someone who joined, a car brought out, is there. */
function loadForm(which) {
    const n = ++formAsk;
    if (which === 'player') {
        people = null;
        nuiCallback('ibPlayers', {}).then((res) => {
            if (n !== formAsk) return;
            people = listOf(res && res.players);
            if (form === 'player') renderDetailKeepingFocus();
        });
    } else {
        cars = null;
        nuiCallback('ibVehicles', {}).then((res) => {
            if (n !== formAsk) return;
            cars = listOf(res && res.vehicles);
            if (form === 'vehicle') renderDetailKeepingFocus();
        });
    }
}

/** A list form's first line, which says How many: typing in the box redraws only this. */
function formHint(which) {
    const money = isMoney(items[selectedKey] || {});
    const n = money ? amountText(amount) : howMany(amount);
    return WP.el('div', 'wp-hint ib-form-hint', which === 'player'
        ? 'In the game now. Each one you pick gets ' + (money ? n : n.toLowerCase())
            + '; what does not fit in their pockets lands at their feet.'
        : 'Nearest first. ' + n + ' go' + (amount === 1 || money ? 'es' : '')
            + ' into the one you pick, all of it or none, wherever the vehicle is.');
}

/** Give to a player, into its form: everyone in the game, you first, as the Player Manager lists them. */
function playerForm(box) {
    box.appendChild(formHint('player'));
    const list = WP.el('div', 'wp-list wp-flush ib-form-list');
    if (!people) {
        list.appendChild(WP.empty('Reading who is in the game…'));
    } else if (!people.length) {
        list.appendChild(WP.empty('Nobody is in the game'));
    } else {
        for (const p of people) {
            const row = WP.el('button', 'wp-list-item wp-has-icon ib-person');
            row.type = 'button';
            row.dataset.action = 'ibGiveTo';
            row.dataset.arg = p.charId;
            const face = avatar(p.name, true, p.charId);
            const dot = face.querySelector('.wp-dot');
            if (dot) dot.title = 'Online';
            row.appendChild(face);
            const top = WP.el('div', 'wp-item-top');
            top.appendChild(WP.el('span', 'wp-item-title', p.name || 'Character #' + p.charId));
            if (p.me) top.appendChild(WP.el('span', 'wp-pill wp-pill-accent', 'YOU'));
            row.appendChild(top);
            row.appendChild(WP.el('div', 'wp-item-sub', '#' + p.source + '  ·  character #' + p.charId));
            row.appendChild(WP.el('span', 'ib-row-go', 'Give'));
            list.appendChild(row);
        }
    }
    box.appendChild(list);
}

/** Where a vehicle is, in a few words. */
function carWhere(v) {
    if (v.distance !== undefined && v.distance !== null) return v.distance.toLocaleString('en-US') + ' m from you';
    if (v.state === 'impounded') return 'impounded';
    if (v.state === 'garaged') return v.garage ? 'in ' + v.garage : 'in a garage';
    return 'not in the world';
}

function carMatches(v, q) {
    if (!q) return true;
    return [v.plate, v.model, v.display, v.owner && v.owner.name, v.owner && String(v.owner.charId), String(v.vehicleId)]
        .some((x) => x && String(x).toLowerCase().includes(q));
}

/** Put in a vehicle, into its form: every vehicle, the ones near you first, each with its trunk and glovebox. */
function vehicleForm(box) {
    box.appendChild(formHint('vehicle'));
    const find = WP.input({ placeholder: 'Find a plate, model or owner…', value: carSearch, inputAction: 'ibCarSearch' });
    find.dataset.k = 'ib-car-search';
    find.setAttribute('aria-label', find.placeholder);
    find.classList.add('ib-form-find');
    box.appendChild(find);

    const list = WP.el('div', 'ib-cars');
    if (!cars) {
        list.appendChild(WP.empty('Reading the vehicles…'));
    } else {
        const q = carSearch.trim().toLowerCase();
        const shown = cars.filter((v) => carMatches(v, q));
        for (const v of shown.slice(0, CARS_SHOWN)) list.appendChild(carRow(v));
        if (!shown.length) list.appendChild(WP.empty(q ? 'No vehicle matches' : 'No vehicles yet'));
        else if (shown.length > CARS_SHOWN) {
            list.appendChild(WP.el('div', 'wp-hint ib-cars-more', (shown.length - CARS_SHOWN) + ' more: find one by its plate'));
        }
    }
    box.appendChild(list);
}

function carRow(v) {
    const row = WP.el('div', 'ib-car');
    const img = WP.el('img', 'ib-car-pic');
    img.alt = '';
    img.loading = 'lazy';
    img.dataset.vehImg = '';   // utils.js's stand-in for a model with no picture
    img.src = vehicleImageUrl(v.model);
    row.appendChild(img);
    const text = WP.el('div', 'ib-car-text');
    const top = WP.el('div', 'wp-item-top');
    top.appendChild(WP.el('span', 'wp-item-title', v.display || v.model || '?'));
    top.appendChild(WP.el('span', 'ib-plate', v.plate || '—'));
    text.appendChild(top);
    const owner = v.session ? 'a street car'
        : (v.owner && (v.owner.name || 'Character #' + v.owner.charId)) || 'nobody\'s';
    text.appendChild(WP.el('div', 'wp-item-sub', owner + '  ·  ' + carWhere(v)));
    row.appendChild(text);
    for (const [label, storage] of [['Trunk', 'trunk'], ['Glovebox', 'glovebox']]) {
        const b = WP.btn(label, 'ibPutIn', null, v.vehicleId + ':' + storage);
        b.classList.add('wp-btn-sm');
        row.appendChild(b);
    }
    return row;
}

// ---- one item: its settings ----

/** One setting's editor, as the Config page's (wp/config.js): a switch, a list, a box. */
function editor(s) {
    const v = current(s);
    const k = keyOf(s);
    if (s.type === 'bool') {
        const b = WP.btn(v ? 'On' : 'Off', 'ibToggle', v ? 'primary' : null, k);
        b.classList.add('cfg-toggle');
        return b;
    }
    if (s.type === 'enum') {
        const sel = WP.select(listOf(s.options).map((o) => ({ value: o.value, label: o.label || String(o.value) })), { changeAction: 'ibEdit' });
        sel.value = String(v);
        sel.dataset.k = k;
        return sel;
    }
    const num = s.type === 'int' || s.type === 'number';
    let box;
    // A long text (a description) gets a short paragraph's box; longer text scrolls inside it.
    if (s.type === 'string' && (s.maxLen || 0) > 80) {
        box = WP.el('textarea', 'wp-input cfg-input-long');
        box.rows = 2;
        box.dataset.input = 'ibEdit';
        box.value = v === null || v === undefined ? '' : String(v);
    } else {
        box = WP.input({ type: num ? 'number' : 'text', value: v === null || v === undefined || v === false ? '' : v, inputAction: 'ibEdit' });
        if (num) {
            if (s.min !== undefined && s.min !== null) box.min = s.min;
            if (s.max !== undefined && s.max !== null) box.max = s.max;
            box.step = s.step || (s.type === 'int' ? 1 : 'any');
            box.classList.add('cfg-input-num');
        } else {
            box.classList.add('cfg-input-name');
        }
    }
    if (s.nullable) box.placeholder = 'none';
    box.dataset.k = k;
    return box;
}

// The item's own fields, a line each, sharing it by weight: its name, weight and stacking; its description across the
// whole line; then (config.lua's items) how many to a slot, the cooldown and its kind. A field in none of these goes
// on a last line.
const ROWS = [
    { name: 3, weight: 2, stack: 1 },
    { desc: 1 },
    { maxStack: 1, cooldown: 1, type: 1 },
];
// Set elsewhere: how it is picked up and the player's walk (Edit hand position), whether it is used and its prop
// (config.lua).
const ELSEWHERE = new Set(['grab', 'playerWalk', 'usable', 'prop']);
const fieldOf = (s) => String(s.path).split('.').pop();

/** One setting's cell: its name, the editor, and when it is not its own value, its own with Reset; who changed it
 *  last. Its help only for a resource's own settings (`withHelp`). Read only when this admin may not change it. */
function settingCell(s, mayEdit, span, withHelp) {
    const k = keyOf(s);
    const r = WP.el('div', 'cfg-row cfg-row-compact ib-cell');
    r.style.gridColumn = 'span ' + span;
    r.dataset.k = k;
    const edited = pending.has(k);
    if (edited) r.classList.add('cfg-row-edited');
    const head = WP.el('div', 'cfg-row-head');
    head.appendChild(WP.el('span', 'cfg-row-label', s.label || s.path));
    r.appendChild(head);
    if (withHelp && s.help) r.appendChild(WP.el('div', 'wp-hint cfg-help', s.help));
    const isChanged = !sameSetting(current(s), defaultOf(s));

    if (!mayEdit) {
        r.appendChild(WP.el('div', 'cfg-fixed', describeSetting(s, savedOf(s))));
        if (isChanged) r.appendChild(WP.el('div', 'cfg-default', 'Its own: ' + describeSetting(s, defaultOf(s))));
    } else {
        const line = WP.el('div', 'cfg-row-edit');
        const num = s.type === 'int' || s.type === 'number';
        const u = unitParts(s);
        if (num && u.before) line.appendChild(WP.el('span', 'cfg-unit', u.before));
        line.appendChild(editor(s));
        if (num && u.after) line.appendChild(WP.el('span', 'cfg-unit', u.after));
        r.appendChild(line);
        if (isChanged) {
            const foot = WP.el('div', 'ib-cell-foot');
            foot.appendChild(WP.el('span', 'cfg-default', 'Its own: ' + describeSetting(s, defaultOf(s))));
            const reset = WP.btn('Reset', 'ibReset', 'ghost', k);
            reset.classList.add('wp-btn-sm');
            foot.appendChild(reset);
            r.appendChild(foot);
        }
        const err = WP.el('div', 'wp-field-msg cfg-error');
        err.style.display = 'none';
        r.appendChild(err);
    }
    if (s.changedBy && !edited) {
        r.appendChild(WP.el('div', 'cfg-meta', 'Changed by ' + s.changedBy + (s.changedAt ? ', ' + s.changedAt : '')));
    }
    return r;
}

/** The item's own fields in ROWS, each line's fields sharing its 12 columns by their weight. */
function itemCells(list, mayEdit) {
    const by = new Map(list.map((s) => [fieldOf(s), s]));
    const lines = ROWS.map((row) => Object.keys(row).filter((f) => by.has(f)).map((f) => ({ s: by.get(f), w: row[f] })));
    const rest = list.filter((s) => !ROWS.some((row) => row[fieldOf(s)] !== undefined));
    for (let i = 0; i < rest.length; i += 4) lines.push(rest.slice(i, i + 4).map((s) => ({ s, w: 1 })));
    const cells = [];
    for (const line of lines) {
        const total = line.reduce((n, x) => n + x.w, 0);
        let left = 12;
        line.forEach((x, i) => {
            const span = i === line.length - 1 ? left : Math.max(2, Math.round((12 * x.w) / total));
            left -= span;
            cells.push(settingCell(x.s, mayEdit, span, false));
        });
    }
    return cells;
}

/** A resource's own setting: a long text across the whole line, the rest half of it. */
const ownSpan = (s) => (s.type === 'string' && (s.maxLen || 0) > 80 ? 12 : 6);

function renderSettings(body, key) {
    const head = WP.el('div', 'ib-head ib-part');
    head.appendChild(WP.el('div', 'wp-section-title', 'Settings'));
    if (detail && detail.key === key && detail.groups && !detail.mayEdit) {
        head.appendChild(WP.el('span', 'ib-head-note', 'Only an admin from server.cfg can change these'));
    }
    body.appendChild(head);
    if (!detail || detail.key !== key || detail.loading) {
        body.appendChild(WP.el('div', 'wp-hint', 'Reading its settings…'));
        return;
    }
    if (detail.why) {
        body.appendChild(WP.el('div', 'wp-hint', detail.why));
        return;
    }
    for (const g of listOf(detail.groups)) {
        if (g.id === 'pictures') continue;   // under Pictures
        const own = g.id === 'own';
        const list = listOf(g.settings).filter((s) => own || !ELSEWHERE.has(fieldOf(s)));
        if (!list.length) continue;
        const grid = WP.el('div', 'ib-fields');
        if (own) {
            body.appendChild(WP.el('div', 'ib-sub-title', 'Its own, from ' + ((items[key] && items[key].resource) || 'its resource')));
            for (const s of list) grid.appendChild(settingCell(s, detail.mayEdit, ownSpan(s), true));
        } else {
            for (const cell of itemCells(list, detail.mayEdit)) grid.appendChild(cell);
        }
        body.appendChild(grid);
    }
}

// ---- one item: what players see, its pictures ----

let picSel = -1;      // the picture picked to edit (its row's index), -1 for none
let picDraft = null;  // { key, rows }: the pictures as being edited, a wrong one too (the pending edit only ever holds a right one)
let picWhy = null;    // what is wrong with the draft, or null

const PLUS = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true">' + ICON_PATH.plus + '</svg>';

/** The picked item's pictures setting (every item has one), or null before its settings are read. */
function picSetting() {
    const g = listOf(detail && detail.groups).find((x) => x.id === 'pictures');
    return g ? listOf(g.settings)[0] || null : null;
}

/** Its pictures as the page shows them: the draft, else the pending edit or what is saved. */
function picRows(s) {
    if (picDraft && picDraft.key === selectedKey) return picDraft.rows;
    return listOf(current(s)).map(picRow);
}

/** The item's own pictures (its resource's), which a row may keep without a link. */
const picOwn = (s) => new Set(listOf(defaultOf(s)).map((r) => picRow(r).image).filter(Boolean));

/** A test's starting words for a field just picked. */
function picDefaults(f) {
    if (!f) return { op: 'is', value: '' };
    if (f.type === 'bool') return { op: 'is', value: 'true' };
    if (f.type === 'number') return { op: 'atLeast', value: '' };
    return { op: 'has', value: '' };
}

/** Pictures edited: kept as the draft, and pending when they are right. `redraw` false while typing (the box keeps
 *  its caret): only the message, the list and the bar change. */
function commitPictures(rows, redraw) {
    const s = picSetting();
    if (!s || !detail.mayEdit) return;
    picDraft = { key: selectedKey, rows };
    picWhy = picProblem(rows, picOwn(s));
    if (picWhy) pending.delete(keyOf(s));
    else setPending(s, rows.map((r) => ({ ...r })));
    if (redraw) {
        renderDetailKeepingFocus();
    } else if (els.body) {
        const msg = els.body.querySelector('.ib-pic-why');
        if (msg) { msg.textContent = picWhy || ''; msg.hidden = !picWhy; }
    }
    renderList();
    renderBar();
}

/** The picked picture changed by `fn`. */
function editPic(fn, redraw) {
    const s = picSetting();
    if (!s || picSel < 0) return;
    const rows = picRows(s).map((r) => ({ ...r }));
    if (!rows[picSel]) return;
    fn(rows[picSel]);
    commitPictures(rows, redraw);
}

/** A picture: the picture filling its square, and under it, outside, its name. A button when it does something. */
function picTile(o) {
    const fig = WP.el('div', 'ib-pic' + (o.cls ? ' ' + o.cls : ''));
    const frame = WP.el(o.action ? 'button' : 'div', 'ib-pic-frame');
    if (o.action) {
        frame.type = 'button';
        frame.dataset.action = o.action;
        if (o.arg !== undefined) frame.dataset.arg = String(o.arg);
    }
    if (o.img) {
        frame.appendChild(o.img);
    } else if (o.url) {
        const img = WP.el('img');
        img.alt = '';
        img.onerror = () => { img.remove(); frame.insertAdjacentHTML('beforeend', NO_PICTURE); };
        img.src = o.url;
        frame.appendChild(img);
    } else {
        frame.innerHTML = o.icon || NO_PICTURE;   // fixed icons, no data
    }
    fig.appendChild(frame);
    fig.appendChild(WP.el('div', 'ib-pic-cap', o.caption));
    return fig;
}

/** One labelled box of the picture editor. */
function picPart(label, input, cls) {
    const f = WP.field(label, input);
    f.classList.add('ib-pic-edit-part');
    if (cls) f.classList.add(cls);
    return f;
}

/** The picked picture's editor: its link, what shows it, the test and value, and its place among the others. */
function picEditor(rows, i) {
    const row = rows[i];
    const box = WP.el('div', 'ib-pic-edit');
    const link = WP.input({ value: row.image, inputAction: 'ibPicImage',
        placeholder: (listOf(detail.pictureLinks)[0] || 'https://') + '…' });
    link.dataset.change = 'ibPicCommit';
    link.dataset.k = 'pic-image';
    box.appendChild(picPart('Picture', link, 'ib-pic-edit-link'));

    const fields = listOf(detail.pictureFields);
    const opts = [{ value: '', label: 'Always' }].concat(fields.map((f) => ({ value: f.key, label: f.label })));
    if (row.field && !fields.some((f) => f.key === row.field)) opts.push({ value: row.field, label: row.field });
    const by = WP.select(opts, { changeAction: 'ibPicField' });
    by.value = row.field;
    box.appendChild(picPart('Shown by', by));

    const f = picField(row.field);
    if (f && f.type === 'bool') {
        const yes = WP.select([{ value: 'true', label: 'Yes' }, { value: 'false', label: 'No' }], { changeAction: 'ibPicValue' });
        yes.value = row.value === 'false' ? 'false' : 'true';
        box.appendChild(picPart('Is', yes));
    } else if (f) {
        const ops = PIC_OPS[f.type === 'number' ? 'number' : 'text'];
        const op = WP.select(ops.map(([value, label]) => ({ value, label })), { changeAction: 'ibPicOp' });
        op.value = row.op;
        box.appendChild(picPart('Test', op));
        if (row.op !== 'has' && row.op !== 'empty') {
            const val = WP.input({ type: f.type === 'number' ? 'number' : 'text', value: row.value, inputAction: 'ibPicValueTyped' });
            val.dataset.change = 'ibPicCommit';
            val.dataset.k = 'pic-value';
            box.appendChild(picPart('Value', val, 'ib-pic-edit-value'));
        }
    }

    const btns = WP.el('div', 'ib-pic-edit-btns');
    const earlier = WP.backBtn('Earlier', 'ibPicMove', '-1');
    earlier.disabled = i === 0;
    const later = WP.btn('Later', 'ibPicMove', 'ghost', '1');
    later.classList.add('wp-btn-ic');
    later.insertAdjacentHTML('beforeend', uiIcon('forward'));   // a fixed icon, no data
    later.disabled = i === rows.length - 1;
    btns.appendChild(earlier);
    btns.appendChild(later);
    btns.appendChild(WP.btn('Remove', 'ibPicRemove', 'ghost'));
    box.appendChild(btns);
    return box;
}

/** Which of the game's car makers have a picture at `path` ({make} in it): shown under the pictures. */
function renderMakers(into, root, path) {
    const note = WP.el('div', 'wp-hint wp-after', 'Looking for each maker\'s picture…');
    into.appendChild(note);
    const strip = WP.el('div', 'ib-pics ib-pics-small wp-after');
    into.appendChild(strip);
    const rest = WP.el('div', 'wp-hint wp-after');
    rest.hidden = true;
    into.appendChild(rest);
    const go = (list) => {
        if (!note.isConnected) return;
        if (!list.length) { note.textContent = 'This game has no cars to name makers from.'; return; }
        Promise.all(list.map((m) => probe(root + path.replace(/\{make\}/g, m)).then((ok) => ({ m, ok })))).then((found) => {
            if (!note.isConnected) return;
            const have = found.filter((f) => f.ok).map((f) => f.m);
            const missing = found.filter((f) => !f.ok).map((f) => f.m);
            note.textContent = have.length
                ? 'Pictures for ' + have.length + ' of the ' + list.length + ' makers this game has cars from. The rest show Default.'
                : 'No maker has a picture yet, so every one shows Default. Name a picture after the maker, in small letters: '
                    + path.split('/').pop().replace('{make}', list[0]) + '.';
            for (const m of have) strip.appendChild(picTile({ url: root + path.replace(/\{make\}/g, m), caption: m }));
            if (missing.length) {
                rest.textContent = 'Not made yet: ' + missing.join(', ');
                rest.hidden = false;
            }
        });
    };
    if (makers) go(makers);
    else nuiCallback('ibVehicleMakes', {}).then((res) => { makers = listOf(res && res.makes); go(makers); });
}

/** Its pictures: Default (its own) and each of its rows, the first from the left that fits drawn, Default when none
 *  does; the picked one's editor under them; Add picture; Reset when they are not its resource's. */
function renderPictures(body, key, it) {
    const s = picSetting();
    const part = WP.el('div', 'ib-pics-part');
    body.appendChild(part);
    const head = WP.el('div', 'ib-head ib-part');
    head.appendChild(WP.el('div', 'wp-section-title', 'Pictures'));
    part.appendChild(head);

    const mayEdit = !!(s && detail.mayEdit);
    const rows = s ? picRows(s) : [];
    if (s && pending.has(keyOf(s))) part.classList.add('ib-pics-edited');
    if (mayEdit && !sameSetting(current(s), defaultOf(s))) {
        const reset = WP.btn('Reset pictures', 'ibPicReset', 'ghost');
        reset.classList.add('wp-btn-sm');
        head.appendChild(reset);
    }
    part.appendChild(WP.el('div', 'wp-hint', rows.length
        ? 'What players see: the first from the left that fits, Default when none does.'
        : 'What players see. Add a picture to show another one by what the item holds: how many, a flavour.'));

    const strip = WP.el('div', 'ib-pics');
    // Default goes through the inventory's path and fallback, as everywhere else.
    strip.appendChild(picTile({ img: itemImg(key), caption: 'Default' }));
    rows.forEach((row, i) => {
        strip.appendChild(picTile({ url: picUrl(it, row), caption: picCaption(row),
            action: mayEdit ? 'ibPicSelect' : null, arg: i, cls: i === picSel ? 'ib-pic-sel' : '' }));
    });
    if (mayEdit && rows.length < 24) {
        strip.appendChild(picTile({ icon: PLUS, caption: 'Add picture', action: 'ibPicAdd', cls: 'ib-pic-add' }));
    }
    part.appendChild(strip);
    if (mayEdit && picSel >= 0 && picSel < rows.length) part.appendChild(picEditor(rows, picSel));
    const why = WP.el('div', 'wp-field-msg cfg-error ib-pic-why', picWhy || '');
    why.hidden = !(picDraft && picDraft.key === key && picWhy);
    part.appendChild(why);
    const made = new Set();
    for (const row of rows) {
        if (!row.field && /\{make\}/.test(row.image) && !made.has(row.image)) {
            made.add(row.image);
            renderMakers(part, it.imgRoot || '', row.image);
        }
    }
}

function renderItem() {
    const key = selectedKey;
    const it = items[key];
    if (!it) { selectedKey = null; renderOverview(); return; }
    const body = els.body;
    body.innerHTML = '';
    els.back.style.display = '';
    renderInfo(body, key, it);
    renderActions(body);
    renderSettings(body, key);
    renderPictures(body, key, it);
}

function renderDetail() {
    if (!els.body) return;
    if (selectedKey && items[selectedKey]) renderItem();
    else { selectedKey = null; renderOverview(); }
}

/** Redraw the item, keeping the box being typed in: another admin's save redraws it, and must not take
 *  the caret (or a half-typed value) away. */
function renderDetailKeepingFocus() {
    const a = document.activeElement;
    const keep = a && els.body && els.body.contains(a) && a.dataset && a.dataset.k
        ? { k: a.dataset.k, value: a.value, start: a.selectionStart, end: a.selectionEnd } : null;
    const scroll = els.detail ? els.detail.scrollTop : 0;
    renderDetail();
    if (els.detail) els.detail.scrollTop = scroll;
    if (!keep) return;
    const box = els.body.querySelector('[data-k="' + CSS.escape(keep.k) + '"]:is(input, textarea, select)');
    if (!box) return;
    box.value = keep.value;
    box.focus();
    try { if (keep.start !== null) box.setSelectionRange(keep.start, keep.end); } catch (e) { /* not a text box */ }
}

function renderBar(msg, isErr) {
    if (!els.bar) return;
    const n = pending.size;
    els.barText.textContent = msg || (sending ? 'Saving…'
        : n === 0 ? 'No unsaved changes · Saved over each item\'s defaults'
        : n + ' unsaved change' + (n === 1 ? '' : 's'));
    els.barText.classList.toggle('cfg-bar-err', !!isErr);
    els.apply.disabled = n === 0 || !!sending;
    els.discard.disabled = n === 0 || !!sending;
    els.bar.classList.toggle('cfg-bar-live', n > 0);
}

function renderAll() {
    renderList();
    renderDetailKeepingFocus();
    renderBar();
}

/** Ask the server for the picked item's settings. */
function fetchDetail(key) {
    const n = ++asked;
    if (!detail || detail.key !== key) detail = { key, loading: true };
    nuiCallback('ibSettings', { key }).then((res) => {
        if (n !== asked || key !== selectedKey) return;
        if (!res || typeof res !== 'object' || res.why || !res.groups) {
            detail = { key, why: (res && res.why) || 'Its settings could not be read' };
        } else {
            detail = { key, mayEdit: res.mayEdit === true, groups: listOf(res.groups).map((g) => ({ ...g, settings: listOf(g.settings) })),
                       pictureFields: listOf(res.pictureFields), pictureLinks: listOf(res.pictureLinks) };
            // An edit that now matches what is saved (another admin made the same change, or a reset
            // whose default is saved) goes.
            for (const [k, p] of [...pending]) {
                if (p.item !== key) continue;
                const s = settingAt(k);
                if (!s) { pending.delete(k); continue; }
                if (p.reset ? sameSetting(savedOf(s), defaultOf(s)) : sameSetting(p.value, savedOf(s))) pending.delete(k);
            }
        }
        renderList();
        renderDetailKeepingFocus();
        renderBar();
    });
}

function select(key) {
    selectedKey = key && items[key] ? key : null;
    picSel = -1;
    picDraft = null;
    picWhy = null;
    // Another item starts with its cards closed, at one.
    form = null;
    pick = null;
    amount = 1;
    carSearch = '';
    if (selectedKey) fetchDetail(selectedKey);
    renderList();
    renderDetail();
    if (els.detail) els.detail.scrollTop = 0;
}

// ---- edits ----

function showRowError(k, why) {
    const r = els.body && els.body.querySelector('.cfg-row[data-k="' + CSS.escape(k) + '"]');
    const e = r && r.querySelector('.cfg-error');
    if (!e) return;
    e.textContent = why || '';
    e.style.display = why ? '' : 'none';
}

/** Record an edit, or drop it when it puts the value back to what is saved. */
function setPending(s, value) {
    if (sameSetting(value, savedOf(s))) pending.delete(keyOf(s));
    else pending.set(keyOf(s), { item: selectedKey, value });
}

/** An edit typed in a box: checked as it is typed, recorded only when it is allowed. */
function typed(el) {
    const s = settingAt(el.dataset.k);
    if (!s) return;
    const c = checkSetting(s, el.value);
    if (c.why) {
        showRowError(keyOf(s), s.label + ' ' + c.why);
        // Not recorded: Apply never sends a value the page already knows is wrong.
        pending.delete(keyOf(s));
    } else {
        showRowError(keyOf(s), null);
        setPending(s, c.value);
    }
    // Only the row's ring, the list and the bar redraw while typing: redrawing the row would take the
    // caret out of the box.
    const r = el.closest('.cfg-row');
    if (r) r.classList.toggle('cfg-row-edited', pending.has(keyOf(s)));
    renderList();
    renderBar();
}

/** How many as typed: a whole number from 1 to the server's cap, or null. */
function amountOf(el) {
    const n = Number(String(el.value).trim());
    return Number.isInteger(n) && n >= 1 && n <= MAX_AMOUNT ? n : null;
}

// ---- section ----

WhipPanel.registerSection({
    id: 'items',
    group: 'economy',
    label: 'Items',
    order: 10,   // the Economy tab's first page, then Shops

    render(root) {
        els = {};
        search = '';
        els.resFilter = WP.select([{ value: '', label: 'Every resource' }], { changeAction: 'ibFilterRes' });
        root.appendChild(WP.toolbar({
            left: [els.resFilter],
            search: { inputAction: 'ibSearch', placeholder: 'Name, key or resource…', id: 'wp-ib-search' },
        }));

        const split = WP.el('div', 'wp-split');
        const listCol = WP.el('div', 'wp-list-col');
        els.count = WP.el('div', 'wp-list-count', '');
        listCol.appendChild(els.count);
        els.list = WP.el('div', 'wp-list');
        listCol.appendChild(els.list);
        split.appendChild(listCol);

        els.detail = WP.el('div', 'wp-detail cfg-detail');
        // Back to the items at a glance, over an item's page (as the Item Log's "Back to everything").
        els.back = WP.backBtn('All items', 'ibBack');
        els.back.classList.add('wp-log-back');
        els.back.style.display = 'none';
        els.detail.appendChild(els.back);
        els.body = WP.el('div');
        els.detail.appendChild(els.body);
        split.appendChild(els.detail);
        root.appendChild(split);

        // The Apply bar, as the Config page's: quiet until an edit is waiting.
        els.bar = WP.el('div', 'cfg-bar');
        els.barText = WP.el('span', 'cfg-bar-text', '');
        els.bar.appendChild(els.barText);
        els.bar.appendChild(WP.el('span', 'cfg-spacer'));
        els.discard = WP.btn('Discard', 'ibDiscard', 'ghost');
        els.apply = WP.btn('Apply', 'ibApply', 'primary');
        els.bar.appendChild(els.discard);
        els.bar.appendChild(els.apply);
        root.appendChild(els.bar);

        renderResourceOptions();
        renderList();
        renderDetail();
        renderBar();
        if (selectedKey) fetchDetail(selectedKey);
        if (form && HAND_BY_KEY[form] && HAND_BY_KEY[form].form) loadForm(form);
    },

    onData(kind, payload) {
        if (kind === 'all') {
            // The server re-pushes the whole catalogue whenever an item is registered or one's settings
            // change: the search, the filter and the pick stay.
            items = payload && typeof payload === 'object' ? payload : {};
            renderResourceOptions();
            if (selectedKey && !items[selectedKey]) selectedKey = null;
            renderList();
            renderDetailKeepingFocus();
        } else if (kind === 'settingsSaved') {
            if (selectedKey) fetchDetail(selectedKey);
        } else if (kind === 'applied') {
            // Only what was sent is done: an edit made while the save was on its way stays.
            if (sending) {
                for (const [k, sent] of sending) if (sameSetting(pending.get(k), sent)) pending.delete(k);
            }
            sending = null;
            // Saved pictures are what is saved now: the draft goes unless an edit is still waiting.
            const ps = picSetting();
            if (picDraft && !(ps && pending.has(keyOf(ps)))) { picDraft = null; picWhy = null; }
            renderAll();
        } else if (kind === 'applyFailed') {
            sending = null;
            renderBar((payload && payload.why) || 'Not saved', true);
        }
    },

    onEscape() {
        // An open form closes first; then an open item backs out to the items at a glance.
        if (form !== null) {
            closeForm();
            return true;
        }
        if (selectedKey !== null) { select(null); return true; }
        return false;
    },

    actions: {
        ibSearch: (el) => { search = (el.value || '').trim().toLowerCase(); renderList(); },
        ibFilterRes: (el) => { resFilter = el.value; renderList(); if (!selectedKey) renderOverview(); },
        ibShowResource: (el) => {
            // The one already shown again: every resource.
            const r = el.dataset.arg || '';
            resFilter = resFilter === r ? '' : r;
            if (els.resFilter) els.resFilter.value = resFilter;
            renderList();
            renderOverview();
        },
        ibSelect: (el) => select(el.dataset.id || el.dataset.arg),
        ibBack: () => select(null),

        // ---- handing it out ----
        // An amount on a Hand out card: Give to me and Drop hand that many out at once; Give to a player and Put in a
        // vehicle open their list with it (the same amount again closes it). … opens How many, at 1 (or the list's).
        ibHand: (el) => {
            const [k, v] = String(el.dataset.arg || '').split(':');
            const d = HAND_BY_KEY[k];
            if (!d || !selectedKey) return;
            if (v === 'more') {
                if (form === k && pick === 'more') { closeForm(); return; }
                if (form !== k) amount = 1;
                openForm(k, 'more');
                const box = els.body && els.body.querySelector('[data-k="ib-amount"]');
                if (box) { box.focus(); box.select(); }
                return;
            }
            const n = Number(v);
            if (!Number.isInteger(n) || n < 1 || n > MAX_AMOUNT) return;
            if (d.run) {
                nuiCallback(d.run, { itemKey: selectedKey, amount: n });
                return;
            }
            if (form === k && pick === n) { closeForm(); return; }
            amount = n;
            openForm(k, n);
        },
        // The open form's How many as it is typed: its sentence, its button and the lit amount follow; a list stays.
        ibAmount: (el) => {
            const n = amountOf(el);
            if (els.amountWhy) els.amountWhy.hidden = n !== null || el.value === '';
            if (n === null || n === amount) return;
            amount = n;
            if (pick !== 'more') { pick = 'more'; litAmounts(); }
            const hint = form && els.body && els.body.querySelector('.ib-form-hint');
            if (hint) hint.replaceWith(formHint(form));
            const d = HAND_BY_KEY[form];
            if (els.go && d && d.run) els.go.textContent = goText(d);
        },
        // Let go of or Enter: the box says the number that is used.
        ibAmountDone: (el) => {
            el.value = String(amount);
            if (els.amountWhy) els.amountWhy.hidden = true;
        },
        ibHandGo: () => {
            const d = HAND_BY_KEY[form];
            if (!d || !d.run || !selectedKey) return;
            nuiCallback(d.run, { itemKey: selectedKey, amount });
        },
        ibVerb: (el) => {
            const d = MORE.find((m) => m.key === el.dataset.arg);
            if (!d || !selectedKey || (d.off && d.off())) return;
            if (d.key === 'hand') {
                // How it sits in the hand when held out to give or throw, how it is picked up, and the walk
                // (tools/hand_edit.lua: the panel steps aside).
                nuiCallback('ibHandEdit', { itemKey: selectedKey, label: nameOf(selectedKey) });
            } else if (d.key === 'log') {
                WhipPanel.switchTo('itemlog', { itemKey: selectedKey });
            }
        },
        ibGiveTo: (el) => {
            const charId = Number(el.dataset.arg);
            if (!selectedKey || !(charId > 0)) return;
            nuiCallback('ibGiveTo', { itemKey: selectedKey, amount, charId });
        },
        ibCarSearch: (el) => {
            carSearch = el.value || '';
            if (form === 'vehicle') renderDetailKeepingFocus();
        },
        ibPutIn: (el) => {
            const [id, storage] = String(el.dataset.arg || '').split(':');
            const vehicleId = Number(id);
            if (!selectedKey || !(vehicleId > 0) || (storage !== 'trunk' && storage !== 'glovebox')) return;
            nuiCallback('ibPutIn', { itemKey: selectedKey, amount, vehicleId, storage });
        },

        // ---- its settings ----
        ibEdit: (el) => typed(el),
        ibToggle: (el) => {
            const s = settingAt(el.dataset.arg);
            if (!s) return;
            setPending(s, !current(s));
            renderAll();
        },
        ibReset: (el) => {
            const s = settingAt(el.dataset.arg);
            if (!s) return;
            // What is saved is already its own (an unsent edit made it differ): dropping the edit is the
            // reset. Otherwise its own is saved on Apply.
            if (sameSetting(savedOf(s), defaultOf(s))) pending.delete(keyOf(s));
            else pending.set(keyOf(s), { item: selectedKey, reset: true });
            renderAll();
        },
        ibDiscard: () => {
            if (sending) return;
            pending.clear();
            picDraft = null;
            picWhy = null;
            picSel = -1;
            renderAll();
        },
        // ---- its pictures ----
        ibPicSelect: (el) => {
            const i = Number(el.dataset.arg);
            picSel = picSel === i ? -1 : i;
            renderDetailKeepingFocus();
        },
        ibPicAdd: () => {
            const s = picSetting();
            if (!s) return;
            const rows = picRows(s).map((r) => ({ ...r }));
            // Shown by the first thing it can be (the count, for an item that stacks), not Always: an Always picture
            // would stand in for Default whenever nothing before it fits.
            const first = listOf(detail.pictureFields)[0] || null;
            rows.push({ image: '', field: first ? first.key : '', ...picDefaults(first) });
            picSel = rows.length - 1;
            commitPictures(rows, true);
        },
        ibPicImage: (el) => editPic((r) => { r.image = el.value.trim(); }, false),
        ibPicValueTyped: (el) => editPic((r) => { r.value = el.value.trim(); }, false),
        // A box let go: only the picked picture's tile is drawn again (a full redraw would take away the control
        // being clicked next).
        ibPicCommit: () => {
            const s = picSetting();
            const it = items[selectedKey];
            const row = s && picSel >= 0 ? picRows(s)[picSel] : null;
            const tile = els.body && els.body.querySelector('.ib-pic-sel');
            if (!row || !it || !tile) return;
            tile.replaceWith(picTile({ url: picUrl(it, row), caption: picCaption(row), action: 'ibPicSelect', arg: picSel, cls: 'ib-pic-sel' }));
        },
        ibPicField: (el) => editPic((r) => { r.field = el.value; Object.assign(r, picDefaults(picField(r.field))); }, true),
        ibPicOp: (el) => editPic((r) => { r.op = el.value; if (r.op === 'has' || r.op === 'empty') r.value = ''; }, true),
        ibPicValue: (el) => editPic((r) => { r.value = el.value; }, true),
        ibPicMove: (el) => {
            const s = picSetting();
            if (!s || picSel < 0) return;
            const rows = picRows(s).map((r) => ({ ...r }));
            const to = picSel + Number(el.dataset.arg);
            if (to < 0 || to >= rows.length) return;
            [rows[picSel], rows[to]] = [rows[to], rows[picSel]];
            picSel = to;
            commitPictures(rows, true);
        },
        ibPicRemove: () => {
            const s = picSetting();
            if (!s || picSel < 0) return;
            const rows = picRows(s).map((r) => ({ ...r }));
            rows.splice(picSel, 1);
            picSel = -1;
            commitPictures(rows, true);
        },
        ibPicReset: () => {
            const s = picSetting();
            if (!s) return;
            picDraft = null;
            picWhy = null;
            picSel = -1;
            if (sameSetting(savedOf(s), defaultOf(s))) pending.delete(keyOf(s));
            else pending.set(keyOf(s), { item: selectedKey, reset: true });
            renderAll();
        },
        ibApply: () => {
            if (pending.size === 0 || sending) return;
            const changes = [];
            sending = new Map();
            for (const [k, p] of pending) {
                sending.set(k, p);
                const at = k.indexOf('|');
                const owner = k.slice(0, at), path = k.slice(at + 1);
                if (p.reset) changes.push({ owner, path, reset: true });
                else if (p.value === null) changes.push({ owner, path, isNil: true });
                else changes.push({ owner, path, value: p.value });
            }
            renderBar();
            // The Config page's own door (tools/panel_sections/config.lua): the answer comes back here.
            nuiCallback('cfgApply', { changes, section: 'items' });
        },
    },
});
