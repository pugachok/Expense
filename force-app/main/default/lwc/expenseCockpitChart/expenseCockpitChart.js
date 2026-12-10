import { LightningElement, api } from 'lwc';
import { formatCompact, formatMoney, formatShortDate, formatWeekdayDate, parseDate } from 'c/expenseCockpitFormat';

const HEIGHT = 240;
const PAD = { top: 22, right: 52, bottom: 28, left: 6 };
const BAR_BAND = 0.26;
const DEFAULT_WIDTH = 640;

/** 1, 2, 2.5 or 5 x 10^n, at least `raw`. */
function niceStep(raw) {
    if (!(raw > 0)) {
        return 1;
    }
    const power = Math.pow(10, Math.floor(Math.log10(raw)));
    const fraction = raw / power;
    const nice = fraction <= 1 ? 1 : fraction <= 2 ? 2 : fraction <= 2.5 ? 2.5 : fraction <= 5 ? 5 : 10;
    return nice * power;
}

function round(n) {
    return Math.round(n * 100) / 100;
}

/** Smooth path through points with increasing x that never overshoots (monotone cubic, Fritsch–Carlson). */
function monotonePath(points) {
    const n = points.length;
    if (n === 0) {
        return '';
    }
    if (n === 1) {
        return `M${round(points[0][0])},${round(points[0][1])}`;
    }
    const slopes = [];
    for (let i = 0; i < n - 1; i++) {
        const dx = points[i + 1][0] - points[i][0];
        slopes.push(dx === 0 ? 0 : (points[i + 1][1] - points[i][1]) / dx);
    }
    const tangents = new Array(n);
    tangents[0] = slopes[0];
    tangents[n - 1] = slopes[n - 2];
    for (let i = 1; i < n - 1; i++) {
        tangents[i] = slopes[i - 1] * slopes[i] <= 0 ? 0 : (slopes[i - 1] + slopes[i]) / 2;
    }
    for (let i = 0; i < n - 1; i++) {
        if (slopes[i] === 0) {
            tangents[i] = 0;
            tangents[i + 1] = 0;
        } else {
            const a = tangents[i] / slopes[i];
            const b = tangents[i + 1] / slopes[i];
            const s = a * a + b * b;
            if (s > 9) {
                const tau = 3 / Math.sqrt(s);
                tangents[i] = tau * a * slopes[i];
                tangents[i + 1] = tau * b * slopes[i];
            }
        }
    }
    let d = `M${round(points[0][0])},${round(points[0][1])}`;
    for (let i = 0; i < n - 1; i++) {
        const [x0, y0] = points[i];
        const [x1, y1] = points[i + 1];
        const h = (x1 - x0) / 3;
        d += ` C${round(x0 + h)},${round(y0 + tangents[i] * h)} ${round(x1 - h)},${round(y1 - tangents[i + 1] * h)} ${round(x1)},${round(y1)}`;
    }
    return d;
}

/**
 * Cumulative spending by day (smooth line, soft fill, daily bars) against an even-pace line from 0 to the income at
 * the period end. Hover, tap or arrow keys show one day's numbers. Pure SVG, sized to its container.
 */
export default class ExpenseCockpitChart extends LightningElement {
    /** ExpenseCockpitController.DayPoint list. */
    @api days = [];
    /** Money spread evenly over the period by the even-pace line: the cockpit passes income - net savings. */
    @api income = 0;
    /** Day of the period for the current period (today marker); empty otherwise. */
    @api todayDay;
    /** 'current', 'past' or 'future'. */
    @api state;
    @api currencyCode;
    /** Changes per period, so the line draws in again. */
    @api periodKey;
    @api endEstimated = false;

    width = DEFAULT_WIDTH;
    hoverDay = null;

    _observer;
    _modelDeps;
    _model;

    renderedCallback() {
        if (this._observer !== undefined) {
            return;
        }
        const wrap = this.template.querySelector('.chart-wrap');
        if (!wrap) {
            return;
        }
        if (typeof ResizeObserver === 'function') {
            this._observer = new ResizeObserver((entries) => {
                const w = Math.round(entries[0].contentRect.width);
                if (w > 0 && w !== this.width) {
                    this.width = w;
                }
            });
            this._observer.observe(wrap);
        } else {
            this._observer = null;
            const w = Math.round(wrap.getBoundingClientRect().width);
            if (w > 0) {
                this.width = w;
            }
        }
    }

    disconnectedCallback() {
        if (this._observer) {
            this._observer.disconnect();
        }
        this._observer = undefined;
    }

    get model() {
        const deps = [this.days, this.income, this.todayDay, this.state, this.width];
        if (!this._modelDeps || deps.some((d, i) => d !== this._modelDeps[i])) {
            this._modelDeps = deps;
            this._model = this.computeModel();
        }
        return this._model;
    }

    computeModel() {
        const days = Array.isArray(this.days) ? this.days : [];
        const total = Math.max(days.length, 1);
        const width = Math.max(this.width, 240);
        const plotL = PAD.left;
        const plotR = width - PAD.right;
        const plotT = PAD.top;
        const plotB = HEIGHT - PAD.bottom;
        const plotW = plotR - plotL;
        const plotH = plotB - plotT;
        const income = Math.max(0, Number(this.income) || 0);

        const cumulative = days.map((d) => Number(d.cumulative) || 0);
        const amounts = days.map((d) => Number(d.amount) || 0);
        const maxCum = cumulative.length ? Math.max(...cumulative) : 0;
        const maxDaily = amounts.length ? Math.max(...amounts) : 0;
        let lastNonZero = 0;
        amounts.forEach((a, i) => {
            if (a !== 0) {
                lastNonZero = i + 1;
            }
        });

        let lastDrawn;
        if (this.state === 'past') {
            lastDrawn = days.length;
        } else if (this.state === 'future') {
            lastDrawn = 0;
        } else {
            lastDrawn = Math.min(days.length, Math.max(Number(this.todayDay) || 0, lastNonZero));
        }

        const rawMax = Math.max(income, maxCum, 1) * 1.08;
        const step = niceStep(rawMax / 3);
        const yMax = Math.ceil(rawMax / step) * step;
        const x = (i) => plotL + (i / total) * plotW;
        const y = (v) => plotB - (v / yMax) * plotH;

        const points = [[x(0), y(0)]];
        for (let n = 1; n <= lastDrawn; n++) {
            points.push([x(n), y(cumulative[n - 1])]);
        }
        const linePath = lastDrawn > 0 ? monotonePath(points) : '';
        const areaPath = lastDrawn > 0 ? `${linePath} L${round(x(lastDrawn))},${plotB} L${round(x(0))},${plotB} Z` : '';

        const grid = [];
        for (let v = 0; v <= yMax + step / 2; v += step) {
            grid.push({ key: `g${v}`, y: round(y(v)), labelY: round(y(v) + 4), label: v === 0 ? '0' : formatCompact(v) });
        }

        const barWidth = Math.max(2, Math.min(14, (plotW / total) * 0.56));
        const bars = [];
        days.forEach((d, i) => {
            const a = amounts[i];
            if (a <= 0 || maxDaily <= 0) {
                return;
            }
            const h = Math.max(2, (a / maxDaily) * plotH * BAR_BAND);
            bars.push({
                key: `b${i}`,
                day: i + 1,
                x: round(x(i + 0.5) - barWidth / 2),
                y: round(plotB - h),
                width: round(barWidth),
                height: round(h)
            });
        });

        const labelDays = [...new Set([1, Math.ceil(total / 2), total])].filter((n) => n >= 1 && n <= days.length);
        const xLabels = labelDays.map((n, idx) => {
            const date = parseDate(days[n - 1].day);
            let anchor = 'middle';
            let lx = x(n - 0.5);
            if (idx === 0) {
                anchor = 'start';
                lx = plotL;
            } else if (n === total) {
                anchor = 'end';
                lx = plotR;
            }
            const estimated = n === total && this.endEstimated;
            return {
                key: `x${n}`,
                x: round(lx),
                y: HEIGHT - 8,
                anchor,
                text: `${estimated ? '≈ ' : ''}${formatShortDate(date)}`
            };
        });

        const hasToday = this.state === 'current' && Number(this.todayDay) > 0;
        const todayX = hasToday ? round(x(Number(this.todayDay))) : 0;

        return {
            width,
            total,
            plotL,
            plotR,
            plotT,
            plotB,
            plotW,
            income,
            maxCum,
            lastDrawn,
            x,
            y,
            linePath,
            areaPath,
            pacePath: income > 0 ? `M${round(x(0))},${round(y(0))} L${round(x(total))},${round(y(income))}` : '',
            grid,
            bars,
            xLabels,
            hasToday,
            todayX,
            todayLabelX: round(Math.min(todayX, plotR - 16)),
            endX: round(x(lastDrawn)),
            endY: round(y(lastDrawn > 0 ? cumulative[lastDrawn - 1] : 0))
        };
    }

    // ---- template bindings ----

    get viewBox() {
        return `0 0 ${this.model.width} ${HEIGHT}`;
    }

    get svgHeight() {
        return HEIGHT;
    }

    get grid() {
        return this.model.grid;
    }

    get gridLabelX() {
        return this.model.width - 4;
    }

    get gridX1() {
        return this.model.plotL;
    }

    get gridX2() {
        return this.model.plotR;
    }

    get bars() {
        const hover = this.hoverDay;
        return this.model.bars.map((b) => ({ ...b, cls: b.day === hover ? 'bar is-active' : 'bar' }));
    }

    get xLabels() {
        return this.model.xLabels;
    }

    get pacePath() {
        return this.model.pacePath;
    }

    get hasLine() {
        return !!this.model.linePath;
    }

    /** One-item list keyed by period: a new period re-creates the paths and replays the draw-in animation. */
    get lineLayers() {
        if (!this.model.linePath) {
            return [];
        }
        return [{ key: `line-${this.periodKey || 'p'}`, line: this.model.linePath, area: this.model.areaPath }];
    }

    get hasToday() {
        return this.model.hasToday;
    }

    get todayX() {
        return this.model.todayX;
    }

    get todayLabelX() {
        return this.model.todayLabelX;
    }

    get todayTop() {
        return this.model.plotT - 4;
    }

    get todayLabelY() {
        return this.model.plotT - 9;
    }

    get plotBottom() {
        return this.model.plotB;
    }

    get endX() {
        return this.model.endX;
    }

    get endY() {
        return this.model.endY;
    }

    get showEndDot() {
        return this.hasLine && !this.hoverDay;
    }

    get emptyMessage() {
        if (this.state === 'future') {
            return 'This period has not started yet';
        }
        return this.model.maxCum > 0 ? null : 'No expenses yet';
    }

    get ariaLabel() {
        const m = this.model;
        const days = Array.isArray(this.days) ? this.days : [];
        if (!m.lastDrawn || !days.length) {
            return 'Spending pace chart: no spending yet';
        }
        const spent = days[m.lastDrawn - 1].cumulative;
        const pace = (m.income * m.lastDrawn) / m.total;
        return `Spending pace: ${formatMoney(spent, this.currencyCode)} spent by day ${m.lastDrawn} of ${m.total}; an even pace would be ${formatMoney(pace, this.currencyCode)}. Use the arrow keys to inspect days.`;
    }

    // ---- hover / tooltip ----

    get hover() {
        const n = this.hoverDay;
        const days = Array.isArray(this.days) ? this.days : [];
        if (!n || n > days.length) {
            return null;
        }
        const m = this.model;
        const point = days[n - 1];
        const drawn = n <= m.lastDrawn;
        const gx = round(m.x(n));
        const cum = Number(point.cumulative) || 0;
        const amount = Number(point.amount) || 0;
        const count = point.count || 0;
        const flip = gx > m.width * 0.6;
        const today = parseDate(point.day);
        return {
            x: gx,
            y: round(m.y(cum)),
            drawn,
            title: formatWeekdayDate(today),
            dayLabel: `Day ${n} of ${m.total}`,
            spent: amount > 0 ? formatMoney(amount, this.currencyCode) : '—',
            countText: count ? `${count} ${count === 1 ? 'expense' : 'expenses'}` : 'No expenses',
            total: formatMoney(cum, this.currencyCode),
            pace: m.income > 0 ? formatMoney((m.income * n) / m.total, this.currencyCode) : null,
            style: flip ? `left:${gx - 12}px;transform:translateX(-100%);` : `left:${gx + 12}px;`
        };
    }

    get hasHover() {
        return !!this.hover;
    }

    handlePointer(event) {
        const svg = this.template.querySelector('.chart-main');
        if (!svg) {
            return;
        }
        const rect = svg.getBoundingClientRect();
        const m = this.model;
        const scale = rect.width > 0 ? m.width / rect.width : 1;
        const px = (event.clientX - rect.left) * scale;
        const n = Math.ceil(((px - m.plotL) / m.plotW) * m.total);
        this.hoverDay = Math.max(1, Math.min(m.total, n || 1));
    }

    handleLeave() {
        this.hoverDay = null;
    }

    handleKeydown(event) {
        const m = this.model;
        let n = this.hoverDay || (m.lastDrawn || 1);
        if (event.key === 'ArrowRight') {
            n = Math.min(m.total, (this.hoverDay ? n + 1 : n));
        } else if (event.key === 'ArrowLeft') {
            n = Math.max(1, (this.hoverDay ? n - 1 : n));
        } else if (event.key === 'Escape') {
            this.hoverDay = null;
            return;
        } else {
            return;
        }
        event.preventDefault();
        this.hoverDay = n;
    }
}
