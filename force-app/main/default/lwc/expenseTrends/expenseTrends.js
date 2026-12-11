import { LightningElement, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { refreshApex } from '@salesforce/apex';
import { subscribe, unsubscribe, MessageContext, APPLICATION_SCOPE } from 'lightning/messageService';
import EXPENSE_EVENTS from '@salesforce/messageChannel/ExpenseEvents__c';
import getTrends from '@salesforce/apex/ExpenseTrendsController.getTrends';
import { formatCompact, formatMoney, formatNumber, formatShortDate, hexToRgba, parseDate } from 'c/expenseCockpitFormat';

const PERIOD_OBJECT = 'Accounting_for_Expenses_and_Income__c';
/** ExpenseEvents__c message types that change what the trends show. */
const REFRESH_TYPES = new Set(['expenseCreated', 'periodCreated', 'savingCreated']);
const RANGES = [6, 12, 24];
const DEFAULT_RANGE = 12;
const TOP_CATEGORIES = 6;
const OTHER_KEY = '__other';
const OTHER_COLOR = '#CBD5E1';
const NARROW_WIDTH = 640;
const MINUS = '−';

const HEIGHT = 260;
const PAD = { top: 26, right: 44, bottom: 36, left: 4 };
const DEFAULT_WIDTH = 640;
const SPARK_W = 72;
const SPARK_H = 24;

function errorMessage(error) {
    if (!error) {
        return undefined;
    }
    if (Array.isArray(error.body)) {
        return error.body.map((e) => e.message).join(', ');
    }
    if (error.body && typeof error.body.message === 'string') {
        return error.body.message;
    }
    return error.message || 'Unknown error';
}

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

function num(value) {
    return Number(value) || 0;
}

function percentOf(value, baseline) {
    return baseline ? Math.round(((value - baseline) * 100) / Math.abs(baseline)) : null;
}

/** Trend badge: spending down is good (green), up is bad (red). */
function trendBadge(trend, percent) {
    if (trend === 'up') {
        return { cls: 'trend trend-up', arrow: '▲', text: `${Math.abs(percent)}%`, title: `${percent}% above the average of the periods before` };
    }
    if (trend === 'down') {
        return { cls: 'trend trend-down', arrow: '▼', text: `${Math.abs(percent)}%`, title: `${Math.abs(percent)}% below the average of the periods before` };
    }
    if (trend === 'same') {
        return { cls: 'trend trend-same', arrow: '=', text: '0%', title: 'Same as the average of the periods before' };
    }
    if (trend === 'new') {
        return { cls: 'trend trend-up', arrow: '▲', text: 'new', title: 'Nothing spent in the periods before' };
    }
    return { cls: 'trend trend-none', arrow: '', text: '—', title: 'Not enough complete periods to compare' };
}

/**
 * Trends: spending over the last 6 / 12 / 24 accounting periods (Expenses app "Trends" tab).
 * One Apex call (ExpenseTrendsController.getTrends) per range; refreshes when the Quick Expense form publishes on
 * ExpenseEvents__c. KPI strip, a stacked bar chart by category (tap a bar for its breakdown) and a category table
 * (tap a category to chart it alone against its average). Pure SVG, all chart text inside the SVG.
 */
export default class ExpenseTrends extends NavigationMixin(LightningElement) {
    periodCount = DEFAULT_RANGE;
    data;
    error;
    loaded = false;
    switching = false;
    /** Index into data.periods of the tapped bar; null = none. */
    selectedIndex = null;
    /** CategoryTrend.value shown alone in the chart; null = all categories. */
    selectedCategory = null;
    chartWidth = DEFAULT_WIDTH;
    containerWidth;

    wiredResult;
    subscription;
    _observer;
    _observedWrap;
    _modelDeps;
    _model;

    @wire(MessageContext)
    messageContext;

    @wire(getTrends, { periodCount: '$periodCount' })
    wiredTrends(result) {
        this.wiredResult = result;
        const { data, error } = result;
        if (data) {
            this.data = data;
            this.error = undefined;
            this.loaded = true;
            this.switching = false;
            const count = data.periods ? data.periods.length : 0;
            if (this.selectedIndex !== null && this.selectedIndex >= count) {
                this.selectedIndex = null;
            }
            if (this.selectedCategory !== null && !(data.categories || []).some((c) => c.value === this.selectedCategory)) {
                this.selectedCategory = null;
            }
        } else if (error) {
            this.error = error;
            this.loaded = true;
            this.switching = false;
        }
    }

    connectedCallback() {
        if (!this.subscription) {
            this.subscription = subscribe(this.messageContext, EXPENSE_EVENTS, (message) => this.handleExpenseEvent(message), {
                scope: APPLICATION_SCOPE
            });
        }
    }

    disconnectedCallback() {
        unsubscribe(this.subscription);
        this.subscription = undefined;
        if (this._observer) {
            this._observer.disconnect();
        }
        this._observer = undefined;
    }

    renderedCallback() {
        const root = this.template.querySelector('.trends');
        const wrap = this.template.querySelector('.chart-wrap');
        if (!root || !wrap || this._observedWrap === wrap) {
            return;
        }
        if (this._observer) {
            this._observer.disconnect();
        }
        this._observedWrap = wrap;
        if (typeof ResizeObserver === 'function') {
            this._observer = new ResizeObserver((entries) => {
                entries.forEach((entry) => {
                    const w = Math.round(entry.contentRect.width);
                    if (w <= 0) {
                        return;
                    }
                    if (entry.target === wrap && w !== this.chartWidth) {
                        this.chartWidth = w;
                    } else if (entry.target === root && w !== this.containerWidth) {
                        this.containerWidth = w;
                    }
                });
            });
            this._observer.observe(root);
            this._observer.observe(wrap);
        } else {
            this.chartWidth = Math.round(wrap.getBoundingClientRect().width) || DEFAULT_WIDTH;
            this.containerWidth = Math.round(root.getBoundingClientRect().width) || undefined;
        }
    }

    handleExpenseEvent(message) {
        if (!message || !this.wiredResult) {
            return;
        }
        if (message.type && !REFRESH_TYPES.has(message.type)) {
            return;
        }
        refreshApex(this.wiredResult);
    }

    // ---------- page state ----------

    get isNarrow() {
        return this.containerWidth !== undefined && this.containerWidth < NARROW_WIDTH;
    }

    get rootClass() {
        let cls = 'trends';
        if (this.isNarrow) {
            cls += ' is-narrow';
        }
        if (this.switching) {
            cls += ' is-switching';
        }
        return cls;
    }

    get showSkeleton() {
        return !this.loaded && !this.data;
    }

    get showError() {
        return !!this.error && !this.data;
    }

    get inlineError() {
        return this.error && this.data ? errorMessage(this.error) : undefined;
    }

    get errorText() {
        return errorMessage(this.error);
    }

    get noPeriods() {
        return !!this.data && !this.data.hasPeriods;
    }

    get showTrends() {
        return !!this.data && this.data.hasPeriods;
    }

    get iso() {
        return this.data ? this.data.currencyIsoCode : undefined;
    }

    get periods() {
        return (this.data && this.data.periods) || [];
    }

    get categories() {
        return (this.data && this.data.categories) || [];
    }

    get summary() {
        return (this.data && this.data.summary) || {};
    }

    get rangeOptions() {
        return RANGES.map((value) => ({
            value,
            label: String(value),
            cls: value === this.periodCount ? 'xp-chip range-chip xp-chip-selected' : 'xp-chip range-chip',
            pressed: value === this.periodCount ? 'true' : 'false'
        }));
    }

    get subtitle() {
        const count = this.periods.length;
        const first = this.periods[0];
        const last = this.periods[count - 1];
        if (!first) {
            return '';
        }
        const range = count > 1 ? `${first.name} – ${last.name}` : last.name;
        return `${range} · ${count} ${count === 1 ? 'period' : 'periods'}`;
    }

    handleRange(event) {
        const value = Number(event.currentTarget.dataset.value);
        if (!value || value === this.periodCount) {
            return;
        }
        this.switching = true;
        this.selectedIndex = null;
        this.periodCount = value;
    }

    handleRetry() {
        this.error = undefined;
        if (this.wiredResult) {
            this.loaded = false;
            refreshApex(this.wiredResult).finally(() => {
                this.loaded = true;
            });
        }
    }

    handleOpenPeriods() {
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: PERIOD_OBJECT, actionName: 'list' },
            state: { filterName: 'Recent' }
        });
    }

    // ---------- KPIs ----------

    get kpis() {
        const s = this.summary;
        const iso = this.iso;
        const complete = s.completeCount || 0;
        const list = [];

        list.push({
            key: 'avg',
            label: 'Average per period',
            value: s.averageSpend !== undefined && s.averageSpend !== null ? formatNumber(s.averageSpend, iso) : '—',
            unit: s.averageSpend !== undefined && s.averageSpend !== null ? iso : '',
            sub: complete ? `${complete} complete ${complete === 1 ? 'period' : 'periods'}` : 'No complete period yet',
            subCls: 'kpi-sub'
        });

        const current = s.current;
        if (current) {
            const avg = num(s.averageSpend);
            list.push({
                key: 'current',
                label: 'This period so far',
                value: formatNumber(current.total, iso),
                unit: iso,
                sub: avg > 0 ? `${Math.round((num(current.total) * 100) / avg)}% of the average` : current.name,
                subCls: 'kpi-sub'
            });
        }

        if (s.mostExpensive) {
            const diff = s.averageSpend ? percentOf(num(s.mostExpensive.total), num(s.averageSpend)) : null;
            list.push({
                key: 'max',
                label: 'Most expensive',
                value: formatNumber(s.mostExpensive.total, iso),
                unit: iso,
                sub: diff ? `${s.mostExpensive.name} · +${diff}% vs avg` : s.mostExpensive.name,
                subCls: 'kpi-sub'
            });
        }

        const yoy = s.yearOverYear;
        if (yoy && yoy.percentChange !== undefined && yoy.percentChange !== null) {
            const p = yoy.percentChange;
            list.push({
                key: 'yoy',
                label: 'Year over year',
                value: `${p > 0 ? '+' : p < 0 ? MINUS : ''}${Math.abs(p)}%`,
                unit: '',
                valueCls: p > 0 ? 'kpi-value is-up' : p < 0 ? 'kpi-value is-down' : 'kpi-value',
                sub: `Last ${yoy.periods} periods ${formatCompact(yoy.lastYearTotal)} vs ${formatCompact(yoy.previousYearTotal)}`,
                title: `${yoy.lastYearFrom} – ${yoy.lastYearTo}: ${formatMoney(yoy.lastYearTotal, iso)}\n${yoy.previousYearFrom} – ${yoy.previousYearTo}: ${formatMoney(yoy.previousYearTotal, iso)}`,
                subCls: 'kpi-sub'
            });
        } else {
            list.push({
                key: 'yoy',
                label: 'Year over year',
                value: '—',
                unit: '',
                sub: 'Needs 24 complete periods',
                subCls: 'kpi-sub'
            });
        }
        return list.map((k) => ({ ...k, valueCls: k.valueCls || 'kpi-value', title: k.title || '' }));
    }

    // ---------- chart ----------

    /** Top categories shown as own segments; the rest go into "Other". */
    get topCategories() {
        return this.categories.slice(0, TOP_CATEGORIES);
    }

    get focusCategory() {
        return this.selectedCategory === null ? null : this.categories.find((c) => c.value === this.selectedCategory) || null;
    }

    get isCategoryMode() {
        return !!this.focusCategory;
    }

    get model() {
        const deps = [this.data, this.chartWidth, this.selectedCategory];
        if (!this._modelDeps || deps.some((d, i) => d !== this._modelDeps[i])) {
            this._modelDeps = deps;
            this._model = this.computeModel();
        }
        return this._model;
    }

    computeModel() {
        const periods = this.periods;
        const n = Math.max(periods.length, 1);
        const width = Math.max(this.chartWidth || DEFAULT_WIDTH, 260);
        const plotL = PAD.left;
        const plotR = width - PAD.right;
        const plotT = PAD.top;
        const plotB = HEIGHT - PAD.bottom;
        const plotW = plotR - plotL;
        const plotH = plotB - plotT;
        const focus = this.focusCategory;

        // Stacks: one list of { key, color, value } per period, bottom first.
        const stacks = periods.map((p, i) => {
            if (focus) {
                return [{ key: focus.value, label: focus.label, color: focus.color, value: num(focus.series[i]) }];
            }
            const segments = this.topCategories.map((c) => ({ key: c.value, label: c.label, color: c.color, value: num(c.series[i]) }));
            const topSum = segments.reduce((sum, s) => sum + s.value, 0);
            const other = Math.max(0, num(p.total) - topSum);
            if (other > 0.5) {
                segments.push({ key: OTHER_KEY, label: 'Other', color: OTHER_COLOR, value: other });
            }
            return segments;
        });
        const totals = stacks.map((segments) => segments.reduce((sum, s) => sum + s.value, 0));
        const average = focus ? num(focus.average) : num(this.summary.averageSpend);

        const rawMax = Math.max(...totals, average, 1) * 1.1;
        const step = niceStep(rawMax / 3);
        const yMax = Math.ceil(rawMax / step) * step;
        const y = (v) => plotB - (v / yMax) * plotH;
        const slot = plotW / n;
        const barWidth = Math.max(4, Math.min(46, slot * 0.62));
        const xCenter = (i) => plotL + slot * (i + 0.5);

        const bars = periods.map((p, i) => {
            const cx = xCenter(i);
            const x = round(cx - barWidth / 2);
            let base = plotB;
            const rects = [];
            stacks[i].forEach((s) => {
                if (s.value <= 0) {
                    return;
                }
                const h = Math.max(1, (s.value / yMax) * plotH);
                rects.push({ key: `${i}-${s.key}`, x, y: round(base - h), width: round(barWidth), height: round(h), fill: s.color });
                base -= h;
            });
            return {
                index: i,
                key: `bar-${p.id}`,
                isCurrent: p.isCurrent,
                total: totals[i],
                rects,
                top: round(base),
                x,
                cx: round(cx),
                width: round(barWidth),
                hitX: round(plotL + slot * i),
                hitWidth: round(slot)
            };
        });

        const grid = [];
        for (let v = 0; v <= yMax + step / 2; v += step) {
            grid.push({ key: `g${v}`, y: round(y(v)), labelY: round(y(v) + 4), label: v === 0 ? '0' : formatCompact(v) });
        }

        // Month labels: thin out so 3-letter labels never overlap; the current period always keeps its label.
        const every = Math.max(1, Math.ceil(28 / slot));
        const last = periods.length - 1;
        const labels = [];
        let shownYear;
        periods.forEach((p, i) => {
            if ((last - i) % every !== 0) {
                return;
            }
            const yearText = p.year !== shownYear ? `’${String(p.year).slice(-2)}` : '';
            shownYear = p.year;
            labels.push({ key: `l${i}`, index: i, x: round(xCenter(i)), text: p.monthLabel, yearText, isCurrent: p.isCurrent });
        });

        const showValues = barWidth >= 26;
        return {
            width,
            plotL,
            plotR,
            plotT,
            plotB,
            plotW,
            slot,
            grid,
            bars,
            labels,
            showValues,
            average,
            averageY: average > 0 ? round(y(average)) : null,
            focus
        };
    }

    get viewBox() {
        return `0 0 ${this.model.width} ${HEIGHT}`;
    }

    get svgHeight() {
        return HEIGHT;
    }

    get gridLines() {
        return this.model.grid;
    }

    get gridX1() {
        return this.model.plotL;
    }

    get gridX2() {
        return this.model.plotR;
    }

    get gridLabelX() {
        return this.model.width - 4;
    }

    get chartBars() {
        const selected = this.selectedIndex;
        const m = this.model;
        return m.bars.map((b) => {
            let cls = 'bar';
            if (b.isCurrent) {
                cls += ' is-current';
            }
            if (selected !== null && selected !== b.index) {
                cls += ' is-dim';
            }
            if (selected === b.index) {
                cls += ' is-selected';
            }
            const outlineHeight = Math.max(2, m.plotB - b.top);
            return {
                ...b,
                cls,
                outline: b.isCurrent || selected === b.index,
                outlineCls: b.isCurrent ? 'bar-outline is-current' : 'bar-outline',
                outlineX: round(b.x - 2),
                outlineY: round(b.top - 2),
                outlineWidth: round(b.width + 4),
                outlineHeight: round(outlineHeight + 2),
                showValue: m.showValues && b.total > 0,
                valueText: `${b.isCurrent ? '≈' : ''}${formatCompact(b.total)}`,
                valueY: round(b.top - 6),
                hitKey: `hit-${b.key}`,
                hitHeight: m.plotB - m.plotT + PAD.top,
                hitY: 0
            };
        });
    }

    get xLabels() {
        const selected = this.selectedIndex;
        return this.model.labels.map((l) => ({
            ...l,
            y: HEIGHT - 18,
            yearY: HEIGHT - 4,
            cls: `x-label${l.isCurrent ? ' is-current' : ''}${selected === l.index ? ' is-selected' : ''}`
        }));
    }

    get hasAverageLine() {
        return this.model.averageY !== null && this.model.averageY !== undefined;
    }

    get averageY() {
        return this.model.averageY;
    }

    get averageLabelY() {
        return round(this.model.averageY - 5);
    }

    get averageLabelX() {
        return this.model.plotL + 4;
    }

    get averageLabel() {
        return `avg ${formatCompact(this.model.average)}`;
    }

    get chartTitle() {
        const focus = this.focusCategory;
        return focus ? `${focus.icon} ${focus.label} per period` : 'Spending by period';
    }

    get legend() {
        if (this.isCategoryMode) {
            return [];
        }
        const items = this.topCategories.map((c) => ({
            key: c.value || 'none',
            value: c.value,
            label: c.label,
            cls: 'legend-item is-selectable',
            title: `Show ${c.label} alone`,
            style: `background:${c.color};`
        }));
        const topTotal = this.topCategories.reduce((sum, c) => sum + num(c.total), 0);
        const all = this.periods.reduce((sum, p) => sum + num(p.total), 0);
        if (this.categories.length > TOP_CATEGORIES || all - topTotal > 0.5) {
            items.push({ key: OTHER_KEY, value: OTHER_KEY, label: 'Other', cls: 'legend-item', title: 'Categories outside the top six', style: `background:${OTHER_COLOR};` });
        }
        return items;
    }

    get chartAriaLabel() {
        const m = this.model;
        const focus = this.focusCategory;
        const what = focus ? focus.label : 'Spending';
        return `${what} over ${this.periods.length} periods; average ${formatMoney(m.average, this.iso)} per period. Use the arrow keys to pick a period.`;
    }

    get chartHint() {
        return this.selectedIndex === null ? 'Tap a bar to see that period' : '';
    }

    handleBarClick(event) {
        const index = Number(event.currentTarget.dataset.index);
        if (Number.isNaN(index)) {
            return;
        }
        this.selectedIndex = this.selectedIndex === index ? null : index;
    }

    handleChartKeydown(event) {
        const count = this.periods.length;
        if (!count) {
            return;
        }
        let index = this.selectedIndex;
        if (event.key === 'ArrowRight') {
            index = index === null ? count - 1 : Math.min(count - 1, index + 1);
        } else if (event.key === 'ArrowLeft') {
            index = index === null ? count - 1 : Math.max(0, index - 1);
        } else if (event.key === 'Escape') {
            index = null;
        } else {
            return;
        }
        event.preventDefault();
        this.selectedIndex = index;
    }

    handleLegendClick(event) {
        const value = event.currentTarget.dataset.value;
        if (value === undefined || value === OTHER_KEY) {
            return;
        }
        this.selectedCategory = value;
    }

    handleShowAll() {
        this.selectedCategory = null;
    }

    // ---------- selected period breakdown ----------

    get selectedPeriod() {
        if (this.selectedIndex === null) {
            return null;
        }
        const i = this.selectedIndex;
        const p = this.periods[i];
        if (!p) {
            return null;
        }
        const iso = this.iso;
        const total = num(p.total);
        const start = parseDate(p.startDate);
        const end = parseDate(p.endDate);
        const withYear = start && end ? start.getUTCFullYear() !== end.getUTCFullYear() : false;
        const dateRange = end ? `${formatShortDate(start, withYear)} – ${formatShortDate(end, true)}` : `${formatShortDate(start, true)} – now`;
        const avg = num(this.summary.averageSpend);
        let vsAverage = '';
        let vsAverageCls = 'bd-vs';
        if (avg > 0) {
            const diff = percentOf(total, avg);
            if (p.isCurrent) {
                vsAverage = `${Math.round((total * 100) / avg)}% of an average period so far`;
            } else if (diff === 0) {
                vsAverage = 'Right on the average';
            } else {
                vsAverage = `${Math.abs(diff)}% ${diff > 0 ? 'above' : 'below'} the average`;
                vsAverageCls = diff > 0 ? 'bd-vs is-up' : 'bd-vs is-down';
            }
        }

        const rows = this.categories
            .map((c) => ({ c, value: num(c.series[i]) }))
            .filter((r) => r.value > 0)
            .sort((a, b) => b.value - a.value)
            .map(({ c, value }) => {
                const share = total > 0 ? Math.min(100, (value * 100) / total) : 0;
                return {
                    key: c.value || 'none',
                    value: c.value,
                    icon: c.icon,
                    label: c.label,
                    amount: formatMoney(value, iso),
                    share: `${Math.round(share)}%`,
                    cls: c.value === this.selectedCategory ? 'bd-row is-focus' : 'bd-row',
                    bubbleStyle: `background:${hexToRgba(c.color, 0.16)};`,
                    fillStyle: `width:${round(share)}%;background:${c.color};`
                };
            });

        const free = num(p.freeBalance);
        return {
            id: p.id,
            name: p.name,
            dateRange,
            isCurrent: p.isCurrent,
            total: formatMoney(total, iso),
            income: formatMoney(p.income, iso),
            saved: formatMoney(p.netSavings, iso),
            hasSaved: num(p.netSavings) !== 0,
            free: `${free < 0 ? MINUS : ''}${formatMoney(Math.abs(free), iso)}`,
            freeCls: free < 0 ? 'bd-stat-value is-negative' : 'bd-stat-value',
            vsAverage,
            vsAverageCls,
            rows,
            hasRows: rows.length > 0,
            hasPrevious: i > 0,
            hasNext: i < this.periods.length - 1
        };
    }

    get noPreviousPeriod() {
        return !(this.selectedPeriod && this.selectedPeriod.hasPrevious);
    }

    get noNextPeriod() {
        return !(this.selectedPeriod && this.selectedPeriod.hasNext);
    }

    handlePreviousPeriod() {
        if (this.selectedIndex > 0) {
            this.selectedIndex -= 1;
        }
    }

    handleNextPeriod() {
        if (this.selectedIndex !== null && this.selectedIndex < this.periods.length - 1) {
            this.selectedIndex += 1;
        }
    }

    handleCloseBreakdown() {
        this.selectedIndex = null;
    }

    handleOpenPeriod() {
        const p = this.selectedPeriod;
        if (!p || !p.id) {
            return;
        }
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId: p.id, objectApiName: PERIOD_OBJECT, actionName: 'view' }
        });
    }

    handleBreakdownCategory(event) {
        const value = event.currentTarget.dataset.value;
        if (value !== undefined) {
            this.selectedCategory = this.selectedCategory === value ? null : value;
        }
    }

    // ---------- category table ----------

    get hasCategories() {
        return this.categories.length > 0;
    }

    get lastCompleteName() {
        const complete = this.periods.filter((p) => !p.isCurrent);
        return complete.length ? complete[complete.length - 1].name : '';
    }

    get categoryRows() {
        const iso = this.iso;
        const selected = this.selectedCategory;
        return this.categories.map((c) => {
            const badge = trendBadge(c.trend, c.trendPercent);
            const isSelected = c.value === selected;
            const hasLast = c.lastValue !== undefined && c.lastValue !== null;
            return {
                key: c.value || 'none',
                value: c.value,
                icon: c.icon,
                label: c.label,
                share: `${formatNumber(c.sharePercent, null, 1)}% of spending`,
                average: formatMoney(c.average, iso),
                averageCompact: formatCompact(c.average),
                last: hasLast ? formatMoney(c.lastValue, iso) : '—',
                lastCompact: hasLast ? formatCompact(c.lastValue) : '—',
                badge,
                cls: isSelected ? 'cat-row is-selected' : 'cat-row',
                pressed: isSelected ? 'true' : 'false',
                bubbleStyle: `background:${hexToRgba(c.color, 0.16)};`,
                spark: this.sparkline(c),
                ariaLabel: `${c.label}: average ${formatMoney(c.average, iso)} per period, last period ${hasLast ? formatMoney(c.lastValue, iso) : 'none'}. ${badge.title}.`
            };
        });
    }

    /** Tiny line of the category over the range; the running period is a hollow dot. */
    sparkline(category) {
        const values = (category.series || []).map(num);
        const n = values.length;
        const max = Math.max(...values, num(category.average), 1);
        const pad = 3;
        const x = (i) => (n <= 1 ? SPARK_W / 2 : pad + (i * (SPARK_W - 2 * pad)) / (n - 1));
        const y = (v) => SPARK_H - pad - (v / max) * (SPARK_H - 2 * pad);
        const points = values.map((v, i) => `${round(x(i))},${round(y(v))}`).join(' ');
        const lastIndex = n - 1;
        const current = n && this.periods[lastIndex] && this.periods[lastIndex].isCurrent;
        return {
            viewBox: `0 0 ${SPARK_W} ${SPARK_H}`,
            width: SPARK_W,
            height: SPARK_H,
            points,
            stroke: category.color,
            avgY: round(y(num(category.average))),
            dotX: n ? round(x(lastIndex)) : 0,
            dotY: n ? round(y(values[lastIndex])) : 0,
            dotCls: current ? 'spark-dot is-current' : 'spark-dot',
            dotStyle: `stroke:${category.color};`,
            lineStyle: `stroke:${category.color};`
        };
    }

    handleCategoryClick(event) {
        const value = event.currentTarget.dataset.value;
        if (value === undefined) {
            return;
        }
        this.selectedCategory = this.selectedCategory === value ? null : value;
        const chart = this.template.querySelector('.chart-card');
        if (chart && this.selectedCategory !== null && this.isNarrow && typeof chart.scrollIntoView === 'function') {
            chart.scrollIntoView({ behavior: 'smooth', block: 'start' });
        }
    }

    handleCategoryKeydown(event) {
        if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault();
            this.handleCategoryClick(event);
        }
    }
}
