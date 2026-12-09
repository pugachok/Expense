/*
 * Formatting helpers shared by the expenseCockpit components.
 * Numbers use the user's locale (thousands separators); dates are English ("27 Nov", "Mon, 7 Dec") like the rest of
 * the app. Apex Date values arrive as 'YYYY-MM-DD' strings and are handled as UTC calendar dates.
 */
import LOCALE from '@salesforce/i18n/locale';

const ZERO_DECIMAL_CURRENCIES = new Set(['HUF', 'JPY', 'KRW', 'ISK', 'CLP', 'VND']);
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const WEEKDAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const DAY_MS = 86400000;

const formatters = new Map();

function numberFormatter(digits, compact) {
    const key = `${digits}|${compact ? 'c' : ''}`;
    if (!formatters.has(key)) {
        // Full amounts follow the user's locale and always group thousands (pl-PL would leave 4-digit numbers
        // ungrouped); compact axis labels are English ('150K') like the rest of the UI.
        const options = compact
            ? { notation: 'compact', maximumFractionDigits: 1 }
            : { minimumFractionDigits: digits, maximumFractionDigits: digits, useGrouping: 'always' };
        let formatter;
        try {
            formatter = new Intl.NumberFormat(compact ? 'en-US' : LOCALE || 'en-US', options);
        } catch (e) {
            formatter = new Intl.NumberFormat('en-US', options);
        }
        formatters.set(key, formatter);
    }
    return formatters.get(key);
}

/** Decimal places to show: none for HUF and the like, none for whole amounts, else 2. */
export function fractionDigits(value, currencyCode) {
    if (ZERO_DECIMAL_CURRENCIES.has(currencyCode)) {
        return 0;
    }
    const n = Math.abs(Number(value) || 0);
    return Math.abs(n - Math.round(n)) < 0.005 ? 0 : 2;
}

/** Number only, e.g. 1116060 HUF -> '1 116 060' (separator from the locale). */
export function formatNumber(value, currencyCode, digits) {
    const n = Number(value) || 0;
    const d = digits === undefined ? fractionDigits(n, currencyCode) : digits;
    return numberFormatter(d, false).format(d === 0 ? Math.round(n) : n);
}

/** Number with the ISO code, e.g. '25 000 HUF'. */
export function formatMoney(value, currencyCode) {
    const text = formatNumber(value, currencyCode);
    return currencyCode ? `${text} ${currencyCode}` : text;
}

/** Short axis label, e.g. 150000 -> '150K'. */
export function formatCompact(value) {
    return numberFormatter(0, true).format(Number(value) || 0);
}

/** 'YYYY-MM-DD' -> Date at UTC midnight; undefined for empty input. */
export function parseDate(iso) {
    if (!iso) {
        return undefined;
    }
    const [y, m, d] = String(iso).slice(0, 10).split('-').map(Number);
    return new Date(Date.UTC(y, m - 1, d));
}

/** Date -> 'YYYY-MM-DD'. */
export function toIso(date) {
    return date ? date.toISOString().slice(0, 10) : undefined;
}

export function addDays(date, days) {
    return new Date(date.getTime() + days * DAY_MS);
}

/** '27 Nov', or '27 Nov 2024' with the year. */
export function formatShortDate(date, withYear) {
    if (!date) {
        return '';
    }
    const text = `${date.getUTCDate()} ${MONTHS[date.getUTCMonth()]}`;
    return withYear ? `${text} ${date.getUTCFullYear()}` : text;
}

/** 'Mon, 7 Dec' (year added when it is not the given current year). */
export function formatWeekdayDate(date, currentYear) {
    if (!date) {
        return '';
    }
    const text = `${WEEKDAYS[date.getUTCDay()]}, ${formatShortDate(date)}`;
    return currentYear && date.getUTCFullYear() !== currentYear ? `${text} ${date.getUTCFullYear()}` : text;
}

/** '#2E9E5B', 0.15 -> 'rgba(46, 158, 91, 0.15)'. Falls back to slate for anything that is not a hex colour. */
export function hexToRgba(hex, alpha) {
    let h = String(hex || '').trim().replace('#', '');
    if (h.length === 3) {
        h = h
            .split('')
            .map((c) => c + c)
            .join('');
    }
    if (!/^[0-9a-fA-F]{6}$/.test(h)) {
        h = '94A3B8';
    }
    const r = parseInt(h.slice(0, 2), 16);
    const g = parseInt(h.slice(2, 4), 16);
    const b = parseInt(h.slice(4, 6), 16);
    return `rgba(${r}, ${g}, ${b}, ${alpha})`;
}

/** true when the user asked the OS for less motion. */
export function prefersReducedMotion() {
    try {
        return typeof window !== 'undefined' && window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    } catch (e) {
        return false;
    }
}
