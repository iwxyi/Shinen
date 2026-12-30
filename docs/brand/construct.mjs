// Run with Node.js. This file only generates the static C studies beside it.
import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
let serial = 0;
const S = [116, 209],
  plus = (a, b) => a.map((x, i) => x + b[i]),
  mul = (a, t) => a.map((x) => t * x),
  sub = (a, b) => plus(a, mul(b, -1)),
  dot = (a, b) => a[0] * b[0] + a[1] * b[1],
  len = (a) => Math.hypot(...a),
  unit = (a) => mul(a, 1 / len(a)),
  perp = ([x, y]) => [-y, x],
  rot = ([x, y], t) => [
    x * Math.cos(t) - y * Math.sin(t),
    y * Math.cos(t) + x * Math.sin(t),
  ],
  ang = (a) => Math.atan2(a[1], a[0]),
  fmt = (p) => p.map((x) => +x.toFixed(2)).join(",");
const bez = (a, b, c, d) => (t) =>
  plus(
    plus(mul(a, (1 - t) ** 3), mul(b, 3 * t * (1 - t) ** 2)),
    plus(mul(c, 3 * t * t * (1 - t)), mul(d, t ** 3)),
  );
function geometry(k, i) {
  const span = [0.52, 0.79, 1][k - 2],
    v = 0.41 * (1 - span) + (span * i) / (k - 1);
  const E = [116 + 65 * v - 28 * v * v, 38 + 64 * v],
    J = [39 + 52 * v, 114 + 28 * v],
    P = [75 + 34 * v, 165 - 6 * v];
  const V = sub(E, J),
    radius = dot(V, V) / (2 * V[0]),
    O = plus(J, [radius, 0]);
  const turn = Math.atan2(-V[1], radius - V[0]);
  const b = (t) => plus(O, rot([-radius, 0], turn * t));
  const h = Math.sqrt((2 * radius * (P[0] - J[0])) / 3),
    Q = plus(J, [0, h]);
  const a = bez(S, P, Q, J);
  return {
    a,
    b,
    join: J,
    E,
    circles: [{ O, r: radius, end: E }],
    handles: [S, P, Q, J],
  };
}
function outline(g) {
  const pts = Array.from({ length: 101 }, (_, i) =>
    i <= 50 ? g.a(i / 50) : g.b((i - 50) / 50),
  );
  const L = [0];
  for (let j = 1; j < pts.length; j++)
    L.push(L[j - 1] + len(sub(pts[j], pts[j - 1])));
  const edge = (sign) =>
    pts.map((p, i) => {
      const f = L[i] / L[100],
        h = 3.7 * Math.sin(Math.PI * f) ** 0.85 + 1.65 * f ** 3;
      const normal = perp(
        unit(sub(pts[Math.min(i + 1, 100)], pts[Math.max(0, i - 1)])),
      );
      return fmt(plus(p, mul(normal, h * sign)));
    });
  return (
    "M" +
    edge(1).join(" L") +
    " A1.65 1.65 0 0 0 " +
    edge(-1).reverse().join(" L") +
    "Z"
  );
}
function guide(g, em) {
  let out =
    '<g fill="none" stroke="' +
    (em ? "#99602d" : "#467f7b") +
    '" stroke-width="' +
    (em ? 0.8 : 0.55) +
    '" opacity="' +
    (em ? 0.93 : 0.49) +
    '">';
  const line = (arr) =>
    '<polyline points="' +
    arr.map(fmt).join(" ") +
    '" stroke-dasharray="2 2"/>';
  for (const { O, r, end } of g.circles) {
    out +=
      '<circle cx="' +
      O[0] +
      '" cy="' +
      O[1] +
      '" r="' +
      r +
      '" stroke-dasharray="3 2"/>';
    out += line([g.join, O, end]);
    if (em)
      out += '<path d="M' + fmt(O) + 'm-3 0h6m-3 -3v6" stroke-width="1.3"/>';
  }
  if (g.handles.length) out += line(g.handles);
  if (em)
    out +=
      '<path stroke="#fbf4e8" stroke-width=".85" stroke-dasharray="2 2" d="M' +
      Array.from({ length: 101 }, (_, i) =>
        fmt(i <= 50 ? g.a(i / 50) : g.b((i - 50) / 50)),
      ).join(" L") +
      '"/>';
  out +=
    '<circle cx="' +
    g.join[0] +
    '" cy="' +
    g.join[1] +
    '" r="2.4" fill="#fbf4e8"/><path d="M' +
    fmt(g.E) +
    'm0 -3l3 3 -3 3 -3 -3Z" fill="#fbf4e8"/></g>';
  return out;
}
const rad = (a) => (a * Math.PI) / 180,
  vec = (a) => rot([1, 0], rad(a)),
  at = (p, a, r) => plus(p, mul(vec(a), r));
const center = plus(S, [73, -134]),
  paper = "#fbf4e8",
  accent = "#a34e23";
function page(i, pct) {
  const [
    J,
    start,
    R,
    sweep,
    h,
    back,
    tipR,
    lower,
    side,
    down,
    reverse,
    grow,
    base,
    range,
  ] =
    i === 0
      ? [
          [187, 118],
          -22,
          120,
          13,
          23,
          51,
          4,
          [199, 138],
          112,
          167,
          30,
          [143, 160],
          6,
          11,
        ]
      : [
          [204, 148],
          -10,
          155,
          9,
          24,
          51,
          4,
          [215, 169],
          115,
          178,
          32,
          [156, 165],
          2.5,
          6,
        ];
  const angle = base - (range * pct) / 100,
    turn = (p) => plus(S, rot(sub(p, S), rad(angle)));
  const Q = at(J, start, -h),
    P = at(at(J, start, -back), start + 90, (1.5 * h * h) / R);
  const O = at(J, start + 90, R),
    T = at(O, start - 90 + sweep, R);
  const F = at(lower, down + 90, tipR),
    D = at(F, side - 90, tipR);
  const U = at(lower, down, reverse),
    V = at(D, side, -len(sub(D, T)) * 0.5);
  const C = at(T, side, len(sub(D, T)) * 0.38);
  const pts = [S, P, Q, J, O, T, C, V, D, F, lower, U, grow].map(turn);
  const [s, a, b, j, o, t, c, v, d, f, l, u, z] = pts;
  const path = [
    "M",
    fmt(s),
    "C",
    fmt(a),
    fmt(b),
    fmt(j),
    "A",
    R,
    R,
    0,
    0,
    1,
    fmt(t),
    "C",
    fmt(c),
    fmt(v),
    fmt(d),
    "A",
    tipR,
    tipR,
    0,
    0,
    1,
    fmt(l),
    "C",
    fmt(u),
    fmt(z),
    fmt(s),
    "Z",
  ].join(" ");
  return {
    path,
    pts,
    R,
    tipR,
    angle,
    T: t,
    J: j,
    O: o,
    F: f,
    D: d,
    L: l,
    upper: bez(s, a, b, j),
    lower: bez(s, z, u, l),
    side: bez(t, c, v, d),
    start,
    sweep,
  };
}
function cover(i) {
  const E = [S[0] + (i ? 106 : -106), 183],
    Y = 212;
  const C = [S[0], Y],
    delta = sub(E, C),
    R = -dot(delta, delta) / (2 * delta[1]),
    O = [E[0], E[1] + R];
  const theta = ang(sub(C, O)) + Math.PI / 2;
  const path = (t) => plus(O, rot([0, -R], theta * (1 - t)));
  const side = (sign) =>
    Array.from({ length: 49 }, (_, n) => {
      const t = n / 48;
      return fmt(
        plus(path(t), rot([0, sign * (3.8 - 1.7 * t * t)], theta * (1 - t))),
      );
    });
  const a = side(-1),
    b = side(1).reverse();
  a[0] = fmt([116, 207]);
  b[b.length - 1] = fmt([116, 216]);
  return {
    R,
    O,
    E,
    C,
    path,
    d: "M" + a.join(" L") + " A2.1 2.1 0 0 " + i + " " + b.join(" L") + "Z",
  };
}
const circle = (p, r) =>
    '<circle cx="' + p[0] + '" cy="' + p[1] + '" r="' + r + '"/>',
  line = (pts) => '<polyline points="' + pts.map(fmt).join(" ") + '"/>',
  cross = (p) => '<path d="M' + fmt(p) + 'm-3 0h6m-3 -3v6"/>';
function pageGuide(p, i) {
  const [s, a, b, j, o, t, c, v, d, f, l, u, z] = p.pts;
  const start = page(i, 0).T,
    end = page(i, 100).T,
    r = len(sub(t, s));
  return (
    '<g stroke="' +
    accent +
    '" stroke-width=".7" fill="none"><g opacity=".78" stroke-dasharray="2.5 2">' +
    circle(o, p.R) +
    circle(f, p.tipR) +
    line([s, a, b, j, o, t]) +
    line([t, c, v, d, f, l, u, z, s]) +
    line([s, start]) +
    line([s, end]) +
    '</g><path stroke-width="1.2" d="M' +
    fmt(start) +
    "A" +
    r +
    " " +
    r +
    " 0 0 0 " +
    fmt(end) +
    '"/>' +
    cross(o) +
    cross(f) +
    '<g fill="' +
    paper +
    '">' +
    [s, j, t, l, d].map((pt) => circle(pt, 2)).join("") +
    "</g></g>"
  );
}
function sky(m, id) {
  const sun = "#dfa954",
    o = plus(center, [11, -5]);
  return (
    '<g fill="' +
    sun +
    '">' +
    (m === 0
      ? circle(center, 19)
      : '<mask id="' +
        id +
        'm"><g fill="white">' +
        circle(center, 20) +
        '</g><g fill="black">' +
        circle(o, 18) +
        '</g></mask><g mask="url(#' +
        id +
        'm)">' +
        circle(center, 20) +
        '</g><path transform="translate(' +
        fmt(center) +
        ')" d="M14 -13 Q15 -6 21 -5 Q15 -4 14 3 Q13 -4 7 -5 Q13 -6 14 -13Z"/>') +
    "</g>"
  );
}
function logo(k, pct, m, focus = -1) {
  const id = "book" + ++serial,
    gs = Array.from({ length: k }, (_, i) => geometry(k, i)),
    pages = [page(0, pct), page(1, pct)],
    covers = [cover(0), cover(1)];
  let s =
    '<svg viewBox="0 0 256 256" role="img" aria-label="拾年 · ' +
    k +
    " 条年轮 · 翻页 " +
    pct +
    '%"><defs><linearGradient id="' +
    id +
    '" gradientUnits="userSpaceOnUse" x1="40" y1="65" x2="215" y2="192"><stop stop-color="#3c492a"/><stop offset="1" stop-color="#387569"/></linearGradient></defs><rect width="256" height="256" rx="56" fill="' +
    paper +
    '"/>';
  const fill = (d) => '<path fill="url(#' + id + ')" d="' + d + '"/>';
  s +=
    sky(m, id) +
    gs.map((g) => fill(outline(g))).join("") +
    covers.map((c) => fill(c.d)).join("") +
    fill("M110 209 Q116 205 122 209 L116 216Z") +
    pages.map((p) => fill(p.path)).join("");
  if (focus >= 0) {
    s +=
      '<g fill="none" stroke="#426e70" stroke-width=".55" opacity=".55" stroke-dasharray="2 2">' +
      line([
        [S[0], 16],
        [S[0], 240],
      ]) +
      line([
        [16, S[1]],
        [240, S[1]],
      ]) +
      line([
        [center[0], 12],
        [center[0], 233],
      ]) +
      line([
        [16, center[1]],
        [240, center[1]],
      ]) +
      "</g>";
    if (focus < 2) s += pageGuide(pages[focus], focus);
    if (focus === 2) s += gs.map((g) => guide(g, true)).join("");
    if (focus === 3 || focus === 4) {
      s +=
        '<g fill="none" stroke="' +
        accent +
        '" stroke-width=".75">' +
        cross(center) +
        cross(S) +
        '<g stroke-dasharray="3 2">' +
        circle(center, m ? 20 : 19) +
        (m ? circle(plus(center, [11, -5]), 18) : "") +
        line([S, center]) +
        circle(S, len(sub(center, S))) +
        circle(center, 36) +
        '<rect x="23" y="36" width="210" height="180"/>';
      for (const x of [56, 200])
        for (const y of [56, 200]) s += circle([x, y], 56);
      for (const { O, E, R, C } of covers) s += circle(O, R) + line([C, O, E]);
      s += "</g></g>";
    }
    if (focus === 4)
      s +=
        gs.map((g) => guide(g, false)).join("") + pages.map(pageGuide).join("");
  }
  return s + "</svg>";
}

// Check the mathematical curves before rounding to SVG coordinates.
const samples = (fn, n = 120) =>
  Array.from({ length: n + 1 }, (_, i) => fn(i / n));
const arc = (O, A, sweep) =>
  samples((t) => plus(O, rot(sub(A, O), t * rad(sweep))), 28);
const upper = (p) => samples(p.upper).concat(arc(p.O, p.J, p.sweep));
const gap = (a, b) => {
  let min = Infinity;
  for (const x of a)
    for (const y of b)
      min = Math.min(min, (x[0] - y[0]) ** 2 + (x[1] - y[1]) ** 2);
  return Math.sqrt(min);
};
const skip = (p) => len(sub(p, S)) >= 16;
const gaps = [999, 999, 999, 999];
for (let p = 0; p <= 100; p++) {
  const a = page(0, p),
    b = page(1, p);
  for (const q of [a, b]) {
    const [s, P, Q, J, O, T, C, V, D, F, L, U, Z] = q.pts;
    const K = (2 * dot(perp(sub(J, Q)), sub(P, Q))) / (3 * len(sub(J, Q)) ** 3);
    assert(Math.abs(K - 1 / q.R) < 1e-8);
    assert(Math.abs(len(sub(J, O)) - q.R) < 1e-8);
    assert(Math.abs(len(sub(T, O)) - q.R) < 1e-8);
    assert(Math.abs(dot(unit(sub(Q, J)), unit(sub(J, O)))) < 1e-8);
    assert(Math.abs(dot(unit(sub(D, F)), unit(sub(D, V)))) < 1e-8);
    assert(Math.abs(dot(unit(sub(L, F)), unit(sub(U, L)))) < 1e-8);
  }
  const left = cover(0), right = cover(1);
  for(let i=0;i<=48;i++){
    const l=left.path(i/48), r=right.path(i/48);
    assert(Math.abs(l[0]+r[0]-2*S[0])<1e-8 && Math.abs(l[1]-r[1])<1e-8);
  }
  const vals = [
    gap(samples(a.lower).filter(skip), upper(b).filter(skip)),
    gap(samples(b.lower).filter(skip), samples(cover(1).path).filter(skip)) -
      3.8,
    gap(upper(a), [center]) - 20,
    gap(upper(a).filter(skip), samples(geometry(4, 3).a).filter(skip)),
  ];
  vals.forEach((d, i) => (gaps[i] = Math.min(gaps[i], d)));
}
console.log("Sampled clearances at 256 units", gaps);
assert(gaps.every((gap, i) => gap > [2, 3, 9, 4][i]));
for (let k = 2; k <= 4; k++) {
  let last = 0;
  for (let i = 0; i < k; i++) {
    const {
      a,
      b,
      join,
      E,
      circles,
      handles: [s, P, Q, J],
    } = geometry(k, i);
    assert(len(sub(a(1), b(0))) < 1e-6 && len(sub(b(1), E)) < 1e-6);
    assert(
      Math.abs(
        (2 * (P[0] - J[0])) / (3 * (Q[1] - J[1]) ** 2) - 1 / circles[0].r,
      ) < 1e-8,
    );
    assert(E[0] > last);
    last = E[0];
  }
  for (let pct = 0; pct <= 100; pct++)
    for (let moon = 0; moon <= 1; moon++) {
      const svg = logo(k, pct, moon);
      assert(!/NaN|Infinity|undefined/.test(svg));
      assert(svg.includes('viewBox="0 0 256 256"'));
    }
}
serial = 0;
function sheet(name, cols, items) {
  const width = cols * 272 - 16,
    height = Math.ceil(items.length / cols) * 272 - 16;
  const tiles = items.map((args, i) =>
    logo(...args).replace(
      "<svg ",
      '<svg x="' +
        (i % cols) * 272 +
        '" y="' +
        Math.floor(i / cols) * 272 +
        '" width="256" height="256" ',
    ),
  );
  const svg =
    '<svg xmlns="http://www.w3.org/2000/svg" width="' +
    width +
    '" height="' +
    height +
    '" viewBox="0 0 ' +
    width +
    " " +
    height +
    '">' +
    tiles.join("") +
    "</svg>";
  writeFileSync(
    new URL(name + ".svg", import.meta.url),
    svg.replaceAll("><", ">\n<") + "\n",
  );
}
sheet(
  "c-geometry",
  3,
  [0, 1, 2, 3, 4, -1].map((f) => [4, 61, 1, f]),
);
sheet(
  "c-growth",
  3,
  [2, 3, 4].flatMap((k) => [0, 50, 100].map((p) => [k, p, 1])),
);
sheet(
  "c-day",
  3,
  [2, 3, 4].map((k) => [k, 61, 0]),
);
