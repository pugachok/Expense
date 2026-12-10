import { LightningElement, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { refreshApex } from '@salesforce/apex';
import { subscribe, unsubscribe, MessageContext, APPLICATION_SCOPE } from 'lightning/messageService';
import EXPENSE_EVENTS from '@salesforce/messageChannel/ExpenseEvents__c';
import FORM_FACTOR from '@salesforce/client/formFactor';
import getCockpit from '@salesforce/apex/ExpenseCockpitController.getCockpit';
import {
    addDays,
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

/**
 * Period cockpit: the Expenses app home page. One Apex call (ExpenseCockpitController.getCockpit) per period;
 * refreshes when the Quick Expense form publishes on ExpenseEvents__c.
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

    get remainingAbs() {
        return Math.abs(this.remaining);
    }

    get ringPercent() {
        if (this.income > 0) {
            return (this.spent / this.income) * 100;
        }
        return this.spent > 0 ? 100 : 0;
    }

    get pacePercent() {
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
        return `${formatMoney(this.spent, this.iso)} spent${spentPct !== null && spentPct !== undefined ? ` (${spentPct}% of income)` : ''}, ${this.remainingCaption.toLowerCase()} ${formatMoney(this.remainingAbs, this.iso)}`;
    }

    get remainingCaption() {
        if (this.totals.overspent) {
            return 'Over budget';
        }
        return this.isPast ? 'Saved' : 'Left';
    }

    get ringCaption() {
        return this.iso ? `${this.remainingCaption} · ${this.iso}` : this.remainingCaption;
    }

    get ringSubText() {
        return this.income > 0 ? `of ${formatMoney(this.income, this.iso)}` : 'No income set';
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
        return this.balance >= 0 ? `Closed with ${formatMoney(this.balance, this.iso)} saved` : `Closed ${formatMoney(Math.abs(this.balance), this.iso)} over budget`;
    }

    get closedClass() {
        return `allowance${this.balance < 0 ? ' allowance-over' : ''}`;
    }

    get balanceClass() {
        return `stat-value${this.balance < 0 ? ' is-negative' : ''}`;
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
        const p = this.totals.spentPercent;
        return p === null || p === undefined ? 'No income set' : `${formatNumber(p, null, p % 1 === 0 ? 0 : 1)}% of income spent`;
    }

    get paceFillStyle() {
        const width = this.barsReady ? Math.min(100, Math.max(0, this.ringPercent)) : 0;
        return `width:${width}%;`;
    }

    get paceFillClass() {
        return `pace-fill tone-${this.ringTone}`;
    }

    get showPaceMarker() {
        return this.pacePercent !== null;
    }

    get paceMarkerStyle() {
        return `left:${Math.min(100, Math.max(0, this.pacePercent || 0))}%;`;
    }

    get paceMarkerTitle() {
        return `Even pace by today: ${formatMoney(this.totals.paceAmount, this.iso)}`;
    }

    get paceText() {
        if (!this.isCurrent || this.totals.paceAmount === null || this.totals.paceAmount === undefined || this.income <= 0) {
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
        return 'Cumulative spending vs an even spread of income';
    }
}
