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
import createSaving from '@salesforce/apex/QuickExpenseController.createSaving';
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
const NOTE_MAX = 80; // Saving__c.Note__c length
const SUCCESS_MS = 1100;
const MINIMIZE_DELAY_MS = 650;
const MODE_KEY = 'quickExpense.mode';
const MODE_EXPENSE = 'expense';
const MODE_SAVING = 'saving';
const BUY = 'Buy';
const SELL = 'Sell';

function clampPercent(value) {
    return Math.min(100, Math.max(0, Number(value) || 0));
}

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

// Live-formats an amount input in place and keeps the caret after the same digits. Returns { normalized, display }.
function applyAmountInput(input) {
    const raw = input.value;
    const caret = typeof input.selectionStart === 'number' ? input.selectionStart : raw.length;
    const significantBefore = [...raw.slice(0, caret)].filter(isAmountChar).length;
    const parsed = parseAmountInput(raw);
    const display = parsed.display;
    if (input.value !== display) {
        input.value = display;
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
    return parsed;
}

function numberOf(normalized) {
    const value = Number(normalized);
    return normalized && !isNaN(value) ? value : 0;
}

export default class QuickExpense extends LightningElement {
    mode = MODE_EXPENSE; // 'expense' | 'saving'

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
    savings; // getFormData().savings: rates, goal, this period's net saved
    activeTrip; // getFormData().activeTrip: the trip on today ({ id, name, ... }) or undefined
    tripOn = true; // tag new records with the active trip (chip, on by default)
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

    // Saving mode (the date chips and paymentDate are shared with expense mode)
    savingType = BUY;
    savingCurrency;
    foreignAmount = ''; // normalized, savingCurrency: the main amount (hero)
    foreignAmountDisplay = '';
    foreignAmountError;
    hufAmount = ''; // normalized, user currency: paid (Buy) / received (Sell), optional
    hufAmountDisplay = '';
    hufAmountError;
    note = '';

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
            this.savings = data.savings;
            const trip = data.activeTrip || undefined;
            if (!trip || !this.activeTrip || trip.id !== this.activeTrip.id) {
                // A new trip (or none): the chip starts on again.
                this.tripOn = true;
            }
            this.activeTrip = trip;
            if (!this.savingCurrency && data.savings) {
                this.savingCurrency = data.savings.defaultCurrency;
            }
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

    connectedCallback() {
        try {
            if (window.sessionStorage && window.sessionStorage.getItem(MODE_KEY) === MODE_SAVING) {
                this.mode = MODE_SAVING;
            }
        } catch (e) {
            // storage unavailable: start in expense mode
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

    get spentValue() {
        return this.currentPeriod ? Number(this.currentPeriod.totalExpenses) || 0 : 0;
    }

    get netSavingsValue() {
        return this.currentPeriod ? Number(this.currentPeriod.netSavings) || 0 : 0;
    }

    // Income = All_Income__c; older payloads without it: spent + balance.
    get incomeValue() {
        if (!this.currentPeriod) {
            return 0;
        }
        if (this.currentPeriod.income !== undefined && this.currentPeriod.income !== null) {
            return Number(this.currentPeriod.income) || 0;
        }
        return this.spentValue + (Number(this.currentPeriod.balance) || 0);
    }

    // Money left until payday after savings.
    get freeValue() {
        if (!this.currentPeriod) {
            return 0;
        }
        if (this.currentPeriod.freeBalance !== undefined && this.currentPeriod.freeBalance !== null) {
            return Number(this.currentPeriod.freeBalance) || 0;
        }
        return (Number(this.currentPeriod.balance) || 0) - this.netSavingsValue;
    }

    get periodCurrency() {
        return this.currentPeriod ? this.currentPeriod.currencyIsoCode : undefined;
    }

    get spentText() {
        return this.currentPeriod ? formatMoney(this.spentValue, this.periodCurrency, 0) : '';
    }

    get hasSaved() {
        return this.netSavingsValue > 0;
    }

    get savedText() {
        return formatMoney(this.netSavingsValue, this.periodCurrency, 0);
    }

    get freeText() {
        return this.currentPeriod ? formatMoney(this.freeValue, this.periodCurrency, 0) : '';
    }

    get incomeText() {
        return formatMoney(this.incomeValue, this.periodCurrency, 0);
    }

    get freeClass() {
        return `xp-amount free-value${this.freeValue < 0 ? ' stat-value_negative' : ''}`;
    }

    get spentRatio() {
        const income = this.incomeValue;
        return income > 0 ? Math.min(1, Math.max(0, this.spentValue / income)) : null;
    }

    // Saved share of income, drawn after the spent segment (never past the end of the bar).
    get savedRatio() {
        const income = this.incomeValue;
        if (!(income > 0) || !this.hasSaved) {
            return 0;
        }
        return Math.min(1 - (this.spentRatio || 0), this.netSavingsValue / income);
    }

    get hasProgress() {
        return this.spentRatio !== null;
    }

    get progressStyle() {
        return `width: ${Math.round((this.spentRatio || 0) * 100)}%;`;
    }

    get savedProgressStyle() {
        return `width: ${Math.round(this.savedRatio * 100)}%;`;
    }

    get progressWarning() {
        return (this.spentRatio || 0) + this.savedRatio > 0.9;
    }

    get progressClass() {
        return `progress-fill${this.progressWarning ? ' progress-fill_warning' : ''}`;
    }

    get spentDotClass() {
        return `legend-dot${this.progressWarning ? ' legend-dot_warning' : ''}`;
    }

    get progressValue() {
        return Math.round(((this.spentRatio || 0) + this.savedRatio) * 100);
    }

    get progressLabel() {
        const spent = Math.round((this.spentRatio || 0) * 100);
        const saved = Math.round(this.savedRatio * 100);
        return saved > 0 ? `${spent}% of income spent, ${saved}% saved` : `${spent}% of income spent`;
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
        const { normalized, display } = applyAmountInput(event.target);
        this.amount = normalized;
        this.amountDisplay = display;
        this.amountError = undefined;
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

    get dateInputLabel() {
        return this.isSavingMode ? 'Date' : 'Date of payment';
    }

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
        if (this.isSavingMode) {
            return this.savingPrimaryLabel;
        }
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
        if (!this.justAdded) {
            return '';
        }
        return this.isSavingMode ? 'Saving recorded' : 'Expense added';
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
        // Enter in a text field = Save & New (expense) or Save (saving). Buttons and tiles handle Enter themselves.
        if (event.key === 'Enter' && !event.isComposing && event.target && event.target.tagName === 'INPUT') {
            if (this.isSavingMode) {
                this.saveSaving();
            } else {
                this.save(true);
            }
        }
    }

    handleSave() {
        if (this.isSavingMode) {
            this.saveSaving();
        } else {
            this.save(false);
        }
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
                description: description || null,
                tripId: this.tripIdToTag
            });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Expense added',
                    message: `${result.expenseName} → ${result.period.periodName}${this.tripSuffix}`,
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

    // ---- Trip ----

    /** Trip__c Id for the next save: the active trip while its chip is on, else null. */
    get tripIdToTag() {
        return this.activeTrip && this.tripOn ? this.activeTrip.id : null;
    }

    get tripSuffix() {
        return this.tripIdToTag ? ` · ✈ ${this.activeTrip.name}` : '';
    }

    get tripChipClass() {
        return `xp-chip trip-chip${this.tripOn ? ' xp-chip-selected' : ''}`;
    }

    get tripPressed() {
        return this.tripOn ? 'true' : 'false';
    }

    get tripCheck() {
        return this.tripOn ? '✓' : '';
    }

    get tripChipTitle() {
        return this.tripOn ? 'Tagged with this trip. Tap to leave it out.' : 'Not tagged. Tap to add it to this trip.';
    }

    get tripHint() {
        if (!this.tripOn) {
            return 'Not part of the trip';
        }
        return this.isSavingMode ? 'Counts as money for the trip' : 'Counts in the trip cost';
    }

    handleTripToggle() {
        this.tripOn = !this.tripOn;
    }

    // ---- Mode ----

    get isExpenseMode() {
        return this.mode !== MODE_SAVING;
    }

    get isSavingMode() {
        return this.mode === MODE_SAVING;
    }

    get expenseModeClass() {
        return `segment segment_mode${this.isExpenseMode ? ' segment_selected' : ''}`;
    }

    get savingModeClass() {
        return `segment segment_mode${this.isSavingMode ? ' segment_selected' : ''}`;
    }

    get expenseModePressed() {
        return this.isExpenseMode ? 'true' : 'false';
    }

    get savingModePressed() {
        return this.isSavingMode ? 'true' : 'false';
    }

    handleModeChange(event) {
        const mode = event.currentTarget.dataset.mode === MODE_SAVING ? MODE_SAVING : MODE_EXPENSE;
        if (mode === this.mode) {
            return;
        }
        this.mode = mode;
        this.error = undefined;
        this.showCurrencyPicker = false;
        try {
            window.sessionStorage.setItem(MODE_KEY, mode);
        } catch (e) {
            // not remembered, that's fine
        }
        this.focusAmount(false);
    }

    // ---- Saving: type, amounts, currency ----

    get isBuy() {
        return this.savingType !== SELL;
    }

    get buyClass() {
        return `segment${this.isBuy ? ' segment_selected' : ''}`;
    }

    get sellClass() {
        return `segment${this.isBuy ? '' : ' segment_selected'}`;
    }

    get buyPressed() {
        return this.isBuy ? 'true' : 'false';
    }

    get sellPressed() {
        return this.isBuy ? 'false' : 'true';
    }

    handleSavingType(event) {
        this.savingType = event.currentTarget.dataset.value === SELL ? SELL : BUY;
        this.error = undefined;
    }

    get userCurrency() {
        return (this.savings && this.savings.userCurrency) || this.currencyIsoCode;
    }

    // The hero: the amount in the saving currency.
    get foreignAmountLabel() {
        return this.isBuy ? 'You buy' : 'You sell';
    }

    get foreignAmountValue() {
        return numberOf(this.foreignAmount);
    }

    get hufAmountValue() {
        return numberOf(this.hufAmount);
    }

    get foreignAmountStyle() {
        return `width: ${(this.foreignAmountDisplay || '0').length + 0.4}ch;`;
    }

    get foreignAmountInputClass() {
        return `amount-input xp-amount xp-amount-xl${this.foreignAmountError ? ' amount-input_invalid' : ''}`;
    }

    get foreignAmountWrapClass() {
        return `amount-field${this.foreignAmountError ? ' amount-field_invalid' : ''}`;
    }

    get foreignAmountInvalid() {
        return this.foreignAmountError ? 'true' : 'false';
    }

    handleForeignAmountInput(event) {
        const { normalized, display } = applyAmountInput(event.target);
        this.foreignAmount = normalized;
        this.foreignAmountDisplay = display;
        this.foreignAmountError = undefined;
    }

    handleHufAmountInput(event) {
        const { normalized, display } = applyAmountInput(event.target);
        this.hufAmount = normalized;
        this.hufAmountDisplay = display;
        this.hufAmountError = undefined;
    }

    get savingCurrencyList() {
        return (this.savings && this.savings.currencies) || [];
    }

    // The currency that one tap on the chip switches to (the next one in the list); undefined with a single currency.
    get nextSavingCurrency() {
        const list = this.savingCurrencyList;
        if (list.length < 2) {
            return undefined;
        }
        const index = list.findIndex((option) => option.isoCode === this.savingCurrency);
        return list[(index + 1) % list.length].isoCode;
    }

    get canSwitchSavingCurrency() {
        return Boolean(this.nextSavingCurrency);
    }

    get savingCurrencyChipLabel() {
        const next = this.nextSavingCurrency;
        return next ? `Currency ${this.savingCurrency}. Switch to ${next}` : `Currency ${this.savingCurrency || ''}`;
    }

    handleSavingCurrencySwitch() {
        const next = this.nextSavingCurrency;
        if (next) {
            this.savingCurrency = next;
            this.error = undefined;
        }
    }

    get selectedSavingCurrency() {
        return this.savingCurrencyList.find((option) => option.isoCode === this.savingCurrency);
    }

    // User currency per 1 unit of savingCurrency at the org's current rate; null without a rate.
    get savingUnitPrice() {
        const option = this.selectedSavingCurrency;
        if (!option) {
            return null;
        }
        if (Number(option.rate) > 0) {
            return 1 / Number(option.rate);
        }
        return Number(option.unitPrice) > 0 ? Number(option.unitPrice) : null;
    }

    // The currency amount in the user currency at the current rate, as SavingTriggerHandler estimates it; null without
    // an amount or a rate.
    get estimatedHuf() {
        const unitPrice = this.savingUnitPrice;
        if (!unitPrice || !(this.foreignAmountValue > 0)) {
            return null;
        }
        return this.foreignAmountValue * unitPrice;
    }

    get hufLabel() {
        return `${this.isBuy ? 'You paid' : 'You received'} (${this.userCurrency || ''})`;
    }

    get hufPlaceholder() {
        const estimate = this.estimatedHuf;
        return estimate ? `≈ ${formatNumber(estimate, 0)} at current rate` : 'Leave empty to estimate';
    }

    get rateHint() {
        const currency = this.savingCurrency;
        const user = this.userCurrency;
        if (!currency) {
            return '';
        }
        if (this.foreignAmountValue > 0 && this.hufAmountValue > 0) {
            return `Rate ≈ ${formatNumber(this.hufAmountValue / this.foreignAmountValue, 2)} ${user}/${currency}`;
        }
        const estimate = this.estimatedHuf;
        if (estimate) {
            return `≈ ${formatMoney(estimate, user, 0)} at current rate (estimate)`;
        }
        const unitPrice = this.savingUnitPrice;
        if (unitPrice) {
            return `1 ${currency} ≈ ${formatMoney(unitPrice, user, 2)} at current rate`;
        }
        return '';
    }

    // ---- Saving: note ----

    get noteMax() {
        return NOTE_MAX;
    }

    get noteCounter() {
        const length = (this.note || '').length;
        return length >= NOTE_MAX - 10 ? `${length}/${NOTE_MAX}` : undefined;
    }

    handleNoteChange(event) {
        this.note = event.target.value;
    }

    // ---- Saving: goal (Buy only) ----

    get showGoal() {
        const savings = this.savings;
        return Boolean(
            this.isBuy &&
                this.currentPeriod &&
                savings &&
                savings.goalCurrency &&
                Number(savings.goalMax) > 0 &&
                savings.netSaved !== undefined &&
                savings.netSaved !== null
        );
    }

    get netSavedInGoal() {
        return (this.savings && Number(this.savings.netSavedInGoalCurrency)) || 0;
    }

    // Goal currency per 1 unit of savingCurrency; null without a rate.
    get savingGoalUnitRate() {
        const savings = this.savings;
        if (!savings || !savings.goalCurrency) {
            return null;
        }
        if (this.savingCurrency === savings.goalCurrency) {
            return 1;
        }
        const option = this.selectedSavingCurrency;
        if (option && Number(option.goalUnitRate) > 0) {
            return Number(option.goalUnitRate);
        }
        // Older server response: go through the user currency.
        const unitPrice = this.savingUnitPrice;
        return unitPrice && Number(savings.goalRate) > 0 ? unitPrice * Number(savings.goalRate) : null;
    }

    // The currency amount being entered, in goal currency (converted at the current rate for another currency).
    get pendingInGoal() {
        if (!this.showGoal || !(this.foreignAmountValue > 0)) {
            return 0;
        }
        const rate = this.savingGoalUnitRate;
        return rate ? this.foreignAmountValue * rate : 0;
    }

    get pendingConverted() {
        return this.pendingInGoal > 0 && this.savingCurrency !== this.savings.goalCurrency;
    }

    get goalRangeText() {
        const savings = this.savings;
        return `goal ${formatNumber(Number(savings.goalMin) || 0, 0)}–${formatMoney(savings.goalMax, savings.goalCurrency, 0)}`;
    }

    get goalText() {
        const savings = this.savings;
        const netSaved = Number(savings.netSaved) || 0;
        if (netSaved === 0 && this.netSavedInGoal === 0) {
            return `This period: nothing saved yet · ${this.goalRangeText}`;
        }
        const approx = savings.netSavedInGoalEstimated ? '≈ ' : '';
        return `This period: ${approx}${formatMoney(this.netSavedInGoal, savings.goalCurrency, 0)} · ${this.goalRangeText}`;
    }

    get goalSavedPercent() {
        return Math.round(clampPercent((this.netSavedInGoal * 100) / Number(this.savings.goalMax)));
    }

    get goalSavedStyle() {
        return `width: ${this.goalSavedPercent}%;`;
    }

    get goalPendingStyle() {
        const pending = clampPercent((this.pendingInGoal * 100) / Number(this.savings.goalMax));
        return `width: ${Math.min(100 - this.goalSavedPercent, Math.round(pending))}%;`;
    }

    get showGoalMin() {
        const min = Number(this.savings.goalMin);
        return min > 0 && min < Number(this.savings.goalMax);
    }

    get goalMinStyle() {
        return `left: ${clampPercent((Number(this.savings.goalMin) * 100) / Number(this.savings.goalMax))}%;`;
    }

    get goalAriaLabel() {
        return `${this.goalSavedPercent}% of the savings goal`;
    }

    get goalAfterText() {
        const savings = this.savings;
        const pending = this.pendingInGoal;
        const total = this.netSavedInGoal + pending;
        const reached = Number(savings.goalMin) > 0 && total >= Number(savings.goalMin);
        if (pending > 0) {
            const approx = this.pendingConverted || savings.netSavedInGoalEstimated ? '≈ ' : '';
            return `With this one: ${approx}${formatMoney(total, savings.goalCurrency, 0)}${reached ? ' · goal reached ✓' : ''}`;
        }
        return reached ? 'Goal reached ✓' : undefined;
    }

    // ---- Saving: save ----

    get savingPrimaryLabel() {
        if (this.justAdded === 'primary') {
            return this.isBuy ? 'Saved ✓' : 'Sold ✓';
        }
        if (this.saving && this.savingTarget === 'primary') {
            return 'Saving…';
        }
        const currency = this.savingCurrency || '';
        const amount = this.foreignAmountValue;
        if (this.isBuy) {
            return amount > 0 ? `Save ${formatMoney(amount, currency)}` : `Save to ${currency}`;
        }
        return amount > 0 ? `Sell ${formatMoney(amount, currency)}` : `Sell ${currency}`;
    }

    validateSaving() {
        let valid = true;
        if (!(this.foreignAmountValue > 0)) {
            this.foreignAmountError = 'Enter an amount greater than zero';
            valid = false;
        }
        if (this.hufAmount && !(this.hufAmountValue > 0)) {
            this.hufAmountError = 'Enter an amount greater than zero, or leave it empty';
            valid = false;
        }
        if (!this.savingCurrency) {
            this.error = 'Choose the currency.';
            valid = false;
        }
        if (!this.paymentDate) {
            this.error = 'Choose the date.';
            valid = false;
        }
        if (this.foreignAmountError) {
            this.focusAmount(true);
        }
        return valid;
    }

    async saveSaving() {
        if (this.saving) {
            return;
        }
        this.error = undefined;
        if (!this.validateSaving()) {
            return;
        }
        this.saving = true;
        this.savingTarget = 'primary';
        const isBuy = this.isBuy;
        try {
            const note = (this.note || '').trim();
            const result = await createSaving({
                type: isBuy ? BUY : SELL,
                amount: this.hufAmountValue > 0 ? this.hufAmountValue : null,
                foreignCurrency: this.savingCurrency,
                foreignAmount: this.foreignAmountValue,
                savingDate: this.paymentDate,
                note: note || null,
                tripId: this.tripIdToTag
            });
            const amountText = formatMoney(result.foreignAmount, result.foreignCurrency || this.savingCurrency);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: isBuy ? 'Saving recorded' : 'Sale recorded',
                    message: `${result.savingName} → ${result.period.periodName} · ${amountText}${this.tripSuffix}`,
                    variant: 'success'
                })
            );
            this.flashSuccess('primary');
            notifyRecordUpdateAvailable([{ recordId: result.period.periodId }]);
            this.publishEvent('savingCreated', result.savingId, result.period.periodId);
            await this.refreshData();
            this.resetSavingForm();
            if (this.utilityId) {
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

    resetSavingForm() {
        this.savingType = BUY;
        this.foreignAmount = '';
        this.foreignAmountDisplay = '';
        this.foreignAmountError = undefined;
        this.hufAmount = '';
        this.hufAmountDisplay = '';
        this.hufAmountError = undefined;
        this.note = '';
        this.savingCurrency = this.savings ? this.savings.defaultCurrency : this.savingCurrency;
        this.paymentDate = todayIso();
        this.showDateInput = false;
        this.focusAmount(false);
    }
}
