@IsTest
private class QuickExpenseControllerTest {
	private static Accounting_for_Expenses_and_Income__c insertPeriod(String name, Date startDate, Decimal income) {
		Accounting_for_Expenses_and_Income__c period = new Accounting_for_Expenses_and_Income__c(
			Name = name,
			Date_Period__c = startDate,
			All_Income__c = income,
			CurrencyIsoCode = UserInfo.getDefaultCurrency()
		);
		insert period;
		return period;
	}

	@IsTest
	static void formDataListsCategoriesCurrenciesAndCurrentPeriod() {
		Accounting_for_Expenses_and_Income__c current = insertPeriod('Current', Date.today().addDays(-3), 1000);

		QuickExpenseController.FormData data = QuickExpenseController.getFormData();

		Assert.isFalse(data.categories.isEmpty(), 'Categories come from the Category__c picklist');
		Assert.isFalse(data.currencies.isEmpty(), 'Active currencies are listed');
		Assert.areEqual(UserInfo.getDefaultCurrency(), data.defaultCurrency, 'Default currency is the user currency');
		Assert.isNotNull(data.currentPeriod, 'The period containing today is returned');
		Assert.areEqual(current.Id, data.currentPeriod.periodId, 'Current period');
	}

	@IsTest
	static void formDataWithoutPeriods() {
		QuickExpenseController.FormData data = QuickExpenseController.getFormData();
		Assert.isNull(data.currentPeriod, 'No period yet');
	}

	@IsTest
	static void createExpenseLinksPeriodAndReturnsTotals() {
		Accounting_for_Expenses_and_Income__c period = insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 1000);

		QuickExpenseController.SaveResult result = QuickExpenseController.createExpense(
			250, 'Groceries', Date.newInstance(2026, 12, 5), UserInfo.getDefaultCurrency(), '  Market  ', null
		);

		Expense__c saved = [SELECT Accounting_for_Expenses__c, Amount__c, Another_name__c FROM Expense__c WHERE Id = :result.expenseId];
		Assert.areEqual(period.Id, saved.Accounting_for_Expenses__c, 'Linked by the trigger');
		Assert.areEqual('Market', saved.Another_name__c, 'Description is trimmed');
		Assert.areEqual('December 2026', result.period.periodName, 'Period name returned');
		Assert.areEqual(250, result.period.totalExpenses.intValue(), 'Roll-up total returned');
		Assert.areEqual(750, result.period.balance.intValue(), 'Balance returned');
	}

	@IsTest
	static void createExpenseBeforeFirstPeriodFails() {
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 1000);

		try {
			QuickExpenseController.createExpense(10, 'Groceries', Date.newInstance(2020, 1, 1), null, null, null);
			Assert.fail('Expected an error');
		} catch (AuraHandledException e) {
			Assert.areEqual(AccountingPeriodService.noPeriodMessage(Date.newInstance(2020, 1, 1)), e.getMessage(), 'Trigger message is passed through');
		}
	}

	@IsTest
	static void createExpenseValidatesInput() {
		List<String> messages = new List<String>();
		for (Integer i = 0; i < 3; i++) {
			try {
				if (i == 0) {
					QuickExpenseController.createExpense(0, 'Groceries', Date.today(), null, null, null);
				} else if (i == 1) {
					QuickExpenseController.createExpense(10, '', Date.today(), null, null, null);
				} else {
					QuickExpenseController.createExpense(10, 'Groceries', null, null, null, null);
				}
			} catch (AuraHandledException e) {
				messages.add(e.getMessage());
			}
		}
		Assert.areEqual(3, messages.size(), 'Each invalid input is rejected: ' + messages);
	}

	private static final Date TODAY = Date.newInstance(2026, 12, 9);

	private static void insertExpense(Decimal amount, Date paymentDate) {
		insert new Expense__c(Amount__c = amount, Category__c = 'Groceries', Date_of_Payment__c = paymentDate);
	}

	// ---- New period ----

	@IsTest
	static void suggestPeriodNameUsesMonthOfStartPlus15Days() {
		Assert.areEqual('December 2026', QuickExpenseController.suggestPeriodName(Date.newInstance(2026, 11, 27)), 'Late-month start names the next month');
		Assert.areEqual('January 2027', QuickExpenseController.suggestPeriodName(Date.newInstance(2026, 12, 28)), 'December start rolls over the year');
		Assert.areEqual('December 2026', QuickExpenseController.suggestPeriodName(Date.newInstance(2026, 12, 16)), '+15 days = Dec 31 stays in December');
		Assert.areEqual('January 2027', QuickExpenseController.suggestPeriodName(Date.newInstance(2026, 12, 17)), '+15 days = Jan 1 is January');
		Assert.areEqual('December 2026', QuickExpenseController.suggestPeriodName(Date.newInstance(2026, 12, 1)), 'Early-month start keeps the month');
		Assert.areEqual('February 2028', QuickExpenseController.suggestPeriodName(Date.newInstance(2028, 2, 14)), 'Leap day Feb 29');
		Assert.isNull(QuickExpenseController.suggestPeriodName(null), 'No date, no name');
	}

	@IsTest
	static void formDataSuggestsNewPeriodFromLatestPeriod() {
		QuickExpenseController.todayOverride = TODAY;
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 1000);
		insertPeriod('January 2027', Date.newInstance(2026, 12, 28), 1500);

		QuickExpenseController.NewPeriodDefaults defaults = QuickExpenseController.getFormData().newPeriodDefaults;

		Assert.areEqual(TODAY, defaults.startDate, 'Start defaults to today');
		Assert.areEqual('December 2026', defaults.name, 'Name of today + 15 days');
		Assert.areEqual(1500, defaults.income.intValue(), 'Income of the latest period by start date');
		Assert.areEqual(UserInfo.getDefaultCurrency(), defaults.currencyIsoCode, 'Currency of the latest period');
	}

	@IsTest
	static void formDataNewPeriodDefaultsWithoutPeriods() {
		QuickExpenseController.todayOverride = Date.newInstance(2026, 12, 28);

		QuickExpenseController.NewPeriodDefaults defaults = QuickExpenseController.getFormData().newPeriodDefaults;

		Assert.areEqual('January 2027', defaults.name, 'Name rolls over the year');
		Assert.areEqual(0, defaults.income.intValue(), 'No income without periods');
		Assert.areEqual(UserInfo.getDefaultCurrency(), defaults.currencyIsoCode, 'User currency without periods');
	}

	@IsTest
	static void createPeriodInsertsAndClosesPreviousPeriod() {
		Accounting_for_Expenses_and_Income__c december = insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 1000);

		QuickExpenseController.PeriodSummary summary = QuickExpenseController.createPeriod(
			'  January 2027 ', Date.newInstance(2026, 12, 28), 1200, UserInfo.getDefaultCurrency()
		);

		Accounting_for_Expenses_and_Income__c created = [
			SELECT Name, Date_Period__c, All_Income__c, Period_End__c
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Id = :summary.periodId
		];
		Assert.areEqual('January 2027', created.Name, 'Name is trimmed');
		Assert.areEqual(Date.newInstance(2026, 12, 28), created.Date_Period__c, 'Start date');
		Assert.areEqual(1200, created.All_Income__c.intValue(), 'Income');
		Assert.isNull(created.Period_End__c, 'Latest period has no end');
		Assert.areEqual('January 2027', summary.periodName, 'Summary name');
		Assert.areEqual(Date.newInstance(2026, 12, 28), summary.startDate, 'Summary start');
		Assert.areEqual(1200, summary.balance.intValue(), 'Balance = income with no expenses');
		Assert.areEqual(UserInfo.getDefaultCurrency(), summary.currencyIsoCode, 'Summary currency');

		december = [SELECT Period_End__c FROM Accounting_for_Expenses_and_Income__c WHERE Id = :december.Id];
		Assert.areEqual(Date.newInstance(2026, 12, 27), december.Period_End__c, 'Trigger closes the previous period');
	}

	@IsTest
	static void createPeriodWithoutIncomeOrCurrencyUsesDefaults() {
		QuickExpenseController.PeriodSummary summary = QuickExpenseController.createPeriod('January 2027', Date.newInstance(2026, 12, 28), null, null);

		Accounting_for_Expenses_and_Income__c created = [SELECT All_Income__c FROM Accounting_for_Expenses_and_Income__c WHERE Id = :summary.periodId];
		Assert.areEqual(0, created.All_Income__c, 'Null income is stored as 0');
	}

	@IsTest
	static void createPeriodRejectsDuplicateStart() {
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 1000);

		try {
			QuickExpenseController.createPeriod('Another', Date.newInstance(2026, 11, 27), 100, null);
			Assert.fail('Expected an error');
		} catch (AuraHandledException e) {
			Assert.isTrue(e.getMessage().contains('"December 2026" already starts on 2026-11-27'), e.getMessage());
		}
		Assert.areEqual(1, [SELECT COUNT() FROM Accounting_for_Expenses_and_Income__c], 'Nothing inserted');
	}

	@IsTest
	static void createPeriodValidatesInput() {
		List<String> messages = new List<String>();
		for (Integer i = 0; i < 3; i++) {
			try {
				if (i == 0) {
					QuickExpenseController.createPeriod('  ', Date.newInstance(2026, 12, 28), 100, null);
				} else if (i == 1) {
					QuickExpenseController.createPeriod('January 2027', null, 100, null);
				} else {
					QuickExpenseController.createPeriod('January 2027', Date.newInstance(2026, 12, 28), -1, null);
				}
			} catch (AuraHandledException e) {
				messages.add(e.getMessage());
			}
		}
		Assert.areEqual(new List<String>{ 'Enter the period name.', 'Choose the start date.', 'Income cannot be negative.' }, messages, 'Each invalid input is rejected');
		Assert.areEqual(0, [SELECT COUNT() FROM Accounting_for_Expenses_and_Income__c], 'Nothing inserted');
	}

	// ---- Comparison with the previous period ----

	@IsTest
	static void comparisonLessThanPreviousPeriod() {
		QuickExpenseController.todayOverride = TODAY;
		insertPeriod('November 2026', Date.newInstance(2026, 10, 29), 1000);
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 1000);
		// Day 13 of December 2026 -> November 2026 window is 2026-10-29 .. 2026-11-10.
		insertExpense(100, Date.newInstance(2026, 10, 29));
		insertExpense(100, Date.newInstance(2026, 11, 10));
		insertExpense(500, Date.newInstance(2026, 11, 11));
		insertExpense(150, Date.newInstance(2026, 11, 30));
		insertExpense(30, TODAY);
		insertExpense(1000, Date.newInstance(2026, 12, 20));

		QuickExpenseController.PeriodComparison comparison = QuickExpenseController.getFormData().comparison;

		Assert.areEqual(13, comparison.dayOfPeriod, 'Day N = today - start + 1');
		Assert.areEqual(180, comparison.spentSoFar.intValue(), 'Future-dated expenses are not spent yet');
		Assert.areEqual('November 2026', comparison.previousPeriodName, 'Previous period');
		Assert.areEqual(200, comparison.previousSameDay.intValue(), 'Previous period over the same 13 days');
		Assert.areEqual(700, comparison.previousTotal.intValue(), 'Previous period full total');
		Assert.areEqual(-10, comparison.percentDifference, '180 vs 200');
		Assert.areEqual('less', comparison.trend, 'Trend');
		Assert.areEqual('10% less than at this point last period', comparison.comparisonText, 'Wording');
		Assert.isNotNull(comparison.currencyIsoCode, 'Corporate currency');
	}

	@IsTest
	static void comparisonWindowIsCappedAtPreviousPeriodEnd() {
		QuickExpenseController.todayOverride = TODAY;
		Accounting_for_Expenses_and_Income__c previous = insertPeriod('Short', Date.newInstance(2026, 11, 20), 1000);
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 1000);
		insertExpense(100, Date.newInstance(2026, 11, 26));
		// Explicitly linked to the previous period but dated after its end: in the total, not in the same-day window.
		insert new Expense__c(Amount__c = 50, Category__c = 'Groceries', Date_of_Payment__c = Date.newInstance(2026, 11, 28), Accounting_for_Expenses__c = previous.Id);
		insertExpense(250, Date.newInstance(2026, 12, 1));

		QuickExpenseController.PeriodComparison comparison = QuickExpenseController.getFormData().comparison;

		Assert.areEqual(100, comparison.previousSameDay.intValue(), 'Window ends on the previous period end');
		Assert.areEqual(150, comparison.previousTotal.intValue(), 'Total includes every expense of the period');
		Assert.areEqual(150, comparison.percentDifference, '250 vs 100');
		Assert.areEqual('more', comparison.trend, 'Trend');
		Assert.areEqual('150% more than at this point last period', comparison.comparisonText, 'Wording');
	}

	@IsTest
	static void comparisonWithoutPreviousPeriod() {
		QuickExpenseController.todayOverride = TODAY;
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 1000);
		insertExpense(150, Date.newInstance(2026, 11, 30));

		QuickExpenseController.PeriodComparison comparison = QuickExpenseController.getFormData().comparison;

		Assert.areEqual(13, comparison.dayOfPeriod, 'Day N is shown anyway');
		Assert.areEqual(150, comparison.spentSoFar.intValue(), 'Spent so far');
		Assert.isNull(comparison.previousPeriodName, 'No previous period');
		Assert.isNull(comparison.previousTotal, 'No previous total');
		Assert.isNull(comparison.percentDifference, 'Nothing to compare with');
		Assert.isNull(comparison.comparisonText, 'Comparison hidden');
	}

	@IsTest
	static void comparisonHiddenWhenPreviousSameDayIsZero() {
		QuickExpenseController.todayOverride = TODAY;
		insertPeriod('November 2026', Date.newInstance(2026, 10, 29), 1000);
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 1000);
		insertExpense(500, Date.newInstance(2026, 11, 20));
		insertExpense(150, Date.newInstance(2026, 11, 30));

		QuickExpenseController.PeriodComparison comparison = QuickExpenseController.getFormData().comparison;

		Assert.areEqual(0, comparison.previousSameDay.intValue(), 'Nothing spent by day 13 last period');
		Assert.areEqual(500, comparison.previousTotal.intValue(), 'Previous total still shown');
		Assert.isNull(comparison.trend, 'Comparison hidden');
		Assert.isNull(comparison.comparisonText, 'Comparison hidden');
	}

	@IsTest
	static void applyDifferenceMath() {
		QuickExpenseController.PeriodComparison comparison = new QuickExpenseController.PeriodComparison();
		comparison.spentSoFar = 112;
		comparison.previousSameDay = 100;
		QuickExpenseController.applyDifference(comparison);
		Assert.areEqual(12, comparison.percentDifference, 'More');
		Assert.areEqual('12% more than at this point last period', comparison.comparisonText, 'More wording');

		comparison.spentSoFar = 92;
		QuickExpenseController.applyDifference(comparison);
		Assert.areEqual(-8, comparison.percentDifference, 'Less');
		Assert.areEqual('8% less than at this point last period', comparison.comparisonText, 'Less wording');

		comparison.spentSoFar = 100.4;
		QuickExpenseController.applyDifference(comparison);
		Assert.areEqual(0, comparison.percentDifference, 'Rounds to 0');
		Assert.areEqual('same', comparison.trend, 'Same');

		comparison.spentSoFar = 0;
		QuickExpenseController.applyDifference(comparison);
		Assert.areEqual(-100, comparison.percentDifference, 'Nothing spent yet');
		Assert.areEqual('less', comparison.trend, 'Less');

		comparison.previousSameDay = 0;
		QuickExpenseController.applyDifference(comparison);
		Assert.isNull(comparison.percentDifference, 'No base, no comparison');
		Assert.isNull(comparison.trend, 'No base, no trend');
	}

	// ---- Quick picks ----

	private static void insertExpense(String category, String description, Decimal amount, Date paymentDate) {
		insert new Expense__c(Amount__c = amount, Category__c = category, Another_name__c = description, Date_of_Payment__c = paymentDate);
	}

	@IsTest
	static void quickPicksOrderedByFrequency() {
		QuickExpenseController.todayOverride = TODAY;
		insertPeriod('Old', TODAY.addDays(-200), 1000);
		insertExpense('Groceries', 'Spar', 1000, TODAY.addDays(-30));
		insertExpense('Groceries', 'spar ', 2000, TODAY.addDays(-20));
		insertExpense('Groceries', ' SPAR', 3200, TODAY.addDays(-1));
		insertExpense('Shopping', 'dm', 500, TODAY.addDays(-10));
		insertExpense('Shopping', 'dm', 700, TODAY.addDays(-5));
		insertExpense('Entertainment', 'cinema', 4000, TODAY);
		// Same description in another category is another pick.
		insertExpense('Eating out', 'Spar', 900, TODAY.addDays(-2));

		List<QuickExpenseController.QuickPick> picks = QuickExpenseController.getQuickPicks();

		Assert.areEqual(4, picks.size(), 'One pick per (category, description): ' + JSON.serialize(picks));
		QuickExpenseController.QuickPick spar = picks[0];
		Assert.areEqual('Groceries', spar.category, 'Most frequent first');
		Assert.areEqual(3, spar.count, 'Case and spaces are ignored when matching');
		Assert.areEqual('SPAR', spar.description, 'Spelling of the latest expense, trimmed');
		Assert.areEqual(3200, spar.lastAmount.intValue(), 'Amount of the latest expense');
		Assert.areEqual(TODAY.addDays(-1), spar.lastDate, 'Date of the latest expense');
		Assert.areEqual(UserInfo.getDefaultCurrency(), spar.lastCurrencyIsoCode, 'Currency of the latest expense');
		Assert.isNotNull(spar.icon, 'Category icon');
		Assert.isNotNull(spar.color, 'Category colour');
		Assert.isNotNull(spar.categoryLabel, 'Category label');

		Assert.areEqual('Shopping', picks[1].category, 'Second most frequent');
		Assert.areEqual(2, picks[1].count, 'dm twice');
		Assert.areEqual(700, picks[1].lastAmount.intValue(), 'Latest dm amount');
		Assert.areEqual('Entertainment', picks[2].category, 'Ties: most recent first');
		Assert.areEqual('Eating out', picks[3].category, 'Ties: older last');
	}

	@IsTest
	static void quickPicksUseLast90DaysAndSkipBlankDescriptions() {
		QuickExpenseController.todayOverride = TODAY;
		insertPeriod('Old', TODAY.addDays(-200), 1000);
		insertExpense('Groceries', 'Edge', 100, TODAY.addDays(-QuickExpenseController.QUICK_PICK_DAYS));
		insertExpense('Groceries', 'Too old', 100, TODAY.addDays(-QuickExpenseController.QUICK_PICK_DAYS - 1));
		insertExpense('Groceries', 'Future', 100, TODAY.addDays(1));
		insertExpense('Groceries', '   ', 100, TODAY);
		insertExpense('Groceries', null, 100, TODAY);
		insertExpense('Groceries', null, 100, TODAY.addDays(-1));

		List<QuickExpenseController.QuickPick> picks = QuickExpenseController.getQuickPicks();

		Assert.areEqual(1, picks.size(), 'Only the expense inside the window with a description: ' + JSON.serialize(picks));
		Assert.areEqual('Edge', picks[0].description, 'The 90th day back is included');
	}

	@IsTest
	static void quickPicksAreLimited() {
		QuickExpenseController.todayOverride = TODAY;
		insertPeriod('Old', TODAY.addDays(-200), 1000);
		List<Expense__c> expenses = new List<Expense__c>();
		for (Integer i = 0; i < QuickExpenseController.QUICK_PICK_LIMIT + 3; i++) {
			expenses.add(new Expense__c(Amount__c = 10 + i, Category__c = 'Groceries', Another_name__c = 'Shop ' + i, Date_of_Payment__c = TODAY.addDays(-i)));
		}
		// One pair used twice beats newer single uses.
		expenses.add(new Expense__c(Amount__c = 99, Category__c = 'Groceries', Another_name__c = 'Shop 10', Date_of_Payment__c = TODAY.addDays(-60)));
		insert expenses;

		List<QuickExpenseController.QuickPick> picks = QuickExpenseController.getQuickPicks();

		Assert.areEqual(QuickExpenseController.QUICK_PICK_LIMIT, picks.size(), 'Limited');
		Assert.areEqual('Shop 10', picks[0].description, 'Frequency beats recency');
		Assert.areEqual(2, picks[0].count, 'Used twice');
		Assert.areEqual('Shop 0', picks[1].description, 'Then the most recent');
		Assert.areEqual('Shop 6', picks[picks.size() - 1].description, 'Oldest single uses are dropped');
	}

	@IsTest
	static void quickPicksEmptyWithoutHistory() {
		QuickExpenseController.todayOverride = TODAY;
		Assert.isTrue(QuickExpenseController.getQuickPicks().isEmpty(), 'No expenses, no picks');
	}

	// ---- Savings ----

	private static Map<String, Decimal> rates() {
		Map<String, Decimal> rateByIso = new Map<String, Decimal>();
		for (CurrencyType currencyType : [SELECT IsoCode, ConversionRate FROM CurrencyType WHERE IsActive = TRUE]) {
			rateByIso.put(currencyType.IsoCode, currencyType.ConversionRate);
		}
		return rateByIso;
	}

	// amount in the user currency -> isoCode at the org's current rates
	private static Decimal fromUserCurrency(Decimal amount, String isoCode) {
		Map<String, Decimal> rateByIso = rates();
		return amount.divide(rateByIso.get(UserInfo.getDefaultCurrency()), 10) * rateByIso.get(isoCode);
	}

	private static void assertClose(Decimal expected, Decimal actual, String message) {
		Assert.isNotNull(actual, message);
		Assert.isTrue(Math.abs(expected - actual) < 0.01, message + ': expected ' + expected + ', got ' + actual);
	}

	private static Savings_Goal__mdt euroGoal() {
		return new Savings_Goal__mdt(Min_Amount__c = 500, Max_Amount__c = 1000, Currency__c = 'EUR');
	}

	// amount in isoCode -> user currency at the org's current rates
	private static Decimal toUserCurrency(Decimal amount, String isoCode) {
		Map<String, Decimal> rateByIso = rates();
		return amount.divide(rateByIso.get(isoCode), 10) * rateByIso.get(UserInfo.getDefaultCurrency());
	}

	// amount in fromIso -> toIso at the org's current rates
	private static Decimal convertAmount(Decimal amount, String fromIso, String toIso) {
		Map<String, Decimal> rateByIso = rates();
		return amount.divide(rateByIso.get(fromIso), 10) * rateByIso.get(toIso);
	}

	@IsTest
	static void createSavingBuyWithBothAmountsKeepsHuf() {
		Accounting_for_Expenses_and_Income__c period = insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 900000);
		insertExpense(50000, Date.newInstance(2026, 12, 1));

		QuickExpenseController.SavingResult result = QuickExpenseController.createSaving(
			'Buy', 380000, 'EUR', 1000, Date.newInstance(2026, 12, 5), '  Wise  ', null
		);

		Saving__c saved = [
			SELECT Period__c, Type__c, Amount__c, Foreign_Currency__c, Foreign_Amount__c, HUF_Amount_Estimated__c, Note__c, Date__c, CurrencyIsoCode
			FROM Saving__c
			WHERE Id = :result.savingId
		];
		Assert.areEqual(period.Id, saved.Period__c, 'Linked by the trigger');
		Assert.areEqual('Buy', saved.Type__c, 'Type');
		Assert.areEqual(1000, saved.Foreign_Amount__c, 'Currency amount as entered');
		Assert.areEqual('EUR', saved.Foreign_Currency__c, 'Currency');
		Assert.areEqual(380000, saved.Amount__c, 'Typed HUF side is kept');
		Assert.isFalse(saved.HUF_Amount_Estimated__c, 'Typed, not estimated');
		Assert.areEqual('Wise', saved.Note__c, 'Note is trimmed');
		Assert.areEqual(UserInfo.getDefaultCurrency(), saved.CurrencyIsoCode, 'Record currency = user currency');
		Assert.isNotNull(result.savingName, 'Auto number returned');
		Assert.areEqual('EUR', result.foreignCurrency, 'Currency returned');
		Assert.areEqual(1000, result.foreignAmount, 'Currency amount returned');
		Assert.isFalse(result.foreignAmountEstimated, 'Currency amount is never estimated');
		Assert.areEqual(380000, result.hufAmount, 'HUF side returned');
		Assert.areEqual(UserInfo.getDefaultCurrency(), result.hufCurrency, 'HUF side currency returned');
		Assert.isFalse(result.hufAmountEstimated, 'Flag returned');
		Assert.areEqual(period.Id, result.period.periodId, 'Period returned');
		Assert.areEqual(380000, result.period.netSavings.intValue(), 'Net savings roll-up');
		Assert.areEqual(900000, result.period.income.intValue(), 'Income');
		Assert.areEqual(850000, result.period.balance.intValue(), 'Balance ignores savings');
		Assert.areEqual(470000, result.period.freeBalance.intValue(), 'Free = income - expenses - savings');
	}

	@IsTest
	static void createSavingBuyWithCurrencyAmountOnlyEstimatesHuf() {
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 900000);

		QuickExpenseController.SavingResult result = QuickExpenseController.createSaving(
			'Buy', null, 'EUR', 1000, Date.newInstance(2026, 12, 5), null, null
		);

		Saving__c saved = [SELECT Amount__c, Foreign_Amount__c, HUF_Amount_Estimated__c FROM Saving__c WHERE Id = :result.savingId];
		Assert.areEqual(1000, saved.Foreign_Amount__c, 'Currency amount as entered');
		assertClose(toUserCurrency(1000, 'EUR'), saved.Amount__c, 'HUF side estimated from the current rates');
		Assert.isTrue(saved.HUF_Amount_Estimated__c, 'Estimated flag');
		Assert.isTrue(result.hufAmountEstimated, 'Estimated flag returned');
		Assert.areEqual(saved.Amount__c, result.hufAmount, 'Estimated HUF side returned');
		Assert.areEqual(saved.Amount__c.round(System.RoundingMode.HALF_UP), result.period.netSavings.round(System.RoundingMode.HALF_UP), 'An estimate counts in net savings');
		Assert.areEqual(
			(900000 - saved.Amount__c).round(System.RoundingMode.HALF_UP),
			result.period.freeBalance.round(System.RoundingMode.HALF_UP),
			'An estimate reduces the free balance'
		);
	}

	@IsTest
	static void createSavingSellWithoutHufIsEstimated() {
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 900000);

		QuickExpenseController.SavingResult result = QuickExpenseController.createSaving(
			'Sell', null, 'USD', 250, Date.newInstance(2026, 12, 5), '   ', null
		);

		Saving__c saved = [SELECT Amount__c, Foreign_Amount__c, HUF_Amount_Estimated__c, Note__c FROM Saving__c WHERE Id = :result.savingId];
		Assert.areEqual(250, saved.Foreign_Amount__c, 'Currency amount as entered');
		assertClose(toUserCurrency(250, 'USD'), saved.Amount__c, 'Estimated from the current rates');
		Assert.isTrue(saved.HUF_Amount_Estimated__c, 'Estimated flag');
		Assert.isTrue(result.hufAmountEstimated, 'Estimated flag returned');
		Assert.isNull(saved.Note__c, 'Blank note is stored as null');
		Assert.areEqual(-saved.Amount__c.round(System.RoundingMode.HALF_UP), result.period.netSavings.round(System.RoundingMode.HALF_UP), 'A sale reduces net savings');
		Assert.areEqual(
			(900000 + saved.Amount__c).round(System.RoundingMode.HALF_UP),
			result.period.freeBalance.round(System.RoundingMode.HALF_UP),
			'A sale adds to the free balance'
		);
	}

	@IsTest
	static void createSavingBeforeFirstPeriodFails() {
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 1000);

		try {
			QuickExpenseController.createSaving('Buy', null, 'EUR', 1000, Date.newInstance(2020, 1, 1), null, null);
			Assert.fail('Expected an error');
		} catch (AuraHandledException e) {
			Assert.areEqual(AccountingPeriodService.noPeriodMessage(Date.newInstance(2020, 1, 1)), e.getMessage(), 'Trigger message is passed through');
		}
		Assert.areEqual(0, [SELECT COUNT() FROM Saving__c], 'Nothing inserted');
	}

	@IsTest
	static void createSavingValidatesInput() {
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 1000);
		Date day = Date.newInstance(2026, 12, 5);
		List<String> messages = new List<String>();
		for (Integer i = 0; i < 10; i++) {
			try {
				switch on i {
					when 0 { QuickExpenseController.createSaving('Hold', null, 'EUR', 1000, day, null, null); }
					when 1 { QuickExpenseController.createSaving(null, null, 'EUR', 1000, day, null, null); }
					when 2 { QuickExpenseController.createSaving('Buy', null, 'GBP', 1000, day, null, null); }
					when 3 { QuickExpenseController.createSaving('Buy', 380000, 'EUR', null, day, null, null); }
					when 4 { QuickExpenseController.createSaving('Buy', null, 'EUR', 0, day, null, null); }
					when 5 { QuickExpenseController.createSaving('Sell', null, 'USD', -5, day, null, null); }
					when 6 { QuickExpenseController.createSaving('Buy', 0, 'EUR', 1000, day, null, null); }
					when 7 { QuickExpenseController.createSaving('Buy', -1, 'EUR', 1000, day, null, null); }
					when 8 { QuickExpenseController.createSaving('Buy', null, 'EUR', 1000, null, null, null); }
					when else { QuickExpenseController.createSaving('Buy', null, 'EUR', 1000, day, 'x'.repeat(81), null); }
				}
			} catch (AuraHandledException e) {
				messages.add(e.getMessage());
			}
		}
		String hufMessage = 'The ' + UserInfo.getDefaultCurrency() + ' amount must be greater than zero, or leave it empty.';
		Assert.areEqual(
			new List<String>{
				'Choose Buy or Sell.',
				'Choose Buy or Sell.',
				'Choose the currency: EUR or USD.',
				'Enter an amount in EUR greater than zero.',
				'Enter an amount in EUR greater than zero.',
				'Enter an amount in USD greater than zero.',
				hufMessage,
				hufMessage,
				'Choose the date.',
				'The note can be at most 80 characters.'
			},
			messages,
			'Each invalid input is rejected'
		);
		Assert.areEqual(0, [SELECT COUNT() FROM Saving__c], 'Nothing inserted');
	}

	@IsTest
	static void formDataSavingsBlock() {
		QuickExpenseController.todayOverride = TODAY;
		QuickExpenseController.goalOverride = euroGoal();
		insertPeriod('November 2026', Date.newInstance(2026, 10, 29), 800000);
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 900000);
		insertExpense(50000, Date.newInstance(2026, 12, 1));
		insert new List<Saving__c>{
			new Saving__c(Type__c = 'Buy', Amount__c = 380000, Foreign_Currency__c = 'EUR', Foreign_Amount__c = 1000, Date__c = Date.newInstance(2026, 11, 27)),
			new Saving__c(Type__c = 'Sell', Amount__c = 38000, Foreign_Currency__c = 'EUR', Foreign_Amount__c = 100, Date__c = Date.newInstance(2026, 12, 3)),
			new Saving__c(Type__c = 'Buy', Amount__c = 32000, Foreign_Currency__c = 'USD', Foreign_Amount__c = 100, Date__c = Date.newInstance(2026, 12, 4)),
			// Opening balance: never counted.
			new Saving__c(Type__c = 'Opening', Amount__c = 1900000, Foreign_Currency__c = 'EUR', Foreign_Amount__c = 5000, Date__c = Date.newInstance(2026, 12, 2)),
			// Previous period: not counted.
			new Saving__c(Type__c = 'Buy', Amount__c = 99000, Foreign_Currency__c = 'EUR', Foreign_Amount__c = 250, Date__c = Date.newInstance(2026, 11, 1))
		};

		QuickExpenseController.FormData data = QuickExpenseController.getFormData();
		QuickExpenseController.SavingsInfo savings = data.savings;

		Assert.areEqual(UserInfo.getDefaultCurrency(), savings.userCurrency, 'HUF side is entered in the user currency');
		Assert.areEqual(2, savings.currencies.size(), 'EUR and USD: ' + JSON.serialize(savings.currencies));
		Assert.areEqual('EUR', savings.currencies[0].isoCode, 'Picklist order');
		Assert.areEqual('USD', savings.currencies[1].isoCode, 'Picklist order');
		for (QuickExpenseController.SavingCurrency option : savings.currencies) {
			assertClose(fromUserCurrency(1, option.isoCode), option.rate, option.isoCode + ' per user currency unit');
			assertClose(1 / fromUserCurrency(1, option.isoCode), option.unitPrice, 'User currency per ' + option.isoCode);
			assertClose(convertAmount(1, option.isoCode, 'EUR'), option.goalUnitRate, 'Goal currency per ' + option.isoCode);
		}
		Assert.areEqual(1, savings.currencies[0].goalUnitRate, 'Goal currency per goal currency');
		Assert.areEqual('EUR', savings.defaultCurrency, 'Goal currency first');
		Assert.areEqual(500, savings.goalMin, 'Goal min');
		Assert.areEqual(1000, savings.goalMax, 'Goal max');
		Assert.areEqual('EUR', savings.goalCurrency, 'Goal currency');
		assertClose(fromUserCurrency(1, 'EUR'), savings.goalRate, 'Goal rate');

		Assert.areEqual(374000, savings.netSaved.intValue(), '380000 - 38000 + 32000');
		Assert.areEqual(UserInfo.getDefaultCurrency(), savings.netSavedCurrency, 'Period currency');
		Decimal expectedEur = 1000 - 100 + convertAmount(100, 'USD', 'EUR');
		assertClose(expectedEur, savings.netSavedInGoalCurrency, 'Currency amounts: EUR as is, USD converted');
		Assert.isTrue(savings.netSavedInGoalEstimated, 'USD converted at the current rates');
		Integer expectedPercent = Math.min(100, (expectedEur * 100 / 1000).setScale(0, RoundingMode.HALF_UP).intValue());
		Assert.areEqual(expectedPercent, savings.goalPercent, 'Share of the goal max');

		Assert.areEqual(374000, data.currentPeriod.netSavings.intValue(), 'Header net savings');
		Assert.areEqual(476000, data.currentPeriod.freeBalance.intValue(), '900000 - 50000 - 374000');
		Assert.areEqual(850000, data.currentPeriod.balance.intValue(), 'Balance unchanged');
	}

	@IsTest
	static void formDataSavingsGoalPercentIsCapped() {
		QuickExpenseController.todayOverride = TODAY;
		QuickExpenseController.goalOverride = euroGoal();
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 900000);
		insert new Saving__c(Type__c = 'Buy', Amount__c = 760000, Foreign_Currency__c = 'EUR', Foreign_Amount__c = 2000, Date__c = TODAY);

		QuickExpenseController.SavingsInfo savings = QuickExpenseController.getFormData().savings;

		Assert.areEqual(2000, savings.netSavedInGoalCurrency, 'Above the goal');
		Assert.isFalse(savings.netSavedInGoalEstimated, 'Goal currency only: exact');
		Assert.areEqual(100, savings.goalPercent, 'Capped at 100');
	}

	@IsTest
	static void formDataSavingsWithoutPeriod() {
		QuickExpenseController.todayOverride = TODAY;

		QuickExpenseController.SavingsInfo savings = QuickExpenseController.getFormData().savings;

		Assert.isNotNull(savings, 'Savings block without a period');
		Assert.isFalse(savings.currencies.isEmpty(), 'Rates are there');
		Assert.isNull(savings.netSaved, 'No period, no net saved');
		Assert.isNull(savings.goalPercent, 'No period, no progress');
		Savings_Goal__mdt goal = Savings_Goal__mdt.getInstance('Default');
		if (goal != null) {
			Assert.areEqual(goal.Min_Amount__c, savings.goalMin, 'Goal min from custom metadata');
			Assert.areEqual(goal.Max_Amount__c, savings.goalMax, 'Goal max from custom metadata');
			Assert.areEqual(goal.Currency__c, savings.goalCurrency, 'Goal currency from custom metadata');
		} else {
			Assert.isNull(savings.goalCurrency, 'No goal record');
		}
	}

	@IsTest
	static void formDataSavingsWithoutSavings() {
		QuickExpenseController.todayOverride = TODAY;
		QuickExpenseController.goalOverride = euroGoal();
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 900000);

		QuickExpenseController.FormData data = QuickExpenseController.getFormData();

		Assert.areEqual(0, data.savings.netSaved, 'Nothing saved yet');
		Assert.areEqual(0, data.savings.netSavedInGoalCurrency, 'Nothing saved yet');
		Assert.areEqual(0, data.savings.goalPercent, 'No progress');
		Assert.areEqual(900000, data.currentPeriod.freeBalance.intValue(), 'Free = income');
	}

	// ---- Trips ----

	@IsTest
	static void formDataReturnsActiveTrip() {
		QuickExpenseController.todayOverride = TODAY;
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 900000);
		Trip__c trip = new Trip__c(Name = 'Vienna', Start_Date__c = TODAY.addDays(-1), End_Date__c = TODAY.addDays(2));
		insert new List<Trip__c>{ trip, new Trip__c(Name = 'Old', Start_Date__c = TODAY.addDays(-30), End_Date__c = TODAY.addDays(-20)) };

		QuickExpenseController.FormData data = QuickExpenseController.getFormData();

		Assert.isNotNull(data.activeTrip, 'Trip on today');
		Assert.areEqual(trip.Id, data.activeTrip.id, 'Active trip id');
		Assert.areEqual('Vienna', data.activeTrip.name, 'Active trip name');
	}

	@IsTest
	static void formDataWithoutActiveTrip() {
		QuickExpenseController.todayOverride = TODAY;
		insert new Trip__c(Name = 'Old', Start_Date__c = TODAY.addDays(-30), End_Date__c = TODAY.addDays(-20));
		Assert.isNull(QuickExpenseController.getFormData().activeTrip, 'No trip on today');
	}

	@IsTest
	static void createExpenseAndSavingTagTrip() {
		insertPeriod('December 2026', Date.newInstance(2026, 11, 27), 900000);
		Trip__c trip = new Trip__c(Name = 'Vienna', Start_Date__c = Date.newInstance(2026, 12, 4), End_Date__c = Date.newInstance(2026, 12, 6));
		insert trip;

		QuickExpenseController.SaveResult tagged = QuickExpenseController.createExpense(
			40, 'Eating out', Date.newInstance(2026, 12, 5), 'EUR', 'Schnitzel', trip.Id
		);
		QuickExpenseController.SaveResult untagged = QuickExpenseController.createExpense(
			5000, 'Groceries', Date.newInstance(2026, 12, 5), UserInfo.getDefaultCurrency(), null, null
		);
		QuickExpenseController.SavingResult sold = QuickExpenseController.createSaving(
			'Sell', null, 'EUR', 200, Date.newInstance(2026, 12, 3), 'For Vienna', trip.Id
		);

		Assert.areEqual(trip.Id, [SELECT Trip__c FROM Expense__c WHERE Id = :tagged.expenseId].Trip__c, 'Expense tagged');
		Assert.isNull([SELECT Trip__c FROM Expense__c WHERE Id = :untagged.expenseId].Trip__c, 'No trip when not chosen');
		Assert.areEqual(trip.Id, [SELECT Trip__c FROM Saving__c WHERE Id = :sold.savingId].Trip__c, 'Saving tagged');
		Assert.isNotNull(tagged.period, 'Still linked to its period');
	}
}
