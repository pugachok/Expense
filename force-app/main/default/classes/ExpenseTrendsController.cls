/**
 * Backend of the expenseTrends LWC (Expenses app "Trends" tab): spending over the last N accounting periods,
 * Accounting_for_Expenses_and_Income__c, split by category, in a single call.
 *
 * Range: the last N periods by Date_Period__c up to and including the current period (the last one that starts on or
 * before today, ordered like AccountingPeriodService: Date_Period__c, CreatedDate, Id), oldest first. Future periods are
 * left out. A degenerate period whose Period_End__c is before its start (two periods with the same start date) has no
 * days and no expenses, so it is skipped.
 *
 * Complete vs current: the current period is still running. It is shown (isCurrent = true) but every average, the most
 * expensive / cheapest period, the category trends and the year-over-year comparison use complete periods only.
 *
 * Currency: everything is returned in one display currency, the current period's currency (HUF in practice).
 * - Period totals, income and net savings are the period fields (Total_Expenses__c and Net_Savings__c are platform
 *   roll-ups) in the period currency, converted into the display currency at the static CurrencyType rates.
 * - Category sums come from an aggregate SUM(Amount__c) GROUP BY, which a multi-currency org returns in the corporate
 *   currency; they are converted into the display currency with the same rates (see PeriodSummaryService).
 *
 * Three SOQL queries per call, whatever the range: periods, currency rates and one aggregate over the range.
 */
public with sharing class ExpenseTrendsController {
	public static final Integer DEFAULT_PERIOD_COUNT = 12;
	public static final Integer MAX_PERIOD_COUNT = 24;
	/** Complete periods per side of the year-over-year comparison. */
	public static final Integer YEAR_PERIODS = 12;

	public static final String TREND_UP = 'up';
	public static final String TREND_DOWN = 'down';
	public static final String TREND_SAME = 'same';
	/** Spent in the last complete period, nothing before it. */
	public static final String TREND_NEW = 'new';

	@TestVisible
	private static final String NO_CATEGORY_LABEL = 'No category';
	private static final String NO_CATEGORY_KEY = '';
	// Same neutral look as CategoryStyleService uses for a category without a style record.
	private static final String FALLBACK_COLOR = '#94A3B8';
	private static final String FALLBACK_ICON = '💸';
	private static final List<String> MONTHS = new List<String>{
		'jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'
	};

	@TestVisible
	private static Date todayOverride;
	/** Tests: replaces CurrencyType rates (ISO code -> units per 1 corporate unit). */
	@TestVisible
	private static Map<String, Decimal> ratesOverride;

	public class Trends {
		/** false when no period starts on or before today: everything else is empty. */
		@AuraEnabled public Boolean hasPeriods = false;
		@AuraEnabled public Date today;
		/** The range actually used (requested count, clamped to 1..MAX_PERIOD_COUNT). */
		@AuraEnabled public Integer periodCount;
		/** Display currency of every amount: the current period's currency. */
		@AuraEnabled public String currencyIsoCode;
		/** Oldest first; the last one is the current (running) period. */
		@AuraEnabled public List<PeriodPoint> periods = new List<PeriodPoint>();
		/** Categories with spending in the range, largest range total first. */
		@AuraEnabled public List<CategoryTrend> categories = new List<CategoryTrend>();
		@AuraEnabled public Summary summary;
	}

	public class PeriodPoint {
		@AuraEnabled public Id id;
		@AuraEnabled public String name;
		/** Short month label, e.g. 'Dec' (from the name, else the month of start + 15 days). */
		@AuraEnabled public String monthLabel;
		@AuraEnabled public Integer year;
		@AuraEnabled public Date startDate;
		/** Period_End__c; null for the latest (open) period. */
		@AuraEnabled public Date endDate;
		@AuraEnabled public Boolean isCurrent = false;
		/** Total_Expenses__c. */
		@AuraEnabled public Decimal total = 0;
		/** All_Income__c. */
		@AuraEnabled public Decimal income = 0;
		/** Net_Savings__c. */
		@AuraEnabled public Decimal netSavings = 0;
		/** income - total - net savings. */
		@AuraEnabled public Decimal freeBalance = 0;
	}

	public class CategoryTrend {
		/** Picklist API value; '' for expenses without a category. */
		@AuraEnabled public String value;
		@AuraEnabled public String label;
		@AuraEnabled public String color;
		@AuraEnabled public String icon;
		/** Sum over the whole range, current period included. */
		@AuraEnabled public Decimal total = 0;
		/** Share of all spending in the range in %, one decimal. */
		@AuraEnabled public Decimal sharePercent = 0;
		/** Average per complete period in the range, periods without spending counted as 0. */
		@AuraEnabled public Decimal average = 0;
		/** Last complete period; null without a complete period. */
		@AuraEnabled public Decimal lastValue;
		/** The running period so far. */
		@AuraEnabled public Decimal currentValue = 0;
		/** lastValue vs the average of the complete periods before it, rounded %; null when that average is 0. */
		@AuraEnabled public Integer trendPercent;
		/** 'up', 'down', 'same' or 'new'; null with fewer than two complete periods or nothing spent in either. */
		@AuraEnabled public String trend;
		/** One value per period, aligned with Trends.periods. */
		@AuraEnabled public List<Decimal> series = new List<Decimal>();
	}

	public class Summary {
		/** Complete periods in the range. */
		@AuraEnabled public Integer completeCount = 0;
		/** Averages over complete periods; null without one. */
		@AuraEnabled public Decimal averageSpend;
		@AuraEnabled public Decimal averageIncome;
		@AuraEnabled public Decimal averageNetSavings;
		/** Sum of Total_Expenses__c over the whole range, current period included. */
		@AuraEnabled public Decimal rangeTotal = 0;
		/** Complete periods only; null without one. */
		@AuraEnabled public PeriodRef mostExpensive;
		@AuraEnabled public PeriodRef cheapest;
		/** The running period: spent so far. */
		@AuraEnabled public PeriodRef current;
		/** Last YEAR_PERIODS complete periods vs the YEAR_PERIODS before; null without 2 x YEAR_PERIODS complete periods. */
		@AuraEnabled public YearOverYear yearOverYear;
	}

	public class PeriodRef {
		@AuraEnabled public Id id;
		@AuraEnabled public String name;
		@AuraEnabled public Decimal total;
	}

	public class YearOverYear {
		@AuraEnabled public Integer periods;
		@AuraEnabled public Decimal lastYearTotal;
		@AuraEnabled public Decimal previousYearTotal;
		/** Rounded %; null when the previous year total is 0. */
		@AuraEnabled public Integer percentChange;
		/** 'up', 'down' or 'same'. */
		@AuraEnabled public String trend;
		/** First and last period names of each side, e.g. 'January 2026', 'December 2026'. */
		@AuraEnabled public String lastYearFrom;
		@AuraEnabled public String lastYearTo;
		@AuraEnabled public String previousYearFrom;
		@AuraEnabled public String previousYearTo;
	}

	/**
	 * @param periodCount periods to show, current one included; null or < 1 = DEFAULT_PERIOD_COUNT, capped at MAX_PERIOD_COUNT
	 */
	@AuraEnabled(cacheable=true)
	public static Trends getTrends(Integer periodCount) {
		try {
			return build(clampCount(periodCount));
		} catch (Exception e) {
			AuraHandledException error = new AuraHandledException(e.getMessage());
			error.setMessage(e.getMessage());
			throw error;
		}
	}

	@TestVisible
	private static Integer clampCount(Integer periodCount) {
		if (periodCount == null || periodCount < 1) {
			return DEFAULT_PERIOD_COUNT;
		}
		return Math.min(periodCount, MAX_PERIOD_COUNT);
	}

	private static Date today() {
		return todayOverride != null ? todayOverride : Date.today();
	}

	private static Trends build(Integer periodCount) {
		Trends trends = new Trends();
		trends.today = today();
		trends.periodCount = periodCount;

		// Every period that has started: enough for the range and the year-over-year comparison.
		List<Accounting_for_Expenses_and_Income__c> started = new List<Accounting_for_Expenses_and_Income__c>();
		for (Accounting_for_Expenses_and_Income__c period : [
			SELECT Id, Name, Date_Period__c, Period_End__c, All_Income__c, Total_Expenses__c, Net_Savings__c, CurrencyIsoCode
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Date_Period__c != NULL AND Date_Period__c <= :trends.today
			ORDER BY Date_Period__c ASC, CreatedDate ASC, Id ASC
			LIMIT 5000
		]) {
			if (period.Period_End__c == null || period.Period_End__c >= period.Date_Period__c) {
				started.add(period);
			}
		}
		if (started.isEmpty()) {
			return trends;
		}
		trends.hasPeriods = true;

		Map<String, Decimal> rates = conversionRates();
		Accounting_for_Expenses_and_Income__c current = started[started.size() - 1];
		String displayIso = (String) current.get('CurrencyIsoCode');
		trends.currencyIsoCode = displayIso;

		Integer first = Math.max(0, started.size() - periodCount);
		Map<Id, Integer> indexById = new Map<Id, Integer>();
		for (Integer i = first; i < started.size(); i++) {
			PeriodPoint point = periodPoint(started[i], displayIso, rates);
			point.isCurrent = i == started.size() - 1;
			indexById.put(point.id, trends.periods.size());
			trends.periods.add(point);
		}

		trends.categories = categoryTrends(trends.periods, indexById, displayIso, rates);
		trends.summary = summary(trends.periods, started, displayIso, rates);
		return trends;
	}

	private static PeriodPoint periodPoint(Accounting_for_Expenses_and_Income__c period, String displayIso, Map<String, Decimal> rates) {
		String iso = (String) period.get('CurrencyIsoCode');
		PeriodPoint point = new PeriodPoint();
		point.id = period.Id;
		point.name = period.Name;
		point.startDate = period.Date_Period__c;
		point.endDate = period.Period_End__c;
		point.total = money(convert(nvl(period.Total_Expenses__c), iso, displayIso, rates));
		point.income = money(convert(nvl(period.All_Income__c), iso, displayIso, rates));
		point.netSavings = money(convert(nvl(period.Net_Savings__c), iso, displayIso, rates));
		point.freeBalance = point.income - point.total - point.netSavings;
		setMonthLabel(point);
		return point;
	}

	/** 'December 2026' / 'Dec 2026' -> 'Dec', 2026; anything else -> the month of start + 15 days (salary day is late in the month). */
	@TestVisible
	private static void setMonthLabel(PeriodPoint point) {
		Date fallback = point.startDate.addDays(15);
		point.monthLabel = MONTHS[fallback.month() - 1].capitalize();
		point.year = fallback.year();
		if (String.isBlank(point.name)) {
			return;
		}
		List<String> words = point.name.trim().split('\\s+');
		String head = words[0].toLowerCase();
		if (head.length() >= 3 && MONTHS.contains(head.left(3))) {
			point.monthLabel = head.left(3).capitalize();
		}
		for (String word : words) {
			if (word.length() == 4 && word.isNumeric()) {
				point.year = Integer.valueOf(word);
			}
		}
	}

	private static List<CategoryTrend> categoryTrends(
		List<PeriodPoint> periods,
		Map<Id, Integer> indexById,
		String displayIso,
		Map<String, Decimal> rates
	) {
		Integer size = periods.size();
		Decimal corporateToDisplay = rate(rates, displayIso);
		Map<String, CategoryStyleService.CategoryStyle> styles = new Map<String, CategoryStyleService.CategoryStyle>();
		for (CategoryStyleService.CategoryStyle style : CategoryStyleService.getStyles()) {
			styles.put(style.value, style);
		}

		Map<String, CategoryTrend> byKey = new Map<String, CategoryTrend>();
		Decimal grandTotal = 0;
		Set<Id> periodIds = indexById.keySet();
		for (AggregateResult row : [
			SELECT Accounting_for_Expenses__c periodId, Category__c category, SUM(Amount__c) amount
			FROM Expense__c
			WHERE Accounting_for_Expenses__c IN :periodIds
			GROUP BY Accounting_for_Expenses__c, Category__c
		]) {
			Decimal amount = nvl((Decimal) row.get('amount')) * corporateToDisplay;
			if (amount == 0) {
				continue;
			}
			String category = (String) row.get('category');
			String key = category == null ? NO_CATEGORY_KEY : category;
			CategoryTrend trend = byKey.get(key);
			if (trend == null) {
				trend = newCategoryTrend(category, styles, size);
				byKey.put(key, trend);
			}
			Integer index = indexById.get((Id) row.get('periodId'));
			trend.series[index] = trend.series[index] + amount;
			trend.total += amount;
			grandTotal += amount;
		}

		List<CategoryTrend> result = byKey.values();
		for (CategoryTrend trend : result) {
			for (Integer i = 0; i < size; i++) {
				trend.series[i] = trend.series[i].setScale(2, RoundingMode.HALF_UP);
			}
			trend.total = trend.total.setScale(2, RoundingMode.HALF_UP);
			trend.sharePercent = grandTotal == 0 ? 0 : (trend.total * 100 / grandTotal).setScale(1, RoundingMode.HALF_UP);
			fillStatistics(trend, periods);
		}
		sortByTotalDesc(result);
		return result;
	}

	private static CategoryTrend newCategoryTrend(String category, Map<String, CategoryStyleService.CategoryStyle> styles, Integer size) {
		CategoryTrend trend = new CategoryTrend();
		trend.value = category == null ? NO_CATEGORY_KEY : category;
		CategoryStyleService.CategoryStyle style = category == null ? null : styles.get(category);
		if (style != null) {
			trend.label = style.label;
			trend.color = style.color;
			trend.icon = style.icon;
		} else {
			// Inactive picklist value or no category: neutral look.
			trend.label = category == null ? NO_CATEGORY_LABEL : category;
			trend.color = FALLBACK_COLOR;
			trend.icon = FALLBACK_ICON;
		}
		for (Integer i = 0; i < size; i++) {
			trend.series.add(0);
		}
		return trend;
	}

	/** Average, last complete value and trend of one category; the current period is never part of them. */
	private static void fillStatistics(CategoryTrend trend, List<PeriodPoint> periods) {
		List<Decimal> complete = new List<Decimal>();
		for (Integer i = 0; i < periods.size(); i++) {
			if (periods[i].isCurrent) {
				trend.currentValue = trend.series[i];
			} else {
				complete.add(trend.series[i]);
			}
		}
		if (complete.isEmpty()) {
			return;
		}
		trend.average = average(complete);
		trend.lastValue = complete[complete.size() - 1];
		if (complete.size() < 2) {
			return;
		}
		List<Decimal> before = new List<Decimal>();
		for (Integer i = 0; i < complete.size() - 1; i++) {
			before.add(complete[i]);
		}
		Decimal baseline = average(before);
		if (baseline == 0) {
			trend.trend = trend.lastValue > 0 ? TREND_NEW : null;
			return;
		}
		trend.trendPercent = percentChange(trend.lastValue, baseline);
		trend.trend = direction(trend.trendPercent);
	}

	private static Summary summary(
		List<PeriodPoint> periods,
		List<Accounting_for_Expenses_and_Income__c> started,
		String displayIso,
		Map<String, Decimal> rates
	) {
		Summary summary = new Summary();
		List<Decimal> spend = new List<Decimal>();
		List<Decimal> income = new List<Decimal>();
		List<Decimal> savings = new List<Decimal>();
		for (PeriodPoint point : periods) {
			summary.rangeTotal += point.total;
			if (point.isCurrent) {
				summary.current = ref(point);
				continue;
			}
			spend.add(point.total);
			income.add(point.income);
			savings.add(point.netSavings);
			if (summary.mostExpensive == null || point.total > summary.mostExpensive.total) {
				summary.mostExpensive = ref(point);
			}
			if (summary.cheapest == null || point.total < summary.cheapest.total) {
				summary.cheapest = ref(point);
			}
		}
		summary.completeCount = spend.size();
		if (!spend.isEmpty()) {
			summary.averageSpend = average(spend);
			summary.averageIncome = average(income);
			summary.averageNetSavings = average(savings);
		}
		summary.yearOverYear = yearOverYear(started, displayIso, rates);
		return summary;
	}

	/** Uses every started period, not just the range: the last 2 x YEAR_PERIODS complete ones. */
	private static YearOverYear yearOverYear(List<Accounting_for_Expenses_and_Income__c> started, String displayIso, Map<String, Decimal> rates) {
		Integer lastComplete = started.size() - 2;
		Integer firstNeeded = lastComplete - 2 * YEAR_PERIODS + 1;
		if (firstNeeded < 0) {
			return null;
		}
		YearOverYear yoy = new YearOverYear();
		yoy.periods = YEAR_PERIODS;
		yoy.lastYearTotal = 0;
		yoy.previousYearTotal = 0;
		for (Integer i = firstNeeded; i <= lastComplete; i++) {
			Accounting_for_Expenses_and_Income__c period = started[i];
			Decimal total = money(convert(nvl(period.Total_Expenses__c), (String) period.get('CurrencyIsoCode'), displayIso, rates));
			if (i > lastComplete - YEAR_PERIODS) {
				yoy.lastYearTotal += total;
			} else {
				yoy.previousYearTotal += total;
			}
		}
		yoy.previousYearFrom = started[firstNeeded].Name;
		yoy.previousYearTo = started[firstNeeded + YEAR_PERIODS - 1].Name;
		yoy.lastYearFrom = started[firstNeeded + YEAR_PERIODS].Name;
		yoy.lastYearTo = started[lastComplete].Name;
		if (yoy.previousYearTotal != 0) {
			yoy.percentChange = percentChange(yoy.lastYearTotal, yoy.previousYearTotal);
			yoy.trend = direction(yoy.percentChange);
		}
		return yoy;
	}

	private static PeriodRef ref(PeriodPoint point) {
		PeriodRef ref = new PeriodRef();
		ref.id = point.id;
		ref.name = point.name;
		ref.total = point.total;
		return ref;
	}

	@TestVisible
	private static Integer percentChange(Decimal value, Decimal baseline) {
		if (baseline == null || baseline == 0) {
			return null;
		}
		return ((nvl(value) - baseline) * 100 / baseline.abs()).setScale(0, RoundingMode.HALF_UP).intValue();
	}

	@TestVisible
	private static String direction(Integer percent) {
		if (percent == null) {
			return null;
		}
		return percent > 0 ? TREND_UP : percent < 0 ? TREND_DOWN : TREND_SAME;
	}

	private static Decimal average(List<Decimal> values) {
		Decimal sum = 0;
		for (Decimal value : values) {
			sum += nvl(value);
		}
		return (sum / values.size()).setScale(2, RoundingMode.HALF_UP);
	}

	private static void sortByTotalDesc(List<CategoryTrend> rows) {
		// Insertion sort: a few dozen categories at most. Ties by label.
		for (Integer i = 1; i < rows.size(); i++) {
			CategoryTrend current = rows[i];
			Integer j = i - 1;
			while (j >= 0 && (rows[j].total < current.total || (rows[j].total == current.total && rows[j].label > current.label))) {
				rows[j + 1] = rows[j];
				j--;
			}
			rows[j + 1] = current;
		}
	}

	/** Static rates by ISO code, relative to the corporate currency (corporate = 1). */
	private static Map<String, Decimal> conversionRates() {
		Map<String, Decimal> rates = new Map<String, Decimal>();
		for (CurrencyType ct : [SELECT IsoCode, ConversionRate FROM CurrencyType]) {
			rates.put(ct.IsoCode, ct.ConversionRate);
		}
		if (ratesOverride != null) {
			rates.putAll(ratesOverride);
		}
		return rates;
	}

	private static Decimal rate(Map<String, Decimal> rates, String isoCode) {
		Decimal value = isoCode == null ? null : rates.get(isoCode);
		return value == null || value == 0 ? 1 : value;
	}

	@TestVisible
	private static Decimal convert(Decimal amount, String fromIso, String toIso, Map<String, Decimal> rates) {
		if (amount == null || fromIso == toIso) {
			return amount;
		}
		return (amount / rate(rates, fromIso) * rate(rates, toIso)).setScale(2, RoundingMode.HALF_UP);
	}

	/** Roll-ups of converted children can carry many decimals: two are enough. */
	private static Decimal money(Decimal value) {
		return nvl(value).setScale(2, RoundingMode.HALF_UP);
	}

	private static Decimal nvl(Decimal value) {
		return value == null ? 0 : value;
	}
}
