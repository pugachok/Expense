import { LightningElement, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { refreshApex } from '@salesforce/apex';
import { EnclosingUtilityId, minimize } from 'lightning/platformUtilityBarApi';
import getFormData from '@salesforce/apex/QuickExpenseController.getFormData';
import createExpense from '@salesforce/apex/QuickExpenseController.createExpense';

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
    error;
    saving = false;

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
            this.error = undefined;
        } else if (error) {
            this.error = errorMessage(error);
        }
    }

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

    isValid() {
        return [...this.template.querySelectorAll('.field')].reduce(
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
