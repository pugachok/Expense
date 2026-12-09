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
			250, 'Groceries', Date.newInstance(2026, 12, 5), UserInfo.getDefaultCurrency(), '  Market  '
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
			QuickExpenseController.createExpense(10, 'Groceries', Date.newInstance(2020, 1, 1), null, null);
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
					QuickExpenseController.createExpense(0, 'Groceries', Date.today(), null, null);
				} else if (i == 1) {
					QuickExpenseController.createExpense(10, '', Date.today(), null, null);
				} else {
					QuickExpenseController.createExpense(10, 'Groceries', null, null, null);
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
}
