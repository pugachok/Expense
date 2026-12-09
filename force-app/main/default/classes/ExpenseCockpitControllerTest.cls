/**
 * ExpenseCockpitController: period cockpit data. Today is fixed at 2026-12-09. All records use the user currency.
 *
 * Fixture:
 * - October 2026 (starts 2026-09-29, income 350 000): one 100 000 expense.
 * - November 2026 (starts 2026-10-29, ends 2026-11-26, income 400 000): 223 000 in total, 218 000 by its day 13.
 * - December 2026 (starts 2026-11-27, open, income 300 000): 252 000 by today, day 13.
 */
@IsTest
private class ExpenseCockpitControllerTest {
	private static final String ISO = UserInfo.getDefaultCurrency();
	private static final Date TODAY = Date.newInstance(2026, 12, 9);

	@TestSetup
	static void setup() {
		TriggerHandler.enabledOverride = true;
		PeriodSummaryEmailJob.sendingEnabled = false;
		Accounting_for_Expenses_and_Income__c october = newPeriod('October 2026', Date.newInstance(2026, 9, 29), 350000);
		Accounting_for_Expenses_and_Income__c november = newPeriod('November 2026', Date.newInstance(2026, 10, 29), 400000);
		Accounting_for_Expenses_and_Income__c december = newPeriod('December 2026', Date.newInstance(2026, 11, 27), 300000);
		insert new List<Accounting_for_Expenses_and_Income__c>{ october, november, december };

		insert new List<Expense__c>{
			newExpense(october.Id, 100000, 'Apartment', 'Rent', Date.newInstance(2026, 10, 1)),
			// November: by its day 13 (2026-11-10) 218 000, in total 223 000.
			newExpense(november.Id, 10000, 'Groceries', 'Market', Date.newInstance(2026, 10, 30)),
			newExpense(november.Id, 200000, 'Apartment', 'Rent', Date.newInstance(2026, 11, 1)),
			newExpense(november.Id, 8000, 'Transport', 'BKK pass', Date.newInstance(2026, 11, 5)),
			newExpense(november.Id, 5000, 'Groceries', 'Tesco', Date.newInstance(2026, 11, 20)),
			// December: 252 000 by today.
			newExpense(december.Id, 200000, 'Apartment', 'Rent', Date.newInstance(2026, 11, 28)),
			newExpense(december.Id, 30000, 'Groceries', 'Market', Date.newInstance(2026, 12, 1)),
			newExpense(december.Id, 4000, 'Transport', null, Date.newInstance(2026, 12, 3)),
			newExpense(december.Id, 12000, 'Groceries', 'Tesco', TODAY),
			newExpense(december.Id, 6000, 'Eating out', 'Lunch', TODAY)
		};
	}

	private static Accounting_for_Expenses_and_Income__c newPeriod(String name, Date startDate, Decimal income) {
		return new Accounting_for_Expenses_and_Income__c(Name = name, Date_Period__c = startDate, All_Income__c = income, CurrencyIsoCode = ISO);
	}

	private static Expense__c newExpense(Id periodId, Decimal amount, String category, String description, Date paymentDate) {
		return new Expense__c(
			Accounting_for_Expenses__c = periodId,
			Amount__c = amount,
			Category__c = category,
			Another_name__c = description,
			Date_of_Payment__c = paymentDate,
			CurrencyIsoCode = ISO
		);
	}

	private static Id periodId(String name) {
		return [SELECT Id FROM Accounting_for_Expenses_and_Income__c WHERE Name = :name].Id;
	}

	private static ExpenseCockpitController.Cockpit cockpit(Id periodId) {
		ExpenseCockpitController.todayOverride = TODAY;
		return ExpenseCockpitController.getCockpit(periodId);
	}

	@IsTest
	static void defaultsToCurrentPeriodWithEstimatedEnd() {
		ExpenseCockpitController.Cockpit c = cockpit(null);

		Assert.isTrue(c.hasPeriods, 'Periods exist');
		Assert.areEqual(TODAY, c.today, 'Today');
		Assert.areEqual(periodId('December 2026'), c.period.id, 'Current period by default');
		Assert.areEqual('December 2026', c.period.name, 'Name');
		Assert.areEqual(ISO, c.period.currencyIsoCode, 'Currency');
		Assert.areEqual(ExpenseCockpitController.STATE_CURRENT, c.period.state, 'State');
		Assert.isTrue(c.period.isLatest, 'Latest period');
		// November lasted 29 days (2026-10-29 .. 2026-11-26), so December is estimated to end on 2026-12-25.
		Assert.isTrue(c.period.endEstimated, 'Open period end is estimated');
		Assert.areEqual(Date.newInstance(2026, 12, 25), c.period.endDate, 'Estimated end = previous length');
		Assert.areEqual(29, c.period.totalDays, 'Total days');
		Assert.areEqual(13, c.period.dayOfPeriod, 'Day of period');
		Assert.areEqual(17, c.period.daysLeft, 'Days left including today');
		Assert.areEqual(c.period.id, c.period.currentPeriodId, 'Current period Id');
		Assert.areEqual(5, c.expenseCount, 'Expense count');
	}

	@IsTest
	static void totalsPaceAndDailyAllowance() {
		ExpenseCockpitController.Totals t = cockpit(null).totals;

		Assert.areEqual(252000, t.spent, 'Spent = roll-up');
		Assert.areEqual(300000, t.income, 'Income');
		Assert.areEqual(48000, t.remaining, 'Remaining');
		Assert.areEqual(48000, t.balance, 'Balance');
		Assert.isFalse(t.overspent, 'Not overspent');
		Assert.areEqual(84.0, t.spentPercent, 'Spent share of income');
		Assert.areEqual(134482.76, t.paceAmount, 'Even pace: 300 000 * 13 / 29');
		Assert.areEqual(252000 - 134482.76, t.paceDifference, 'Ahead of pace');
		Assert.areEqual(2823.53, t.dailyAllowance, '48 000 / 17 days');
	}

	@IsTest
	static void overspentPeriodHasNoAllowance() {
		Id decemberId = periodId('December 2026');
		update new Accounting_for_Expenses_and_Income__c(Id = decemberId, All_Income__c = 200000);

		ExpenseCockpitController.Totals t = cockpit(decemberId).totals;

		Assert.areEqual(-52000, t.remaining, 'Remaining is negative');
		Assert.isTrue(t.overspent, 'Overspent');
		Assert.areEqual(0, t.dailyAllowance, 'Allowance never negative');
	}

	@IsTest
	static void dailyAllowanceMath() {
		Assert.areEqual(33.33, ExpenseCockpitController.dailyAllowance(100, 3), 'Remaining / days left');
		Assert.areEqual(0, ExpenseCockpitController.dailyAllowance(-50, 3), 'Overspent gives 0');
		Assert.areEqual(0, ExpenseCockpitController.dailyAllowance(100, 0), 'No days left gives 0');
		Assert.areEqual(0, ExpenseCockpitController.dailyAllowance(null, 5), 'No remaining gives 0');
	}

	@IsTest
	static void explicitPastPeriodWithNavigation() {
		ExpenseCockpitController.Cockpit c = cockpit(periodId('November 2026'));

		Assert.areEqual('November 2026', c.period.name, 'Requested period');
		Assert.areEqual(ExpenseCockpitController.STATE_PAST, c.period.state, 'Past');
		Assert.isFalse(c.period.endEstimated, 'Real end');
		Assert.areEqual(Date.newInstance(2026, 11, 26), c.period.endDate, 'End');
		Assert.areEqual(29, c.period.dayOfPeriod, 'Past period: last day');
		Assert.areEqual(0, c.period.daysLeft, 'No days left');
		Assert.areEqual(periodId('October 2026'), c.period.previousPeriodId, 'Previous');
		Assert.areEqual('October 2026', c.period.previousPeriodName, 'Previous name');
		Assert.areEqual(periodId('December 2026'), c.period.nextPeriodId, 'Next');
		Assert.areEqual('December 2026', c.period.nextPeriodName, 'Next name');
		Assert.areEqual(periodId('December 2026'), c.period.currentPeriodId, 'Current period to jump back to');
		Assert.isNull(c.totals.paceAmount, 'No pace for a past period');
		Assert.isNull(c.totals.dailyAllowance, 'No allowance for a past period');

		Assert.areEqual('total', c.comparison.mode, 'Whole periods compared');
		Assert.areEqual(223000, c.comparison.currentAmount, 'November total');
		Assert.areEqual(100000, c.comparison.previousAmount, 'October total');
		Assert.areEqual(123, c.comparison.percentDifference, '+123%');
		Assert.areEqual('more', c.comparison.trend, 'Trend');
		Assert.areEqual('123% more than in October 2026', c.comparison.text, 'Text');
	}

	@IsTest
	static void firstAndLatestPeriodsHaveNoNeighbours() {
		ExpenseCockpitController.Cockpit first = cockpit(periodId('October 2026'));
		ExpenseCockpitController.Cockpit latest = cockpit(periodId('December 2026'));

		Assert.isNull(first.period.previousPeriodId, 'Nothing before the first period');
		Assert.isNull(first.comparison, 'No comparison without a previous period');
		Assert.isNull(first.categoryDeltaHint, 'No category hint');
		Assert.isNull(first.categories[0].trend, 'No category trend');
		Assert.areEqual(periodId('November 2026'), first.period.nextPeriodId, 'Next of the first');
		Assert.isNull(latest.period.nextPeriodId, 'Nothing after the latest period');
	}

	@IsTest
	static void comparesWithPreviousPeriodBySameDay() {
		ExpenseCockpitController.Comparison comparison = cockpit(null).comparison;

		Assert.areEqual('sameDay', comparison.mode, 'Same-day comparison for the current period');
		Assert.areEqual('November 2026', comparison.previousPeriodName, 'Previous name');
		Assert.areEqual(252000, comparison.currentAmount, 'Spent so far');
		Assert.areEqual(218000, comparison.previousAmount, 'November by its day 13');
		Assert.areEqual(16, comparison.percentDifference, '(252 - 218) / 218 = 15.6%');
		Assert.areEqual('more', comparison.trend, 'Trend');
		Assert.areEqual('16% more than at this point last period', comparison.text, 'Text');
	}

	@IsTest
	static void comparisonTexts() {
		Assert.areEqual('less', ExpenseCockpitController.compare('total', 'X', 50, 100).trend, 'Less');
		Assert.areEqual('50% less than in X', ExpenseCockpitController.compare('total', 'X', 50, 100).text, 'Less text');
		Assert.areEqual('About the same as at this point last period', ExpenseCockpitController.compare('sameDay', 'X', 100, 100).text, 'Same');
		Assert.isNull(ExpenseCockpitController.compare('total', 'X', 100, 0).trend, 'Nothing to compare with');
	}

	@IsTest
	static void aggregatesAndSortsCategories() {
		ExpenseCockpitController.Cockpit c = cockpit(null);

		List<String> order = new List<String>();
		for (ExpenseCockpitController.CategoryRow row : c.categories) {
			order.add(row.value);
		}
		Assert.areEqual(new List<String>{ 'Apartment', 'Groceries', 'Eating out', 'Transport' }, order, 'Largest first');

		ExpenseCockpitController.CategoryRow apartment = c.categories[0];
		Assert.areEqual(200000, apartment.amount, 'Apartment sum');
		Assert.areEqual(1, apartment.count, 'Apartment count');
		Assert.areEqual(79.4, apartment.sharePercent, '200 / 252');
		Assert.isTrue(String.isNotBlank(apartment.color), 'Colour from the style service');
		Assert.isTrue(String.isNotBlank(apartment.icon), 'Icon from the style service');
		Assert.areEqual('same', apartment.trend, 'Same rent as in November');

		ExpenseCockpitController.CategoryRow groceries = c.categories[1];
		Assert.areEqual(42000, groceries.amount, 'Groceries sum');
		Assert.areEqual(2, groceries.count, 'Groceries count');
		Assert.areEqual(10000, groceries.previousAmount, 'November groceries by day 13 only');
		Assert.areEqual(320, groceries.deltaPercent, '42 vs 10');
		Assert.areEqual('more', groceries.trend, 'More groceries');

		Assert.areEqual('new', c.categories[2].trend, 'Nothing eaten out in November');
		Assert.areEqual(-50, c.categories[3].deltaPercent, 'Transport 4 000 vs 8 000');
		Assert.areEqual('less', c.categories[3].trend, 'Less transport');
		Assert.areEqual('vs November 2026 by day 13', c.categoryDeltaHint, 'Hint');
	}

	@IsTest
	static void buildsCumulativeDailySeries() {
		ExpenseCockpitController.Cockpit c = cockpit(null);

		Assert.areEqual(29, c.days.size(), 'One point per day');
		Assert.areEqual(Date.newInstance(2026, 11, 27), c.days[0].day, 'Starts on the period start');
		Assert.areEqual(1, c.days[0].dayNumber, 'Day 1');
		Assert.areEqual(0, c.days[0].cumulative, 'Nothing on day 1');
		Assert.areEqual(200000, c.days[1].amount, 'Rent on day 2');
		Assert.areEqual(200000, c.days[1].cumulative, 'Cumulative day 2');
		Assert.areEqual(230000, c.days[4].cumulative, 'Cumulative day 5');
		Assert.areEqual(18000, c.days[12].amount, 'Today');
		Assert.areEqual(2, c.days[12].count, 'Two expenses today');
		Assert.areEqual(252000, c.days[12].cumulative, 'Cumulative today');
		Assert.isFalse(c.days[12].isFuture, 'Today is not future');
		Assert.isTrue(c.days[13].isFuture, 'Tomorrow is future');
		Assert.areEqual(252000, c.days[28].cumulative, 'Cumulative at the end');
		Assert.areEqual(Date.newInstance(2026, 12, 25), c.days[28].day, 'Ends on the estimated end');
	}

	@IsTest
	static void listsRecentExpensesNewestFirst() {
		ExpenseCockpitController.Cockpit c = cockpit(null);

		Assert.areEqual(5, c.recentExpenses.size(), 'All December expenses');
		Assert.areEqual(TODAY, c.recentExpenses[0].paymentDate, 'Newest first');
		Assert.areEqual(Date.newInstance(2026, 11, 28), c.recentExpenses[4].paymentDate, 'Oldest last');
		for (ExpenseCockpitController.ExpenseRow row : c.recentExpenses) {
			Assert.areEqual(row.amount, row.amountInPeriodCurrency, 'Same currency: no conversion');
			Assert.areEqual(ISO, row.currencyIsoCode, 'Own currency');
			Assert.isNotNull(row.name, 'Record name');
			if (row.category == 'Transport') {
				Assert.isNull(row.description, 'No description');
				Assert.areEqual(row.categoryLabel, row.title, 'Title falls back to the category');
			} else {
				Assert.areEqual(row.description, row.title, 'Title = description');
			}
		}
	}

	@IsTest
	static void emptyFuturePeriod() {
		TriggerHandler.enabledOverride = true;
		PeriodSummaryEmailJob.sendingEnabled = false;
		insert newPeriod('January 2027', Date.newInstance(2026, 12, 28), 310000);
		Id januaryId = periodId('January 2027');

		ExpenseCockpitController.Cockpit c = cockpit(januaryId);

		Assert.areEqual(ExpenseCockpitController.STATE_FUTURE, c.period.state, 'Future');
		Assert.areEqual(0, c.period.dayOfPeriod, 'Not started');
		// December lasted 31 days (2026-11-27 .. 2026-12-27).
		Assert.areEqual(Date.newInstance(2027, 1, 27), c.period.endDate, 'Estimated end');
		Assert.areEqual(31, c.period.daysLeft, 'Whole period left');
		Assert.areEqual(0, c.expenseCount, 'No expenses');
		Assert.isTrue(c.categories.isEmpty(), 'No categories');
		Assert.isTrue(c.recentExpenses.isEmpty(), 'No recent expenses');
		Assert.areEqual(31, c.days.size(), 'Days still listed');
		Assert.areEqual(0, c.days[30].cumulative, 'Nothing spent');
		Assert.areEqual(0, c.totals.spent, 'Spent');
		Assert.areEqual(10000, c.totals.dailyAllowance, '310 000 / 31');
		Assert.isNull(c.comparison, 'No comparison for a future period');

		ExpenseCockpitController.Cockpit december = cockpit(null);
		Assert.isFalse(december.period.endEstimated, 'December now has a real end');
		Assert.areEqual(Date.newInstance(2026, 12, 27), december.period.endDate, 'Day before January starts');
		Assert.areEqual(januaryId, december.period.nextPeriodId, 'Next = January');
	}

	@IsTest
	static void overduePaydayKeepsOpenPeriodCurrent() {
		ExpenseCockpitController.todayOverride = Date.newInstance(2026, 12, 30);
		ExpenseCockpitController.Cockpit c = ExpenseCockpitController.getCockpit(null);

		Assert.areEqual('December 2026', c.period.name, 'Still December');
		Assert.areEqual(ExpenseCockpitController.STATE_CURRENT, c.period.state, 'Current');
		Assert.areEqual(Date.newInstance(2026, 12, 30), c.period.endDate, 'Estimate never before today');
		Assert.areEqual(1, c.period.daysLeft, 'Today left');
	}

	@IsTest
	static void unknownPeriodFallsBackToCurrent() {
		Id expenseId = [SELECT Id FROM Expense__c LIMIT 1].Id;
		Assert.areEqual(periodId('December 2026'), cockpit(expenseId).period.id, 'Unknown Id shows the current period');
	}

	@IsTest
	static void noPeriods() {
		TriggerHandler.enabledOverride = true;
		delete [SELECT Id FROM Accounting_for_Expenses_and_Income__c];

		ExpenseCockpitController.Cockpit c = cockpit(null);

		Assert.isFalse(c.hasPeriods, 'No periods');
		Assert.isNull(c.period, 'No period');
		Assert.isNull(c.totals, 'No totals');
		Assert.isTrue(c.days.isEmpty(), 'No days');
		Assert.isTrue(c.recentExpenses.isEmpty(), 'No expenses');
	}
}
