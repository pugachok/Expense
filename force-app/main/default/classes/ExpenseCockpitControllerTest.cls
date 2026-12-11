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

	private static Saving__c newSaving(Id periodId, String type, Decimal amount, String fx, Decimal foreignAmount, Date savingDate, String note) {
		return new Saving__c(
			Period__c = periodId,
			Type__c = type,
			Amount__c = amount,
			Foreign_Currency__c = fx,
			Foreign_Amount__c = foreignAmount,
			Date__c = savingDate,
			Note__c = note,
			CurrencyIsoCode = ISO
		);
	}

	/**
	 * Savings fixture. Rates: 400 per EUR, 320 per USD.
	 * - November: buy 200 EUR for 76 000.
	 * - December: buy 100 EUR for 40 000, buy 50 USD for 16 000, sell 20 EUR for 8 400 -> net 47 600.
	 */
	private static void insertSavings() {
		TriggerHandler.enabledOverride = true;
		insert new List<Saving__c>{
			newSaving(periodId('November 2026'), 'Buy', 76000, 'EUR', 200, Date.newInstance(2026, 11, 1), null),
			newSaving(periodId('December 2026'), 'Buy', 40000, 'EUR', 100, Date.newInstance(2026, 11, 28), 'Payday'),
			newSaving(periodId('December 2026'), 'Buy', 16000, 'USD', 50, Date.newInstance(2026, 12, 2), null),
			newSaving(periodId('December 2026'), 'Sell', 8400, 'EUR', 20, Date.newInstance(2026, 12, 5), 'Holiday')
		};
	}

	private static void useTestRatesAndGoal() {
		ExpenseCockpitController.ratesOverride = new Map<String, Decimal>{ ISO => 1, 'EUR' => 0.0025, 'USD' => 0.003125 };
		ExpenseCockpitController.goalOverride = new Savings_Goal__mdt(Min_Amount__c = 500, Max_Amount__c = 1000, Currency__c = 'EUR');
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
	static void totalsWithoutSavingsKeepIncomeBasis() {
		ExpenseCockpitController.Totals t = cockpit(null).totals;

		Assert.areEqual(0, t.netSavings, 'Nothing saved');
		Assert.areEqual(48000, t.freeBalance, 'Free balance = balance without savings');
		Assert.areEqual(300000, t.spendable, 'Spendable = income');
		Assert.areEqual(0.0, t.savedPercent, 'Saved share');
		Assert.areEqual(84.0, t.spentOfSpendablePercent, 'Same as share of income');
	}

	@IsTest
	static void savingsReduceFreeBalancePaceAndAllowance() {
		insertSavings();
		useTestRatesAndGoal();

		ExpenseCockpitController.Totals t = cockpit(null).totals;

		Assert.areEqual(47600, t.netSavings, '40 000 + 16 000 - 8 400: the sell reduces it');
		Assert.areEqual(400, t.freeBalance, '300 000 - 252 000 - 47 600');
		Assert.areEqual(400, t.remaining, 'Remaining = free balance');
		Assert.areEqual(48000, t.balance, 'Balance still income - spent');
		Assert.areEqual(252400, t.spendable, 'Income - net savings');
		Assert.isFalse(t.overspent, 'Not overspent');
		Assert.areEqual(15.9, t.savedPercent, '47 600 / 300 000');
		Assert.areEqual(84.0, t.spentPercent, 'Spent share of income unchanged');
		Assert.areEqual(99.8, t.spentOfSpendablePercent, '252 000 / 252 400');
		Assert.areEqual(113144.83, t.paceAmount, 'Even pace of the spendable money: 252 400 * 13 / 29');
		Assert.areEqual(252000 - 113144.83, t.paceDifference, 'Ahead of pace');
		Assert.areEqual(23.53, t.dailyAllowance, '400 / 17 days');
	}

	@IsTest
	static void savingsPushIntoOverspent() {
		TriggerHandler.enabledOverride = true;
		insert newSaving(periodId('December 2026'), 'Buy', 60000, 'EUR', 150, Date.newInstance(2026, 11, 27), null);

		ExpenseCockpitController.Totals t = cockpit(null).totals;

		Assert.areEqual(-12000, t.freeBalance, '300 000 - 252 000 - 60 000');
		Assert.isTrue(t.overspent, 'Spent more than the spendable money');
		Assert.areEqual(0, t.dailyAllowance, 'No allowance');
		Assert.areEqual(48000, t.balance, 'Balance ignores savings');
	}

	@IsTest
	static void periodSavingsBlock() {
		insertSavings();
		useTestRatesAndGoal();

		ExpenseCockpitController.PeriodSavings s = cockpit(null).savings;

		Assert.isTrue(s.hasSavings, 'Has savings');
		Assert.areEqual(3, s.count, 'Three records');
		Assert.areEqual(47600, s.netSaved, 'Net saved = roll-up');
		Assert.areEqual(ISO, s.currencyIsoCode, 'Period currency');
		Assert.areEqual(2, s.foreign.size(), 'Two currencies');
		Assert.areEqual('EUR', s.foreign[0].currencyCode, 'Largest value first: 80 EUR = 32 000');
		Assert.areEqual(80, s.foreign[0].amount, '100 bought - 20 sold');
		Assert.areEqual('USD', s.foreign[1].currencyCode, 'USD second');
		Assert.areEqual(50, s.foreign[1].amount, 'USD');
		Assert.isFalse(s.anyEstimated, 'All entered');

		Assert.areEqual(3, s.items.size(), 'All rows');
		ExpenseCockpitController.SavingRow sell = s.items[0];
		Assert.areEqual(Date.newInstance(2026, 12, 5), sell.savingDate, 'Newest first');
		Assert.areEqual('Sell', sell.type, 'Type');
		Assert.isFalse(sell.isBuy, 'Sell');
		Assert.areEqual(8400, sell.amount, 'HUF side');
		Assert.areEqual(ISO, sell.currencyIsoCode, 'Record currency');
		Assert.areEqual('EUR', sell.foreignCurrency, 'Foreign currency');
		Assert.areEqual(20, sell.foreignAmount, 'Foreign amount');
		Assert.areEqual(420, sell.rate, '8 400 / 20');
		Assert.areEqual('Holiday', sell.note, 'Note');
		Assert.isFalse(sell.estimated, 'Entered');
		Assert.isNotNull(sell.name, 'Name');
		Assert.isTrue(s.items[2].isBuy, 'Oldest is the payday buy');

		ExpenseCockpitController.SavingsGoal goal = s.goal;
		Assert.areEqual(500, goal.minAmount, 'Min');
		Assert.areEqual(1000, goal.maxAmount, 'Max');
		Assert.areEqual('EUR', goal.currencyCode, 'Goal currency');
		Assert.areEqual(120, goal.progress, '80 EUR + 50 USD (= 40 EUR at 320 vs 400)');
		Assert.isTrue(goal.progressApproximate, 'USD converted');
		Assert.areEqual(ExpenseCockpitController.GOAL_BELOW, goal.status, 'Below the minimum');
		Assert.areEqual(380, goal.toMinimum, '500 - 120');
		Assert.areEqual(24, goal.percentOfMinimum, '120 / 500');

		ExpenseCockpitController.PeriodSavings november = cockpit(periodId('November 2026')).savings;
		Assert.areEqual(1, november.count, 'November savings only');
		Assert.areEqual(200, november.foreign[0].amount, '200 EUR');
		Assert.isFalse(november.goal.progressApproximate, 'Same currency: exact');
	}

	@IsTest
	static void goalStatuses() {
		ExpenseCockpitController.goalOverride = new Savings_Goal__mdt(Min_Amount__c = 500, Max_Amount__c = 1000, Currency__c = 'eur');
		Map<String, Decimal> rates = new Map<String, Decimal>{ ISO => 1, 'EUR' => 0.0025, 'USD' => 0.003125 };

		ExpenseCockpitController.ForeignAmount eur = new ExpenseCockpitController.ForeignAmount();
		eur.currencyCode = 'EUR';
		eur.amount = 700;
		ExpenseCockpitController.SavingsGoal within = ExpenseCockpitController.goal(new List<ExpenseCockpitController.ForeignAmount>{ eur }, rates);
		Assert.areEqual('EUR', within.currencyCode, 'Currency normalised');
		Assert.areEqual(ExpenseCockpitController.GOAL_WITHIN, within.status, 'Within the band');
		Assert.areEqual(0, within.toMinimum, 'Nothing missing');
		Assert.isFalse(within.progressApproximate, 'Exact');

		eur.amount = 1200;
		eur.estimated = true;
		ExpenseCockpitController.SavingsGoal above = ExpenseCockpitController.goal(new List<ExpenseCockpitController.ForeignAmount>{ eur }, rates);
		Assert.areEqual(ExpenseCockpitController.GOAL_ABOVE, above.status, 'Above the band');
		Assert.isTrue(above.progressApproximate, 'Estimated amount');

		ExpenseCockpitController.SavingsGoal empty = ExpenseCockpitController.goal(new List<ExpenseCockpitController.ForeignAmount>(), rates);
		Assert.areEqual(0, empty.progress, 'Nothing saved');
		Assert.areEqual(ExpenseCockpitController.GOAL_BELOW, empty.status, 'Below');
		Assert.areEqual(0, empty.percentOfMinimum, '0%');

		ExpenseCockpitController.goalOverride = new Savings_Goal__mdt(Min_Amount__c = 500, Max_Amount__c = 100, Currency__c = null);
		ExpenseCockpitController.SavingsGoal odd = ExpenseCockpitController.goal(new List<ExpenseCockpitController.ForeignAmount>(), rates);
		Assert.areEqual('EUR', odd.currencyCode, 'Default goal currency');
		Assert.areEqual(500, odd.maxAmount, 'Max never below min');

		ExpenseCockpitController.goalOverride = new Savings_Goal__mdt();
		Assert.isNull(ExpenseCockpitController.goal(new List<ExpenseCockpitController.ForeignAmount>(), rates), 'No amounts: no goal');

		ExpenseCockpitController.goalOverride = null;
		ExpenseCockpitController.goalDisabled = true;
		Assert.isNull(ExpenseCockpitController.goal(new List<ExpenseCockpitController.ForeignAmount>(), rates), 'No goal record');
	}

	@IsTest
	static void piggyBankHoldingsValueAndGain() {
		insertSavings();
		useTestRatesAndGoal();

		ExpenseCockpitController.PiggyBank p = cockpit(periodId('October 2026')).piggyBank;

		Assert.isTrue(p.hasHoldings, 'All time, whatever the period');
		Assert.isNotNull(p.currencyIsoCode, 'Corporate currency');
		Assert.areEqual(2, p.holdings.size(), 'EUR and USD');

		ExpenseCockpitController.Holding eur = p.holdings[0];
		Assert.areEqual('EUR', eur.currencyCode, 'Largest value first');
		Assert.areEqual(300, eur.bought, '200 + 100');
		Assert.areEqual(20, eur.sold, 'Sold');
		Assert.areEqual(280, eur.amount, 'Held');
		Assert.areEqual(107600, eur.netPaid, '76 000 + 40 000 - 8 400');
		Assert.areEqual(400, eur.currentRate, '1 / 0.0025');
		Assert.areEqual(112000, eur.value, '280 * 400');
		Assert.areEqual(4400, eur.gain, 'Value - net paid');
		Assert.areEqual(4.1, eur.gainPercent, '4 400 / 107 600');
		Assert.areEqual(386.6667, eur.averageBuyRate, '116 000 / 300 on buys only');
		Assert.isFalse(eur.estimated, 'Entered');

		ExpenseCockpitController.Holding usd = p.holdings[1];
		Assert.areEqual(50, usd.amount, 'USD held');
		Assert.areEqual(16000, usd.value, '50 * 320');
		Assert.areEqual(0, usd.gain, 'Bought at today\'s rate');
		Assert.areEqual(320, usd.averageBuyRate, 'Average');

		Assert.areEqual(123600, p.netPaid, 'Net paid');
		Assert.areEqual(128000, p.value, 'Value now');
		Assert.areEqual(4400, p.gain, 'Gain');
		Assert.areEqual(3.6, p.gainPercent, '4 400 / 123 600');
		Assert.isFalse(p.anyEstimated, 'Nothing estimated');
	}

	@IsTest
	static void openingBalanceCountsOnlyInThePiggyBank() {
		insertSavings();
		useTestRatesAndGoal();
		insert newSaving(periodId('October 2026'), 'Opening', 30000, 'USD', 100, Date.newInstance(2026, 10, 1), 'Before tracking');

		ExpenseCockpitController.Cockpit october = cockpit(periodId('October 2026'));

		Assert.areEqual(0, october.totals.netSavings, 'Opening is not saved this period');
		Assert.areEqual(250000, october.totals.freeBalance, '350 000 - 100 000, savings untouched');
		Assert.isFalse(october.savings.hasSavings, 'Opening rows are left out of the period block');
		Assert.isTrue(october.savings.items.isEmpty(), 'No rows');
		Assert.areEqual(0, october.savings.goal.progress, 'No goal progress');

		ExpenseCockpitController.Holding usd;
		for (ExpenseCockpitController.Holding h : october.piggyBank.holdings) {
			if (h.currencyCode == 'USD') {
				usd = h;
			}
		}
		Assert.areEqual(150, usd.amount, '50 bought + 100 opening');
		Assert.areEqual(150, usd.bought, 'Opening counts as bought');
		Assert.areEqual(46000, usd.netPaid, '16 000 + 30 000 cost basis');
		Assert.areEqual(306.6667, usd.averageBuyRate, '46 000 / 150');
		Assert.areEqual(48000, usd.value, '150 * 320');
		Assert.areEqual(2000, usd.gain, 'Gain over the cost basis');
		Assert.areEqual(153600, october.piggyBank.netPaid, '123 600 + 30 000 opening cost basis');
		Assert.areEqual(160000, october.piggyBank.value, 'EUR 112 000 + USD 48 000');
		Assert.areEqual(6400, october.piggyBank.gain, '160 000 - 153 600');
	}

	@IsTest
	static void hufSideEstimatedFromCurrencyAmount() {
		TriggerHandler.enabledOverride = true;
		insert newSaving(periodId('December 2026'), 'Buy', null, 'EUR', 100, Date.newInstance(2026, 11, 28), null);
		Saving__c saved = [SELECT Amount__c, HUF_Amount_Estimated__c FROM Saving__c LIMIT 1];
		ExpenseCockpitController.goalOverride = new Savings_Goal__mdt(Min_Amount__c = 500, Max_Amount__c = 1000, Currency__c = 'EUR');

		ExpenseCockpitController.Cockpit c = cockpit(null);

		Assert.areEqual(100, c.piggyBank.holdings[0].amount, 'Currency amount held as entered');
		Assert.isFalse(c.savings.anyEstimated, 'Currency amounts are entered, never estimated');
		if (saved.HUF_Amount_Estimated__c) {
			Assert.isTrue(saved.Amount__c > 0, 'HUF side estimated from rates');
			Assert.isTrue(c.totals.netSavings > 0, 'Estimated HUF counts as saved');
		}
	}

	@IsTest
	static void noSavings() {
		useTestRatesAndGoal();
		ExpenseCockpitController.Cockpit c = cockpit(null);

		Assert.isFalse(c.savings.hasSavings, 'No savings');
		Assert.areEqual(0, c.savings.netSaved, 'Nothing saved');
		Assert.isTrue(c.savings.items.isEmpty(), 'No rows');
		Assert.isTrue(c.savings.foreign.isEmpty(), 'No foreign amounts');
		Assert.areEqual(0, c.savings.goal.progress, 'Goal still shown, at zero');
		Assert.isFalse(c.piggyBank.hasHoldings, 'Empty piggy bank');
		Assert.isTrue(c.piggyBank.holdings.isEmpty(), 'No holdings');
		Assert.areEqual(0, c.piggyBank.value, 'Nothing held');
		Assert.isNull(c.piggyBank.gainPercent, 'No gain %');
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

	@IsTest
	static void activeTripCard() {
		Trip__c trip = new Trip__c(Name = 'Vienna', Start_Date__c = Date.newInstance(2026, 12, 8), End_Date__c = Date.newInstance(2026, 12, 11));
		insert trip;
		Expense__c tagged = [SELECT Id FROM Expense__c WHERE Another_name__c = 'Tesco' AND Date_of_Payment__c = :TODAY];
		tagged.Trip__c = trip.Id;
		update tagged;

		ExpenseCockpitController.Cockpit c = cockpit(null);

		Assert.isNotNull(c.activeTrip, 'Trip on today');
		Assert.areEqual(trip.Id, c.activeTrip.id, 'Trip id');
		Assert.areEqual('Vienna', c.activeTrip.name, 'Trip name');
		Assert.areEqual(2, c.activeTrip.dayOfTrip, 'Day 2');
		Assert.areEqual(4, c.activeTrip.days, 'Of 4');
		Assert.areEqual(12000, c.activeTrip.spentSoFar.intValue(), 'Tagged expenses so far');
	}

	@IsTest
	static void noActiveTrip() {
		Assert.isNull(cockpit(null).activeTrip, 'No trip, no card');
	}
}
