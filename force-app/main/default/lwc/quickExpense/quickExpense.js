import { LightningElement, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { refreshApex } from '@salesforce/apex';
import { EnclosingUtilityId, minimize } from 'lightning/platformUtilityBarApi';
import { MessageContext, publish } from 'lightning/messageService';
import LOCALE from '@salesforce/i18n/locale';
import EXPENSE_EVENTS from '@salesforce/messageChannel/ExpenseEvents__c';
import getFormData from '@salesforce/apex/QuickExpenseController.getFormData';
import getQuickPicks from '@salesforce/apex/QuickExpenseController.getQuickPicks';
import createExpense from '@salesforce/apex/QuickExpenseController.createExpense';
import createPeriod from '@salesforce/apex/QuickExpenseController.createPeriod';
import getStyles from '@salesforce/apex/CategoryStyleService.getStyles';

const MONTH_NAMES = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December'
];

const FALLBACK_COLOR = '#94A3B8';
const FALLBACK_ICON = '💸';
const DESCRIPTION_MAX = 20; // Expense__c.Another_name__c length
const AMOUNT_MAX_INT_DIGITS = 12;
const SUCCESS_MS = 1100;
const MINIMIZE_DELAY_MS = 650;

// Same rule as QuickExpenseController.suggestPeriodName: English month and year of start + 15 days,
// e.g. 2026-11-27 -> 'December 2026', 2026-12-28 -> 'January 2027'.
function suggestPeriodName(startIso) {
    if (!startIso) {
        return undefined;
    }
    const [year, month, day] = startIso.split('-').map(Number);
    const nameDate = new Date(Date.UTC(year, month - 1, day + 15));
    if (isNaN(nameDate.getTime())) {
        return undefined;
    }
    return `${MONTH_NAMES[nameDate.getUTCMonth()]} ${nameDate.getUTCFullYear()}`;
}

// Today as yyyy-mm-dd in the browser's time zone.
function todayIso() {
    const now = new Date();
    return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
}

function shiftIso(iso, days) {
    const [year, month, day] = iso.split('-').map(Number);
    return new Date(Date.UTC(year, month - 1, day + days)).toISOString().slice(0, 10);
}

function errorMessage(error) {
    if (!error) {
        return undefined;
    }
    if (error.body && typeof error.body.message === 'string') {
        return error.body.message;
    }
    return error.message || 'Unknown error';
}

// ---- Number formatting ----

const numberFormats = new Map();

function numberFormat(minDigits, maxDigits) {
    const key = `${minDigits}-${maxDigits}`;
    if (!numberFormats.has(key)) {
        numberFormats.set(
            key,
            new Intl.NumberFormat(LOCALE, {
                minimumFractionDigits: minDigits,
                maximumFractionDigits: maxDigits,
                useGrouping: false
            })
        );
    }
    return numberFormats.get(key);
}

// Locale digits and decimal separator, but thousands are always grouped (pl-PL alone would print 2500, not 2 500).
// Fractions show all their digits (12,50), whole numbers none (2 500).
function formatNumber(value, fractionDigits) {
    const rounded = Math.round(value * 10 ** fractionDigits) / 10 ** fractionDigits;
    const format = numberFormat(Number.isInteger(rounded) ? 0 : fractionDigits, fractionDigits);
    try {
        return format
            .formatToParts(value)
            .map((part) => (part.type === 'integer' ? groupDigits(part.value) : part.value))
            .join('');
    } catch (e) {
        return format.format(value);
    }
}

// HUF has no decimals in practice; other currencies show up to 2 when there are any.
function fractionDigitsFor(currency) {
    return currency === 'HUF' ? 0 : 2;
}

function formatMoney(value, currency, fractionDigits) {
    if (value === undefined || value === null || isNaN(Number(value))) {
        return '';
    }
    const digits = fractionDigits === undefined ? fractionDigitsFor(currency) : fractionDigits;
    const number = formatNumber(Number(value), digits);
    return currency ? `${number} ${currency}` : number;
}

// Group and decimal separators of the user's locale, for the live-formatted amount input.
const SEPARATORS = (() => {
    let group = ' ';
    let decimal = ',';
    try {
        const parts = new Intl.NumberFormat(LOCALE).formatToParts(12345.6);
        const groupPart = parts.find((part) => part.type === 'group');
        const decimalPart = parts.find((part) => part.type === 'decimal');
        group = groupPart ? groupPart.value : group;
        decimal = decimalPart ? decimalPart.value : decimal;
    } catch (e) {
        // keep defaults
    }
    return { group, decimal };
})();

function isDecimalChar(ch) {
    return (ch === '.' || ch === ',') && ch !== SEPARATORS.group;
}

function isAmountChar(ch) {
    return (ch >= '0' && ch <= '9') || isDecimalChar(ch);
}

function groupDigits(intPart) {
    return intPart.replace(/\B(?=(\d{3})+(?!\d))/g, SEPARATORS.group);
}

// '2500.5' -> '2 500,5' (pl-PL)
function displayFromNormalized(normalized) {
    if (!normalized) {
        return '';
    }
    const [intPart, fracPart] = normalized.split('.');
    return groupDigits(intPart) + (fracPart === undefined ? '' : SEPARATORS.decimal + fracPart);
}

// Whatever was typed -> { normalized: '2500.5', display: '2 500,5' }. Accepts '.' and ',' as the decimal separator
// (unless ',' groups thousands in the user's locale), at most 2 decimals.
function parseAmountInput(raw) {
    let intPart = '';
    let fracPart = '';
    let hasDecimal = false;
    for (const ch of raw || '') {
        if (ch >= '0' && ch <= '9') {
            if (hasDecimal) {
                if (fracPart.length < 2) {
                    fracPart += ch;
                }
            } else if (intPart.length < AMOUNT_MAX_INT_DIGITS) {
                intPart += ch;
            }
        } else if (isDecimalChar(ch) && !hasDecimal) {
            hasDecimal = true;
        }
    }
    intPart = intPart.replace(/^0+(?=\d)/, '');
    if (hasDecimal && !intPart) {
        intPart = '0';
    }
    const normalized = intPart + (hasDecimal ? `.${fracPart}` : '');
    return { normalized, display: displayFromNormalized(normalized) };
}

function normalizedFromNumber(value) {
    const number = Math.round(Number(value) * 100) / 100;
    return isNaN(number) || number <= 0 ? '' : String(number);
}

function hexToRgba(hex, alpha) {
    const match = /^#?([0-9a-f]{3}|[0-9a-f]{6})$/i.exec(hex || '');
    if (!match) {
        return `rgba(148, 163, 184, ${alpha})`;
    }
    let digits = match[1];
    if (digits.length === 3) {
        digits = digits
            .split('')
            .map((d) => d + d)
            .join('');
    }
    const value = parseInt(digits, 16);
    // eslint-disable-next-line no-bitwise
    return `rgba(${(value >> 16) & 255}, ${(value >> 8) & 255}, ${value & 255}, ${alpha})`;
}

function colorVars(color) {
    const safe = /^#[0-9a-f]{3,6}$/i.test(color || '') ? color : FALLBACK_COLOR;
    return `--cat: ${safe}; --cat-soft: ${hexToRgba(safe, 0.1)}; --cat-bubble: ${hexToRgba(safe, 0.16)}; --cat-ring: ${hexToRgba(safe, 0.35)};`;
}

export default class QuickExpense extends LightningElement {
    amount = ''; // normalized, e.g. '2500.5'
    amountDisplay = ''; // as shown in the input, e.g. '2 500,5'
    amountError;
    category;
    categoryError;
    defaultCategory;
    paymentDate = todayIso();
    showDateInput = false;
    currencyIsoCode;
    showCurrencyPicker = false;
    description = '';

    categories = [];
    styles = [];
    quickPicks = [];
    currencies = [];
    currentPeriod;
    comparison;
    newPeriodDefaults;
    loaded = false;
    error;
    saving = false;
    justAdded; // 'primary' | 'secondary' while the success feedback shows
    savingTarget; // the button that started the current save

    showNewPeriod = false;
    newPeriodName;
    newPeriodNameEdited = false;
    newPeriodStartDate;
    newPeriodIncome;
    newPeriodCurrency;
    newPeriodError;
    creatingPeriod = false;

    wiredFormData;
    wiredQuickPicks;
    autofocused = false;
    successTimer;

    @wire(EnclosingUtilityId)
    utilityId;

    @wire(MessageContext)
    messageContext;

    @wire(getFormData)
    handleFormData(result) {
        this.wiredFormData = result;
        const { data, error } = result;
        if (data) {
            this.categories = data.categories || [];
            this.currencies = data.currencies || [];
            this.defaultCategory = data.defaultCategory;
            if (!this.category) {
                this.category = data.defaultCategory;
            }
            if (!this.currencyIsoCode) {
                this.currencyIsoCode = data.defaultCurrency;
            }
            this.currentPeriod = data.currentPeriod;
            this.comparison = data.comparison;
            this.newPeriodDefaults = data.newPeriodDefaults;
            this.loaded = true;
            this.error = undefined;
        } else if (error) {
            this.error = errorMessage(error);
        }
    }

    @wire(getStyles)
    handleStyles({ data }) {
        if (data) {
            this.styles = [...data].sort((a, b) => (a.sortOrder || 0) - (b.sortOrder || 0));
        }
    }

    @wire(getQuickPicks)
    handleQuickPicks(result) {
        this.wiredQuickPicks = result;
        if (result.data) {
            this.quickPicks = result.data;
        }
    }

    renderedCallback() {
        if (!this.autofocused && this.template.querySelector('.amount-input')) {
            this.autofocused = true;
            this.focusAmount(false);
        }
    }

    disconnectedCallback() {
        clearTimeout(this.successTimer);
    }

    // ---- Header ----

    get busy() {
        return this.saving || this.creatingPeriod;
    }

    get showNewPeriodLink() {
        return !this.showNewPeriod;
    }

    get hasComparison() {
        return Boolean(this.comparison && this.comparison.comparisonText);
    }

    get hasPreviousTotal() {
        return Boolean(this.comparison) && this.comparison.previousTotal != null;
    }

    get hasSameDayComparison() {
        return this.hasComparison && this.comparison.previousSameDay != null;
    }

    get dayLabel() {
        return this.comparison && this.comparison.dayOfPeriod ? `Day ${this.comparison.dayOfPeriod}` : undefined;
    }

    get spentText() {
        return this.currentPeriod
            ? formatMoney(this.currentPeriod.totalExpenses || 0, this.currentPeriod.currencyIsoCode, 0)
            : '';
    }

    get balanceText() {
        return this.currentPeriod
            ? formatMoney(this.currentPeriod.balance || 0, this.currentPeriod.currencyIsoCode, 0)
            : '';
    }

    get balanceClass() {
        const negative = this.currentPeriod && Number(this.currentPeriod.balance) < 0;
        return `xp-amount stat-value${negative ? ' stat-value_negative' : ''}`;
    }

    // Spent share of the period income (income = spent + balance).
    get spentRatio() {
        if (!this.currentPeriod) {
            return null;
        }
        const spent = Number(this.currentPeriod.totalExpenses) || 0;
        const income = spent + (Number(this.currentPeriod.balance) || 0);
        return income > 0 ? Math.min(1, Math.max(0, spent / income)) : null;
    }

    get hasProgress() {
        return this.spentRatio !== null;
    }

    get progressStyle() {
        return `width: ${Math.round((this.spentRatio || 0) * 100)}%;`;
    }

    get progressClass() {
        return `progress-fill${this.spentRatio > 0.9 ? ' progress-fill_warning' : ''}`;
    }

    get progressLabel() {
        return `${Math.round((this.spentRatio || 0) * 100)}% of income spent`;
    }

    // Spending less than last period is good news.
    get comparisonClass() {
        const trend = this.comparison && this.comparison.trend;
        if (trend === 'less') {
            return 'xp-badge-positive comparison-badge';
        }
        if (trend === 'more') {
            return 'xp-badge-negative comparison-badge';
        }
        return 'badge-neutral comparison-badge';
    }

    get comparisonIcon() {
        const trend = this.comparison && this.comparison.trend;
        if (trend === 'less') {
            return '▼';
        }
        if (trend === 'more') {
            return '▲';
        }
        return '≈';
    }

    get sameDayText() {
        if (!this.comparison) {
            return '';
        }
        const currency = this.comparison.currencyIsoCode;
        return `${formatMoney(this.comparison.spentSoFar || 0, undefined, 0)} / ${formatMoney(
            this.comparison.previousSameDay || 0,
            currency,
            0
        )}`;
    }

    get previousTotalText() {
        return this.comparison ? formatMoney(this.comparison.previousTotal, this.comparison.currencyIsoCode, 0) : '';
    }

    // ---- New period ----

    get newPeriodCurrencyOptions() {
        return this.currencies.map((option) => ({ ...option, selected: option.value === this.newPeriodCurrency }));
    }

    get createPeriodLabel() {
        return this.creatingPeriod ? 'Creating…' : 'Create period';
    }

    handleNewPeriodOpen() {
        const defaults = this.newPeriodDefaults || {};
        this.newPeriodStartDate = defaults.startDate || todayIso();
        this.newPeriodName = defaults.name || suggestPeriodName(this.newPeriodStartDate);
        this.newPeriodNameEdited = false;
        this.newPeriodIncome = defaults.income === undefined || defaults.income === null ? '' : String(defaults.income);
        this.newPeriodCurrency = defaults.currencyIsoCode || this.currencyIsoCode;
        this.newPeriodError = undefined;
        this.showNewPeriod = true;
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => {
            const nameInput = this.template.querySelector('.period-name');
            if (nameInput) {
                nameInput.focus();
                nameInput.select();
            }
        }, 0);
    }

    handleNewPeriodCancel() {
        this.showNewPeriod = false;
        this.newPeriodError = undefined;
    }

    handleNewPeriodNameChange(event) {
        this.newPeriodName = event.target.value;
        this.newPeriodNameEdited = true;
    }

    // Keeps the suggested name in step with the start date until the user types a name of their own.
    handleNewPeriodStartChange(event) {
        this.newPeriodStartDate = event.target.value;
        if (!this.newPeriodNameEdited) {
            this.newPeriodName = suggestPeriodName(this.newPeriodStartDate);
        }
    }

    handleNewPeriodIncomeChange(event) {
        this.newPeriodIncome = event.target.value;
    }

    handleNewPeriodCurrencyChange(event) {
        this.newPeriodCurrency = event.target.value;
    }

    // Enter in the mini-form creates the period instead of saving an expense.
    handleNewPeriodKeyUp(event) {
        event.stopPropagation();
        if (event.key === 'Enter' && event.target.tagName !== 'BUTTON') {
            this.handleNewPeriodCreate();
        } else if (event.key === 'Escape') {
            this.handleNewPeriodCancel();
        }
    }

    parseIncome() {
        const raw = this.newPeriodIncome === undefined || this.newPeriodIncome === null ? '' : String(this.newPeriodIncome);
        const cleaned = raw.replace(/[\s  ]/g, '').replace(',', '.');
        return cleaned === '' ? null : Number(cleaned);
    }

    validateNewPeriod() {
        if (!this.newPeriodName || !this.newPeriodName.trim()) {
            return 'Enter the period name.';
        }
        if (!this.newPeriodStartDate) {
            return 'Choose the start date.';
        }
        const income = this.parseIncome();
        if (income !== null && (isNaN(income) || income < 0)) {
            return 'Income must be a number, zero or more.';
        }
        if (!this.newPeriodCurrency) {
            return 'Choose the currency.';
        }
        return undefined;
    }

    async handleNewPeriodCreate() {
        if (this.creatingPeriod) {
            return;
        }
        const invalid = this.validateNewPeriod();
        if (invalid) {
            this.newPeriodError = invalid;
            return;
        }
        this.creatingPeriod = true;
        this.newPeriodError = undefined;
        try {
            const period = await createPeriod({
                name: this.newPeriodName,
                startDate: this.newPeriodStartDate,
                income: this.parseIncome(),
                currencyIsoCode: this.newPeriodCurrency
            });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Period created',
                    message: `${period.periodName} starts on ${period.startDate}`,
                    variant: 'success'
                })
            );
            this.publishEvent('periodCreated', period.periodId, period.periodId);
            this.showNewPeriod = false;
            await refreshApex(this.wiredFormData);
        } catch (error) {
            this.newPeriodError = errorMessage(error);
        } finally {
            this.creatingPeriod = false;
        }
    }

    // ---- Amount & currency ----

    get amountValue() {
        const value = Number(this.amount);
        return this.amount && !isNaN(value) ? value : 0;
    }

    get amountStyle() {
        const length = (this.amountDisplay || '0').length;
        return `width: ${length + 0.4}ch;`;
    }

    get amountInputClass() {
        return `amount-input xp-amount xp-amount-xl${this.amountError ? ' amount-input_invalid' : ''}`;
    }

    get amountWrapClass() {
        return `amount-field${this.amountError ? ' amount-field_invalid' : ''}`;
    }

    get amountInvalid() {
        return this.amountError ? 'true' : 'false';
    }

    get currencyExpanded() {
        return this.showCurrencyPicker ? 'true' : 'false';
    }

    get currencyOptions() {
        return this.currencies.map((option) => {
            const selected = option.value === this.currencyIsoCode;
            return {
                ...option,
                pressed: selected ? 'true' : 'false',
                className: `xp-chip currency-option${selected ? ' xp-chip-selected' : ''}`
            };
        });
    }

    handleAmountInput(event) {
        const input = event.target;
        const raw = input.value;
        const caret = typeof input.selectionStart === 'number' ? input.selectionStart : raw.length;
        const significantBefore = [...raw.slice(0, caret)].filter(isAmountChar).length;
        const { normalized, display } = parseAmountInput(raw);

        this.amount = normalized;
        this.amountDisplay = display;
        this.amountError = undefined;
        if (input.value !== display) {
            input.value = display;
            // Put the caret back after the same number of digits.
            let position = 0;
            let seen = 0;
            while (position < display.length && seen < significantBefore) {
                if (isAmountChar(display[position]) || display[position] === SEPARATORS.decimal) {
                    seen++;
                }
                position++;
            }
            try {
                input.setSelectionRange(position, position);
            } catch (e) {
                // some input types do not support selection
            }
        }
    }

    setAmount(value) {
        this.amount = normalizedFromNumber(value);
        this.amountDisplay = displayFromNormalized(this.amount);
        this.amountError = undefined;
    }

    focusAmount(selectAll) {
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => {
            const input = this.template.querySelector('.amount-input');
            if (input) {
                input.focus({ preventScroll: true });
                if (selectAll && input.value) {
                    input.select();
                }
            }
        }, 0);
    }

    handleCurrencyToggle() {
        this.showCurrencyPicker = !this.showCurrencyPicker;
        if (this.showCurrencyPicker) {
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            setTimeout(() => {
                const selected = this.template.querySelector('.currency-option[aria-pressed="true"]');
                const first = selected || this.template.querySelector('.currency-option');
                if (first) {
                    first.focus();
                }
            }, 0);
        }
    }

    handleCurrencySelect(event) {
        this.currencyIsoCode = event.currentTarget.dataset.value;
        this.showCurrencyPicker = false;
        this.focusAmount(false);
    }

    // ---- Quick picks ----

    get hasQuickPicks() {
        return this.quickPicks && this.quickPicks.length > 0;
    }

    get quickPickChips() {
        const description = (this.description || '').trim().toLowerCase();
        return this.quickPicks.map((pick, index) => {
            const selected = pick.category === this.category && pick.description.toLowerCase() === description;
            const last = formatMoney(pick.lastAmount, pick.lastCurrencyIsoCode);
            return {
                key: String(index),
                icon: pick.icon || FALLBACK_ICON,
                description: pick.description,
                lastAmountText: formatMoney(pick.lastAmount, undefined, fractionDigitsFor(pick.lastCurrencyIsoCode)),
                ariaLabel: `${pick.description}, ${pick.categoryLabel || pick.category}, last ${last}, used ${pick.count} times`,
                pressed: selected ? 'true' : 'false',
                className: `pick${selected ? ' pick_selected' : ''}`,
                style: colorVars(pick.color)
            };
        });
    }

    handleQuickPick(event) {
        const pick = this.quickPicks[Number(event.currentTarget.dataset.key)];
        if (!pick) {
            return;
        }
        this.category = pick.category;
        this.categoryError = undefined;
        this.description = pick.description;
        let prefilled = false;
        if (!this.amount && pick.lastAmount > 0) {
            this.setAmount(pick.lastAmount);
            if (pick.lastCurrencyIsoCode && this.currencies.some((c) => c.value === pick.lastCurrencyIsoCode)) {
                this.currencyIsoCode = pick.lastCurrencyIsoCode;
            }
            prefilled = true;
        }
        this.focusAmount(prefilled);
    }

    // ---- Categories ----

    get categoryTiles() {
        const source = this.styles.length
            ? this.styles
            : this.categories.map((option, index) => ({
                  value: option.value,
                  label: option.label,
                  color: FALLBACK_COLOR,
                  icon: FALLBACK_ICON,
                  sortOrder: index
              }));
        const hasSelection = source.some((tile) => tile.value === this.category);
        return source.map((tile, index) => {
            const selected = tile.value === this.category;
            return {
                value: tile.value,
                label: tile.label,
                icon: tile.icon || FALLBACK_ICON,
                checked: selected ? 'true' : 'false',
                tabIndex: selected || (!hasSelection && index === 0) ? '0' : '-1',
                className: `tile${selected ? ' tile_selected' : ''}`,
                style: colorVars(tile.color)
            };
        });
    }

    handleTileClick(event) {
        this.category = event.currentTarget.dataset.value;
        this.categoryError = undefined;
    }

    // Radio-group keyboard model: arrows move and select, Home/End jump.
    handleTileKeyDown(event) {
        const tiles = this.categoryTiles;
        const index = tiles.findIndex((tile) => tile.value === event.currentTarget.dataset.value);
        let next;
        switch (event.key) {
            case 'ArrowRight':
            case 'ArrowDown':
                next = (index + 1) % tiles.length;
                break;
            case 'ArrowLeft':
            case 'ArrowUp':
                next = (index - 1 + tiles.length) % tiles.length;
                break;
            case 'Home':
                next = 0;
                break;
            case 'End':
                next = tiles.length - 1;
                break;
            default:
                return;
        }
        event.preventDefault();
        const value = tiles[next].value;
        this.category = value;
        this.categoryError = undefined;
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => {
            const target = [...this.template.querySelectorAll('.tile')].find((el) => el.dataset.value === value);
            if (target) {
                target.focus();
            }
        }, 0);
    }

    // ---- Date ----

    get isToday() {
        return this.paymentDate === todayIso() && !this.showDateInput;
    }

    get isYesterday() {
        return this.paymentDate === shiftIso(todayIso(), -1) && !this.showDateInput;
    }

    get isOtherDate() {
        return !this.isToday && !this.isYesterday;
    }

    get todayChipClass() {
        return `xp-chip date-chip${this.isToday ? ' xp-chip-selected' : ''}`;
    }

    get yesterdayChipClass() {
        return `xp-chip date-chip${this.isYesterday ? ' xp-chip-selected' : ''}`;
    }

    get otherChipClass() {
        return `xp-chip date-chip${this.isOtherDate ? ' xp-chip-selected' : ''}`;
    }

    get todayPressed() {
        return this.isToday ? 'true' : 'false';
    }

    get yesterdayPressed() {
        return this.isYesterday ? 'true' : 'false';
    }

    get otherPressed() {
        return this.isOtherDate ? 'true' : 'false';
    }

    get otherDateLabel() {
        const today = todayIso();
        if (!this.paymentDate || this.paymentDate === today || this.paymentDate === shiftIso(today, -1)) {
            return 'Other';
        }
        try {
            return new Intl.DateTimeFormat(LOCALE, { day: 'numeric', month: 'short', timeZone: 'UTC' }).format(
                new Date(`${this.paymentDate}T00:00:00Z`)
            );
        } catch (e) {
            return this.paymentDate;
        }
    }

    handleToday() {
        this.paymentDate = todayIso();
        this.showDateInput = false;
    }

    handleYesterday() {
        this.paymentDate = shiftIso(todayIso(), -1);
        this.showDateInput = false;
    }

    handleOtherDate() {
        this.showDateInput = true;
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => {
            const input = this.template.querySelector('.date-input');
            if (input) {
                input.focus();
                try {
                    if (typeof input.showPicker === 'function') {
                        input.showPicker();
                    }
                } catch (e) {
                    // showPicker needs a user gesture in some browsers; the focused input is enough
                }
            }
        }, 0);
    }

    handleDateChange(event) {
        this.paymentDate = event.target.value;
    }

    // ---- Description ----

    get descriptionMax() {
        return DESCRIPTION_MAX;
    }

    get descriptionCounter() {
        const length = (this.description || '').length;
        return length >= DESCRIPTION_MAX - 5 ? `${length}/${DESCRIPTION_MAX}` : undefined;
    }

    handleDescriptionChange(event) {
        this.description = event.target.value;
    }

    // ---- Actions ----

    get primaryLabel() {
        if (this.justAdded === 'primary') {
            return 'Added ✓';
        }
        if (this.saving && this.savingTarget === 'primary') {
            return 'Adding…';
        }
        return this.amountValue > 0 ? `Add ${formatMoney(this.amountValue, this.currencyIsoCode)}` : 'Add expense';
    }

    get secondaryLabel() {
        if (this.justAdded === 'secondary') {
            return 'Added ✓';
        }
        return this.saving && this.savingTarget === 'secondary' ? 'Adding…' : 'Add & next';
    }

    get primarySpinner() {
        return this.saving && this.savingTarget === 'primary' && !this.justAdded;
    }

    get primaryClass() {
        return `btn btn-primary${this.justAdded === 'primary' ? ' btn_success' : ''}`;
    }

    get secondaryClass() {
        return `btn btn-secondary${this.justAdded === 'secondary' ? ' btn_success' : ''}`;
    }

    get successAnnouncement() {
        return this.justAdded ? 'Expense added' : '';
    }

    // Tapping anywhere outside the currency picker closes it.
    handleRootClick(event) {
        if (this.showCurrencyPicker && !(event.target && event.target.closest('.currency-popover, .currency-chip'))) {
            this.showCurrencyPicker = false;
        }
    }

    handleKeyUp(event) {
        if (event.key === 'Escape' && this.showCurrencyPicker) {
            this.showCurrencyPicker = false;
            this.focusAmount(false);
            return;
        }
        // Enter in a text field = Save & New. Buttons and tiles handle Enter themselves.
        if (event.key === 'Enter' && !event.isComposing && event.target && event.target.tagName === 'INPUT') {
            this.save(true);
        }
    }

    handleSave() {
        this.save(false);
    }

    handleSaveAndNew() {
        this.save(true);
    }

    validate() {
        let valid = true;
        if (!(this.amountValue > 0)) {
            this.amountError = 'Enter an amount greater than zero';
            valid = false;
        }
        if (!this.category) {
            this.categoryError = 'Choose a category';
            valid = false;
        }
        if (!this.paymentDate) {
            this.error = 'Choose the date of payment.';
            valid = false;
        }
        if (this.amountError) {
            this.focusAmount(true);
        }
        return valid;
    }

    async save(keepOpen) {
        if (this.saving) {
            return;
        }
        this.error = undefined;
        if (!this.validate()) {
            return;
        }
        this.saving = true;
        this.savingTarget = keepOpen ? 'secondary' : 'primary';
        try {
            const description = (this.description || '').trim();
            const result = await createExpense({
                amount: this.amountValue,
                category: this.category,
                paymentDate: this.paymentDate,
                currencyIsoCode: this.currencyIsoCode,
                description: description || null
            });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Expense added',
                    message: `${result.expenseName} → ${result.period.periodName}`,
                    variant: 'success'
                })
            );
            this.flashSuccess(keepOpen ? 'secondary' : 'primary');
            notifyRecordUpdateAvailable([{ recordId: result.period.periodId }]);
            this.publishEvent('expenseCreated', result.expenseId, result.period.periodId);
            await this.refreshData();
            this.resetForm(keepOpen);
            if (!keepOpen && this.utilityId) {
                const utilityId = this.utilityId;
                // eslint-disable-next-line @lwc/lwc/no-async-operation
                setTimeout(() => {
                    Promise.resolve(minimize(utilityId)).catch(() => {});
                }, MINIMIZE_DELAY_MS);
            }
        } catch (error) {
            this.error = errorMessage(error);
        } finally {
            this.saving = false;
        }
    }

    async refreshData() {
        const refreshes = [refreshApex(this.wiredFormData)];
        if (this.wiredQuickPicks) {
            refreshes.push(refreshApex(this.wiredQuickPicks).catch(() => {}));
        }
        await Promise.all(refreshes);
    }

    publishEvent(type, recordId, periodId) {
        try {
            publish(this.messageContext, EXPENSE_EVENTS, { type, recordId, periodId });
        } catch (e) {
            // The cockpit just won't refresh by itself; the save itself succeeded.
        }
    }

    flashSuccess(which) {
        clearTimeout(this.successTimer);
        this.justAdded = which;
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this.successTimer = setTimeout(() => {
            this.justAdded = undefined;
        }, SUCCESS_MS);
    }

    // Save & New keeps date, currency and category for the next expense.
    resetForm(keepOpen) {
        this.amount = '';
        this.amountDisplay = '';
        this.amountError = undefined;
        this.categoryError = undefined;
        this.description = '';
        this.showCurrencyPicker = false;
        if (!keepOpen) {
            this.category = this.defaultCategory;
            this.paymentDate = todayIso();
            this.showDateInput = false;
        }
        this.focusAmount(false);
    }
}
