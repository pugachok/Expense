/**
 * PeriodSummaryService: summary content of a period. All records use the running user's default currency.
 *
 * Fixture: October 2026 (one 300 000 expense), November 2026 (7 expenses, 360 000 in total, 6 categories,
 * income 400 000) and an empty December 2026.
 */
@IsTest
private class PeriodSummaryServiceTest {
	private static final String ISO = UserInfo.getDefaultCurrency();

	@TestSetup
	static void setup() {
		TriggerHandler.enabledOverride = true;
		PeriodSummaryEmailJob.sendingEnabled = false;
		Accounting_for_Expenses_and_Income__c october = newPeriod('October 2026', Date.newInstance(2026, 9, 29), 350000);
		Accounting_for_Expenses_and_Income__c november = newPeriod('November 2026', Date.newInstance(2026, 10, 29), 400000);
		Accounting_for_Expenses_and_Income__c december = newPeriod('December 2026', Date.newInstance(2026, 11, 27), null);
		insert new List<Accounting_for_Expenses_and_Income__c>{ october, november, december };

		insert new List<Expense__c>{
			newExpense(october.Id, 300000, 'Apartment', 'Rent', Date.newInstance(2026, 10, 1)),
			newExpense(november.Id, 300000, 'Apartment', 'Rent', Date.newInstance(2026, 11, 1)),
			newExpense(november.Id, 15000, 'Groceries', 'Market', Date.newInstance(2026, 11, 5)),
			newExpense(november.Id, 10000, 'Groceries', 'Tesco', Date.newInstance(2026, 11, 10)),
			newExpense(november.Id, 20000, 'Eating out', 'Dinner <&>', Date.newInstance(2026, 11, 12)),
			newExpense(november.Id, 8000, 'Transport', 'BKK pass', Date.newInstance(2026, 10, 30)),
			newExpense(november.Id, 5000, 'Cat', 'Food', Date.newInstance(2026, 11, 20)),
			newExpense(november.Id, 2000, 'Shopping', null, Date.newInstance(2026, 11, 25))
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

	private static Saving__c newSaving(Id periodId, String type, Decimal amount, String fx, Decimal foreignAmount) {
		return new Saving__c(
			Period__c = periodId,
			Type__c = type,
			Amount__c = amount,
			Foreign_Currency__c = fx,
			Foreign_Amount__c = foreignAmount,
			Date__c = Date.newInstance(2026, 11, 2),
			CurrencyIsoCode = ISO
		);
	}

	private static Id periodId(String name) {
		return [SELECT Id FROM Accounting_for_Expenses_and_Income__c WHERE Name = :name].Id;
	}

	@IsTest
	static void summarisesTotalsCategoriesAndLargestExpenses() {
		PeriodSummaryService.Summary s = PeriodSummaryService.build(periodId('November 2026'));

		Assert.areEqual('Expenses: November 2026 summary', s.subject, 'Subject');
		Assert.areEqual(Date.newInstance(2026, 10, 29), s.startDate, 'Start');
		Assert.areEqual(Date.newInstance(2026, 11, 26), s.endDate, 'End = day before December starts');
		Assert.areEqual(7, s.expenseCount, 'Expense count');
		Assert.areEqual(360000, s.totalSpent, 'Total spent = roll-up');
		Assert.areEqual(400000, s.income, 'Income');
		Assert.areEqual(40000, s.balance, 'Balance');

		List<String> categories = new List<String>();
		for (PeriodSummaryService.CategoryLine line : s.topCategories) {
			categories.add(line.category);
		}
		Assert.areEqual(new List<String>{ 'Apartment', 'Groceries', 'Eating out', 'Transport', 'Cat' }, categories, 'Top 5 by amount, Shopping left out');
		Assert.areEqual(25000, s.topCategories[1].amount, 'Groceries summed');
		Assert.areEqual(83.3, s.topCategories[0].sharePercent, 'Apartment share');
		Assert.areEqual(6.9, s.topCategories[1].sharePercent, 'Groceries share');

		Assert.areEqual('October 2026', s.previousPeriodName, 'Compared with the period before');
		Assert.areEqual(300000, s.previousTotalSpent, 'Previous total');
		Assert.areEqual(20.0, s.changePercent, '360 000 vs 300 000');

		Assert.areEqual(3, s.largestExpenses.size(), 'Three largest');
		Assert.areEqual(300000, s.largestExpenses[0].amount, 'Largest first');
		Assert.areEqual('Rent', s.largestExpenses[0].description, 'Largest description');
		Assert.areEqual(20000, s.largestExpenses[1].amount, 'Second');
		Assert.areEqual('Eating out', s.largestExpenses[1].category, 'Second category');
		Assert.areEqual(15000, s.largestExpenses[2].amount, 'Third');
		Assert.areEqual(Date.newInstance(2026, 11, 5), s.largestExpenses[2].paymentDate, 'Third date');

		String text = s.textBody;
		Assert.isTrue(text.contains('29 Oct 2026 - 26 Nov 2026, 7 expenses'), text);
		Assert.isTrue(text.contains('Spent: 360 000 ' + ISO), text);
		Assert.isTrue(text.contains('Income: 400 000 ' + ISO), text);
		Assert.isTrue(text.contains('Balance: 40 000 ' + ISO), text);
		Assert.isTrue(text.contains('Spent 20% more than in October 2026 (300 000 ' + ISO + ').'), text);
		Assert.isTrue(text.contains('1. Apartment: 300 000 ' + ISO + ' (83.3%)'), text);
		Assert.isTrue(text.contains('2. 20 000 ' + ISO + ', Eating out, Dinner <&>, 12 Nov 2026'), text);
		Assert.isFalse(text.contains('Shopping'), 'Only top 5 categories');

		Assert.areEqual(0, s.netSavings, 'Nothing saved');
		Assert.areEqual(40000, s.freeBalance, 'Free balance = balance without savings');
		Assert.isFalse(text.contains('Savings'), 'No savings section when nothing was saved');

		String html = s.htmlBody;
		Assert.isFalse(html.contains('Savings'), 'No savings section in HTML either');
		Assert.isTrue(html.contains('November 2026 summary'), html);
		Assert.isTrue(html.contains('360 000 ' + ISO), html);
		Assert.isTrue(html.contains('Dinner &lt;&amp;&gt;'), 'Descriptions are escaped');
		Assert.isFalse(html.contains('Dinner <&>'), 'No raw description');
	}

	@IsTest
	static void savingsSection() {
		TriggerHandler.enabledOverride = true;
		Id november = periodId('November 2026');
		insert new List<Saving__c>{
			newSaving(november, 'Buy', 152000, 'EUR', 400),
			newSaving(november, 'Buy', 32000, 'USD', 100),
			newSaving(november, 'Sell', 19000, 'EUR', 50),
			// Held before tracking started: not saved in November.
			newSaving(november, 'Opening', 380000, 'EUR', 1000)
		};

		PeriodSummaryService.Summary s = PeriodSummaryService.build(november);

		Assert.areEqual(165000, s.netSavings, '152 000 + 32 000 - 19 000, opening left out');
		Assert.areEqual(41.3, s.savedPercent, '165 000 / 400 000');
		Assert.areEqual(-125000, s.freeBalance, '400 000 - 360 000 - 165 000');
		Assert.areEqual(40000, s.balance, 'Balance unchanged');
		Assert.areEqual(2, s.foreignSavings.size(), 'EUR and USD');
		Assert.areEqual('EUR', s.foreignSavings[0].currencyCode, 'By code');
		Assert.areEqual(350, s.foreignSavings[0].amount, '400 - 50, opening left out');
		Assert.areEqual(100, s.foreignSavings[1].amount, 'USD');

		String text = s.textBody;
		Assert.isTrue(text.contains('Savings:'), text);
		Assert.isTrue(text.contains('Saved: 165 000 ' + ISO + ' (41.3% of income)'), text);
		Assert.isTrue(text.contains('In currency: 350 EUR, 100 USD'), text);
		Assert.isTrue(text.contains('Free balance at the end: -125 000 ' + ISO), text);
		Assert.isTrue(s.htmlBody.contains('Free balance at the end'), s.htmlBody);
		Assert.isTrue(s.htmlBody.contains('350 EUR, 100 USD'), s.htmlBody);
	}

	@IsTest
	static void savingsSectionWithoutIncome() {
		TriggerHandler.enabledOverride = true;
		Id december = periodId('December 2026');
		Saving__c saving = newSaving(december, 'Buy', 10000, 'EUR', 25);
		saving.Date__c = Date.newInstance(2026, 11, 28);
		insert saving;

		PeriodSummaryService.Summary s = PeriodSummaryService.build(december);

		Assert.areEqual(10000, s.netSavings, 'Saved');
		Assert.isNull(s.savedPercent, 'No income: no share');
		Assert.areEqual(-10000, s.freeBalance, '0 - 0 - 10 000');
		Assert.isTrue(s.textBody.contains('Saved: 10 000 ' + ISO + '\n'), s.textBody);
		Assert.isTrue(s.textBody.contains('In currency: 25 EUR'), 'Entered currency amount: ' + s.textBody);
	}

	@IsTest
	static void soldMoreThanBought() {
		TriggerHandler.enabledOverride = true;
		insert newSaving(periodId('November 2026'), 'Sell', 20000, 'EUR', 50);

		PeriodSummaryService.Summary s = PeriodSummaryService.build(periodId('November 2026'));

		Assert.areEqual(-20000, s.netSavings, 'Net sell');
		Assert.areEqual(60000, s.freeBalance, 'Selling adds spendable money');
		Assert.isTrue(s.textBody.contains('Taken from savings: 20 000 ' + ISO), s.textBody);
		Assert.isTrue(s.textBody.contains('In currency: -50 EUR'), s.textBody);
	}

	@IsTest
	static void firstPeriodHasNoComparison() {
		PeriodSummaryService.Summary s = PeriodSummaryService.build(periodId('October 2026'));

		Assert.isNull(s.previousPeriodName, 'No previous period');
		Assert.isNull(s.changePercent, 'No change');
		Assert.isTrue(s.textBody.contains('No previous period to compare with.'), s.textBody);
		Assert.areEqual(1, s.expenseCount, 'One expense');
		Assert.areEqual(1, s.largestExpenses.size(), 'Only one to list');
		Assert.areEqual(100.0, s.topCategories[0].sharePercent, 'Single category');
	}

	@IsTest
	static void emptyPeriod() {
		PeriodSummaryService.Summary s = PeriodSummaryService.build(periodId('December 2026'));

		Assert.areEqual(0, s.expenseCount, 'No expenses');
		Assert.areEqual(0, s.totalSpent, 'Nothing spent');
		Assert.areEqual(0, s.income, 'Blank income counts as 0');
		Assert.isTrue(s.topCategories.isEmpty(), 'No categories');
		Assert.isTrue(s.largestExpenses.isEmpty(), 'No expenses to list');
		Assert.isNull(s.endDate, 'Latest period is open');
		Assert.areEqual(-100.0, s.changePercent, 'Spent nothing vs 360 000');
		Assert.isTrue(s.textBody.contains('Spent 100% less than in November 2026 (360 000 ' + ISO + ').'), s.textBody);
		Assert.isTrue(s.textBody.contains('No expenses recorded in this period.'), s.textBody);
		Assert.isTrue(s.textBody.contains('27 Nov 2026 - open, 0 expenses'), s.textBody);
		Assert.isTrue(s.htmlBody.contains('No expenses recorded in this period.'), s.htmlBody);
	}

	@IsTest
	static void previousPeriodWithoutExpenses() {
		TriggerHandler.enabledOverride = true;
		PeriodSummaryEmailJob.sendingEnabled = false;
		Accounting_for_Expenses_and_Income__c january = newPeriod('January 2027', Date.newInstance(2026, 12, 30), null);
		insert january;

		PeriodSummaryService.Summary s = PeriodSummaryService.build(january.Id);

		Assert.areEqual('December 2026', s.previousPeriodName, 'Previous');
		Assert.isNull(s.changePercent, 'No % change from 0');
		Assert.isTrue(s.textBody.contains('Nothing was spent in December 2026 (0 ' + ISO + ').'), s.textBody);
	}

	@IsTest
	static void previousPeriodFollowsLinkingOrder() {
		Id october = periodId('October 2026');
		Id november = periodId('November 2026');
		Id december = periodId('December 2026');

		Assert.areEqual(november, PeriodSummaryService.previousPeriodId(december), 'Before December');
		Assert.areEqual(october, PeriodSummaryService.previousPeriodId(november), 'Before November');
		Assert.isNull(PeriodSummaryService.previousPeriodId(october), 'Nothing before October');
		Assert.isNull(PeriodSummaryService.previousPeriodId(null), 'Null in, null out');
		Assert.isNull(PeriodSummaryService.build(null), 'Null in, null out');
	}

	@IsTest
	static void formatting() {
		Assert.areEqual('1 234 568 HUF', PeriodSummaryService.formatAmount(1234567.5, 'HUF'), 'Grouped and rounded');
		Assert.areEqual('999 HUF', PeriodSummaryService.formatAmount(999.4, 'HUF'), 'No separator under 1000');
		Assert.areEqual('1 000', PeriodSummaryService.formatAmount(1000, null), 'No code');
		Assert.areEqual('-1 500 EUR', PeriodSummaryService.formatAmount(-1500, 'EUR'), 'Negative');
		Assert.areEqual('0 HUF', PeriodSummaryService.formatAmount(null, 'HUF'), 'Null is 0');
		Assert.areEqual('83.3', PeriodSummaryService.formatPercent(83.333), 'One decimal');
		Assert.areEqual('20', PeriodSummaryService.formatPercent(20), 'Whole number');
		Assert.areEqual('1 Jan 2027', PeriodSummaryService.formatDate(Date.newInstance(2027, 1, 1)), 'Date');
		Assert.areEqual('open', PeriodSummaryService.formatDate(null), 'No end');
	}
}
