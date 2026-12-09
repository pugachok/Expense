import { LightningElement, api } from 'lwc';
import { prefersReducedMotion } from 'c/expenseCockpitFormat';

const SIZE = 200;
const STROKE = 14;
const RADIUS = (SIZE - STROKE) / 2 - 4;
const CIRCUMFERENCE = 2 * Math.PI * RADIUS;

/**
 * Animated progress ring (SVG). The fill sweeps from 0 to `percent` on first render and moves smoothly on changes.
 * An optional tick marks `pacePercent` (where the fill should be on an even pace). Centre content goes in the slot.
 */
export default class ExpenseCockpitRing extends LightningElement {
    /** 0..100+ ; anything above 100 draws a full ring. */
    @api percent = 0;
    /** null/undefined hides the pace tick. */
    @api pacePercent;
    /** 'ok', 'warn' or 'over'. */
    @api tone = 'ok';
    @api label;

    shownPercent = 0;
    _started = false;

    renderedCallback() {
        if (this._started) {
            this.shownPercent = this.clampedPercent;
            return;
        }
        this._started = true;
        if (prefersReducedMotion() || typeof requestAnimationFrame !== 'function') {
            this.shownPercent = this.clampedPercent;
            return;
        }
        // Two frames: the browser must paint the empty ring before the transition can run.
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        requestAnimationFrame(() => {
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            requestAnimationFrame(() => {
                this.shownPercent = this.clampedPercent;
            });
        });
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
