// 潮痕结构窗口：K 线、均线、成交量、MACD、笔、线段、中枢，以及手画结构与导出。分型不在图上标出。
// 数据由 TidemarkChart.load(payload) 注入（tidemark/structure-view v1）；不在 tidemark 里（直接用浏览器打开）时读 sample/payload.js。
// 与 Swift 的消息：window.webkit.messageHandlers.tidemark.postMessage({type: "ready" | "recompute" | "export", ...})。
(() => {
  "use strict";

  const LW = window.LightweightCharts;
  const LEVELS = ["1d", "30m", "5m"];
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
    zoneFill: "rgba(94,141,199,0.10)",
    zoneLine: "rgba(94,141,199,0.60)",
    user: "#45c4c9",
    userFill: "rgba(69,196,201,0.08)",
  };

  const $ = id => document.getElementById(id);
  const bridge = () => window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.tidemark;
  const post = message => { const b = bridge(); if (b) b.postMessage(message); return Boolean(b); };

  const state = {
    payload: null,
    level: "30m",
    showMA: true,
    showStructure: true,
    tool: "view",
    draft: null,
    drawings: {},
    bars: [],
    index: new Map(),
    precision: 2,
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

  // ---------- 结构与手画图层（画在主图上） ----------
  const xOf = i => chart.timeScale().logicalToCoordinate(i);
  const yOf = p => candles.priceToCoordinate(p);
  const idxOf = t => state.index.get(t);

  function strokePath(ctx, a, b, color, width, dashed) {
    const ia = idxOf(a.t), ib = idxOf(b.t);
    if (ia == null || ib == null) return;
    const x1 = xOf(ia), x2 = xOf(ib), y1 = yOf(a.price), y2 = yOf(b.price);
    if ([x1, x2, y1, y2].some(v => v == null)) return;
    ctx.beginPath();
    ctx.setLineDash(dashed ? [5, 4] : []);
    ctx.strokeStyle = color;
    ctx.lineWidth = width;
    ctx.moveTo(x1, y1);
    ctx.lineTo(x2, y2);
    ctx.stroke();
  }

  function rect(ctx, zone, fill, line, dashed) {
    const ia = idxOf(zone.start), ib = idxOf(zone.end);
    if (ia == null || ib == null) return;
    const x1 = xOf(ia), x2 = xOf(ib), y1 = yOf(zone.high), y2 = yOf(zone.low);
    if ([x1, x2, y1, y2].some(v => v == null)) return;
    ctx.setLineDash(dashed ? [5, 4] : []);
    ctx.fillStyle = fill;
    ctx.fillRect(x1, y1, x2 - x1, y2 - y1);
    ctx.strokeStyle = line;
    ctx.lineWidth = 1;
    ctx.strokeRect(x1 + 0.5, y1 + 0.5, x2 - x1, y2 - y1);
  }

  function level() { return state.payload && state.payload.levels[state.level]; }

  function drawBelow(ctx) {
    const lv = level();
    if (!lv) return;
    if (state.showStructure) for (const z of lv.zones) rect(ctx, z, C.zoneFill, C.zoneLine, !!z.forming);
    for (const z of currentDrawings().zones) rect(ctx, z, C.userFill, C.user, true);
    if (state.draft && state.draft.kind === "zone" && state.draft.b) rect(ctx, zoneFromDraft(state.draft), C.userFill, C.user, true);
  }

  function drawAbove(ctx) {
    const lv = level();
    if (!lv) return;
    if (state.showStructure) {
      for (const p of lv.pens) strokePath(ctx, p.from, p.to, C.pen, 1.3, false);
      for (const s of lv.segments) strokePath(ctx, s.from, s.to, C.segment, 2.2, !s.completed);
    }
    const mine = currentDrawings();
    for (const p of mine.pens) strokePath(ctx, toPath(p.points[0]), toPath(p.points[1]), C.user, 1.6, true);
    for (const s of mine.segments) strokePath(ctx, toPath(s.points[0]), toPath(s.points[1]), C.user, 2.6, true);
    const d = state.draft;
    if (d && d.kind !== "zone" && d.b) strokePath(ctx, toPath(d.a), toPath(d.b), C.user, d.kind === "segment" ? 2.6 : 1.6, true);
  }

  const toPath = point => ({ t: point.time, price: point.value });

  const overlay = {
    _request: null,
    _views: [
      { zOrder: () => "bottom", renderer: () => ({ draw: target => target.useMediaCoordinateSpace(({ context }) => drawBelow(context)) }) },
      { zOrder: () => "top", renderer: () => ({ draw: target => target.useMediaCoordinateSpace(({ context }) => drawAbove(context)) }) },
    ],
    attached({ requestUpdate }) { this._request = requestUpdate; },
    detached() { this._request = null; },
    updateAllViews() {},
    paneViews() { return this._views; },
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
    state.bars = lv.bars.map(([t, open, high, low, close, vol]) => ({ t, time: toEpoch(t), open, high, low, close, vol }));
    state.index = new Map(state.bars.map((b, i) => [b.t, i]));

    chart.applyOptions({ timeScale: { timeVisible: key !== "1d", secondsVisible: false } });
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

    setStatus(lv.error ? `${lv.label || key}：${lv.error}` : null);

    const n = state.bars.length;
    const span = key === "1d" ? 220 : 180;
    chart.timeScale().setVisibleLogicalRange({ from: Math.max(0, n - span), to: n + 4 });

    for (const btn of $("levels").children) btn.setAttribute("aria-selected", String(btn.dataset.level === key));
    renderMeta();
    renderLegend(n - 1);
    renderCount();
    overlay.refresh();
  }

  function renderHeader() {
    const p = state.payload;
    $("name").textContent = p.name || p.symbol;
    $("code").textContent = p.symbol.replace(/^(sh|sz|bj)/i, "");
    document.title = `${p.name || p.symbol} · 结构`;
    const withBars = LEVELS.map(k => p.levels[k] && p.levels[k].bars).find(bars => bars && bars.length >= 2);
    const source = withBars || null;
    $("price").textContent = "";
    $("chg").textContent = "";
    if (source) {
      const last = source[source.length - 1][4], prev = source[source.length - 2][4];
      const change = last / prev - 1;
      $("price").textContent = price(last);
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
    const forming = (lv.zones || []).some(z => z.forming) ? " · 虚线框是中枢候选：三笔重叠，等同向出中枢" : "";
    $("meta").textContent = `${adj} · 计算于 ${state.payload.computed_at || "—"}${forming}`;
  }

  function renderLegend(i) {
    const b = state.bars[i];
    if (!b) { $("legend").textContent = ""; return; }
    const prev = state.bars[i - 1];
    const change = prev ? b.close / prev.close - 1 : null;
    const dir = b.close >= b.open ? "up" : "down";
    const lv = level();
    const maRow = state.showMA
      ? `<div class="row">${MA_PERIODS.map(n => `<span class="ma${n}">MA${n} ${price(lv.ma && lv.ma[n] ? lv.ma[n][i] : null)}</span>`).join("")}</div>`
      : "";
    $("legend").innerHTML =
      `<div class="row"><span class="t">${b.t}</span>` +
      `<span><b>开</b><span class="${dir}">${price(b.open)}</span></span>` +
      `<span><b>高</b><span class="${dir}">${price(b.high)}</span></span>` +
      `<span><b>低</b><span class="${dir}">${price(b.low)}</span></span>` +
      `<span><b>收</b><span class="${dir}">${price(b.close)}</span></span>` +
      (change == null ? "" : `<span class="${change >= 0 ? "up" : "down"}">${pct(change)}</span>`) +
      `<span><b>量</b>${volume(b.vol)}</span></div>` + maRow;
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
    if (e.key === "Escape") { setTool("view"); return; }
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "z") { e.preventDefault(); undo(); }
  });
  document.addEventListener("keyup", e => { if (e.key === "CapsLock") syncCapsLock(e); });
  document.addEventListener("mousemove", syncCapsLock, { passive: true });
  document.addEventListener("mousedown", syncCapsLock, { passive: true });

  // ---------- 十字线与图例 ----------
  chart.subscribeCrosshairMove(param => {
    const i = param.logical == null ? null : Math.round(param.logical);
    state.hover = i != null && i >= 0 && i < state.bars.length ? i : null;
    renderLegend(state.hover ?? state.bars.length - 1);
    if (state.draft && param.point && param.paneIndex === 0) {
      state.draft.b = pointAt(param);
      overlay.refresh();
    }
  });

  // ---------- 画图 ----------
  const HINTS = {
    pen: "画笔：点起点，再点终点（吸附到 K 线高低点）· Esc 取消",
    segment: "画线段：点起点，再点终点（吸附到 K 线高低点）· Esc 取消",
    zone: "画中枢：点一个角，再点对角 · Esc 取消",
  };

  function setTool(tool) {
    state.tool = tool;
    state.draft = null;
    for (const btn of document.querySelectorAll("[data-tool]")) btn.classList.toggle("active", btn.dataset.tool === tool);
    const drawing = tool !== "view";
    container.classList.toggle("drawing", drawing);
    chart.applyOptions({ handleScroll: { pressedMouseMove: !drawing } });
    $("hint").textContent = HINTS[tool] || "";
    $("hint").classList.toggle("show", drawing);
    overlay.refresh();
  }

  function pointAt(param) {
    const i = Math.max(0, Math.min(state.bars.length - 1, Math.round(param.logical)));
    const bar = state.bars[i];
    const cursor = candles.coordinateToPrice(param.point.y);
    const snapToBar = state.tool === "pen" || state.tool === "segment";
    const value = snapToBar ? (cursor >= (bar.high + bar.low) / 2 ? bar.high : bar.low) : cursor;
    return { time: bar.t, value: Number(value.toFixed(state.precision)) };
  }

  function zoneFromDraft(d) {
    const ia = idxOf(d.a.time), ib = idxOf(d.b.time);
    const [start, end] = ia <= ib ? [d.a.time, d.b.time] : [d.b.time, d.a.time];
    return { start, end, low: Math.min(d.a.value, d.b.value), high: Math.max(d.a.value, d.b.value) };
  }

  function handleDrawClick(param) {
    if (state.tool === "view" || !param.point || param.paneIndex !== 0 || param.logical == null) return;
    const point = pointAt(param);
    if (!state.draft) {
      state.draft = { kind: state.tool, a: point, b: null };
      overlay.refresh();
      return;
    }
    const d = { ...state.draft, b: point };
    state.draft = null;
    if (d.a.time === d.b.time && d.kind !== "zone") { overlay.refresh(); return; }
    const mine = currentDrawings();
    const now = localStamp();
    if (d.kind === "pen") mine.pens.push({ id: nextId("MB", mine.pens), points: [d.a, d.b], created_at: now });
    if (d.kind === "segment") mine.segments.push({ id: nextId("ML", mine.segments), points: [d.a, d.b], created_at: now });
    if (d.kind === "zone") mine.zones.push({ id: nextId("MZ", mine.zones), ...zoneFromDraft(d), created_at: now });
    mine.history.push(d.kind);
    saveDrawings();
    renderCount();
    overlay.refresh();
  }

  // 画图的点击直接听指针事件：图表库会把两下挨得近的点击当成双击吞掉，第二个点就丢了
  let pressed = null;
  container.addEventListener("pointerdown", e => {
    if (state.tool === "view" || e.button !== 0) return;
    pressed = { x: e.clientX, y: e.clientY };
  });
  container.addEventListener("pointerup", e => {
    if (!pressed || state.tool === "view") return;
    const moved = Math.hypot(e.clientX - pressed.x, e.clientY - pressed.y);
    pressed = null;
    if (moved > 4) return;
    const box = container.getBoundingClientRect();
    const point = { x: e.clientX - box.left, y: e.clientY - box.top };
    const inMainPane = point.y >= 0 && point.y <= chart.panes()[0].getHeight() && point.x <= chart.timeScale().width();
    handleDrawClick({ point, paneIndex: inMainPane ? 0 : -1, logical: chart.timeScale().coordinateToLogical(point.x) });
  });

  function nextId(prefix, list) {
    const used = list.map(x => Number(String(x.id).slice(prefix.length)) || 0);
    return `${prefix}${Math.max(0, ...used) + 1}`;
  }

  function currentDrawings() {
    return state.drawings[state.level] || (state.drawings[state.level] = emptyDrawings());
  }
  const emptyDrawings = () => ({ pens: [], segments: [], zones: [], history: [] });

  function undo() {
    if (state.draft) { state.draft = null; overlay.refresh(); return; }
    const mine = currentDrawings();
    const kind = mine.history.pop();
    if (!kind) return;
    ({ pen: mine.pens, segment: mine.segments, zone: mine.zones })[kind].pop();
    saveDrawings();
    renderCount();
    overlay.refresh();
  }

  function clearDrawings() {
    const mine = currentDrawings();
    const total = mine.pens.length + mine.segments.length + mine.zones.length;
    if (!total) return;
    if (!window.confirm(`清空${level().label}的 ${total} 个画图？`)) return;
    state.drawings[state.level] = emptyDrawings();
    saveDrawings();
    renderCount();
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
        zones: mine.zones.map(({ id, start, end, low, high, created_at }) => ({ id, start, end, low, high, created_at })),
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
  $("recompute").addEventListener("click", () => {
    if (!post({ type: "recompute", symbol: state.payload && state.payload.symbol })) toast("原型里不能重算，接进 tidemark 后可用");
  });

  window.TidemarkChart = { load, setStructureVisible, setMAVisible, setStatus, toast };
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
