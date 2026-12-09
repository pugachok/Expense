import { LightningElement, api } from 'lwc';
import { formatNumber, fractionDigits, prefersReducedMotion } from 'c/expenseCockpitFormat';

const DURATION_MS = 900;

function easeOutCubic(t) {
    return 1 - Math.pow(1 - t, 3);
}

/**
 * Money amount that counts up to its value on first render and tweens to every new value.
 * Font size, weight and colour are inherited from the parent; the ISO code is drawn smaller.
 */
export default class ExpenseCockpitAmount extends LightningElement {
    @api currencyCode;
    /** Hide the ISO code. */
    @api hideCurrency = false;

    shown = 0;
    _value = 0;
    _connected = false;
    _frame;

    @api
    get value() {
        return this._value;
    }
    set value(v) {
        const target = Number(v) || 0;
        this._value = target;
        if (this._connected) {
            this.animateTo(target);
        }
    }

    connectedCallback() {
        this._connected = true;
        this.animateTo(this._value);
    }

    disconnectedCallback() {
        this._connected = false;
        this.cancel();
    }

    get formatted() {
        // Digits of the final value, so decimals do not flicker while counting.
        return formatNumber(this.shown, this.currencyCode, fractionDigits(this._value, this.currencyCode));
    }

    get showCurrency() {
        return !this.hideCurrency && !!this.currencyCode;
    }

    get ariaText() {
        return `${formatNumber(this._value, this.currencyCode)}${this.showCurrency ? ' ' + this.currencyCode : ''}`;
    }

    animateTo(target) {
        this.cancel();
        const from = this.shown;
        if (from === target || prefersReducedMotion() || typeof requestAnimationFrame !== 'function') {
            this.shown = target;
            return;
        }
        const start = Date.now();
        const step = () => {
            const t = Math.min(1, (Date.now() - start) / DURATION_MS);
            this.shown = from + (target - from) * easeOutCubic(t);
            if (t < 1) {
                // eslint-disable-next-line @lwc/lwc/no-async-operation
                this._frame = requestAnimationFrame(step);
            } else {
                this.shown = target;
                this._frame = undefined;
            }
        };
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._frame = requestAnimationFrame(step);
    }

    cancel() {
        if (this._frame && typeof cancelAnimationFrame === 'function') {
            cancelAnimationFrame(this._frame);
        }
        this._frame = undefined;
    }
}
