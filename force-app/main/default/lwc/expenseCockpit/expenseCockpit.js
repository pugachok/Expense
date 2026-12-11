import { LightningElement, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { refreshApex } from '@salesforce/apex';
import { subscribe, unsubscribe, MessageContext, APPLICATION_SCOPE } from 'lightning/messageService';
import EXPENSE_EVENTS from '@salesforce/messageChannel/ExpenseEvents__c';
import FORM_FACTOR from '@salesforce/client/formFactor';
import getCockpit from '@salesforce/apex/ExpenseCockpitController.getCockpit';
import {
    addDays,
    fractionDigits,
    formatMoney,
    formatNumber,
    formatShortDate,
    formatWeekdayDate,
    hexToRgba,
    parseDate,
    prefersReducedMotion,
    toIso
} from 'c/expenseCockpitFormat';

const PERIOD_OBJECT = 'Accounting_for_Expenses_and_Income__c';
const SAVING_OBJECT = 'Saving__c';
const TRIP_OBJECT = 'Trip__c';
/** ExpenseEvents__c message types that change what the cockpit shows. */
const REFRESH_TYPES = new Set(['expenseCreated', 'periodCreated', 'savingCreated']);
const MINUS = '\u2212';
const NARROW_WIDTH = 640;
const MEDIUM_WIDTH = 980;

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

function plural(count, one, many) {
    return `${count} ${count === 1 ? one : many}`;
}

function signed(value, text) {
    if (value > 0) {
        return `+${text}`;
    }
    return value < 0 ? `${MINUS}${text}` : text;
}

/**
 * Period cockpit: the Expenses app home page. One Apex call (ExpenseCockpitController.getCockpit) per period;
 * refreshes when the Quick Expense form publishes on ExpenseEvents__c (expense, period or saving created).
 *
 * Savings: money put aside in foreign currency (Saving__c) is not spendable. "Left", the daily allowance and the even
 * pace use the spendable money (income - net savings); the ring shows spent, saved and free.
 */
export default class ExpenseCockpit extends NavigationMixin(LightningElement) {
    /** null = the current period (resolved on the server). */
    periodId = null;
    data;
    error;
    loaded = false;
    switching = false;
    barsReady = false;
    containerWidth;

    wiredResult;
    subscription;
    _resizeObserver;

    @wire(MessageContext)
    messageContext;

    @wire(getCockpit, { periodId: '$periodId' })
    wiredCockpit(result) {
        this.wiredResult = result;
        const { data, error } = result;
        if (data) {
            this.data = data;
            this.error = undefined;
            this.loaded = true;
            this.switching = false;
            this.animateBars();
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
        if (this._resizeObserver) {
            this._resizeObserver.disconnect();
            this._resizeObserver = undefined;
        }
    }

    renderedCallback() {
        if (this._resizeObserver || typeof ResizeObserver !== 'function') {
            return;
        }
        const root = this.template.querySelector('.cockpit');
        if (!root) {
            return;
        }
        this._resizeObserver = new ResizeObserver((entries) => {
            const width = Math.round(entries[0].contentRect.width);
            if (width > 0 && width !== this.containerWidth) {
                this.containerWidth = width;
            }
        });
        this._resizeObserver.observe(root);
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

    animateBars() {
        if (this.barsReady) {
            return;
        }
        if (prefersReducedMotion() || typeof requestAnimationFrame !== 'function') {
            this.barsReady = true;
            return;
        }
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        requestAnimationFrame(() => {
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            requestAnimationFrame(() => {
                this.barsReady = true;
            });
        });
    }

    // ---------- state ----------

    get rootClass() {
        const width = this.containerWidth;
        let size = 'is-wide';
        if (FORM_FACTOR === 'Small' || (width && width < NARROW_WIDTH)) {
            size = 'is-narrow';
        } else if (width && width < MEDIUM_WIDTH) {
            size = 'is-medium';
        }
        return `cockpit ${size}${this.switching ? ' is-switching' : ''}`;
    }

    get showSkeleton() {
        return !this.loaded;
    }

    get showError() {
        return this.loaded && !!this.error && !this.data;
    }

    get errorText() {
        return errorMessage(this.error);
    }

    /** A refresh or period switch failed while older data is still on screen. */
    get inlineError() {
        return this.loaded && this.error && this.data ? errorMessage(this.error) : undefined;
    }

    get noPeriods() {
        return this.loaded && !!this.data && !this.data.hasPeriods;
    }

    get showCockpit() {
        return this.loaded && !!this.data && this.data.hasPeriods;
    }

    get period() {
        return this.data && this.data.period ? this.data.period : {};
    }

    get totals() {
        return this.data && this.data.totals ? this.data.totals : {};
    }

    get iso() {
        return this.period.currencyIsoCode;
    }

    get isCurrent() {
        return this.period.state === 'current';
    }

    get isPast() {
        return this.period.state === 'past';
    }

    get isFuture() {
        return this.period.state === 'future';
    }

    get todayDate() {
        return parseDate(this.data && this.data.today);
    }

    // ---------- header ----------

    get noPrevious() {
        return !this.period.previousPeriodId || this.switching;
    }

    get noNext() {
        return !this.period.nextPeriodId || this.switching;
    }

    get previousTitle() {
        return this.period.previousPeriodName ? `Previous: ${this.period.previousPeriodName}` : 'No earlier period';
    }

    get nextTitle() {
        return this.period.nextPeriodName ? `Next: ${this.period.nextPeriodName}` : 'No later period';
    }

    get stateLabel() {
        if (this.isPast) {
            return 'Closed';
        }
        if (this.isFuture) {
            return 'Upcoming';
        }
        return 'Current period';
    }

    get stateChipClass() {
        return `state-chip state-${this.period.state || 'current'}`;
    }

    get dateRange() {
        const start = parseDate(this.period.startDate);
        const end = parseDate(this.period.endDate);
        if (!start) {
            return '';
        }
        const today = this.todayDate;
        const thisYear = today ? today.getUTCFullYear() : new Date().getFullYear();
        const showYear = start.getUTCFullYear() !== thisYear || (end && end.getUTCFullYear() !== thisYear);
        const endText = end ? `${this.period.endEstimated ? '≈ ' : ''}${formatShortDate(end, showYear)}` : '…';
        return `${formatShortDate(start, showYear && end && start.getUTCFullYear() !== end.getUTCFullYear())} – ${endText}`;
    }

    get dateRangeTitle() {
        return this.period.endEstimated ? 'End estimated from the previous period length (no next period yet)' : '';
    }

    get showJumpToCurrent() {
        return !!this.period.currentPeriodId && this.period.currentPeriodId !== this.period.id;
    }

    handlePrevious() {
        this.goTo(this.period.previousPeriodId);
    }

    handleNext() {
        this.goTo(this.period.nextPeriodId);
    }

    handleJumpToCurrent() {
        this.goTo(this.period.currentPeriodId);
    }

    goTo(periodId) {
        if (!periodId || periodId === this.period.id) {
            return;
        }
        if (periodId === this.periodId) {
            // Same wire key (the server fell back to another period): the wire would not fire again.
            refreshApex(this.wiredResult);
            return;
        }
        this.switching = true;
        this.periodId = periodId;
    }

    handleOpenPeriod() {
        if (!this.period.id) {
            return;
        }
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId: this.period.id, objectApiName: PERIOD_OBJECT, actionName: 'view' }
        });
    }

    handleOpenPeriods() {
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: PERIOD_OBJECT, actionName: 'list' },
            state: { filterName: 'Recent' }
        });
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

    // ---------- hero ----------

    get spent() {
        return Number(this.totals.spent) || 0;
    }

    get income() {
        return Number(this.totals.income) || 0;
    }

    get remaining() {
        return Number(this.totals.remaining) || 0;
    }

    get balance() {
        return Number(this.totals.balance) || 0;
    }

    /** Net savings of the period (bought - sold); negative when more was sold. */
    get netSavings() {
        return Number(this.totals.netSavings) || 0;
    }

    get savedPositive() {
        return Math.max(this.netSavings, 0);
    }

    get hasSaved() {
        return this.netSavings !== 0;
    }

    get freeBalance() {
        return this.totals.freeBalance !== undefined && this.totals.freeBalance !== null ? Number(this.totals.freeBalance) || 0 : this.remaining;
    }

    /** Income - net savings: what the even pace spreads over the period. */
    get spendable() {
        return this.totals.spendable !== undefined && this.totals.spendable !== null ? Number(this.totals.spendable) || 0 : this.income;
    }

    get remainingAbs() {
        return Math.abs(this.remaining);
    }

    /** The whole ring: income, plus money taken from savings when more was sold than bought. */
    get ringBase() {
        return this.income + Math.max(-this.netSavings, 0);
    }

    get ringPercent() {
        if (this.ringBase > 0) {
            return (this.spent / this.ringBase) * 100;
        }
        return this.spent > 0 ? 100 : 0;
    }

    get ringSavedPercent() {
        return this.ringBase > 0 ? (this.savedPositive / this.ringBase) * 100 : 0;
    }

    /** Where the spent arc should be today on an even pace (of the spendable money). */
    get pacePercent() {
        if (!this.isCurrent || !this.period.totalDays) {
            return null;
        }
        if (this.ringBase > 0 && this.totals.paceAmount !== null && this.totals.paceAmount !== undefined) {
            return (Number(this.totals.paceAmount) / this.ringBase) * 100;
        }
        return (this.period.dayOfPeriod / this.period.totalDays) * 100;
    }

    /** Fill of the hero pace bar: spent share of the spendable money. */
    get spentOfSpendable() {
        const p = this.totals.spentOfSpendablePercent;
        if (p !== null && p !== undefined) {
            return Number(p);
        }
        return this.spent > 0 ? 100 : 0;
    }

    /** Marker on the hero pace bar: share of the period gone. */
    get dayPercent() {
        if (!this.isCurrent || !this.period.totalDays) {
            return null;
        }
        return (this.period.dayOfPeriod / this.period.totalDays) * 100;
    }

    get aheadOfPace() {
        return this.isCurrent && Number(this.totals.paceDifference) > 0;
    }

    get ringTone() {
        if (this.totals.overspent) {
            return 'over';
        }
        return this.aheadOfPace ? 'warn' : 'ok';
    }

    get ringLabel() {
        const spentPct = this.totals.spentPercent;
        const saved = this.hasSaved ? `, ${formatMoney(this.savedPositive, this.iso)} saved` : '';
        return `${formatMoney(this.spent, this.iso)} spent${spentPct !== null && spentPct !== undefined ? ` (${spentPct}% of income)` : ''}${saved}, ${this.remainingCaption.toLowerCase()} ${formatMoney(this.remainingAbs, this.iso)}`;
    }

    get remainingCaption() {
        if (this.totals.overspent) {
            return 'Over budget';
        }
        return this.isPast ? 'Left over' : 'Left';
    }

    get ringCaption() {
        return this.iso ? `${this.remainingCaption} · ${this.iso}` : this.remainingCaption;
    }

    get ringSubText() {
        if (this.netSavings > 0) {
            return `after ${formatNumber(this.netSavings, this.iso)} saved`;
        }
        if (this.netSavings < 0) {
            return `incl. ${formatNumber(-this.netSavings, this.iso)} from savings`;
        }
        return this.income > 0 ? `of ${formatNumber(this.income, this.iso)}` : 'No income set';
    }

    get allowanceClass() {
        return `allowance${this.totals.overspent ? ' allowance-over' : ''}`;
    }

    get showAllowance() {
        return !this.isPast;
    }

    get allowanceText() {
        if (this.totals.overspent) {
            return `Over by ${formatMoney(this.remainingAbs, this.iso)} — no daily budget left`;
        }
        const perDay = formatMoney(this.totals.dailyAllowance, this.iso);
        return this.isFuture ? `≈ ${perDay} / day once it starts` : `≈ ${perDay} / day until payday`;
    }

    get allowanceSub() {
        if (this.isFuture) {
            const start = parseDate(this.period.startDate);
            const today = this.todayDate;
            const days = start && today ? Math.round((start - today) / 86400000) : null;
            return days !== null ? `Starts in ${plural(days, 'day', 'days')}` : '';
        }
        const left = this.period.daysLeft || 0;
        return `${plural(left, 'day', 'days')} left${this.period.endEstimated ? ' (estimated)' : ''}`;
    }

    get closedText() {
        return this.freeBalance >= 0
            ? `Closed with ${formatMoney(this.freeBalance, this.iso)} left over`
            : `Closed ${formatMoney(Math.abs(this.freeBalance), this.iso)} over budget`;
    }

    get closedSub() {
        return this.netSavings > 0 ? `${formatMoney(this.netSavings, this.iso)} put aside` : '';
    }

    get closedClass() {
        return `allowance${this.freeBalance < 0 ? ' allowance-over' : ''}`;
    }

    get freeClass() {
        return `stat-value${this.freeBalance < 0 ? ' is-negative' : ''}`;
    }

    get spentDotClass() {
        return `stat-dot dot-${this.ringTone}`;
    }

    get savedStatValue() {
        return Math.abs(this.netSavings);
    }

    get savedStatLabel() {
        return this.netSavings < 0 ? 'From savings' : 'Saved';
    }

    get incomeLine() {
        const parts = [this.income > 0 ? `Income ${formatMoney(this.income, this.iso)}` : 'No income set'];
        const savedPct = this.totals.savedPercent;
        if (this.netSavings > 0 && savedPct !== null && savedPct !== undefined) {
            parts.push(`${formatNumber(savedPct, null, Number(savedPct) % 1 === 0 ? 0 : 1)}% put aside`);
        }
        return parts.join(' · ');
    }

    get dayLabel() {
        const total = this.period.totalDays || 0;
        if (this.isPast) {
            return `${plural(total, 'day', 'days')} · final`;
        }
        if (this.isFuture) {
            return `${plural(total, 'day', 'days')} · not started`;
        }
        return `Day ${this.period.dayOfPeriod} of ${this.period.endEstimated ? '≈' : ''}${total}`;
    }

    get spentPercentText() {
        if (this.netSavings !== 0) {
            const q = this.totals.spentOfSpendablePercent;
            return q === null || q === undefined ? 'Nothing left to spend' : `${formatNumber(q, null, q % 1 === 0 ? 0 : 1)}% of spendable spent`;
        }
        const p = this.totals.spentPercent;
        return p === null || p === undefined ? 'No income set' : `${formatNumber(p, null, p % 1 === 0 ? 0 : 1)}% of income spent`;
    }

    get paceFillStyle() {
        const width = this.barsReady ? Math.min(100, Math.max(0, this.spentOfSpendable)) : 0;
        return `width:${width}%;`;
    }

    get paceFillClass() {
        return `pace-fill tone-${this.ringTone}`;
    }

    get showPaceMarker() {
        return this.dayPercent !== null;
    }

    get paceMarkerStyle() {
        return `left:${Math.min(100, Math.max(0, this.dayPercent || 0))}%;`;
    }

    get paceMarkerTitle() {
        return `Even pace by today: ${formatMoney(this.totals.paceAmount, this.iso)}`;
    }

    get paceText() {
        if (!this.isCurrent || this.totals.paceAmount === null || this.totals.paceAmount === undefined || this.spendable <= 0) {
            return null;
        }
        const diff = Number(this.totals.paceDifference) || 0;
        const amount = formatMoney(Math.abs(diff), this.iso);
        if (Math.abs(diff) < 1) {
            return 'Right on an even pace';
        }
        return diff > 0 ? `${amount} ahead of an even pace` : `${amount} under an even pace`;
    }

    get paceTextClass() {
        return `pace-text${this.aheadOfPace ? ' is-ahead' : ' is-under'}`;
    }

    get comparison() {
        return this.data && this.data.comparison && this.data.comparison.trend ? this.data.comparison : null;
    }

    get comparisonClass() {
        const trend = this.comparison && this.comparison.trend;
        if (trend === 'less') {
            return 'xp-badge-positive compare-badge';
        }
        if (trend === 'more') {
            return 'xp-badge-negative compare-badge';
        }
        return 'compare-badge compare-same';
    }

    get comparisonIcon() {
        const trend = this.comparison && this.comparison.trend;
        return trend === 'less' ? '▼' : trend === 'more' ? '▲' : '=';
    }

    get comparisonTitle() {
        const c = this.comparison;
        if (!c) {
            return '';
        }
        return `${formatMoney(c.currentAmount, this.iso)} vs ${formatMoney(c.previousAmount, this.iso)} in ${c.previousPeriodName}`;
    }

    // ---------- savings (this period) ----------

    get savings() {
        return (this.data && this.data.savings) || {};
    }

    get piggy() {
        return (this.data && this.data.piggyBank) || {};
    }

    get hasPeriodSavings() {
        return !!this.savings.hasSavings;
    }

    get savingsSub() {
        const count = this.savings.count || 0;
        return count ? `${this.period.name} · ${plural(count, 'entry', 'entries')}` : this.period.name;
    }

    get periodSavedLabel() {
        return Number(this.savings.netSaved) < 0 ? 'Taken from savings' : 'Saved this period';
    }

    get periodSavedValue() {
        return Math.abs(Number(this.savings.netSaved) || 0);
    }

    get periodSavedIso() {
        return this.savings.currencyIsoCode || this.iso;
    }

    get savedShareText() {
        const p = this.totals.savedPercent;
        if (!(Number(this.savings.netSaved) > 0) || p === null || p === undefined) {
            return '';
        }
        return `${formatNumber(p, null, Number(p) % 1 === 0 ? 0 : 1)}% of income`;
    }

    get foreignChips() {
        return (this.savings.foreign || []).map((f) => ({
            key: f.currencyCode,
            text: `${f.estimated ? '≈ ' : ''}${Number(f.amount) < 0 ? MINUS : ''}${formatMoney(Math.abs(Number(f.amount) || 0), f.currencyCode)}`,
            title: f.estimated ? 'Estimated from the exchange rates (amount not entered)' : ''
        }));
    }

    get hasForeignChips() {
        return this.foreignChips.length > 0;
    }

    get goal() {
        const g = this.savings.goal;
        if (!g || g.minAmount === null || g.minAmount === undefined) {
            return null;
        }
        const min = Number(g.minAmount) || 0;
        const max = Math.max(Number(g.maxAmount) || 0, min);
        const progress = Number(g.progress) || 0;
        const code = g.currencyCode;
        // Bar is full at the top of the goal band; above it stays full ("Above the goal").
        const scale = Math.max(max, 1);
        const pct = (v) => Math.max(0, Math.min(100, (v / scale) * 100));
        let statusText;
        let statusClass;
        if (g.status === 'within') {
            statusText = 'In the goal band ✓';
            statusClass = 'goal-status goal-within';
        } else if (g.status === 'above') {
            statusText = 'Above the goal 🎉';
            statusClass = 'goal-status goal-above';
        } else {
            statusText = `${formatMoney(g.toMinimum, code)} to the minimum`;
            statusClass = 'goal-status goal-below';
        }
        const range = min === max ? formatMoney(min, code) : `${formatNumber(min, code)}–${formatMoney(max, code)}`;
        return {
            rangeText: `Goal ${range}`,
            progressText: `${g.progressApproximate ? '≈ ' : ''}${formatMoney(progress, code)}`,
            progressTitle: g.progressApproximate ? `Other currencies converted to ${code} at current rates; estimates included` : '',
            statusText,
            statusClass,
            fillStyle: `width:${this.barsReady ? pct(Math.max(progress, 0)) : 0}%;`,
            bandStyle: `left:${pct(min)}%;width:${Math.max(pct(max) - pct(min), 1)}%;`,
            ariaLabel: `Savings goal ${range}: ${formatMoney(progress, code)} this period`
        };
    }

    get savingRows() {
        const today = this.todayDate;
        const thisYear = today ? today.getUTCFullYear() : undefined;
        return (this.savings.items || []).map((r) => {
            const date = parseDate(r.savingDate);
            const foreign =
                r.foreignAmount !== null && r.foreignAmount !== undefined
                    ? `${r.estimated ? '≈ ' : ''}${r.isBuy ? '+' : MINUS}${formatMoney(r.foreignAmount, r.foreignCurrency)}`
                    : r.foreignCurrency || '';
            const rate = r.rate !== null && r.rate !== undefined ? `@ ${formatNumber(r.rate, null, 2)}` : '';
            return {
                id: r.id,
                typeLabel: r.isBuy ? 'Buy' : 'Sell',
                badgeClass: r.isBuy ? 'sv-type sv-buy' : 'sv-type sv-sell',
                foreignText: foreign,
                amountText: formatMoney(r.amount, r.currencyIsoCode),
                detail: [date ? formatShortDate(date, thisYear && date.getUTCFullYear() !== thisYear) : '', rate, r.note || '']
                    .filter((t) => !!t)
                    .join(' · '),
                ariaLabel: `${r.isBuy ? 'Bought' : 'Sold'} ${foreign} for ${formatMoney(r.amount, r.currencyIsoCode)}, open saving`
            };
        });
    }

    get savingsEmptyText() {
        return this.piggy.hasHoldings
            ? 'Nothing put aside this period yet. Add a saving from Quick Expense → Saving.'
            : 'No savings yet. Add your first saving from Quick Expense → Saving.';
    }

    handleOpenSaving(event) {
        const recordId = event.currentTarget.dataset.id;
        if (!recordId) {
            return;
        }
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId, objectApiName: SAVING_OBJECT, actionName: 'view' }
        });
    }

    // ---------- piggy bank (all time) ----------

    get hasPiggy() {
        return !!this.piggy.hasHoldings;
    }

    get piggyIso() {
        return this.piggy.currencyIsoCode || this.iso;
    }

    get piggyValue() {
        return Number(this.piggy.value) || 0;
    }

    get piggyNetPaidText() {
        return `Paid ${formatMoney(this.piggy.netPaid, this.piggyIso)}`;
    }

    get piggyGain() {
        return this.gainView(this.piggy.gain, this.piggy.gainPercent, this.piggyIso);
    }

    gainView(gainValue, gainPercent, code) {
        const gain = Number(gainValue) || 0;
        const rounded = Math.round(gain);
        const pct = gainPercent !== null && gainPercent !== undefined ? Number(gainPercent) : null;
        const pctText = pct !== null ? ` (${signed(pct, `${formatNumber(Math.abs(pct), null, Math.abs(pct) % 1 === 0 ? 0 : 1)}%`)})` : '';
        if (rounded === 0) {
            return { text: `± 0 ${code || ''}`.trim(), cls: 'gain-badge gain-same' };
        }
        return {
            text: `${rounded > 0 ? '▲' : '▼'} ${signed(rounded, formatMoney(Math.abs(gain), code))}${pctText}`,
            cls: rounded > 0 ? 'xp-badge-positive gain-badge' : 'xp-badge-negative gain-badge'
        };
    }

    get holdingRows() {
        const iso = this.piggyIso;
        return (this.piggy.holdings || []).map((h) => {
            const avg = h.averageBuyRate !== null && h.averageBuyRate !== undefined ? Number(h.averageBuyRate) : null;
            const now = h.currentRate !== null && h.currentRate !== undefined ? Number(h.currentRate) : null;
            let rateClass = 'rate-now';
            if (avg !== null && now !== null) {
                rateClass = now > avg ? 'rate-now rate-up' : now < avg ? 'rate-now rate-down' : 'rate-now';
            }
            const gain = this.gainView(h.gain, h.gainPercent, iso);
            return {
                key: h.currencyCode,
                amountText: `${h.estimated ? '≈ ' : ''}${formatNumber(h.amount, h.currencyCode, fractionDigits(h.amount, h.currencyCode))}`,
                code: h.currencyCode,
                valueText: `≈ ${formatMoney(h.value, iso)}`,
                avgText: avg !== null ? `${formatNumber(avg, null, 2)}` : '—',
                nowText: now !== null ? `${formatNumber(now, null, 2)}` : 'no rate',
                rateClass,
                rateTitle: `${iso} per 1 ${h.currencyCode}`,
                gainText: gain.text,
                gainClass: `${gain.cls} gain-small`,
                title: h.estimated ? 'Includes amounts estimated from exchange rates' : ''
            };
        });
    }

    get piggyFootnote() {
        return `Value and rates at current rates set in Salesforce (${this.piggyIso} per unit).${this.piggy.anyEstimated ? ' ≈ includes estimated amounts.' : ''}`;
    }

    // ---------- categories ----------

    get categories() {
        const rows = (this.data && this.data.categories) || [];
        const max = rows.reduce((m, r) => Math.max(m, Number(r.amount) || 0), 0);
        const hint = this.data && this.data.categoryDeltaHint;
        return rows.map((r) => {
            const pct = max > 0 ? ((Number(r.amount) || 0) / max) * 100 : 0;
            const delta = this.categoryDelta(r);
            return {
                key: r.value || '__none__',
                label: r.label,
                icon: r.icon,
                amountText: formatNumber(r.amount, this.iso),
                shareText: `${formatNumber(r.sharePercent, null, Number(r.sharePercent) % 1 === 0 ? 0 : 1)}%`,
                countText: plural(r.count || 0, 'expense', 'expenses'),
                bubbleStyle: `background-color:${hexToRgba(r.color, 0.15)};`,
                barStyle: `width:${this.barsReady ? Math.max(pct, 1.5) : 0}%;background:linear-gradient(90deg, ${hexToRgba(r.color, 0.7)}, ${hexToRgba(r.color, 1)});`,
                hasDelta: !!delta,
                deltaText: delta && delta.text,
                deltaClass: delta && delta.cls,
                deltaTitle:
                    delta && hint
                        ? `${hint}: ${formatMoney(r.previousAmount, this.iso)}`
                        : ''
            };
        });
    }

    categoryDelta(row) {
        switch (row.trend) {
            case 'more':
                return { text: `▲ ${row.deltaPercent}%`, cls: 'delta delta-more' };
            case 'less':
                return { text: `▼ ${Math.abs(row.deltaPercent)}%`, cls: 'delta delta-less' };
            case 'same':
                return { text: '= same', cls: 'delta delta-same' };
            case 'new':
                return { text: 'new', cls: 'delta delta-new' };
            default:
                return null;
        }
    }

    get hasCategories() {
        return this.categories.length > 0;
    }

    get categoryHint() {
        return this.data && this.data.categoryDeltaHint;
    }

    // ---------- recent expenses ----------

    get feedGroups() {
        const rows = (this.data && this.data.recentExpenses) || [];
        const days = (this.data && this.data.days) || [];
        const totalByDay = new Map(days.map((d) => [d.day, Number(d.amount) || 0]));
        const today = this.todayDate;
        const todayIso = toIso(today);
        const yesterdayIso = today ? toIso(addDays(today, -1)) : undefined;
        const thisYear = today ? today.getUTCFullYear() : undefined;

        const groups = [];
        const byKey = new Map();
        rows.forEach((r) => {
            const key = r.paymentDate || 'none';
            let group = byKey.get(key);
            if (!group) {
                let label;
                if (!r.paymentDate) {
                    label = 'No date';
                } else if (r.paymentDate === todayIso) {
                    label = 'Today';
                } else if (r.paymentDate === yesterdayIso) {
                    label = 'Yesterday';
                } else {
                    label = formatWeekdayDate(parseDate(r.paymentDate), thisYear);
                }
                group = { key, label, rows: [], shownTotal: 0 };
                byKey.set(key, group);
                groups.push(group);
            }
            const foreign = r.currencyIsoCode && r.currencyIsoCode !== this.iso;
            group.shownTotal += Number(r.amountInPeriodCurrency) || 0;
            group.rows.push({
                id: r.id,
                title: r.title || r.categoryLabel,
                subtitle: r.description ? r.categoryLabel : r.name,
                icon: r.icon,
                bubbleStyle: `background-color:${hexToRgba(r.color, 0.15)};`,
                amountText: formatNumber(r.amount, r.currencyIsoCode),
                amountIso: r.currencyIsoCode,
                converted: foreign ? `≈ ${formatMoney(r.amountInPeriodCurrency, this.iso)}` : null,
                ariaLabel: `${r.title || r.categoryLabel}, ${formatMoney(r.amount, r.currencyIsoCode)}, open expense`
            });
        });
        groups.forEach((g) => {
            const total = totalByDay.has(g.key) ? totalByDay.get(g.key) : g.shownTotal;
            g.totalText = formatMoney(total, this.iso);
        });
        return groups;
    }

    get hasRecent() {
        return this.feedGroups.length > 0;
    }

    get feedCaption() {
        const count = (this.data && this.data.expenseCount) || 0;
        const shown = ((this.data && this.data.recentExpenses) || []).length;
        return count > shown ? `Latest ${shown} of ${count}` : plural(count, 'expense', 'expenses');
    }

    get showAllLink() {
        const count = (this.data && this.data.expenseCount) || 0;
        const shown = ((this.data && this.data.recentExpenses) || []).length;
        return count > shown;
    }

    get showAllText() {
        return `See all ${(this.data && this.data.expenseCount) || 0} expenses`;
    }

    handleOpenExpense(event) {
        const recordId = event.currentTarget.dataset.id;
        if (!recordId) {
            return;
        }
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId, objectApiName: 'Expense__c', actionName: 'view' }
        });
    }

    // ---------- active trip ----------

    /** The trip on today: "✈ Vienna · day 2 of 4 · spent 12 000 HUF"; null without one. */
    get activeTrip() {
        const t = this.data && this.data.activeTrip;
        if (!t) {
            return null;
        }
        const spentText = formatMoney(Number(t.spentSoFar) || 0, t.currencyIsoCode);
        const dayText = `Day ${t.dayOfTrip} of ${t.days}`;
        return {
            id: t.id,
            name: t.name,
            dayText,
            spentText,
            ariaLabel: `Trip ${t.name}, ${dayText.toLowerCase()}, spent ${spentText}. Open trip`
        };
    }

    handleOpenTrip() {
        const trip = this.data && this.data.activeTrip;
        if (!trip) {
            return;
        }
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId: trip.id, objectApiName: TRIP_OBJECT, actionName: 'view' }
        });
    }

    // ---------- chart ----------

    get chartDays() {
        return (this.data && this.data.days) || [];
    }

    get chartTitleSub() {
        if (this.isPast) {
            return 'How the period went, day by day';
        }
        if (this.isFuture) {
            return 'Starts on payday';
        }
        return this.netSavings > 0 ? 'Cumulative spending vs an even spread of income after savings' : 'Cumulative spending vs an even spread of income';
    }
}
