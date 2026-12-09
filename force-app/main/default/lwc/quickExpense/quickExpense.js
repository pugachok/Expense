import { LightningElement, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { refreshApex } from '@salesforce/apex';
import { EnclosingUtilityId, minimize } from 'lightning/platformUtilityBarApi';
import getFormData from '@salesforce/apex/QuickExpenseController.getFormData';
import createExpense from '@salesforce/apex/QuickExpenseController.createExpense';
import createPeriod from '@salesforce/apex/QuickExpenseController.createPeriod';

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

function errorMessage(error) {
    if (!error) {
        return undefined;
    }
    if (error.body && typeof error.body.message === 'string') {
        return error.body.message;
    }
    return error.message || 'Unknown error';
}

export default class QuickExpense extends LightningElement {
    amount;
    category;
    defaultCategory;
    paymentDate = todayIso();
    currencyIsoCode;
    description;

    categories = [];
    currencies = [];
    currentPeriod;
    comparison;
    newPeriodDefaults;
    loaded = false;
    error;
    saving = false;

    showNewPeriod = false;
    newPeriodName;
    newPeriodNameEdited = false;
    newPeriodStartDate;
    newPeriodIncome;
    newPeriodCurrency;
    newPeriodError;
    creatingPeriod = false;

    wiredFormData;

    @wire(EnclosingUtilityId)
    utilityId;

    @wire(getFormData)
    handleFormData(result) {
        this.wiredFormData = result;
        const { data, error } = result;
        if (data) {
            this.categories = data.categories;
            this.currencies = data.currencies;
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

    // Spending less than last period is good news.
    get comparisonClass() {
        const trend = this.comparison && this.comparison.trend;
        let color = 'slds-text-color_weak';
        if (trend === 'less') {
            color = 'slds-text-color_success';
        } else if (trend === 'more') {
            color = 'slds-text-color_error';
        }
        return `slds-m-top_xx-small slds-text-title_bold ${color}`;
    }

    // ---- New period ----

    handleNewPeriodOpen() {
        const defaults = this.newPeriodDefaults || {};
        this.newPeriodStartDate = defaults.startDate || todayIso();
        this.newPeriodName = defaults.name || suggestPeriodName(this.newPeriodStartDate);
        this.newPeriodNameEdited = false;
        this.newPeriodIncome = defaults.income;
        this.newPeriodCurrency = defaults.currencyIsoCode || this.currencyIsoCode;
        this.newPeriodError = undefined;
        this.showNewPeriod = true;
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => {
            const nameInput = this.template.querySelector('.period-name');
            if (nameInput) {
                nameInput.focus();
            }
        }, 0);
    }

    handleNewPeriodCancel() {
        this.showNewPeriod = false;
        this.newPeriodError = undefined;
    }

    handleNewPeriodNameChange(event) {
        this.newPeriodName = event.detail.value;
        this.newPeriodNameEdited = true;
    }

    // Keeps the suggested name in step with the start date until the user types a name of their own.
    handleNewPeriodStartChange(event) {
        this.newPeriodStartDate = event.detail.value;
        if (!this.newPeriodNameEdited) {
            this.newPeriodName = suggestPeriodName(this.newPeriodStartDate);
        }
    }

    handleNewPeriodIncomeChange(event) {
        this.newPeriodIncome = event.detail.value;
    }

    handleNewPeriodCurrencyChange(event) {
        this.newPeriodCurrency = event.detail.value;
    }

    // Enter in the mini-form creates the period instead of saving an expense.
    handleNewPeriodKeyUp(event) {
        event.stopPropagation();
        if (event.key === 'Enter') {
            this.handleNewPeriodCreate();
        } else if (event.key === 'Escape') {
            this.handleNewPeriodCancel();
        }
    }

    async handleNewPeriodCreate() {
        if (this.creatingPeriod || !this.isValid('.period-field')) {
            return;
        }
        this.creatingPeriod = true;
        this.newPeriodError = undefined;
        try {
            const income =
                this.newPeriodIncome === undefined || this.newPeriodIncome === null || this.newPeriodIncome === ''
                    ? null
                    : Number(this.newPeriodIncome);
            const period = await createPeriod({
                name: this.newPeriodName,
                startDate: this.newPeriodStartDate,
                income,
                currencyIsoCode: this.newPeriodCurrency
            });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Period created',
                    message: `${period.periodName} starts on ${period.startDate}`,
                    variant: 'success'
                })
            );
            this.showNewPeriod = false;
            await refreshApex(this.wiredFormData);
        } catch (error) {
            this.newPeriodError = errorMessage(error);
        } finally {
            this.creatingPeriod = false;
        }
    }

    // ---- Expense ----

    handleAmountChange(event) {
        this.amount = event.detail.value;
    }

    handleCategoryChange(event) {
        this.category = event.detail.value;
    }

    handleDateChange(event) {
        this.paymentDate = event.detail.value;
    }

    handleCurrencyChange(event) {
        this.currencyIsoCode = event.detail.value;
    }

    handleDescriptionChange(event) {
        this.description = event.detail.value;
    }

    handleKeyUp(event) {
        if (event.key === 'Enter') {
            this.save(true);
        }
    }

    handleSave() {
        this.save(false);
    }

    handleSaveAndNew() {
        this.save(true);
    }

    async save(keepOpen) {
        if (this.saving || !this.isValid()) {
            return;
        }
        this.saving = true;
        this.error = undefined;
        try {
            const result = await createExpense({
                amount: this.amount,
                category: this.category,
                paymentDate: this.paymentDate,
                currencyIsoCode: this.currencyIsoCode,
                description: this.description
            });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Expense added',
                    message: `${result.expenseName} → ${result.period.periodName}`,
                    variant: 'success'
                })
            );
            notifyRecordUpdateAvailable([{ recordId: result.period.periodId }]);
            await refreshApex(this.wiredFormData);
            this.resetForm(keepOpen);
            if (!keepOpen && this.utilityId) {
                minimize(this.utilityId);
            }
        } catch (error) {
            this.error = errorMessage(error);
        } finally {
            this.saving = false;
        }
    }

    isValid(selector = '.field') {
        return [...this.template.querySelectorAll(selector)].reduce(
            (valid, input) => input.reportValidity() && valid,
            true
        );
    }

    // Save & New keeps date, currency and category for the next expense.
    resetForm(keepOpen) {
        this.amount = undefined;
        this.description = undefined;
        if (!keepOpen) {
            this.category = this.defaultCategory;
            this.paymentDate = todayIso();
        }
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => {
            const amountInput = this.template.querySelector('.amount');
            if (amountInput) {
                amountInput.focus();
            }
        }, 0);
    }
}
