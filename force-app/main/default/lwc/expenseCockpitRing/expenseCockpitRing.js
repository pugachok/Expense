import { LightningElement, api } from 'lwc';
import { formatNumber, fractionDigits, prefersReducedMotion } from 'c/expenseCockpitFormat';

const SIZE = 200;
const STROKE = 14;
const RADIUS = (SIZE - STROKE) / 2 - 4;
const CIRCUMFERENCE = 2 * Math.PI * RADIUS;
// Usable width for centre text inside the ring (viewBox units).
const TEXT_WIDTH = (RADIUS - STROKE / 2) * 2 * 0.86;
const AMOUNT_MAX_FONT = 30;
const COUNT_DURATION_MS = 900;

function easeOutCubic(t) {
    return 1 - Math.pow(1 - t, 3);
}

/**
 * Animated progress ring (SVG) in three parts: spent (`percent`, clockwise from the top, tone colour), saved
 * (`savedPercent`, a calm sky arc reserved at the end of the ring, counter-clockwise from the top) and free (the
 * track between them). Both arcs sweep in on first render and move smoothly on changes; spent is drawn over saved
 * when it runs into it (overspent).
 * An optional tick marks `pacePercent` (where the spent fill should be on an even pace).
 * Centre text (caption, amount that counts up, sub line) is drawn inside the SVG, so it stays centred and scales
 * with the ring in every browser, including the Salesforce mobile app.
 */
export default class ExpenseCockpitRing extends LightningElement {
    /** 0..100+ ; anything above 100 draws a full ring. */
    @api percent = 0;
    /** Saved share of the ring, 0..100; 0 hides the saved arc. */
    @api savedPercent = 0;
    /** null/undefined hides the pace tick. */
    @api pacePercent;
    /** 'ok', 'warn' or 'over'. */
    @api tone = 'ok';
    @api label;
    /** Small uppercase line above the amount, e.g. 'Left · HUF'. */
    @api caption;
    /** Line below the amount, e.g. 'of 1 116 060 HUF'. */
    @api subText;
    @api currencyCode;

    shownPercent = 0;
    shownSaved = 0;
    shownAmount = 0;
    _amount = 0;
    _started = false;
    _connected = false;
    _frame;

    @api
    get amount() {
        return this._amount;
    }
    set amount(v) {
        this._amount = Number(v) || 0;
        if (this._connected) {
            this.countTo(this._amount);
        }
    }

    connectedCallback() {
        this._connected = true;
        this.countTo(this._amount);
    }

    disconnectedCallback() {
        this._connected = false;
        if (this._frame && typeof cancelAnimationFrame === 'function') {
            cancelAnimationFrame(this._frame);
        }
    }

    countTo(target) {
        if (this._frame && typeof cancelAnimationFrame === 'function') {
            cancelAnimationFrame(this._frame);
        }
        const from = this.shownAmount;
        if (from === target || prefersReducedMotion() || typeof requestAnimationFrame !== 'function') {
            this.shownAmount = target;
            return;
        }
        const start = Date.now();
        const step = () => {
            const t = Math.min(1, (Date.now() - start) / COUNT_DURATION_MS);
            this.shownAmount = from + (target - from) * easeOutCubic(t);
            if (t < 1) {
                // eslint-disable-next-line @lwc/lwc/no-async-operation
                this._frame = requestAnimationFrame(step);
            } else {
                this.shownAmount = target;
                this._frame = undefined;
            }
        };
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._frame = requestAnimationFrame(step);
    }

    get amountText() {
        return formatNumber(this.shownAmount, this.currencyCode, fractionDigits(this._amount, this.currencyCode));
    }

    // Font size from the final value's length, so the text never overflows the ring and doesn't jump while counting.
    get amountFontSize() {
        const finalText = formatNumber(this._amount, this.currencyCode, fractionDigits(this._amount, this.currencyCode));
        const size = TEXT_WIDTH / (Math.max(finalText.length, 1) * 0.6);
        return Math.min(AMOUNT_MAX_FONT, size).toFixed(1);
    }

    get captionText() {
        return (this.caption || '').toUpperCase();
    }

    get hasSubText() {
        return !!this.subText;
    }

    get subFontSize() {
        const size = TEXT_WIDTH / (Math.max((this.subText || '').length, 1) * 0.56);
        return Math.min(12, size).toFixed(1);
    }

    renderedCallback() {
        if (this._started) {
            this.showTargets();
            return;
        }
        this._started = true;
        if (prefersReducedMotion() || typeof requestAnimationFrame !== 'function') {
            this.showTargets();
            return;
        }
        // Two frames: the browser must paint the empty ring before the transition can run.
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        requestAnimationFrame(() => {
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            requestAnimationFrame(() => {
                this.showTargets();
            });
        });
    }

    showTargets() {
        // Only assign on change: assigning the same value is a no-op, a different one re-renders once.
        if (this.shownPercent !== this.clampedPercent) {
            this.shownPercent = this.clampedPercent;
        }
        if (this.shownSaved !== this.clampedSaved) {
            this.shownSaved = this.clampedSaved;
        }
    }

    get clampedSaved() {
        const p = Number(this.savedPercent) || 0;
        return Math.max(0, Math.min(100, p));
    }

    get savedDashOffset() {
        return (CIRCUMFERENCE * (1 - this.shownSaved / 100)).toFixed(2);
    }

    // Rotate so the arc starts at the top, then mirror around the vertical axis so it runs counter-clockwise.
    get mirrorRotate() {
        return `translate(${SIZE} 0) scale(-1 1) rotate(-90 ${SIZE / 2} ${SIZE / 2})`;
    }

    get savedClass() {
        return `saved${this.shownSaved <= 0 ? ' is-empty' : ''}`;
    }

    get clampedPercent() {
        const p = Number(this.percent) || 0;
        return Math.max(0, Math.min(100, p));
    }

    get viewBox() {
        return `0 0 ${SIZE} ${SIZE}`;
    }

    get center() {
        return SIZE / 2;
    }

    get radius() {
        return RADIUS;
    }

    get strokeWidth() {
        return STROKE;
    }

    get dashArray() {
        return CIRCUMFERENCE.toFixed(2);
    }

    get dashOffset() {
        return (CIRCUMFERENCE * (1 - this.shownPercent / 100)).toFixed(2);
    }

    get rotate() {
        return `rotate(-90 ${SIZE / 2} ${SIZE / 2})`;
    }

    get progressClass() {
        const tone = ['ok', 'warn', 'over'].includes(this.tone) ? this.tone : 'ok';
        return `progress tone-${tone}${this.shownPercent <= 0 ? ' is-empty' : ''}`;
    }

    get hasPace() {
        return this.pacePercent !== null && this.pacePercent !== undefined && !isNaN(Number(this.pacePercent));
    }

    get paceX() {
        return this.pacePoint().x;
    }

    get paceY() {
        return this.pacePoint().y;
    }

    pacePoint() {
        const p = Math.max(0, Math.min(100, Number(this.pacePercent) || 0));
        const angle = (p / 100) * 2 * Math.PI - Math.PI / 2;
        return {
            x: (SIZE / 2 + RADIUS * Math.cos(angle)).toFixed(2),
            y: (SIZE / 2 + RADIUS * Math.sin(angle)).toFixed(2)
        };
    }
}
