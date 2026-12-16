// 潮痕结构窗口：K 线、均线、成交量、MACD、笔、线段、中枢（级别、维持、涨跌着色）、走势分解、买卖点、结构编号，以及手画结构、选中调整与导出。分型不在图上标出。
// 数据由 TidemarkChart.load(payload) 注入（tidemark/structure-view v1）；不在 tidemark 里（直接用浏览器打开）时读 sample/payload.js。
// 与 Swift 的消息：window.webkit.messageHandlers.tidemark.postMessage({type: "ready" | "recompute" | "export" | "level", ...})。
// updateLevel(级别, {bars, ma, macd}, 接口返回时刻或 null) 只更新行情和指标；setLiveNote 写取数失败的原因。
(() => {
  "use strict";

  const LW = window.LightweightCharts;
  const LEVELS = ["1d", "30m", "15m", "5m"];
  const MA_PERIODS = ["5", "10", "20", "250"];
  const C = {
    bg: "#17181a",
    text: "#8b8d92",
    grid: "rgba(255,255,255,0.035)",
    border: "#2a2b2f",
    crosshair: "rgba(207,208,210,0.35)",
    red: "#a6716b",
    green: "#678b71",
    redSoft: "rgba(166,113,107,0.55)",
    greenSoft: "rgba(103,139,113,0.55)",
    ma: { 5: "#cfcfcf", 10: "#c8a951", 20: "#b384c0", 250: "#5b8fc7" },
    dif: "#cfcfcf",
    dea: "#c8a951",
    pen: "rgba(226,226,226,0.85)",
    segment: "#d79a3e",
    user: "#45c4c9",
    userFill: "rgba(69,196,201,0.08)",
    guide: "rgba(69,196,201,0.7)",
  };
  // 手画中枢的涨跌标记：比 K 线的暗红暗绿亮一档，框在 K 线上也认得出
  const MARK = {
    up: { label: "上涨", solid: "#d9776c", line: "rgba(217,119,108,0.95)", fill: "rgba(217,119,108,0.10)" },
    down: { label: "下跌", solid: "#5fae7e", line: "rgba(95,174,126,0.95)", fill: "rgba(95,174,126,0.10)" },
  };
  // 系统算出的中枢按进入方向着色，红涨绿跌，和走势色带、手画中枢的标记同一套颜色：
  // 框线比 K 线亮一档，底色很淡；高一级的框线更实；维持段的底色更淡
  const ZONE = {
    up: { solid: "#d9776c", line: "rgba(217,119,108,0.75)", bigLine: "rgba(230,132,120,1)", fill: "rgba(217,119,108,0.13)", formingFill: "rgba(217,119,108,0.07)", maintainFill: "rgba(217,119,108,0.045)", maintainLine: "rgba(217,119,108,0.6)" },
    down: { solid: "#5fae7e", line: "rgba(95,174,126,0.75)", bigLine: "rgba(110,192,142,1)", fill: "rgba(95,174,126,0.13)", formingFill: "rgba(95,174,126,0.07)", maintainFill: "rgba(95,174,126,0.045)", maintainLine: "rgba(95,174,126,0.6)" },
  };
  const zoneTone = z => ZONE[z.direction] || ZONE.up;
  // 系统结构上的文字（用户 2026-12-09：同级别分解与中枢维持两个视角）
  const POINT_LABEL = { buy1: "一买", buy2: "二买", buy3: "三买", buy2_like: "类二买", buy_ext: "扩展买", sell1: "一卖", sell2: "二卖", sell3: "三卖" };
  const SUBTYPE_LABEL = { trend: "趋势背驰", consolidation: "盘背", quasi: "类盘背" };
  const WALK_LABEL = { trend: "趋势", consolidation: "盘整" };
  const FONT = '11px -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif';
  const KINDS = { pen: "pens", segment: "segments", zone: "zones" };
  const PREFIX = { pen: "MB", segment: "ML", zone: "MZ" };
  // 系统结构的编号前缀，与手画的 MB、ML、MZ 对应；数字是结构 JSON 里的 no
  const SYSTEM_PREFIX = { pen: "B", segment: "L", zone: "Z" };
  const HIT = 6;           // 点中图形的容差（像素）
  const MAGNET = 7;        // 画中枢时离 K 线高低点这么近就吸附
  const HISTORY_LIMIT = 300;

  const $ = id => document.getElementById(id);
  const bridge = () => window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.tidemark;
  const post = message => { const b = bridge(); if (b) b.postMessage(message); return Boolean(b); };

  const state = {
    payload: null,
    level: "30m",
    showMA: true,
    showStructure: true,
    showNumbers: false, // 按 N 显示笔、线段、中枢的编号，反馈结构时按编号说
    tool: "view",
    draft: null,      // 正在画的图：{kind, a, b}
    snap: null,       // 吸附位置：{i, value, side}，i 或 value 为 null 时只画一条指引线
    selected: null,   // 选中的手画图：{kind, id}
    drag: null,       // 正在拖的部位
    mouse: null,      // 光标在图表里的位置
    hover: null,      // 光标所在的 K 线
    drawings: {},
    bars: [],
    index: new Map(),
    precision: 2,
    liveAt: {},       // 分级别记 K 线接口最近一次返回数据的本机时间，报价更新不改它
    liveNote: null,   // 最新 K 线没取到的原因
  };

  // ---------- 时间：按北京时间当作 UTC 显示 ----------
  function toEpoch(t) {
    const [d, hm] = t.split(" ");
    const [y, m, dd] = d.split("-").map(Number);
    const [H, M] = hm ? hm.split(":").map(Number) : [0, 0];
    return Date.UTC(y, m - 1, dd, H, M) / 1000;
  }
  const pad = n => String(n).padStart(2, "0");
  function labelOf(epoch, withTime) {
    const x = new Date(epoch * 1000);
    const d = `${x.getUTCFullYear()}-${pad(x.getUTCMonth() + 1)}-${pad(x.getUTCDate())}`;
    return withTime ? `${d} ${pad(x.getUTCHours())}:${pad(x.getUTCMinutes())}` : d;
  }
  const isDaily = () => state.level === "1d";

  // ---------- 格式 ----------
  const price = v => (v == null || !Number.isFinite(v) ? "—" : v.toFixed(state.precision));
  const roundPrice = v => Number(v.toFixed(state.precision));
  function volume(v) {
    if (!Number.isFinite(v)) return "—";
    if (v >= 1e8) return `${(v / 1e8).toFixed(2)}亿`;
    if (v >= 1e4) return `${(v / 1e4).toFixed(2)}万`;
    return String(Math.round(v));
  }
  const pct = v => `${v >= 0 ? "+" : ""}${(v * 100).toFixed(2)}%`;
  function localStamp(date = new Date()) {
    const off = -date.getTimezoneOffset();
    const sign = off >= 0 ? "+" : "-";
    return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}` +
      `${sign}${pad(Math.floor(Math.abs(off) / 60))}:${pad(Math.abs(off) % 60)}`;
  }
  const clamp = (v, lo, hi) => Math.max(lo, Math.min(hi, v));
  const clone = x => JSON.parse(JSON.stringify(x));

  // ---------- 图表 ----------
  const container = $("chart");
  const chart = LW.createChart(container, {
    autoSize: true,
    layout: {
      background: { type: "solid", color: C.bg },
      textColor: C.text,
      fontSize: 11,
      fontFamily: '-apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif',
      panes: { separatorColor: C.border, separatorHoverColor: "rgba(255,255,255,0.06)", enableResize: false },
    },
    grid: { vertLines: { color: C.grid }, horzLines: { color: C.grid } },
    rightPriceScale: { borderColor: C.border },
    timeScale: {
      borderColor: C.border,
      rightOffset: 6,
      barSpacing: 7,
      minBarSpacing: 1,
      tickMarkFormatter: (time, type) => {
        const x = new Date(time * 1000);
        if (type === 0) return String(x.getUTCFullYear());
        if (type === 1) return `${x.getUTCMonth() + 1}月`;
        if (type === 2) return `${pad(x.getUTCMonth() + 1)}-${pad(x.getUTCDate())}`;
        return `${pad(x.getUTCHours())}:${pad(x.getUTCMinutes())}`;
      },
    },
    crosshair: {
      mode: LW.CrosshairMode.Normal,
      vertLine: { color: C.crosshair, labelBackgroundColor: "#2c2d31" },
      horzLine: { color: C.crosshair, labelBackgroundColor: "#2c2d31" },
    },
    localization: {
      locale: "zh-CN",
      timeFormatter: time => labelOf(time, !isDaily()),
    },
  });

  const candles = chart.addSeries(LW.CandlestickSeries, {
    upColor: C.red, downColor: C.green,
    borderUpColor: C.red, borderDownColor: C.green,
    wickUpColor: C.red, wickDownColor: C.green,
    priceLineColor: "rgba(207,208,210,0.35)",
    priceLineStyle: LW.LineStyle.Dotted,
    priceFormat: { type: "price", precision: 2, minMove: 0.01 },
  }, 0);
  candles.priceScale().applyOptions({ scaleMargins: { top: 0.08, bottom: 0.06 } });

  const maSeries = Object.fromEntries(MA_PERIODS.map(n => [n, chart.addSeries(LW.LineSeries, {
    color: C.ma[n], lineWidth: 1, priceLineVisible: false, lastValueVisible: false, crosshairMarkerVisible: false,
  }, 0)]));

  const volumeSeries = chart.addSeries(LW.HistogramSeries, {
    priceFormat: { type: "custom", formatter: volume, minMove: 1 },
    priceLineVisible: false, lastValueVisible: false,
  }, 1);
  const macdFormat = { type: "price", precision: 3, minMove: 0.001 };
  const macdHist = chart.addSeries(LW.HistogramSeries, { priceFormat: macdFormat, priceLineVisible: false, lastValueVisible: false }, 2);
  const difSeries = chart.addSeries(LW.LineSeries, { color: C.dif, lineWidth: 1, priceFormat: macdFormat, priceLineVisible: false, lastValueVisible: false, crosshairMarkerVisible: false }, 2);
  const deaSeries = chart.addSeries(LW.LineSeries, { color: C.dea, lineWidth: 1, priceFormat: macdFormat, priceLineVisible: false, lastValueVisible: false, crosshairMarkerVisible: false }, 2);

  const panes = chart.panes();
  panes[0].setStretchFactor(64);
  panes[1].setStretchFactor(14);
  panes[2].setStretchFactor(22);

  // ---------- 坐标 ----------
  const xOf = i => chart.timeScale().logicalToCoordinate(i);
  const yOf = p => candles.priceToCoordinate(p);
  const idxOf = t => state.index.get(t);
  const plotWidth = () => chart.timeScale().width();
  const mainHeight = () => chart.panes()[0].getHeight();
  const inMain = p => Boolean(p) && p.x >= 0 && p.x <= plotWidth() && p.y >= 0 && p.y <= mainHeight();

  function lineXY(item) {
    const [a, b] = item.points;
    const ia = idxOf(a.time), ib = idxOf(b.time);
    if (ia == null || ib == null) return null;
    const g = { x1: xOf(ia), y1: yOf(a.value), x2: xOf(ib), y2: yOf(b.value) };
    return Object.values(g).some(v => v == null) ? null : g;
  }

  // 中枢框：左右是起止 K 线的中线，上下是高低价
  function zoneXY(z) {
    const ia = idxOf(z.start), ib = idxOf(z.end);
    if (ia == null || ib == null) return null;
    const x1 = xOf(ia), x2 = xOf(ib), y1 = yOf(z.high), y2 = yOf(z.low);
    if ([x1, x2, y1, y2].some(v => v == null)) return null;
    return { l: Math.min(x1, x2), r: Math.max(x1, x2), t: Math.min(y1, y2), b: Math.max(y1, y2) };
  }

  // 系统中枢框的左边从进入笔穿进上下沿的位置画起，进入笔在框里的那一截也框进来（用户 2026-12-11）；
  // 进入笔是终点落在中枢起点的那一笔，按画出来的线取交点，进入笔起点已在区间里就从起点画；找不到进入笔时从起点 K 线画
  const entryPens = new WeakMap();
  function entryPenOf(lv, z) {
    let byEnd = entryPens.get(lv);
    if (!byEnd) entryPens.set(lv, byEnd = new Map(lv.pens.map(p => [p.to.t, p])));
    return byEnd.get(z.start);
  }
  function systemZoneXY(lv, z) {
    const g = zoneXY(z);
    const pen = g && entryPenOf(lv, z);
    const line = pen && systemLine(pen.from, pen.to);
    if (!line) return g;
    const from = pen.from.price;
    const edge = from < z.low ? yOf(z.low) : from > z.high ? yOf(z.high) : line.y1;
    const share = line.y2 === line.y1 || edge == null ? 0 : clamp((edge - line.y1) / (line.y2 - line.y1), 0, 1);
    return { ...g, l: Math.min(g.l, line.x1 + share * (line.x2 - line.x1)) };
  }

  // 仍在维持的旧中枢：核心上下沿从分解链交接处往右延长，到退出维持为止；还在维持的延到最新一根 K 线
  function maintainXY(z) {
    const m = z.maintain;
    if (!m) return null;
    const ia = idxOf(m.from), ib = m.to ? idxOf(m.to) : state.bars.length - 1;
    if (ia == null || ib == null) return null;
    const x1 = xOf(ia), x2 = xOf(ib), y1 = yOf(z.high), y2 = yOf(z.low);
    if ([x1, x2, y1, y2].some(v => v == null)) return null;
    return { l: Math.min(x1, x2), r: Math.max(x1, x2), t: Math.min(y1, y2), b: Math.max(y1, y2) };
  }

  // ---------- 吸附 ----------
  // 笔、段：光标在 K 线中点以上吸附高点，以下吸附低点。中枢：离高点或低点不到 MAGNET 像素时吸附，否则取光标价。
  function snapAt(x, y, mode) {
    const n = state.bars.length;
    const logical = chart.timeScale().coordinateToLogical(x);
    const cursor = candles.coordinateToPrice(y);
    if (!n || logical == null || cursor == null) return null;
    const i = clamp(Math.round(logical), 0, n - 1);
    const bar = state.bars[i];
    if (mode === "bar") {
      const high = cursor >= (bar.high + bar.low) / 2;
      return { i, value: roundPrice(high ? bar.high : bar.low), side: high ? "high" : "low" };
    }
    const yh = yOf(bar.high), yl = yOf(bar.low);
    if (yh != null && Math.abs(y - yh) <= MAGNET) return { i, value: roundPrice(bar.high), side: "high" };
    if (yl != null && Math.abs(y - yl) <= MAGNET) return { i, value: roundPrice(bar.low), side: "low" };
    return { i, value: roundPrice(cursor), side: null };
  }
  const snapMode = kind => (kind === "zone" ? "free" : "bar");
  const pointOf = s => ({ time: state.bars[s.i].t, value: s.value });

  // ---------- 结构与手画图层（画在主图上） ----------
  function strokeLine(ctx, g, color, width, dashed) {
    if (!g) return;
    ctx.beginPath();
    ctx.setLineDash(dashed ? [5, 4] : []);
    ctx.strokeStyle = color;
    ctx.lineWidth = width;
    ctx.moveTo(g.x1, g.y1);
    ctx.lineTo(g.x2, g.y2);
    ctx.stroke();
  }
  const systemLine = (a, b) => lineXY({ points: [{ time: a.t, value: a.price }, { time: b.t, value: b.price }] });

  // dashed 为 true 时画 5-4 虚线，也可以直接给虚线样式
  function box(ctx, g, fill, line, dashed, width = 1) {
    if (!g) return;
    ctx.setLineDash(Array.isArray(dashed) ? dashed : dashed ? [5, 4] : []);
    ctx.fillStyle = fill;
    ctx.fillRect(g.l, g.t, g.r - g.l, g.b - g.t);
    ctx.strokeStyle = line;
    ctx.lineWidth = width;
    ctx.strokeRect(g.l + 0.5, g.t + 0.5, g.r - g.l, g.b - g.t);
  }

  function pill(ctx, text, left, top, color) {
    ctx.font = FONT;
    const w = ctx.measureText(text).width + 10, h = 16;
    ctx.setLineDash([]);
    ctx.fillStyle = "rgba(23,24,26,0.9)";
    ctx.beginPath();
    if (ctx.roundRect) ctx.roundRect(left, top, w, h, 3); else ctx.rect(left, top, w, h);
    ctx.fill();
    ctx.strokeStyle = color;
    ctx.lineWidth = 1;
    ctx.stroke();
    ctx.fillStyle = color;
    ctx.textBaseline = "middle";
    ctx.fillText(text, left + 5, top + h / 2 + 0.5);
    return w;
  }
  function pillWidth(ctx, text) {
    ctx.font = FONT;
    return ctx.measureText(text).width + 10;
  }

  function dot(ctx, x, y, color) {
    ctx.setLineDash([]);
    ctx.beginPath();
    ctx.arc(x, y, 4, 0, Math.PI * 2);
    ctx.fillStyle = color;
    ctx.fill();
    ctx.lineWidth = 2;
    ctx.strokeStyle = C.bg;
    ctx.stroke();
  }

  function handle(ctx, x, y, color, square) {
    ctx.setLineDash([]);
    ctx.beginPath();
    if (square) ctx.rect(x - 3.5, y - 3.5, 7, 7); else ctx.arc(x, y, 4.5, 0, Math.PI * 2);
    ctx.fillStyle = C.bg;
    ctx.fill();
    ctx.lineWidth = 1.5;
    ctx.strokeStyle = color;
    ctx.stroke();
  }

  function maintainBand(ctx, g, tone) {
    if (!g) return;
    ctx.fillStyle = tone.maintainFill;
    ctx.fillRect(g.l, g.t, g.r - g.l, g.b - g.t);
    ctx.setLineDash([6, 4]);
    ctx.strokeStyle = tone.maintainLine;
    ctx.lineWidth = 1.2;
    ctx.beginPath();
    ctx.moveTo(g.l, g.t + 0.5); ctx.lineTo(g.r, g.t + 0.5);
    ctx.moveTo(g.l, g.b + 0.5); ctx.lineTo(g.r, g.b + 0.5);
    ctx.stroke();
  }

  // ---------- 标签让位 ----------
  // 一帧里放下的标签记在 placed 里：中枢的标签往下让，笔和线段的编号碰上了就不标，放大后再看
  const overlaps = (placed, l, t, w, h) => placed.some(r => l < r.l + r.w + 2 && r.l < l + w + 2 && t < r.t + r.h + 2 && r.t < t + h + 2);
  function placedPill(ctx, placed, text, left, top, color) {
    const w = pillWidth(ctx, text);
    let t = top;
    for (let n = 0; n < 4 && overlaps(placed, left, t, w, 16); n++) t += 19;
    placed.push({ l: left, t, w, h: 16 });
    pill(ctx, text, left, t, color);
  }
  // 框的左上角：框够高放在框里，不够高放在框上面；框的左边滚出画面时贴着画面左边，仍在框内
  function cornerPill(ctx, placed, g, text, color) {
    const w = pillWidth(ctx, text);
    if (!g || g.r - w - 4 < 4 || g.l >= plotWidth()) return;
    placedPill(ctx, placed, text, clamp(g.l + 4, 4, g.r - w - 4), g.b - g.t >= 22 ? g.t + 4 : g.t - 20, color);
  }

  const NUMBER_FONT = '10px -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif';
  // 笔、线段的编号压在线上，先放中点，碰上别的标签就沿线挪；整个放进主图才标
  function lineTag(ctx, placed, g, text, color) {
    if (!g || !text) return;
    ctx.font = NUMBER_FONT;
    const w = Math.ceil(ctx.measureText(text).width) + 6, h = 13;
    if (Math.hypot(g.x2 - g.x1, g.y2 - g.y1) < w + 10) return;
    let spot = null;
    for (const k of [0.5, 0.35, 0.65, 0.22, 0.78]) {
      const l = Math.round(g.x1 + (g.x2 - g.x1) * k - w / 2), t = Math.round(g.y1 + (g.y2 - g.y1) * k - h / 2);
      if (l < 0 || l + w > plotWidth() || t < 0 || t + h > mainHeight() || overlaps(placed, l, t, w, h)) continue;
      spot = { l, t };
      break;
    }
    if (!spot) return;
    const { l, t } = spot;
    placed.push({ l, t, w, h });
    ctx.setLineDash([]);
    ctx.fillStyle = "rgba(23,24,26,0.9)";
    ctx.fillRect(l, t, w, h);
    ctx.fillStyle = color;
    ctx.textBaseline = "middle";
    ctx.fillText(text, l + 3, t + h / 2 + 0.5);
  }
  const systemTag = (kind, item) => (item.no == null ? null : `${SYSTEM_PREFIX[kind]}${item.no}`);

  // 中枢的标签：打开编号时写 Z 编号，高一级的写“高一级”；还在维持的旧中枢在延长线右端标“维持中”
  function drawZoneLabels(ctx, lv, placed) {
    for (const z of lv.zones) {
      const tone = zoneTone(z);
      const number = state.showNumbers ? systemTag("zone", z) : null;
      const text = [number, z.level === 2 ? "高一级" : null].filter(Boolean).join(" ");
      if (text) cornerPill(ctx, placed, systemZoneXY(lv, z), text, tone.solid);
      const m = z.maintain && !z.maintain.to ? maintainXY(z) : null;
      if (m) {
        const tail = [number, "维持中"].filter(Boolean).join(" ");
        placedPill(ctx, placed, tail, Math.max(m.l + 4, m.r - pillWidth(ctx, tail) - 4), m.t - 20, tone.solid);
      }
    }
  }

  // 走势分解画在主图底边：上涨色是向上的走势，下跌色是向下的，灰色是没有新中枢的一段；没走完的画虚线。
  // 按线段分解的几段（kind 为 segment）也用涨跌色，文字写“线段上”“线段下”
  function walkText(w) {
    if (w.kind === "no_zone") return "无新中枢";
    // 线段、线段之后的一笔同时是大一级别的一笔时看成线段，这几段按线段分解，不立笔中枢（用户 2026-12-09）
    if (w.kind === "segment") return `${w.pen_as_segment ? "一笔看成线段" : "线段"}${w.direction === "up" ? "上" : "下"}`;
    const count = w.kind === "trend" ? ` ${w.zones.length}枢` : "";
    const tail = w.forming ? "（候选）" : w.completed ? "" : "（进行中）";
    return `${WALK_LABEL[w.kind] || ""}${w.direction === "up" ? "上" : "下"}${count}${tail}`;
  }
  function drawWalks(ctx, lv) {
    const y = mainHeight() - 9;
    ctx.save();
    ctx.font = FONT;
    ctx.textBaseline = "middle";
    for (const w of lv.walks || []) {
      const ia = idxOf(w.from.t), ib = idxOf(w.to.t);
      const x1 = ia == null ? null : xOf(ia), x2 = ib == null ? null : xOf(ib);
      if (x1 == null || x2 == null) continue;
      const color = w.kind === "no_zone" || !MARK[w.direction] ? C.text : MARK[w.direction].solid;
      ctx.globalAlpha = w.kind === "no_zone" ? 0.7 : 0.95;
      ctx.setLineDash(w.completed && !w.forming ? [] : [5, 4]);
      ctx.strokeStyle = color;
      ctx.lineWidth = 2;
      ctx.beginPath();
      ctx.moveTo(x1 + 1.5, y - 4);
      ctx.lineTo(x1 + 1.5, y);
      ctx.lineTo(x2 - 1.5, y);
      if (w.completed) ctx.lineTo(x2 - 1.5, y - 4);
      ctx.stroke();
      const text = walkText(w);
      const tw = ctx.measureText(text).width;
      const l = Math.max(x1, 0), r = Math.min(x2, plotWidth());
      if (r - l < tw + 12) continue;
      const tx = (l + r - tw) / 2;
      ctx.setLineDash([]);
      ctx.globalAlpha = 1;
      ctx.fillStyle = "rgba(23,24,26,0.88)";
      ctx.fillRect(tx - 4, y - 19, tw + 8, 14);
      ctx.fillStyle = color;
      ctx.fillText(text, tx, y - 12);
    }
    ctx.restore();
  }

  // 买卖点标在笔端点旁：买点在低点下方往下排，卖点在高点上方往上排。“维·”是中枢维持视角，“段”是线段级，
  // “?”是候选；回到核心而失效的三类点调淡
  function pointText(p) {
    const head = p.view === "maintain" ? (p.scope === "segment" ? "维·段" : "维·") : "";
    const sub = p.subtype && SUBTYPE_LABEL[p.subtype] ? `·${SUBTYPE_LABEL[p.subtype]}` : "";
    return `${head}${POINT_LABEL[p.kind] || p.kind}${sub}${p.confirmed_at ? "" : "?"}`;
  }
  function drawPoints(ctx, lv) {
    const placed = [];
    for (const p of lv.points || []) {
      const i = idxOf(p.t);
      const x = i == null ? null : xOf(i), y = yOf(p.price);
      if (x == null || y == null) continue;
      const buy = String(p.kind).startsWith("buy");
      const text = pointText(p);
      const w = pillWidth(ctx, text);
      const left = x - w / 2;
      // 同一端点的几个点、缩小后挤在一起的点，顺着各自的方向一格一格让开
      let top = buy ? y + 7 : y - 23;
      for (let n = 0; n < 8 && placed.some(r => left < r.l + r.w + 2 && r.l < left + w + 2 && Math.abs(r.t - top) < 18); n++) {
        top += buy ? 19 : -19;
      }
      placed.push({ l: left, t: top, w });
      ctx.save();
      if (p.failed_at) ctx.globalAlpha = 0.6;
      pill(ctx, text, left, top, MARK[buy ? "up" : "down"].solid);
      ctx.restore();
    }
  }

  const zoneColors = z => (z.direction && MARK[z.direction]) || { solid: C.user, line: C.user, fill: C.userFill };
  function level() { return state.payload && state.payload.levels[state.level]; }

  // 系统中枢的候选用短虚线，和手画中枢的长虚线分开
  function drawBelow(ctx) {
    const lv = level();
    if (!lv) return;
    if (state.showStructure) {
      for (const z of lv.zones) {
        const tone = zoneTone(z);
        maintainBand(ctx, maintainXY(z), tone);
        box(ctx, systemZoneXY(lv, z), z.forming ? tone.formingFill : tone.fill, z.level === 2 ? tone.bigLine : tone.line,
          z.forming ? [3, 3] : false, z.level === 2 ? 1.8 : 1);
      }
    }
    for (const z of currentDrawings().zones) {
      const c = zoneColors(z);
      box(ctx, zoneXY(z), c.fill, c.line, true, isSelected("zone", z.id) ? 1.6 : 1);
    }
    const d = state.draft;
    if (d && d.kind === "zone" && d.b) box(ctx, zoneXY(zoneFromDraft(d)), C.userFill, C.user, true);
  }

  function drawAbove(ctx, size) {
    const lv = level();
    if (!lv) return;
    for (const gap of lv.gaps || []) {
      const before = idxOf(gap.before), after = idxOf(gap.after);
      if (before == null || after == null) continue;
      const left = xOf(before), right = xOf(after);
      if (left != null && right != null) drawGuideLines(ctx, size, (left + right) / 2, null);
    }
    const structure = state.showStructure;
    const numbers = state.showNumbers;
    if (structure) {
      for (const p of lv.pens) strokeLine(ctx, systemLine(p.from, p.to), C.pen, 1.3, false);
      for (const s of lv.segments) strokeLine(ctx, systemLine(s.from, s.to), C.segment, 2.2, !s.completed);
    }
    const mine = currentDrawings();
    for (const p of mine.pens) strokeLine(ctx, lineXY(p), C.user, isSelected("pen", p.id) ? 2.2 : 1.6, true);
    for (const s of mine.segments) strokeLine(ctx, lineXY(s), C.user, isSelected("segment", s.id) ? 3.2 : 2.6, true);
    // 标签按中枢、手画、线段、笔的先后让位
    const placed = [];
    if (structure) drawZoneLabels(ctx, lv, placed);
    for (const z of mine.zones) {
      const mark = z.direction && MARK[z.direction];
      const text = [numbers ? z.id : null, mark ? mark.label : null].filter(Boolean).join(" ");
      if (text) cornerPill(ctx, placed, zoneXY(z), text, mark ? mark.solid : C.user);
    }
    if (numbers) {
      for (const p of [...mine.segments, ...mine.pens]) lineTag(ctx, placed, lineXY(p), p.id, C.user);
      if (structure) {
        for (const s of lv.segments) lineTag(ctx, placed, systemLine(s.from, s.to), systemTag("segment", s), C.segment);
        for (const p of lv.pens) lineTag(ctx, placed, systemLine(p.from, p.to), systemTag("pen", p), C.pen);
      }
    }
    if (structure) {
      drawWalks(ctx, lv);
      drawPoints(ctx, lv);
    }
    const d = state.draft;
    if (d) {
      if (d.kind !== "zone" && d.b) strokeLine(ctx, lineXY({ points: [d.a, d.b] }), C.user, d.kind === "segment" ? 2.6 : 1.6, true);
      const ia = idxOf(d.a.time), x = ia == null ? null : xOf(ia), y = yOf(d.a.value);
      if (x != null && y != null) dot(ctx, x, y, C.user);
    }
    drawHandles(ctx);
    drawGuides(ctx, size);
    placeSelectionBar();
  }

  function drawHandles(ctx) {
    const sel = selectedItem();
    if (!sel || state.tool !== "view") return;
    if (sel.kind === "zone") {
      const g = zoneXY(sel.item);
      if (!g) return;
      const color = zoneColors(sel.item).solid;
      const mx = (g.l + g.r) / 2, my = (g.t + g.b) / 2;
      for (const [x, y] of [[g.l, g.t], [mx, g.t], [g.r, g.t], [g.r, my], [g.r, g.b], [mx, g.b], [g.l, g.b], [g.l, my]]) handle(ctx, x, y, color, true);
      return;
    }
    const g = lineXY(sel.item);
    if (!g) return;
    handle(ctx, g.x1, g.y1, C.user, false);
    handle(ctx, g.x2, g.y2, C.user, false);
  }

  function drawGuideLines(ctx, size, x, y) {
    ctx.save();
    ctx.setLineDash([4, 4]);
    ctx.strokeStyle = C.guide;
    ctx.lineWidth = 1;
    ctx.beginPath();
    if (x != null) { ctx.moveTo(Math.round(x) + 0.5, 0); ctx.lineTo(Math.round(x) + 0.5, size.height); }
    if (y != null) { ctx.moveTo(0, Math.round(y) + 0.5); ctx.lineTo(size.width, Math.round(y) + 0.5); }
    ctx.stroke();
    ctx.restore();
  }

  // 吸附指引：竖虚线标 K 线，横虚线标价格，交点画圆点并写明吸附到高点、低点还是光标价
  function drawGuides(ctx, size) {
    const s = state.snap;
    if (!s) return;
    const x = s.i == null ? null : xOf(s.i);
    const y = s.value == null ? null : yOf(s.value);
    drawGuideLines(ctx, size, x, y);
    if (x != null && y != null) {
      ctx.save();
      dot(ctx, x, y, C.user);
      const text = s.side ? `${s.side === "high" ? "高" : "低"} ${price(s.value)}` : price(s.value);
      const w = pillWidth(ctx, text);
      const left = x - 8 - w >= 2 ? x - 8 - w : x + 8;
      pill(ctx, text, left, s.side === "low" ? y + 6 : y - 22, C.user);
      ctx.restore();
    }
  }

  // 选中的图形在价格轴上标出关键价，吸附价也标在轴上
  function axisLabel(value, color) {
    return {
      coordinate: () => yOf(value) ?? -100,
      text: () => price(value),
      textColor: () => "#101113",
      backColor: () => color,
      visible: () => yOf(value) != null,
      tickVisible: () => true,
    };
  }

  const CURSORS = {
    a: "move", b: "move", body: "move",
    n: "ns-resize", s: "ns-resize", e: "ew-resize", w: "ew-resize",
    nw: "nwse-resize", se: "nwse-resize", ne: "nesw-resize", sw: "nesw-resize",
  };

  const overlay = {
    _request: null,
    _views: [
      { zOrder: () => "bottom", renderer: () => ({ draw: target => target.useMediaCoordinateSpace(({ context }) => drawBelow(context)) }) },
      { zOrder: () => "top", renderer: () => ({ draw: target => target.useMediaCoordinateSpace(({ context, mediaSize }) => drawAbove(context, mediaSize)) }) },
    ],
    attached({ requestUpdate }) { this._request = requestUpdate; },
    detached() { this._request = null; },
    updateAllViews() {},
    paneViews() { return this._views; },
    priceAxisViews() {
      const labels = [];
      const sel = state.tool === "view" ? selectedItem() : null;
      if (sel && sel.kind === "zone") labels.push(axisLabel(sel.item.high, zoneColors(sel.item).solid), axisLabel(sel.item.low, zoneColors(sel.item).solid));
      else if (sel) for (const p of sel.item.points) labels.push(axisLabel(p.value, C.user));
      if (state.snap && state.snap.value != null) labels.push(axisLabel(state.snap.value, C.user));
      return labels;
    },
    // 只用来换光标样式：选中前是手指，选中后按部位显示移动或拉伸
    hitTest(x, y) {
      if (state.drag) return { cursorStyle: CURSORS[state.drag.part], externalId: "drag", zOrder: "top" };
      if (state.tool !== "view") return null;
      const hit = hitDrawing(x, y);
      if (!hit) return null;
      return { cursorStyle: isSelected(hit.kind, hit.id) ? CURSORS[hit.part] : "pointer", externalId: `${hit.kind}:${hit.id}`, zOrder: "top" };
    },
    refresh() { if (this._request) this._request(); },
  };
  candles.attachPrimitive(overlay);

  // ---------- 载入与切换级别 ----------
  function load(payload) {
    if (!payload || payload.schema !== "tidemark/structure-view") {
      toast("数据格式不对");
      return;
    }
    state.payload = payload;
    state.liveAt = {};
    state.liveNote = null;
    setStatus(null);
    state.precision = Number.isInteger(payload.precision) ? payload.precision : 2;
    const minMove = Number((10 ** -state.precision).toFixed(state.precision));
    candles.applyOptions({ priceFormat: { type: "price", precision: state.precision, minMove } });
    for (const n of MA_PERIODS) maSeries[n].applyOptions({ priceFormat: { type: "price", precision: state.precision, minMove } });
    if (!payload.levels[state.level]) state.level = LEVELS.find(k => payload.levels[k]) || LEVELS[0];
    for (const k of LEVELS) state.drawings[k] = readDrawings(k);
    renderHeader();
    renderLevelTabs();
    showLevel(state.level);
  }

  function showLevel(key) {
    const lv = state.payload.levels[key];
    if (!lv) return;
    state.level = key;
    state.draft = null;
    state.snap = null;
    state.selected = null;
    state.drag = null;
    chart.applyOptions({ timeScale: { timeVisible: key !== "1d", secondsVisible: false } });
    setSeries(lv);

    setStatus(lv.error ? `${lv.label || key}：${lv.error}` : null);

    const n = state.bars.length;
    const span = key === "1d" ? 220 : 180;
    chart.timeScale().setVisibleLogicalRange({ from: Math.max(0, n - span), to: n + 4 });

    for (const btn of $("levels").children) btn.setAttribute("aria-selected", String(btn.dataset.level === key));
    renderMeta();
    renderLegend(n - 1);
    renderInfo();
    renderCount();
    renderHint();
    renderSelectionBar();
    overlay.refresh();
    post({ type: "level", level: key });
  }

  // K 线、均线、成交量、MACD 的数据；结构和画图由 overlay 按时间画，不在这里
  function setSeries(lv) {
    state.bars = lv.bars.map(([t, open, high, low, close, vol]) => ({ t, time: toEpoch(t), open, high, low, close, vol }));
    state.index = new Map(state.bars.map((b, i) => [b.t, i]));
    candles.setData(state.bars.map(b => ({ time: b.time, open: b.open, high: b.high, low: b.low, close: b.close })));
    for (const n of MA_PERIODS) {
      const values = (lv.ma && lv.ma[n]) || [];
      maSeries[n].setData(state.bars.map((b, i) => (Number.isFinite(values[i]) ? { time: b.time, value: values[i] } : { time: b.time })));
    }
    volumeSeries.setData(state.bars.map(b => ({ time: b.time, value: b.vol, color: b.close >= b.open ? C.redSoft : C.greenSoft })));
    const m = lv.macd || { dif: [], dea: [], hist: [] };
    macdHist.setData(state.bars.map((b, i) => (Number.isFinite(m.hist[i]) ? { time: b.time, value: m.hist[i], color: m.hist[i] >= 0 ? C.redSoft : C.greenSoft } : { time: b.time })));
    difSeries.setData(state.bars.map((b, i) => (Number.isFinite(m.dif[i]) ? { time: b.time, value: m.dif[i] } : { time: b.time })));
    deaSeries.setData(state.bars.map((b, i) => (Number.isFinite(m.dea[i]) ? { time: b.time, value: m.dea[i] } : { time: b.time })));
  }

  // 最新 K 线：替换这个级别的 K 线和指标，结构、画图、选中和看的位置都不动；看着最右边时跟着新 K 线往右走
  function updateLevel(key, live, fetchedAt) {
    const lv = state.payload && state.payload.levels[key];
    if (!lv || lv.error || !live || !Array.isArray(live.bars)) return;
    lv.bars = live.bars;
    lv.ma = live.ma;
    lv.macd = live.macd;
    if (fetchedAt != null) state.liveAt[key] = new Date(fetchedAt);
    if (lv === headerLevel()) renderHeader();
    if (key !== state.level) return;
    const before = state.bars.length;
    const range = chart.timeScale().getVisibleLogicalRange();
    setSeries(lv);
    const added = state.bars.length - before;
    if (range) {
      const shift = range.to >= before - 1 ? added : 0;
      chart.timeScale().setVisibleLogicalRange({ from: range.from + shift, to: range.to + shift });
    }
    renderMeta();
    if (state.hover == null) renderLegend(state.bars.length - 1);
    renderInfo();
    overlay.refresh();
  }

  function setLiveNote(text) {
    state.liveNote = text || null;
    if (state.payload && level()) renderMeta();
  }

  const headerLevel = () => LEVELS.map(k => state.payload.levels[k]).find(lv => lv && lv.bars.length >= 2);

  // 当前和前一根都要在最后一段里，才有可比较的前收。
  function previousClose(lv, i) {
    const previous = lv.bars[i - 1];
    return previous && (!lv.calc_from || previous[0] >= lv.calc_from) ? previous[4] : null;
  }

  function renderHeader() {
    const p = state.payload;
    $("name").textContent = p.name || p.symbol;
    $("code").textContent = p.symbol.replace(/^(sh|sz|bj)/i, "");
    document.title = `${p.name || p.symbol} · 结构`;
    const source = headerLevel();
    $("price").textContent = "";
    $("chg").textContent = "";
    $("price").className = "price";
    $("chg").className = "chg";
    if (source) {
      const i = source.bars.length - 1;
      const last = source.bars[i][4], prev = previousClose(source, i);
      $("price").textContent = price(last);
      if (prev == null) return;
      const change = last / prev - 1;
      $("chg").textContent = pct(change);
      $("price").className = `price ${change >= 0 ? "up" : "down"}`;
      $("chg").className = `chg ${change >= 0 ? "up" : "down"}`;
    }
  }

  function renderLevelTabs() {
    const nav = $("levels");
    nav.textContent = "";
    for (const key of LEVELS) {
      const lv = state.payload.levels[key];
      if (!lv) continue;
      const btn = document.createElement("button");
      btn.type = "button";
      btn.role = "tab";
      btn.dataset.level = key;
      btn.textContent = lv.label || key;
      btn.addEventListener("click", () => showLevel(key));
      nav.appendChild(btn);
    }
  }

  function renderMeta() {
    const lv = level();
    const adj = lv.adjustment === "qfq" ? "前复权" : "未复权";
    const at = state.liveAt[state.level];
    const live = state.liveNote ? ` · ${state.liveNote}`
      : at ? ` · K 线更新于 ${pad(at.getHours())}:${pad(at.getMinutes())}:${pad(at.getSeconds())}` : "";
    $("meta").textContent = `${adj} · 结构计算于 ${state.payload.computed_at || "—"}${live}`;
  }

  // 左上角只留均线的数值，兼作均线颜色的图例
  function renderLegend(i) {
    const lv = level();
    if (!state.showMA || !lv || !state.bars[i]) { $("legend").textContent = ""; return; }
    $("legend").innerHTML = `<div class="row">${MA_PERIODS.map(n => `<span class="ma${n}">MA${n} ${price(lv.ma && lv.ma[n] ? lv.ma[n][i] : null)}</span>`).join("")}</div>`;
  }

  // 光标旁的单根 K 线信息：开高低收按昨收着色，涨跌幅、振幅都以上一根的收盘价为基准
  function renderInfo() {
    const el = $("info");
    const i = state.hover, m = state.mouse;
    const b = i == null ? null : state.bars[i];
    if (!b || !m) { el.classList.remove("show"); return; }
    const base = previousClose(level(), i);
    const tone = v => (base == null || v === base ? "" : v > base ? "up" : "down");
    const rows = [
      ["开", price(b.open), tone(b.open)],
      ["高", price(b.high), tone(b.high)],
      ["低", price(b.low), tone(b.low)],
      ["收", price(b.close), tone(b.close)],
      ["涨跌幅", base ? pct(b.close / base - 1) : "—", tone(b.close)],
      ["振幅", base ? `${((b.high - b.low) / base * 100).toFixed(2)}%` : "—", ""],
      ["量", volume(b.vol), ""],
    ];
    el.innerHTML = `<div class="t">${b.t}</div><dl>${rows.map(([k, v, c]) => `<dt>${k}</dt><dd class="${c}">${v}</dd>`).join("")}</dl>`;
    el.classList.add("show");
    const gap = 16, w = el.offsetWidth, h = el.offsetHeight;
    let x = m.x + gap, y = m.y + gap;
    if (x + w > plotWidth() - 4) x = m.x - gap - w;
    if (y + h > container.clientHeight - 4) y = m.y - gap - h;
    el.style.transform = `translate(${Math.round(Math.max(4, x))}px, ${Math.round(Math.max(4, y))}px)`;
  }

  // ---------- 显示开关：Tab 切均线，Caps Lock 灯灭显示结构、灯亮隐藏 ----------
  function setMAVisible(on) {
    state.showMA = Boolean(on);
    for (const n of MA_PERIODS) maSeries[n].applyOptions({ visible: state.showMA });
    $("toggle-ma").classList.toggle("on", state.showMA);
    renderLegend(state.hover ?? state.bars.length - 1);
  }

  function setStructureVisible(on) {
    if (state.showStructure === Boolean(on)) return;
    state.showStructure = Boolean(on);
    $("toggle-structure").classList.toggle("on", state.showStructure);
    overlay.refresh();
  }

  function setNumbersVisible(on) {
    state.showNumbers = Boolean(on);
    $("toggle-numbers").classList.toggle("on", state.showNumbers);
    overlay.refresh();
  }

  function syncCapsLock(event) {
    if (event && typeof event.getModifierState === "function") setStructureVisible(!event.getModifierState("CapsLock"));
  }

  document.addEventListener("keydown", e => {
    if (e.key === "Tab") {
      e.preventDefault();
      setMAVisible(!state.showMA);
      return;
    }
    if (e.key === "CapsLock") { syncCapsLock(e); return; }
    syncCapsLock(e);
    if (e.key === "Escape") { cancelCurrent(); return; }
    if (e.code === "KeyN" && !e.metaKey && !e.ctrlKey && !e.altKey) {
      if (!e.repeat) setNumbersVisible(!state.showNumbers);
      return;
    }
    if ((e.key === "Delete" || e.key === "Backspace") && state.selected && !state.drag) { e.preventDefault(); deleteSelected(); return; }
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "z") { e.preventDefault(); undo(); }
  });
  document.addEventListener("keyup", e => { if (e.key === "CapsLock") syncCapsLock(e); });
  document.addEventListener("mousemove", syncCapsLock, { passive: true });
  document.addEventListener("mousedown", syncCapsLock, { passive: true });

  // ---------- 十字线、光标信息与吸附 ----------
  chart.subscribeCrosshairMove(param => {
    const i = param.logical == null ? null : Math.round(param.logical);
    state.hover = param.point && i != null && i >= 0 && i < state.bars.length ? i : null;
    renderLegend(state.hover ?? state.bars.length - 1);
    renderInfo();
    if (state.tool !== "view" && !state.drag) {
      state.snap = inMain(state.mouse) ? snapAt(state.mouse.x, state.mouse.y, snapMode(state.tool)) : null;
      if (state.draft && state.snap) state.draft.b = pointOf(state.snap);
      overlay.refresh();
    }
  });

  // 画图、拖动时十字线的横线换成吸附指引，竖线只留时间标签
  function setGuideMode(on) {
    chart.applyOptions({ crosshair: { horzLine: { visible: !on, labelVisible: !on }, vertLine: { visible: !on, labelVisible: true } } });
  }

  // ---------- 画图 ----------
  const HINTS = {
    pen: "画笔：点起点，再点终点，端点吸附到虚线标出的 K 线高点或低点 · 画好后回到 ↖ 点选可调整 · 右键或 Esc 取消，再按一次退出",
    segment: "画线段：点起点，再点终点，端点吸附到虚线标出的 K 线高点或低点 · 画好后回到 ↖ 点选可调整 · 右键或 Esc 取消，再按一次退出",
    zone: "画中枢：点一个角，再点对角，靠近 K 线高低点时吸附 · 画好后回到 ↖ 点选，可调整、标上涨或下跌 · 右键或 Esc 取消，再按一次退出",
    line: "拖端点改位置，端点吸附到 K 线高低点 · 拖线身整体平移 · Delete 删除 · 右键或 Esc 取消选中",
    zoneSelected: "拖边或角改范围，拖框内整体平移 · 上方按钮标上涨或下跌 · Delete 删除 · 右键或 Esc 取消选中",
  };

  // 右键和 Esc 一样，一次退一层：拖动中还原，画了一半的作废（仍在画图），没在画就回到 ↖，选中的取消选中
  function cancelCurrent() {
    if (state.drag) cancelDrag();
    else if (state.draft) { state.draft = null; overlay.refresh(); }
    else if (state.tool !== "view") setTool("view");
    else if (state.selected) select(null);
  }

  function renderHint() {
    let text = state.tool === "view" ? "" : HINTS[state.tool];
    const sel = state.tool === "view" ? selectedItem() : null;
    if (sel) text = sel.kind === "zone" ? HINTS.zoneSelected : HINTS.line;
    $("hint").textContent = text || "";
    $("hint").classList.toggle("show", Boolean(text));
  }

  function setTool(tool) {
    state.tool = tool;
    state.draft = null;
    state.snap = null;
    if (tool !== "view") state.selected = null;
    for (const btn of document.querySelectorAll("[data-tool]")) btn.classList.toggle("active", btn.dataset.tool === tool);
    const drawing = tool !== "view";
    container.classList.toggle("drawing", drawing);
    chart.applyOptions({ handleScroll: { pressedMouseMove: !drawing } });
    setGuideMode(drawing);
    renderHint();
    renderSelectionBar();
    overlay.refresh();
  }

  function zoneFromDraft(d) {
    const ia = idxOf(d.a.time), ib = idxOf(d.b.time);
    const [start, end] = ia <= ib ? [d.a.time, d.b.time] : [d.b.time, d.a.time];
    return { start, end, low: Math.min(d.a.value, d.b.value), high: Math.max(d.a.value, d.b.value) };
  }

  function handleDrawClick(p) {
    if (state.tool === "view" || !inMain(p)) return;
    const s = snapAt(p.x, p.y, snapMode(state.tool));
    if (!s) return;
    const point = pointOf(s);
    if (!state.draft) {
      state.draft = { kind: state.tool, a: point, b: null };
      overlay.refresh();
      return;
    }
    const d = { ...state.draft, b: point };
    state.draft = null;
    if (d.a.time === d.b.time && d.kind !== "zone") { overlay.refresh(); return; }
    const now = localStamp();
    const id = nextId(d.kind);
    const item = d.kind === "zone" ? { id, ...zoneFromDraft(d), created_at: now } : { id, points: [d.a, d.b], created_at: now };
    listOf(d.kind).push(item);
    pushHistory({ op: "add", kind: d.kind, id });
    saveDrawings();
    renderCount();
    overlay.refresh();
  }

  // ---------- 选中与调整（只在 ↖ 浏览时） ----------
  function selectedItem() {
    const s = state.selected;
    const item = s && findItem(s.kind, s.id);
    return item ? { kind: s.kind, item } : null;
  }
  const isSelected = (kind, id) => Boolean(state.selected) && state.selected.kind === kind && state.selected.id === id;

  function select(kind, id) {
    state.selected = kind ? { kind, id } : null;
    renderHint();
    renderSelectionBar();
    overlay.refresh();
  }

  function distanceToLine(x, y, g) {
    const dx = g.x2 - g.x1, dy = g.y2 - g.y1;
    const len = dx * dx + dy * dy;
    const k = len ? clamp(((x - g.x1) * dx + (y - g.y1) * dy) / len, 0, 1) : 0;
    return Math.hypot(x - (g.x1 + k * dx), y - (g.y1 + k * dy));
  }

  function hitLine(g, x, y) {
    if (!g) return null;
    if (Math.hypot(x - g.x1, y - g.y1) <= HIT + 1) return "a";
    if (Math.hypot(x - g.x2, y - g.y2) <= HIT + 1) return "b";
    return distanceToLine(x, y, g) <= HIT - 1 ? "body" : null;
  }

  // 没选中的中枢框内或框边都算点中；选中后边和角用来拉伸，框内用来平移
  function hitZone(g, x, y, selected) {
    if (!g) return null;
    if (x < g.l - HIT || x > g.r + HIT || y < g.t - HIT || y > g.b + HIT) return null;
    if (!selected) return "body";
    const tolX = Math.min(HIT, (g.r - g.l) / 3), tolY = Math.min(HIT, (g.b - g.t) / 3);
    const near = (v, edge, inward, tol) => (inward ? Math.abs(v - edge) <= tol : Math.abs(v - edge) <= HIT);
    const v = near(y, g.t, y > g.t, tolY) ? "n" : near(y, g.b, y < g.b, tolY) ? "s" : "";
    const h = near(x, g.l, x > g.l, tolX) ? "w" : near(x, g.r, x < g.r, tolX) ? "e" : "";
    return v + h || "body";
  }

  function hitDrawing(x, y) {
    const mine = currentDrawings();
    const sel = selectedItem();
    let selectedBody = null;
    if (sel) {
      const part = sel.kind === "zone" ? hitZone(zoneXY(sel.item), x, y, true) : hitLine(lineXY(sel.item), x, y);
      if (part && !(sel.kind === "zone" && part === "body")) return { kind: sel.kind, id: sel.item.id, part };
      if (part) selectedBody = { kind: sel.kind, id: sel.item.id, part };
    }
    for (const kind of ["segment", "pen"]) {
      const list = mine[KINDS[kind]];
      for (let k = list.length - 1; k >= 0; k--) if (hitLine(lineXY(list[k]), x, y)) return { kind, id: list[k].id, part: "body" };
    }
    if (selectedBody) return selectedBody;
    for (let k = mine.zones.length - 1; k >= 0; k--) if (hitZone(zoneXY(mine.zones[k]), x, y, false)) return { kind: "zone", id: mine.zones[k].id, part: "body" };
    return null;
  }

  function startDrag(hit, p) {
    const item = findItem(hit.kind, hit.id);
    const fromLogical = chart.timeScale().coordinateToLogical(p.x);
    const fromPrice = candles.coordinateToPrice(p.y);
    if (!item || fromLogical == null || fromPrice == null) return false;
    state.drag = { kind: hit.kind, id: hit.id, part: hit.part, fromLogical, fromPrice, before: clone(item) };
    setGuideMode(true);
    renderSelectionBar();
    return true;
  }

  // 端点原来贴着高点还是低点，平移后还贴同一侧
  function sideOf(point) {
    const bar = state.bars[idxOf(point.time)];
    return Math.abs(point.value - bar.high) <= Math.abs(point.value - bar.low) ? "high" : "low";
  }

  function moveDrag(p) {
    const d = state.drag;
    const item = findItem(d.kind, d.id);
    const logical = chart.timeScale().coordinateToLogical(p.x);
    const cursor = candles.coordinateToPrice(p.y);
    if (!item || logical == null || cursor == null) return;
    const n = state.bars.length;
    const before = d.before;
    if (d.kind !== "zone" && d.part === "body") {
      const ia = idxOf(before.points[0].time), ib = idxOf(before.points[1].time);
      const shift = clamp(Math.round(logical - d.fromLogical), -Math.min(ia, ib), n - 1 - Math.max(ia, ib));
      item.points = before.points.map((pt, j) => {
        const bar = state.bars[(j ? ib : ia) + shift];
        return { time: bar.t, value: roundPrice(sideOf(pt) === "high" ? bar.high : bar.low) };
      });
      state.snap = null;
    } else if (d.kind !== "zone") {
      const j = d.part === "a" ? 0 : 1;
      const s = snapAt(p.x, p.y, "bar");
      if (!s || state.bars[s.i].t === item.points[1 - j].time) return;
      item.points[j] = pointOf(s);
      state.snap = s;
    } else if (d.part === "body") {
      const ia = idxOf(before.start), ib = idxOf(before.end);
      const shift = clamp(Math.round(logical - d.fromLogical), -ia, n - 1 - ib);
      const dp = cursor - d.fromPrice;
      Object.assign(item, {
        start: state.bars[ia + shift].t, end: state.bars[ib + shift].t,
        low: roundPrice(before.low + dp), high: roundPrice(before.high + dp),
      });
      state.snap = null;
    } else {
      const s = snapAt(p.x, p.y, "free");
      if (!s) return;
      let left = idxOf(before.start), right = idxOf(before.end), top = before.high, bottom = before.low;
      const horizontal = /[we]/.test(d.part), vertical = /[ns]/.test(d.part);
      if (d.part.includes("w")) left = s.i;
      if (d.part.includes("e")) right = s.i;
      if (d.part.includes("n")) top = s.value;
      if (d.part.includes("s")) bottom = s.value;
      Object.assign(item, {
        start: state.bars[Math.min(left, right)].t, end: state.bars[Math.max(left, right)].t,
        low: Math.min(top, bottom), high: Math.max(top, bottom),
      });
      state.snap = { i: horizontal ? s.i : null, value: vertical ? s.value : null, side: vertical ? s.side : null };
    }
    overlay.refresh();
  }

  function finishDrag() {
    const d = state.drag;
    state.drag = null;
    state.snap = null;
    const item = findItem(d.kind, d.id);
    if (item && JSON.stringify(item) !== JSON.stringify(d.before)) {
      pushHistory({ op: "edit", kind: d.kind, id: d.id, before: d.before });
      saveDrawings();
    }
    setGuideMode(state.tool !== "view");
    renderSelectionBar();
    overlay.refresh();
  }

  function cancelDrag() {
    const d = state.drag;
    replaceItem(d.kind, d.id, d.before);
    state.drag = null;
    state.snap = null;
    setGuideMode(state.tool !== "view");
    renderSelectionBar();
    overlay.refresh();
  }

  function deleteSelected() {
    const sel = selectedItem();
    if (!sel) return;
    const list = listOf(sel.kind);
    const index = list.indexOf(sel.item);
    list.splice(index, 1);
    pushHistory({ op: "delete", kind: sel.kind, index, item: clone(sel.item) });
    saveDrawings();
    renderCount();
    select(null);
  }

  // 再点一次同一个标记就去掉
  function markSelected(direction) {
    const sel = selectedItem();
    if (!sel || sel.kind !== "zone") return;
    const before = clone(sel.item);
    if (sel.item.direction === direction) delete sel.item.direction;
    else sel.item.direction = direction;
    pushHistory({ op: "edit", kind: "zone", id: sel.item.id, before });
    saveDrawings();
    renderSelectionBar();
    overlay.refresh();
  }

  // 选中图形的操作条：中枢在框的右上方，笔和段在线的上方；放不下就放到下方
  function renderSelectionBar() {
    const el = $("selection");
    const sel = state.tool === "view" && !state.drag ? selectedItem() : null;
    if (!sel) { el.classList.remove("show"); return; }
    $("sel-id").textContent = sel.item.id;
    for (const btn of el.querySelectorAll("[data-mark]")) {
      btn.hidden = sel.kind !== "zone";
      btn.classList.toggle("on", sel.item.direction === btn.dataset.mark);
    }
    el.classList.add("show");
    placeSelectionBar();
  }

  function placeSelectionBar() {
    const el = $("selection");
    if (!el.classList.contains("show")) return;
    const sel = selectedItem();
    if (!sel) return;
    let frame = null;
    if (sel.kind === "zone") frame = zoneXY(sel.item);
    else {
      const g = lineXY(sel.item);
      if (g) frame = { l: Math.min(g.x1, g.x2), r: Math.max(g.x1, g.x2), t: Math.min(g.y1, g.y2), b: Math.max(g.y1, g.y2) };
    }
    const W = plotWidth(), H = mainHeight();
    const visible = frame && frame.r >= 0 && frame.l <= W && frame.b >= 0 && frame.t <= H;
    el.classList.toggle("off", !visible);
    if (!visible) return;
    const w = el.offsetWidth, h = el.offsetHeight;
    let x = sel.kind === "zone" ? frame.r - w : (frame.l + frame.r - w) / 2;
    let y = frame.t - h - 8;
    if (y < 4) y = frame.b + 8;
    x = clamp(x, 4, Math.max(4, W - w - 4));
    y = clamp(y, 4, Math.max(4, H - h - 4));
    el.style.transform = `translate(${Math.round(x)}px, ${Math.round(y)}px)`;
  }

  // ---------- 指针：画图的点击、选中、拖动 ----------
  // 画图的点击直接听指针事件：图表库会把两下挨得近的点击当成双击吞掉，第二个点就丢了。
  // 拖动选中的图形时在捕获阶段拦下 mousedown，图表库就不会同时拖动图表。
  let pressed = null;
  let blockChartPress = false;
  const local = e => {
    const r = container.getBoundingClientRect();
    return { x: e.clientX - r.left, y: e.clientY - r.top };
  };

  container.addEventListener("pointermove", e => { state.mouse = local(e); }, true);
  container.addEventListener("pointerleave", () => {
    state.mouse = null;
    state.hover = null;
    renderInfo();
    if (!state.drag && state.snap) { state.snap = null; overlay.refresh(); }
  });
  container.addEventListener("pointerdown", e => {
    // 按着 Control 点是右键，交给 contextmenu
    if (e.button !== 0 || e.ctrlKey) return;
    const p = local(e);
    if (state.tool !== "view") { pressed = { ...p, hit: null }; return; }
    const hit = inMain(p) ? hitDrawing(p.x, p.y) : null;
    if (hit && isSelected(hit.kind, hit.id) && startDrag(hit, p)) {
      blockChartPress = true;
      e.stopPropagation();
      pressed = null;
      return;
    }
    pressed = { ...p, hit };
  }, true);
  container.addEventListener("mousedown", e => {
    if (blockChartPress) { e.stopPropagation(); e.preventDefault(); }
  }, true);
  // 图表上右键取消当前的画图操作，不弹网页的右键菜单
  container.addEventListener("contextmenu", e => {
    e.preventDefault();
    cancelCurrent();
  });
  window.addEventListener("pointermove", e => { if (state.drag) moveDrag(local(e)); });
  window.addEventListener("pointerup", e => {
    blockChartPress = false;
    if (state.drag) { finishDrag(); return; }
    if (!pressed) return;
    const p = local(e);
    const moved = Math.hypot(p.x - pressed.x, p.y - pressed.y);
    const hit = pressed.hit;
    pressed = null;
    if (moved > 4) return;
    if (state.tool !== "view") { handleDrawClick(p); return; }
    if (hit) select(hit.kind, hit.id);
    else if (state.selected) select(null);
  });

  // ---------- 存取与撤销 ----------
  function currentDrawings() {
    return state.drawings[state.level] || (state.drawings[state.level] = emptyDrawings());
  }
  const emptyDrawings = () => ({ pens: [], segments: [], zones: [], history: [] });
  const listOf = kind => currentDrawings()[KINDS[kind]];
  const findItem = (kind, id) => listOf(kind).find(x => x.id === id);
  function replaceItem(kind, id, item) {
    const list = listOf(kind);
    const k = list.findIndex(x => x.id === id);
    if (k >= 0) list[k] = clone(item);
  }

  // 删掉后可撤销恢复，编号不复用
  function nextId(kind) {
    const prefix = PREFIX[kind];
    const deleted = currentDrawings().history.filter(h => h && h.op === "delete" && h.kind === kind).map(h => h.item.id);
    const used = [...listOf(kind).map(x => x.id), ...deleted].map(id => Number(String(id).slice(prefix.length)) || 0);
    return `${prefix}${Math.max(0, ...used) + 1}`;
  }

  // 撤销记录：{op: "add" | "edit" | "delete", ...}；旧版只记新增的种类（"pen" 等字符串）
  function pushHistory(entry) {
    const history = currentDrawings().history;
    history.push(entry);
    if (history.length > HISTORY_LIMIT) history.splice(0, history.length - HISTORY_LIMIT);
  }

  function undo() {
    if (state.drag) { cancelDrag(); return; }
    if (state.draft) { state.draft = null; overlay.refresh(); return; }
    const entry = currentDrawings().history.pop();
    if (!entry) return;
    if (typeof entry === "string") {
      if (KINDS[entry]) listOf(entry).pop();
    } else if (entry.op === "add") {
      const list = listOf(entry.kind);
      const k = list.findIndex(x => x.id === entry.id);
      if (k >= 0) list.splice(k, 1);
    } else if (entry.op === "edit") {
      replaceItem(entry.kind, entry.id, entry.before);
    } else if (entry.op === "delete") {
      const list = listOf(entry.kind);
      list.splice(Math.min(entry.index, list.length), 0, clone(entry.item));
    }
    if (state.selected && !findItem(state.selected.kind, state.selected.id)) state.selected = null;
    saveDrawings();
    renderCount();
    renderHint();
    renderSelectionBar();
    overlay.refresh();
  }

  function clearDrawings() {
    const mine = currentDrawings();
    const total = mine.pens.length + mine.segments.length + mine.zones.length;
    if (!total) return;
    if (!window.confirm(`清空${level().label}的 ${total} 个画图？`)) return;
    state.drawings[state.level] = emptyDrawings();
    state.selected = null;
    saveDrawings();
    renderCount();
    renderHint();
    renderSelectionBar();
    overlay.refresh();
  }

  function renderCount() {
    const mine = currentDrawings();
    const total = mine.pens.length + mine.segments.length + mine.zones.length;
    $("count").textContent = total ? String(total) : "";
  }

  const storageKey = key => `tidemark:drawings:${state.payload.symbol}:${key}`;
  function readDrawings(key) {
    try {
      const saved = JSON.parse(localStorage.getItem(storageKey(key)) || "null");
      if (saved && Array.isArray(saved.pens)) return { ...emptyDrawings(), ...saved };
    } catch (_) { /* 读不出就当没有 */ }
    return emptyDrawings();
  }
  function saveDrawings() {
    try { localStorage.setItem(storageKey(state.level), JSON.stringify(currentDrawings())); } catch (_) { /* 存不了不影响画图 */ }
  }

  function bundle() {
    const lv = level();
    const mine = currentDrawings();
    const strip = ({ id, points, created_at }) => ({ id, points, created_at });
    return {
      schema: "tidemark/manual-annotations",
      version: 1,
      chart: {
        symbol: state.payload.symbol,
        name: state.payload.name,
        level: state.level,
        label: lv.label,
        adjustment: lv.adjustment,
        first_bar: state.bars[0] && state.bars[0].t,
        last_bar: state.bars.length ? state.bars[state.bars.length - 1].t : null,
        bar_count: state.bars.length,
        computed_at: state.payload.computed_at,
      },
      exported_at: localStamp(),
      annotations: {
        pens: mine.pens.map(strip),
        segments: mine.segments.map(strip),
        zones: mine.zones.map(({ id, start, end, low, high, direction, created_at }) => ({ id, start, end, low, high, direction: direction || null, created_at })),
      },
    };
  }

  async function exportDrawings() {
    const data = bundle();
    const a = data.annotations;
    if (!a.pens.length && !a.segments.length && !a.zones.length) { toast("这个级别还没有画图"); return; }
    const json = JSON.stringify(data, null, 2);
    const stamp = data.exported_at.slice(0, 16).replace(/[-:]/g, "").replace("T", "-");
    const fileName = `${data.chart.symbol}_${data.chart.level}_画图_${stamp}.json`;
    if (post({ type: "export", fileName, json })) return; // 由 Swift 存文件并复制
    let copied = false;
    try { await navigator.clipboard.writeText(json); copied = true; } catch (_) {
      const area = document.createElement("textarea");
      area.value = json;
      document.body.appendChild(area);
      area.select();
      copied = document.execCommand("copy");
      area.remove();
    }
    const link = document.createElement("a");
    link.href = URL.createObjectURL(new Blob([json], { type: "application/json" }));
    link.download = fileName;
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 1000);
    toast(copied ? `已导出 ${fileName}，并复制到剪贴板` : `已导出 ${fileName}`);
  }

  // ---------- 杂项 ----------
  let toastTimer = null;
  function setStatus(text) {
    const el = $("status");
    el.textContent = text || "";
    el.classList.toggle("show", Boolean(text));
  }

  function toast(text) {
    const el = $("toast");
    el.textContent = text;
    el.classList.add("show");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.classList.remove("show"), 2200);
  }

  for (const btn of document.querySelectorAll("[data-tool]")) btn.addEventListener("click", () => setTool(btn.dataset.tool));
  for (const btn of document.querySelectorAll("[data-action]")) {
    btn.addEventListener("click", () => ({ undo, clear: clearDrawings, export: exportDrawings })[btn.dataset.action]());
  }
  for (const btn of document.querySelectorAll("[data-mark]")) {
    btn.addEventListener("click", () => { markSelected(btn.dataset.mark); btn.blur(); });
  }
  $("sel-delete").addEventListener("click", () => deleteSelected());
  $("recompute").addEventListener("click", () => {
    if (!post({ type: "recompute", symbol: state.payload && state.payload.symbol })) toast("原型里不能重算，接进 tidemark 后可用");
  });

  window.TidemarkChart = { load, updateLevel, setLiveNote, setStructureVisible, setMAVisible, setStatus, toast };
  setMAVisible(true);
  $("toggle-structure").classList.add("on");
  setTool("view");
  if (bridge()) {
    post({ type: "ready" });
  } else {
    // 直接用浏览器打开时（看原型、调样式）读样例数据
    const script = document.createElement("script");
    script.src = "sample/payload.js";
    script.onload = () => { if (window.TIDEMARK_SAMPLE) load(window.TIDEMARK_SAMPLE); };
    script.onerror = () => setStatus("没有样例数据");
    document.body.appendChild(script);
  }
})();
