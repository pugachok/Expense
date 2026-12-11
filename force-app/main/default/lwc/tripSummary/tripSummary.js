import { LightningElement, api, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { refreshApex } from '@salesforce/apex';
import { getRecord } from 'lightning/uiRecordApi';
import { subscribe, unsubscribe, MessageContext, APPLICATION_SCOPE } from 'lightning/messageService';
import EXPENSE_EVENTS from '@salesforce/messageChannel/ExpenseEvents__c';
import FORM_FACTOR from '@salesforce/client/formFactor';
import getTrip from '@salesforce/apex/TripController.getTrip';
import getActiveTrip from '@salesforce/apex/TripController.getActiveTrip';
import { addDays, formatMoney, formatNumber, formatShortDate, formatWeekdayDate, hexToRgba, parseDate, prefersReducedMotion, toIso } from 'c/expenseCockpitFormat';

const TRIP_OBJECT = 'Trip__c';
const TRIP_FIELDS = ['Trip__c.LastModifiedDate'];
/** ExpenseEvents__c message types that can change a trip. */
const REFRESH_TYPES = new Set(['expenseCreated', 'savingCreated']);
const NARROW_WIDTH = 640;
const MINUS = '−';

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

function todayIso() {
    const now = new Date();
    return toIso(new Date(Date.UTC(now.getFullYear(), now.getMonth(), now.getDate())));
}

/**
 * Trip summary (Trip__c record page, or an app page where it shows the trip that is on today).
 * One Apex call (TripController.getTrip); refreshes when Quick Expense publishes on ExpenseEvents__c.
 * Totals are in the corporate currency (HUF); foreign expenses keep their own amount and show the converted one.
 */
export default class TripSummary extends NavigationMixin(LightningElement) {
    @api recordId;

    /** App page: the trip on today (from getActiveTrip). */
    activeTripId;
    activeLoaded = false;
    data;
    error;
    loaded = false;
    barsReady = false;
    containerWidth;

    wiredResult;
    subscription;
    _resizeObserver;
    _lastModified;

    @wire(MessageContext)
    messageContext;

    @wire(getTrip, { tripId: '$tripId' })
    wiredTrip(result) {
        this.wiredResult = result;
        const { data, error } = result;
        if (data) {
            this.data = data;
            this.error = undefined;
            this.loaded = true;
            this.animateBars();
        } else if (error) {
            this.error = error;
            this.loaded = true;
        }
    }

    /** Record page: refresh when the trip itself is edited (dates, name, note). */
    @wire(getRecord, { recordId: '$recordId', fields: TRIP_FIELDS })
    wiredTripRecord({ data }) {
        if (!data) {
            return;
        }
        const modified = data.fields && data.fields.LastModifiedDate ? data.fields.LastModifiedDate.value : undefined;
        if (this._lastModified && modified !== this._lastModified && this.wiredResult) {
            refreshApex(this.wiredResult);
        }
        this._lastModified = modified;
    }

    get tripId() {
        return this.recordId || this.activeTripId;
    }

    get isAppPage() {
        return !this.recordId;
    }

    connectedCallback() {
        if (!this.subscription) {
            this.subscription = subscribe(this.messageContext, EXPENSE_EVENTS, (message) => this.handleExpenseEvent(message), {
                scope: APPLICATION_SCOPE
            });
        }
        if (this.isAppPage) {
            this.loadActiveTrip();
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
        const root = this.template.querySelector('.trip');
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

    async loadActiveTrip() {
        try {
            const active = await getActiveTrip();
            this.activeTripId = active ? active.id : undefined;
            this.error = undefined;
        } catch (error) {
            this.error = error;
        } finally {
            this.activeLoaded = true;
            if (!this.activeTripId) {
                this.loaded = true;
            }
        }
    }

    handleExpenseEvent(message) {
        if (!message || (message.type && !REFRESH_TYPES.has(message.type))) {
            return;
        }
        if (this.wiredResult && this.tripId) {
            refreshApex(this.wiredResult);
        }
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
        const narrow = FORM_FACTOR === 'Small' || (this.containerWidth && this.containerWidth < NARROW_WIDTH);
        return `trip ${narrow ? 'is-narrow' : 'is-wide'}`;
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

    get inlineError() {
        return this.loaded && this.error && this.data ? errorMessage(this.error) : undefined;
    }

    get showNoTrip() {
        return this.loaded && this.isAppPage && this.activeLoaded && !this.activeTripId && !this.error;
    }

    get showTrip() {
        return this.loaded && !!this.data;
    }

    get showOpenLink() {
        return this.isAppPage;
    }

    get trip() {
        return (this.data && this.data.trip) || {};
    }

    get iso() {
        return this.data && this.data.currencyIsoCode;
    }

    handleRetry() {
        this.error = undefined;
        if (this.isAppPage && !this.activeTripId) {
            this.loaded = false;
            this.loadActiveTrip();
            return;
        }
        if (this.wiredResult) {
            this.loaded = false;
            refreshApex(this.wiredResult).finally(() => {
                this.loaded = true;
            });
        }
    }

    // ---------- hero ----------

    get stateLabel() {
        switch (this.trip.state) {
            case 'active':
                return `On now · day ${this.trip.dayOfTrip} of ${this.trip.days}`;
            case 'upcoming': {
                const start = parseDate(this.trip.startDate);
                const today = parseDate(todayIso());
                const days = start && today ? Math.round((start - today) / 86400000) : null;
                return days !== null && days > 0 ? `Starts in ${plural(days, 'day', 'days')}` : 'Upcoming';
            }
            default:
                return 'Finished';
        }
    }

    get stateChipClass() {
        return `state-chip state-${this.trip.state || 'past'}`;
    }

    get dateRange() {
        const start = parseDate(this.trip.startDate);
        const end = parseDate(this.trip.endDate);
        if (!start) {
            return '';
        }
        if (!end || toIso(start) === toIso(end)) {
            return formatShortDate(start, true);
        }
        const sameYear = start.getUTCFullYear() === end.getUTCFullYear();
        return `${formatShortDate(start, !sameYear)} – ${formatShortDate(end, true)}`;
    }

    get totalCost() {
        return Number(this.data && this.data.totalCost) || 0;
    }

    get perDay() {
        return Number(this.data && this.data.perDay) || 0;
    }

    get perDayLabel() {
        return this.trip.state === 'active' ? 'Per day so far' : 'Per day';
    }

    get daysText() {
        return `${this.trip.days || 0}`;
    }

    get expenseCount() {
        return (this.data && this.data.expenseCount) || 0;
    }

    get convertedNote() {
        return this.data && this.data.anyConverted ? `Foreign expenses converted to ${this.iso} at the current rates` : '';
    }

    get showProgress() {
        return this.trip.state === 'active' && this.trip.days > 1;
    }

    get progressStyle() {
        const pct = this.trip.days ? (this.trip.dayOfTrip / this.trip.days) * 100 : 0;
        return `width:${this.barsReady ? Math.min(100, Math.max(0, pct)) : 0}%;`;
    }

    get progressText() {
        const left = Math.max((this.trip.days || 0) - (this.trip.dayOfTrip || 0), 0);
        return left === 0 ? 'Last day' : `${plural(left, 'day', 'days')} to go`;
    }

    // ---------- savings ----------

    get savings() {
        return (this.data && this.data.savings) || {};
    }

    get hasSavings() {
        return !!this.savings.hasSavings;
    }

    get hasSold() {
        return (this.savings.sold || []).length > 0;
    }

    get hasBought() {
        return (this.savings.bought || []).length > 0;
    }

    get soldChips() {
        return (this.savings.sold || []).map((f) => ({
            key: f.currencyCode,
            text: `From savings: ${formatMoney(f.amount, f.currencyCode)}`,
            title: `≈ ${formatMoney(f.value, this.iso)} at the sale${f.count > 1 ? 's' : ''}`
        }));
    }

    get soldRows() {
        return (this.savings.sold || []).map((f) => ({
            key: f.currencyCode,
            amountText: formatNumber(f.amount, f.currencyCode),
            code: f.currencyCode,
            valueText: `≈ ${formatMoney(f.value, this.iso)}`
        }));
    }

    get soldFoot() {
        const count = (this.savings.sold || []).reduce((n, f) => n + (f.count || 0), 0);
        return `${plural(count, 'sale', 'sales')} worth ${formatMoney(this.savings.soldValue, this.iso)} went back into the budget for this trip.`;
    }

    get boughtText() {
        const parts = (this.savings.bought || []).map((f) => formatMoney(f.amount, f.currencyCode));
        return `Also bought for the trip: ${parts.join(', ')} (≈ ${formatMoney(this.savings.boughtValue, this.iso)})`;
    }

    get savingRows() {
        const thisYear = new Date().getFullYear();
        return (this.savings.items || []).map((r) => {
            const date = parseDate(r.savingDate);
            const sign = r.isSell ? MINUS : '+';
            const foreign =
                r.foreignAmount !== null && r.foreignAmount !== undefined
                    ? `${sign}${formatMoney(r.foreignAmount, r.foreignCurrency)}`
                    : r.foreignCurrency || '';
            const typeLabel = r.type === 'Opening' ? 'Opening' : r.isSell ? 'Sell' : 'Buy';
            return {
                id: r.id,
                typeLabel,
                badgeClass: r.isSell ? 'sv-type sv-sell' : 'sv-type sv-buy',
                foreignText: foreign,
                amountText: r.amount !== null && r.amount !== undefined ? formatMoney(r.amount, r.currencyIsoCode) : '',
                detail: [date ? formatShortDate(date, date.getUTCFullYear() !== thisYear) : '', r.note || ''].filter((t) => !!t).join(' · '),
                ariaLabel: `${typeLabel} ${foreign}, open saving`
            };
        });
    }

    // ---------- categories ----------

    get categories() {
        const rows = (this.data && this.data.categories) || [];
        const max = rows.reduce((m, r) => Math.max(m, Number(r.amount) || 0), 0);
        return rows.map((r) => {
            const pct = max > 0 ? ((Number(r.amount) || 0) / max) * 100 : 0;
            return {
                key: r.value || '__none__',
                label: r.label,
                icon: r.icon,
                amountText: formatNumber(r.amount, this.iso),
                shareText: `${formatNumber(r.sharePercent, null, Number(r.sharePercent) % 1 === 0 ? 0 : 1)}%`,
                countText: plural(r.count || 0, 'expense', 'expenses'),
                bubbleStyle: `background-color:${hexToRgba(r.color, 0.15)};`,
                barStyle: `width:${this.barsReady ? Math.max(pct, 1.5) : 0}%;background:linear-gradient(90deg, ${hexToRgba(r.color, 0.7)}, ${hexToRgba(r.color, 1)});`
            };
        });
    }

    get hasCategories() {
        return this.categories.length > 0;
    }

    get categoriesSub() {
        return this.hasCategories ? `Where the ${formatMoney(this.totalCost, this.iso)} went` : 'Nothing spent yet';
    }

    // ---------- expenses ----------

    get hasExpenses() {
        return ((this.data && this.data.expenses) || []).length > 0;
    }

    get feedCaption() {
        return plural(this.expenseCount, 'expense', 'expenses');
    }

    get feedGroups() {
        const rows = (this.data && this.data.expenses) || [];
        const totals = new Map(((this.data && this.data.days) || []).map((d) => [d.day, Number(d.amount) || 0]));
        const today = parseDate(todayIso());
        const todayKey = toIso(today);
        const yesterdayKey = toIso(addDays(today, -1));
        const thisYear = today.getUTCFullYear();
        const groups = [];
        const byKey = new Map();
        rows.forEach((r) => {
            const key = r.paymentDate || 'none';
            let group = byKey.get(key);
            if (!group) {
                let label;
                if (!r.paymentDate) {
                    label = 'No date';
                } else if (r.paymentDate === todayKey) {
                    label = 'Today';
                } else if (r.paymentDate === yesterdayKey) {
                    label = 'Yesterday';
                } else {
                    label = formatWeekdayDate(parseDate(r.paymentDate), thisYear);
                }
                group = { key, label, rows: [], shownTotal: 0 };
                byKey.set(key, group);
                groups.push(group);
            }
            group.shownTotal += Number(r.convertedAmount) || 0;
            group.rows.push({
                id: r.id,
                title: r.title || r.categoryLabel,
                subtitle: r.description ? r.categoryLabel : r.name,
                icon: r.icon,
                bubbleStyle: `background-color:${hexToRgba(r.color, 0.15)};`,
                amountText: formatNumber(r.amount, r.currencyIsoCode),
                amountIso: r.currencyIsoCode,
                converted: r.converted ? `≈ ${formatMoney(r.convertedAmount, this.iso)}` : null,
                ariaLabel: `${r.title || r.categoryLabel}, ${formatMoney(r.amount, r.currencyIsoCode)}, open expense`
            });
        });
        groups.forEach((g) => {
            const total = totals.has(g.key) ? totals.get(g.key) : g.shownTotal;
            g.totalText = formatMoney(total, this.iso);
        });
        return groups;
    }

    // ---------- navigation ----------

    navigateToRecord(recordId, objectApiName) {
        if (!recordId) {
            return;
        }
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId, objectApiName, actionName: 'view' }
        });
    }

    handleOpenExpense(event) {
        this.navigateToRecord(event.currentTarget.dataset.id, 'Expense__c');
    }

    handleOpenSaving(event) {
        this.navigateToRecord(event.currentTarget.dataset.id, 'Saving__c');
    }

    handleOpenTrip() {
        this.navigateToRecord(this.trip.id, TRIP_OBJECT);
    }

    handleOpenTrips() {
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: TRIP_OBJECT, actionName: 'list' },
            state: { filterName: 'All' }
        });
    }
}
