/**
 * ExpenseTrendsController: trends over the last N periods. Today is fixed at 2026-12-09. All records use the user
 * currency.
 *
 * Fixture (complete periods: September, October, November; December is current; January 2027 is in the future):
 * - September 2026 (starts 2026-08-28, income 300 000): Apartment 200 000, Groceries 30 000 = 230 000.
 * - October 2026 (starts 2026-09-29, income 310 000): Apartment 200 000, Groceries 50 000, Transport 10 000 = 260 000.
 * - November 2026 (starts 2026-10-29, income 320 000): Apartment 200 000, Groceries 70 000, Cat 5 000 = 275 000.
 * - December 2026 (starts 2026-11-27, income 330 000): Apartment 200 000, Groceries 12 000 = 212 000 so far.
 * - January 2027 (starts 2026-12-28): not started, never shown.
 */
@IsTest
private class ExpenseTrendsControllerTest {
	private static final String ISO = UserInfo.getDefaultCurrency();
	private static final Date TODAY = Date.newInstance(2026, 12, 9);

	@TestSetup
	static void setup() {
		TriggerHandler.enabledOverride = true;
		PeriodSummaryEmailJob.sendingEnabled = false;
		Accounting_for_Expenses_and_Income__c september = newPeriod('September 2026', Date.newInstance(2026, 8, 28), 300000);
		Accounting_for_Expenses_and_Income__c october = newPeriod('October 2026', Date.newInstance(2026, 9, 29), 310000);
		Accounting_for_Expenses_and_Income__c november = newPeriod('November 2026', Date.newInstance(2026, 10, 29), 320000);
		Accounting_for_Expenses_and_Income__c december = newPeriod('December 2026', Date.newInstance(2026, 11, 27), 330000);
		Accounting_for_Expenses_and_Income__c january = newPeriod('January 2027', Date.newInstance(2026, 12, 28), 340000);
		insert new List<Accounting_for_Expenses_and_Income__c>{ september, october, november, december, january };

		insert new List<Expense__c>{
			newExpense(september.Id, 200000, 'Apartment', Date.newInstance(2026, 9, 1)),
			newExpense(september.Id, 30000, 'Groceries', Date.newInstance(2026, 9, 5)),
			newExpense(october.Id, 200000, 'Apartment', Date.newInstance(2026, 10, 1)),
			newExpense(october.Id, 50000, 'Groceries', Date.newInstance(2026, 10, 5)),
			newExpense(october.Id, 10000, 'Transport', Date.newInstance(2026, 10, 7)),
			newExpense(november.Id, 200000, 'Apartment', Date.newInstance(2026, 11, 1)),
			newExpense(november.Id, 70000, 'Groceries', Date.newInstance(2026, 11, 5)),
			newExpense(november.Id, 5000, 'Cat', Date.newInstance(2026, 11, 6)),
			newExpense(december.Id, 200000, 'Apartment', Date.newInstance(2026, 11, 28)),
			newExpense(december.Id, 12000, 'Groceries', TODAY)
		};
	}

	private static Accounting_for_Expenses_and_Income__c newPeriod(String name, Date startDate, Decimal income) {
		return new Accounting_for_Expenses_and_Income__c(Name = name, Date_Period__c = startDate, All_Income__c = income, CurrencyIsoCode = ISO);
	}

	private static Expense__c newExpense(Id periodId, Decimal amount, String category, Date paymentDate) {
		return new Expense__c(
			Accounting_for_Expenses__c = periodId,
			Amount__c = amount,
			Category__c = category,
			Date_of_Payment__c = paymentDate,
			CurrencyIsoCode = ISO
		);
	}

	private static Id periodId(String name) {
		return [SELECT Id FROM Accounting_for_Expenses_and_Income__c WHERE Name = :name].Id;
	}

	private static ExpenseTrendsController.Trends trends(Integer periodCount) {
		ExpenseTrendsController.todayOverride = TODAY;
		return ExpenseTrendsController.getTrends(periodCount);
	}

	private static ExpenseTrendsController.CategoryTrend category(ExpenseTrendsController.Trends t, String value) {
		for (ExpenseTrendsController.CategoryTrend c : t.categories) {
			if (c.value == value) {
				return c;
			}
		}
		return null;
	}

	@IsTest
	static void periodsUpToCurrentOldestFirst() {
		ExpenseTrendsController.Trends t = trends(12);

		Assert.isTrue(t.hasPeriods, 'Periods exist');
		Assert.areEqual(TODAY, t.today, 'Today');
		Assert.areEqual(12, t.periodCount, 'Requested range');
		Assert.areEqual(ISO, t.currencyIsoCode, 'Display currency');
		Assert.areEqual(4, t.periods.size(), 'Future period left out');

		List<String> names = new List<String>();
		for (ExpenseTrendsController.PeriodPoint p : t.periods) {
			names.add(p.name);
		}
		Assert.areEqual(new List<String>{ 'September 2026', 'October 2026', 'November 2026', 'December 2026' }, names, 'Oldest first');

		ExpenseTrendsController.PeriodPoint november = t.periods[2];
		Assert.areEqual(periodId('November 2026'), november.id, 'Id');
		Assert.areEqual('Nov', november.monthLabel, 'Month label');
		Assert.areEqual(2026, november.year, 'Year');
		Assert.areEqual(Date.newInstance(2026, 10, 29), november.startDate, 'Start');
		Assert.areEqual(Date.newInstance(2026, 11, 26), november.endDate, 'End');
		Assert.areEqual(275000, november.total, 'Roll-up total');
		Assert.areEqual(320000, november.income, 'Income');
		Assert.areEqual(0, november.netSavings, 'No savings');
		Assert.areEqual(45000, november.freeBalance, 'Income - total - savings');
		Assert.isFalse(november.isCurrent, 'Complete');

		ExpenseTrendsController.PeriodPoint december = t.periods[3];
		Assert.isTrue(december.isCurrent, 'Current period last');
		Assert.areEqual(Date.newInstance(2026, 12, 27), december.endDate, 'Day before January');
		Assert.areEqual(212000, december.total, 'So far');
	}

	@IsTest
	static void summaryUsesCompletePeriodsOnly() {
		ExpenseTrendsController.Summary s = trends(12).summary;

		Assert.areEqual(3, s.completeCount, 'September to November');
		Assert.areEqual(255000, s.averageSpend, '(230 + 260 + 275) / 3');
		Assert.areEqual(310000, s.averageIncome, '(300 + 310 + 320) / 3');
		Assert.areEqual(0, s.averageNetSavings, 'No savings');
		Assert.areEqual(977000, s.rangeTotal, 'Current period included');
		Assert.areEqual('November 2026', s.mostExpensive.name, 'Most expensive');
		Assert.areEqual(275000, s.mostExpensive.total, 'Most expensive total');
		Assert.areEqual('September 2026', s.cheapest.name, 'Cheapest');
		Assert.areEqual(periodId('December 2026'), s.current.id, 'Current');
		Assert.areEqual(212000, s.current.total, 'Current so far');
		Assert.isNull(s.yearOverYear, 'Not enough history');
	}

	@IsTest
	static void categoriesSortedWithAveragesAndTrends() {
		ExpenseTrendsController.Trends t = trends(12);

		List<String> order = new List<String>();
		for (ExpenseTrendsController.CategoryTrend c : t.categories) {
			order.add(c.value);
		}
		Assert.areEqual(new List<String>{ 'Apartment', 'Groceries', 'Transport', 'Cat' }, order, 'Largest range total first');

		ExpenseTrendsController.CategoryTrend apartment = t.categories[0];
		Assert.areEqual(800000, apartment.total, 'Range total');
		Assert.areEqual(81.9, apartment.sharePercent, '800 / 977');
		Assert.areEqual(200000, apartment.average, 'Average');
		Assert.areEqual(200000, apartment.lastValue, 'Last complete');
		Assert.areEqual(200000, apartment.currentValue, 'Current');
		Assert.areEqual(0, apartment.trendPercent, 'Same');
		Assert.areEqual(ExpenseTrendsController.TREND_SAME, apartment.trend, 'Same trend');
		Assert.isTrue(String.isNotBlank(apartment.color), 'Colour');
		Assert.isTrue(String.isNotBlank(apartment.icon), 'Icon');

		ExpenseTrendsController.CategoryTrend groceries = t.categories[1];
		List<Decimal> expected = new List<Decimal>{ 30000, 50000, 70000, 12000 };
		Assert.areEqual(expected.size(), groceries.series.size(), 'One value per period');
		for (Integer i = 0; i < expected.size(); i++) {
			Assert.isTrue(expected[i] == groceries.series[i], 'Series aligned with periods at ' + i);
		}
		Assert.areEqual(50000, groceries.average, 'Complete periods only');
		Assert.areEqual(70000, groceries.lastValue, 'November');
		Assert.areEqual(12000, groceries.currentValue, 'December so far');
		Assert.areEqual(75, groceries.trendPercent, '70 vs (30 + 50) / 2');
		Assert.areEqual(ExpenseTrendsController.TREND_UP, groceries.trend, 'Up');

		ExpenseTrendsController.CategoryTrend transport = t.categories[2];
		Assert.areEqual(3333.33, transport.average, 'Zero periods count');
		Assert.areEqual(0, transport.lastValue, 'Nothing in November');
		Assert.areEqual(-100, transport.trendPercent, 'Down to zero');
		Assert.areEqual(ExpenseTrendsController.TREND_DOWN, transport.trend, 'Down');

		ExpenseTrendsController.CategoryTrend cat = t.categories[3];
		Assert.areEqual(ExpenseTrendsController.TREND_NEW, cat.trend, 'Nothing before November');
		Assert.isNull(cat.trendPercent, 'No percent for new');
	}

	@IsTest
	static void shortRangeHasNoTrend() {
		ExpenseTrendsController.Trends t = trends(2);

		Assert.areEqual(2, t.periods.size(), 'November and December');
		Assert.areEqual('November 2026', t.periods[0].name, 'Oldest in range');
		Assert.isNull(category(t, 'Transport'), 'Nothing in range');
		ExpenseTrendsController.CategoryTrend groceries = category(t, 'Groceries');
		Assert.areEqual(70000, groceries.average, 'One complete period');
		Assert.isNull(groceries.trend, 'Nothing to compare with');
		Assert.areEqual(1, t.summary.completeCount, 'One complete');

		ExpenseTrendsController.Trends currentOnly = trends(1);
		Assert.areEqual(1, currentOnly.periods.size(), 'Current only');
		Assert.areEqual(0, currentOnly.summary.completeCount, 'Nothing complete');
		Assert.isNull(currentOnly.summary.averageSpend, 'No average');
		Assert.isNull(currentOnly.summary.mostExpensive, 'No most expensive');
		Assert.isNull(category(currentOnly, 'Groceries').lastValue, 'No complete period');
		Assert.areEqual(0, category(currentOnly, 'Groceries').average, 'No average');
	}

	@IsTest
	static void clampsPeriodCount() {
		Assert.areEqual(12, ExpenseTrendsController.clampCount(null), 'Default');
		Assert.areEqual(12, ExpenseTrendsController.clampCount(0), 'Too small');
		Assert.areEqual(24, ExpenseTrendsController.clampCount(100), 'Capped');
		Assert.areEqual(6, ExpenseTrendsController.clampCount(6), 'Kept');
		Assert.areEqual(12, trends(null).periodCount, 'Null request');
	}

	@IsTest
	static void yearOverYearWithEnoughHistory() {
		TriggerHandler.enabledOverride = true;
		PeriodSummaryEmailJob.sendingEnabled = false;
		// 21 older periods (2024-11-28 .. 2026-07-28) with 100 000 each: 25 started periods, 24 of them complete.
		List<Accounting_for_Expenses_and_Income__c> older = new List<Accounting_for_Expenses_and_Income__c>();
		for (Integer i = 0; i < 21; i++) {
			older.add(newPeriod('Old ' + i, Date.newInstance(2024, 11, 28).addMonths(i), 300000));
		}
		insert older;
		List<Expense__c> expenses = new List<Expense__c>();
		for (Accounting_for_Expenses_and_Income__c period : older) {
			expenses.add(newExpense(period.Id, 100000, 'Groceries', period.Date_Period__c));
		}
		insert expenses;

		ExpenseTrendsController.Trends t = trends(24);
		Assert.areEqual(24, t.periods.size(), 'Capped range');
		Assert.areEqual('Old 1', t.periods[0].name, 'Oldest of the last 24');

		ExpenseTrendsController.YearOverYear yoy = t.summary.yearOverYear;
		Assert.areEqual(12, yoy.periods, 'Periods per side');
		Assert.areEqual(1200000, yoy.previousYearTotal, 'Old 0 .. Old 11');
		Assert.areEqual(1665000, yoy.lastYearTotal, 'Old 12 .. Old 20 + September .. November');
		Assert.areEqual(39, yoy.percentChange, '1 665 / 1 200 = +38.75%');
		Assert.areEqual(ExpenseTrendsController.TREND_UP, yoy.trend, 'Up');
		Assert.areEqual('Old 0', yoy.previousYearFrom, 'Previous from');
		Assert.areEqual('Old 11', yoy.previousYearTo, 'Previous to');
		Assert.areEqual('Old 12', yoy.lastYearFrom, 'Last from');
		Assert.areEqual('November 2026', yoy.lastYearTo, 'Last to');
	}

	@IsTest
	static void skipsPeriodSharingItsStartDate() {
		TriggerHandler.enabledOverride = true;
		PeriodSummaryEmailJob.sendingEnabled = false;
		insert newPeriod('October 2026 (dup)', Date.newInstance(2026, 9, 29), 0);

		List<String> names = new List<String>();
		for (ExpenseTrendsController.PeriodPoint p : trends(12).periods) {
			names.add(p.name);
		}
		Assert.isFalse(names.contains('October 2026'), 'Ends before it starts: skipped');
		Assert.isTrue(names.contains('October 2026 (dup)'), 'Later created one kept');
	}

	@IsTest
	static void noStartedPeriods() {
		ExpenseTrendsController.todayOverride = Date.newInstance(2020, 1, 1);
		ExpenseTrendsController.Trends t = ExpenseTrendsController.getTrends(12);

		Assert.isFalse(t.hasPeriods, 'Nothing started');
		Assert.isTrue(t.periods.isEmpty(), 'No periods');
		Assert.isTrue(t.categories.isEmpty(), 'No categories');
		Assert.isNull(t.summary, 'No summary');
	}

	@IsTest
	static void monthLabels() {
		ExpenseTrendsController.PeriodPoint p = new ExpenseTrendsController.PeriodPoint();
		p.startDate = Date.newInstance(2024, 7, 1);
		p.name = 'Jul 2024';
		ExpenseTrendsController.setMonthLabel(p);
		Assert.areEqual('Jul', p.monthLabel, 'Short name');
		Assert.areEqual(2024, p.year, 'Year');

		p.name = 'Bonus';
		p.startDate = Date.newInstance(2025, 12, 27);
		ExpenseTrendsController.setMonthLabel(p);
		Assert.areEqual('Jan', p.monthLabel, 'Start + 15 days');
		Assert.areEqual(2026, p.year, 'Year of start + 15 days');

		p.name = null;
		ExpenseTrendsController.setMonthLabel(p);
		Assert.areEqual('Jan', p.monthLabel, 'No name');
	}

	@IsTest
	static void mathHelpers() {
		Assert.areEqual(50, ExpenseTrendsController.percentChange(150, 100), '+50%');
		Assert.areEqual(-25, ExpenseTrendsController.percentChange(75, 100), '-25%');
		Assert.isNull(ExpenseTrendsController.percentChange(10, 0), 'No baseline');
		Assert.areEqual(ExpenseTrendsController.TREND_SAME, ExpenseTrendsController.direction(0), 'Same');
		Assert.areEqual(ExpenseTrendsController.TREND_DOWN, ExpenseTrendsController.direction(-3), 'Down');
		Assert.isNull(ExpenseTrendsController.direction(null), 'Unknown');

		ExpenseTrendsController.ratesOverride = new Map<String, Decimal>{ 'HUF' => 1, 'EUR' => 0.0025 };
		Map<String, Decimal> rates = ExpenseTrendsController.ratesOverride;
		Assert.areEqual(400, ExpenseTrendsController.convert(1, 'EUR', 'HUF', rates), '1 EUR = 400 HUF');
		Assert.areEqual(1, ExpenseTrendsController.convert(400, 'HUF', 'EUR', rates), '400 HUF = 1 EUR');
		Assert.areEqual(5, ExpenseTrendsController.convert(5, 'EUR', 'EUR', rates), 'Same currency');
		Assert.areEqual(7, ExpenseTrendsController.convert(7, 'XXX', null, rates), 'Unknown rates count as 1');
	}
}
