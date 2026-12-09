/**
 * Backend of the expenseCockpit LWC (Expenses app "Home" page): everything the period cockpit shows for one
 * accounting period, Accounting_for_Expenses_and_Income__c, in a single call.
 *
 * Periods are ordered like AccountingPeriodService (Date_Period__c, CreatedDate, Id); the current period is the last
 * one that starts on or before today. A period lasts until Period_End__c; the latest (open) period has no end, so its
 * end is estimated from the previous period's length (endEstimated = true).
 *
 * Currency: every amount is in the period's currency.
 * - spent / income / balance are the period fields (Total_Expenses__c is the platform roll-up, already converted).
 * - Daily and category sums come from an aggregate SUM(Amount__c) GROUP BY, which a multi-currency org returns in the
 *   corporate currency; they are converted into the period currency with CurrencyType.ConversionRate, the same static
 *   rates the roll-up uses (see PeriodSummaryService). The previous period's sums get the same factor, so comparisons
 *   are made in one currency.
 * - Recent expenses keep their own amount and currency and also carry amountInPeriodCurrency.
 *
 * Four SOQL queries per call, whatever the data size: periods, currency rates, one aggregate over the period and the
 * previous one (grouped by period, category and date), and the latest expenses.
 */
public with sharing class ExpenseCockpitController {
	public static final Integer RECENT_EXPENSE_COUNT = 20;
	public static final String STATE_CURRENT = 'current';
	public static final String STATE_PAST = 'past';
	public static final String STATE_FUTURE = 'future';

	@TestVisible
	private static final String NO_CATEGORY_LABEL = 'No category';
	private static final String NO_CATEGORY_KEY = '';
	// Same neutral look as CategoryStyleService uses for a category without a style record.
	private static final String FALLBACK_COLOR = '#94A3B8';
	private static final String FALLBACK_ICON = '💸';
	private static final Integer MAX_DAYS = 400;

	@TestVisible
	private static Date todayOverride;

	public class Cockpit {
		/** false when the org has no period at all: everything else is empty. */
		@AuraEnabled public Boolean hasPeriods = false;
		@AuraEnabled public Date today;
		@AuraEnabled public PeriodInfo period;
		@AuraEnabled public Totals totals;
		/** null for a future period or without a previous period. */
		@AuraEnabled public Comparison comparison;
		/** One point per day of the period, start to (estimated) end. */
		@AuraEnabled public List<DayPoint> days = new List<DayPoint>();
		/** Categories with spending, largest first. */
		@AuraEnabled public List<CategoryRow> categories = new List<CategoryRow>();
		/** What the category deltas compare with, e.g. 'vs November 2026 by day 13'; null without a previous period. */
		@AuraEnabled public String categoryDeltaHint;
		/** Up to RECENT_EXPENSE_COUNT, newest payment date first. */
		@AuraEnabled public List<ExpenseRow> recentExpenses = new List<ExpenseRow>();
		@AuraEnabled public Integer expenseCount = 0;
	}

	public class PeriodInfo {
		@AuraEnabled public Id id;
		@AuraEnabled public String name;
		@AuraEnabled public String currencyIsoCode;
		@AuraEnabled public Date startDate;
		@AuraEnabled public Date endDate;
		/** true when endDate is a guess (open period: previous period's length). */
		@AuraEnabled public Boolean endEstimated = false;
		/** 'current', 'past' or 'future'. */
		@AuraEnabled public String state;
		@AuraEnabled public Boolean isLatest = false;
		@AuraEnabled public Integer totalDays;
		/** 1..totalDays for the current period, totalDays for a past one, 0 for a future one. */
		@AuraEnabled public Integer dayOfPeriod;
		/** Days until payday including today; 0 for a past period. */
		@AuraEnabled public Integer daysLeft;
		@AuraEnabled public Id previousPeriodId;
		@AuraEnabled public String previousPeriodName;
		@AuraEnabled public Id nextPeriodId;
		@AuraEnabled public String nextPeriodName;
		/** The period that contains today, to jump back to it. */
		@AuraEnabled public Id currentPeriodId;
	}

	public class Totals {
		@AuraEnabled public Decimal spent = 0;
		@AuraEnabled public Decimal income = 0;
		@AuraEnabled public Decimal balance = 0;
		/** income - spent; negative when overspent. */
		@AuraEnabled public Decimal remaining = 0;
		@AuraEnabled public Boolean overspent = false;
		/** spent / income in %, one decimal; null when there is no income. */
		@AuraEnabled public Decimal spentPercent;
		/** Spending expected by today if the income were spread evenly over the period; current period only. */
		@AuraEnabled public Decimal paceAmount;
		/** spent - paceAmount: positive = ahead of the even pace (spending too fast). Current period only. */
		@AuraEnabled public Decimal paceDifference;
		/** max(remaining, 0) / daysLeft; null for a past period. */
		@AuraEnabled public Decimal dailyAllowance;
	}

	public class Comparison {
		/** 'sameDay' (current period vs the previous one by the same day) or 'total' (whole periods). */
		@AuraEnabled public String mode;
		@AuraEnabled public String previousPeriodName;
		@AuraEnabled public Decimal currentAmount;
		@AuraEnabled public Decimal previousAmount;
		/** Rounded %, null when the previous amount is 0. */
		@AuraEnabled public Integer percentDifference;
		/** 'less', 'more' or 'same'; null when there is nothing to compare with. */
		@AuraEnabled public String trend;
		@AuraEnabled public String text;
	}

	public class DayPoint {
		@AuraEnabled public Integer dayNumber;
		@AuraEnabled public Date day;
		@AuraEnabled public Decimal amount = 0;
		@AuraEnabled public Decimal cumulative = 0;
		@AuraEnabled public Integer count = 0;
		/** After today (current period) or any day of a future period. */
		@AuraEnabled public Boolean isFuture = false;
	}

	public class CategoryRow {
		@AuraEnabled public String value;
		@AuraEnabled public String label;
		@AuraEnabled public String color;
		@AuraEnabled public String icon;
		@AuraEnabled public Decimal amount = 0;
		@AuraEnabled public Integer count = 0;
		/** Share of all category spending in %, one decimal. */
		@AuraEnabled public Decimal sharePercent = 0;
		/** Previous period, by the same day for the current period, whole period otherwise; null without one. */
		@AuraEnabled public Decimal previousAmount;
		@AuraEnabled public Integer deltaPercent;
		/** 'less', 'more', 'same' or 'new' (nothing spent in the previous period); null without a previous period. */
		@AuraEnabled public String trend;
	}

	public class ExpenseRow {
		@AuraEnabled public Id id;
		@AuraEnabled public String name;
		@AuraEnabled public String description;
		/** Description, or the category label when there is none. */
		@AuraEnabled public String title;
		@AuraEnabled public String category;
		@AuraEnabled public String categoryLabel;
		@AuraEnabled public String color;
		@AuraEnabled public String icon;
		@AuraEnabled public Decimal amount;
		@AuraEnabled public String currencyIsoCode;
		@AuraEnabled public Decimal amountInPeriodCurrency;
		@AuraEnabled public Date paymentDate;
	}

	/**
	 * @param periodId the period to show; null (or a period that no longer exists) = the current period
	 */
	@AuraEnabled(cacheable=true)
	public static Cockpit getCockpit(Id periodId) {
		try {
			return build(periodId);
		} catch (Exception e) {
			AuraHandledException error = new AuraHandledException(e.getMessage());
			error.setMessage(e.getMessage());
			throw error;
		}
	}

	private static Date today() {
		return todayOverride != null ? todayOverride : Date.today();
	}

	private static Cockpit build(Id periodId) {
		Cockpit cockpit = new Cockpit();
		Date today = today();
		cockpit.today = today;

		List<Accounting_for_Expenses_and_Income__c> periods = [
			SELECT Id, Name, Date_Period__c, Period_End__c, All_Income__c, Total_Expenses__c, Balance__c, CurrencyIsoCode
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Date_Period__c != NULL
			ORDER BY Date_Period__c ASC, CreatedDate ASC, Id ASC
			LIMIT 5000
		];
		if (periods.isEmpty()) {
			return cockpit;
		}
		cockpit.hasPeriods = true;

		Integer currentIndex = 0;
		Integer selectedIndex;
		for (Integer i = 0; i < periods.size(); i++) {
			if (periods[i].Date_Period__c <= today) {
				currentIndex = i;
			}
			if (periodId != null && periods[i].Id == periodId) {
				selectedIndex = i;
			}
		}
		if (selectedIndex == null) {
			selectedIndex = currentIndex;
		}

		Accounting_for_Expenses_and_Income__c period = periods[selectedIndex];
		Accounting_for_Expenses_and_Income__c previous = selectedIndex > 0 ? periods[selectedIndex - 1] : null;
		Accounting_for_Expenses_and_Income__c next = selectedIndex + 1 < periods.size() ? periods[selectedIndex + 1] : null;

		cockpit.period = periodInfo(period, previous, next, today);
		cockpit.period.currentPeriodId = periods[currentIndex].Id;
		cockpit.totals = totals(period, cockpit.period);

		Map<String, Decimal> rates = conversionRates();
		Decimal corporateToPeriod = rate(rates, cockpit.period.currencyIsoCode);
		Map<String, CategoryStyleService.CategoryStyle> styles = CategoryStyleService.getStyleMap();

		addAggregates(cockpit, previous, corporateToPeriod, styles);
		addRecentExpenses(cockpit, rates, styles);
		return cockpit;
	}

	private static PeriodInfo periodInfo(
		Accounting_for_Expenses_and_Income__c period,
		Accounting_for_Expenses_and_Income__c previous,
		Accounting_for_Expenses_and_Income__c next,
		Date today
	) {
		PeriodInfo info = new PeriodInfo();
		info.id = period.Id;
		info.name = period.Name;
		info.currencyIsoCode = (String) period.get('CurrencyIsoCode');
		info.startDate = period.Date_Period__c;
		info.isLatest = next == null;
		if (previous != null) {
			info.previousPeriodId = previous.Id;
			info.previousPeriodName = previous.Name;
		}
		if (next != null) {
			info.nextPeriodId = next.Id;
			info.nextPeriodName = next.Name;
		}

		Date endDate = period.Period_End__c;
		if (endDate == null) {
			endDate = estimateEnd(period, previous, next, today);
			info.endEstimated = next == null;
		}
		if (endDate < info.startDate) {
			// Bad data (two periods with the same start): the earlier one ends before it starts.
			endDate = info.startDate;
		}
		if (info.startDate.daysBetween(endDate) + 1 > MAX_DAYS) {
			endDate = info.startDate.addDays(MAX_DAYS - 1);
		}
		info.endDate = endDate;
		info.totalDays = info.startDate.daysBetween(endDate) + 1;

		if (today < info.startDate) {
			info.state = STATE_FUTURE;
			info.dayOfPeriod = 0;
			info.daysLeft = info.totalDays;
		} else if (today > endDate) {
			info.state = STATE_PAST;
			info.dayOfPeriod = info.totalDays;
			info.daysLeft = 0;
		} else {
			info.state = STATE_CURRENT;
			info.dayOfPeriod = info.startDate.daysBetween(today) + 1;
			info.daysLeft = today.daysBetween(endDate) + 1;
		}
		return info;
	}

	/**
	 * End of a period without Period_End__c. Not the latest: the day before the next start (the trigger has not run).
	 * Latest (open) period: as long as the previous period (one month without one), and never before today, so an
	 * overdue payday keeps the period current.
	 */
	@TestVisible
	private static Date estimateEnd(
		Accounting_for_Expenses_and_Income__c period,
		Accounting_for_Expenses_and_Income__c previous,
		Accounting_for_Expenses_and_Income__c next,
		Date today
	) {
		if (next != null) {
			return next.Date_Period__c.addDays(-1);
		}
		Date startDate = period.Date_Period__c;
		Integer previousLength = previous == null ? 0 : previous.Date_Period__c.daysBetween(startDate);
		Date estimate = previousLength > 0 ? startDate.addDays(previousLength - 1) : startDate.addMonths(1).addDays(-1);
		if (today >= startDate && today > estimate) {
			estimate = today;
		}
		return estimate;
	}

	private static Totals totals(Accounting_for_Expenses_and_Income__c period, PeriodInfo info) {
		Totals totals = new Totals();
		totals.spent = nvl(period.Total_Expenses__c);
		totals.income = nvl(period.All_Income__c);
		totals.remaining = totals.income - totals.spent;
		totals.balance = period.Balance__c != null ? period.Balance__c : totals.remaining;
		totals.overspent = totals.remaining < 0;
		if (totals.income > 0) {
			totals.spentPercent = (totals.spent * 100 / totals.income).setScale(1, System.RoundingMode.HALF_UP);
		}

		if (info.state == STATE_CURRENT) {
			totals.paceAmount = (totals.income * info.dayOfPeriod / info.totalDays).setScale(2, System.RoundingMode.HALF_UP);
			totals.paceDifference = totals.spent - totals.paceAmount;
		}
		if (info.state != STATE_PAST) {
			totals.dailyAllowance = dailyAllowance(totals.remaining, info.daysLeft);
		}
		return totals;
	}

	/**
	 * What can be spent per day until payday: remaining / days left, never negative (0 when overspent).
	 */
	@TestVisible
	private static Decimal dailyAllowance(Decimal remaining, Integer daysLeft) {
		if (remaining == null || remaining <= 0 || daysLeft == null || daysLeft <= 0) {
			return 0;
		}
		return (remaining / daysLeft).setScale(2, System.RoundingMode.HALF_UP);
	}

	/**
	 * Daily series, categories and the comparison with the previous period, from one aggregate query.
	 */
	private static void addAggregates(
		Cockpit cockpit,
		Accounting_for_Expenses_and_Income__c previous,
		Decimal corporateToPeriod,
		Map<String, CategoryStyleService.CategoryStyle> styles
	) {
		PeriodInfo info = cockpit.period;
		Date today = cockpit.today;
		Id periodId = info.id;
		Set<Id> periodIds = new Set<Id>{ periodId };

		// Previous period window "by the same day": its first dayOfPeriod days, never past its own end.
		Date previousWindowEnd;
		if (previous != null) {
			periodIds.add(previous.Id);
			previousWindowEnd = previous.Date_Period__c.addDays(Math.max(info.dayOfPeriod, 1) - 1);
			Date previousEnd = previous.Period_End__c != null ? previous.Period_End__c : info.startDate.addDays(-1);
			if (previousWindowEnd > previousEnd) {
				previousWindowEnd = previousEnd;
			}
		}

		Map<Date, Decimal> amountByDay = new Map<Date, Decimal>();
		Map<Date, Integer> countByDay = new Map<Date, Integer>();
		Map<String, CategoryRow> rowByCategory = new Map<String, CategoryRow>();
		Map<String, Decimal> previousByCategory = new Map<String, Decimal>();
		Decimal currentTotal = 0;
		Decimal currentToDate = 0;
		Decimal previousTotal = 0;
		Decimal previousToDate = 0;
		Boolean sameDay = info.state == STATE_CURRENT;

		for (AggregateResult row : [
			SELECT Accounting_for_Expenses__c periodId, Category__c category, Date_of_Payment__c paymentDate, SUM(Amount__c) amount, COUNT(Id) records
			FROM Expense__c
			WHERE Accounting_for_Expenses__c IN :periodIds
			GROUP BY Accounting_for_Expenses__c, Category__c, Date_of_Payment__c
		]) {
			Decimal amount = nvl((Decimal) row.get('amount')) * corporateToPeriod;
			Integer records = (Integer) row.get('records');
			Date paymentDate = (Date) row.get('paymentDate');
			String category = (String) row.get('category');
			String key = category == null ? NO_CATEGORY_KEY : category;

			if ((Id) row.get('periodId') == periodId) {
				cockpit.expenseCount += records;
				currentTotal += amount;
				if (paymentDate == null || paymentDate <= today) {
					currentToDate += amount;
				}

				Date day = clamp(paymentDate, info.startDate, info.endDate);
				amountByDay.put(day, nvl(amountByDay.get(day)) + amount);
				countByDay.put(day, (countByDay.containsKey(day) ? countByDay.get(day) : 0) + records);

				CategoryRow categoryRow = rowByCategory.get(key);
				if (categoryRow == null) {
					categoryRow = newCategoryRow(category, styles);
					rowByCategory.put(key, categoryRow);
				}
				categoryRow.amount += amount;
				categoryRow.count += records;
			} else {
				previousTotal += amount;
				Boolean inWindow = paymentDate == null || paymentDate <= previousWindowEnd;
				if (inWindow) {
					previousToDate += amount;
				}
				if (!sameDay || inWindow) {
					previousByCategory.put(key, nvl(previousByCategory.get(key)) + amount);
				}
			}
		}

		buildDays(cockpit, amountByDay, countByDay);
		buildCategories(cockpit, rowByCategory, previous == null ? null : previousByCategory, currentTotal);

		if (previous != null && info.state != STATE_FUTURE) {
			cockpit.comparison = sameDay
				? compare('sameDay', previous.Name, currentToDate, previousToDate)
				: compare('total', previous.Name, currentTotal, previousTotal);
			cockpit.categoryDeltaHint = sameDay ? 'vs ' + previous.Name + ' by day ' + info.dayOfPeriod : 'vs ' + previous.Name;
		}
	}

	private static void buildDays(Cockpit cockpit, Map<Date, Decimal> amountByDay, Map<Date, Integer> countByDay) {
		PeriodInfo info = cockpit.period;
		Decimal cumulative = 0;
		for (Integer i = 0; i < info.totalDays; i++) {
			Date day = info.startDate.addDays(i);
			DayPoint point = new DayPoint();
			point.dayNumber = i + 1;
			point.day = day;
			point.amount = nvl(amountByDay.get(day));
			point.count = countByDay.containsKey(day) ? countByDay.get(day) : 0;
			cumulative += point.amount;
			point.cumulative = cumulative;
			point.isFuture = day > cockpit.today;
			cockpit.days.add(point);
		}
	}

	private static void buildCategories(Cockpit cockpit, Map<String, CategoryRow> rowByCategory, Map<String, Decimal> previousByCategory, Decimal total) {
		List<CategoryRow> rows = new List<CategoryRow>();
		for (String key : rowByCategory.keySet()) {
			CategoryRow row = rowByCategory.get(key);
			if (row.amount == 0) {
				continue;
			}
			row.sharePercent = total == 0 ? 0 : (row.amount * 100 / total).setScale(1, System.RoundingMode.HALF_UP);
			if (previousByCategory != null) {
				row.previousAmount = nvl(previousByCategory.get(key));
				if (row.previousAmount > 0) {
					row.deltaPercent = ((row.amount - row.previousAmount) * 100 / row.previousAmount).setScale(0, System.RoundingMode.HALF_UP).intValue();
					row.trend = row.deltaPercent < 0 ? 'less' : (row.deltaPercent > 0 ? 'more' : 'same');
				} else {
					row.trend = 'new';
				}
			}
			rows.add(row);
		}
		sortByAmountDesc(rows);
		cockpit.categories = rows;
	}

	@TestVisible
	private static Comparison compare(String mode, String previousName, Decimal currentAmount, Decimal previousAmount) {
		Comparison comparison = new Comparison();
		comparison.mode = mode;
		comparison.previousPeriodName = previousName;
		comparison.currentAmount = currentAmount;
		comparison.previousAmount = previousAmount;
		if (previousAmount == null || previousAmount <= 0 || currentAmount == null) {
			return comparison;
		}
		comparison.percentDifference = ((currentAmount - previousAmount) * 100 / previousAmount).setScale(0, System.RoundingMode.HALF_UP).intValue();
		String reference = mode == 'sameDay' ? 'at this point last period' : 'in ' + previousName;
		if (comparison.percentDifference < 0) {
			comparison.trend = 'less';
			comparison.text = Math.abs(comparison.percentDifference) + '% less than ' + reference;
		} else if (comparison.percentDifference > 0) {
			comparison.trend = 'more';
			comparison.text = comparison.percentDifference + '% more than ' + reference;
		} else {
			comparison.trend = 'same';
			comparison.text = 'About the same as ' + reference;
		}
		return comparison;
	}

	private static void addRecentExpenses(Cockpit cockpit, Map<String, Decimal> rates, Map<String, CategoryStyleService.CategoryStyle> styles) {
		Id periodId = cockpit.period.id;
		String periodCurrency = cockpit.period.currencyIsoCode;
		for (Expense__c expense : [
			SELECT Id, Name, Amount__c, CurrencyIsoCode, Category__c, Another_name__c, Date_of_Payment__c
			FROM Expense__c
			WHERE Accounting_for_Expenses__c = :periodId
			ORDER BY Date_of_Payment__c DESC NULLS LAST, CreatedDate DESC, Id DESC
			LIMIT :RECENT_EXPENSE_COUNT
		]) {
			CategoryRow style = newCategoryRow(expense.Category__c, styles);
			ExpenseRow row = new ExpenseRow();
			row.id = expense.Id;
			row.name = expense.Name;
			row.description = String.isBlank(expense.Another_name__c) ? null : expense.Another_name__c.trim();
			row.category = expense.Category__c;
			row.categoryLabel = style.label;
			row.color = style.color;
			row.icon = style.icon;
			row.title = row.description != null ? row.description : style.label;
			row.amount = nvl(expense.Amount__c);
			row.currencyIsoCode = (String) expense.get('CurrencyIsoCode');
			row.amountInPeriodCurrency = convert(row.amount, row.currencyIsoCode, periodCurrency, rates);
			row.paymentDate = expense.Date_of_Payment__c;
			cockpit.recentExpenses.add(row);
		}
	}

	private static CategoryRow newCategoryRow(String category, Map<String, CategoryStyleService.CategoryStyle> styles) {
		CategoryRow row = new CategoryRow();
		row.value = category;
		CategoryStyleService.CategoryStyle style = category == null ? null : styles.get(category);
		if (style != null) {
			row.label = style.label;
			row.color = style.color;
			row.icon = style.icon;
		} else {
			// Inactive picklist value or no category: neutral look.
			row.label = category == null ? NO_CATEGORY_LABEL : category;
			row.color = FALLBACK_COLOR;
			row.icon = FALLBACK_ICON;
		}
		return row;
	}

	private static void sortByAmountDesc(List<CategoryRow> rows) {
		// Insertion sort: a few dozen categories at most. Ties by label.
		for (Integer i = 1; i < rows.size(); i++) {
			CategoryRow current = rows[i];
			Integer j = i - 1;
			while (j >= 0 && comesAfter(rows[j], current)) {
				rows[j + 1] = rows[j];
				j--;
			}
			rows[j + 1] = current;
		}
	}

	private static Boolean comesAfter(CategoryRow a, CategoryRow b) {
		if (a.amount != b.amount) {
			return a.amount < b.amount;
		}
		return a.label > b.label;
	}

	private static Date clamp(Date value, Date minDate, Date maxDate) {
		if (value == null || value < minDate) {
			return minDate;
		}
		return value > maxDate ? maxDate : value;
	}

	/** Static rates by ISO code, relative to the corporate currency (corporate = 1). */
	private static Map<String, Decimal> conversionRates() {
		Map<String, Decimal> rates = new Map<String, Decimal>();
		for (CurrencyType ct : [SELECT IsoCode, ConversionRate FROM CurrencyType]) {
			rates.put(ct.IsoCode, ct.ConversionRate);
		}
		return rates;
	}

	private static Decimal rate(Map<String, Decimal> rates, String isoCode) {
		Decimal value = isoCode == null ? null : rates.get(isoCode);
		return value == null || value == 0 ? 1 : value;
	}

	private static Decimal convert(Decimal amount, String fromIso, String toIso, Map<String, Decimal> rates) {
		if (amount == null || fromIso == toIso) {
			return amount;
		}
		return amount / rate(rates, fromIso) * rate(rates, toIso);
	}

	private static Decimal nvl(Decimal value) {
		return value == null ? 0 : value;
	}
}
