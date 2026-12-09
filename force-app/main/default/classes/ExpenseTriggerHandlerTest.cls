/**
 * Created by Michael Pugach on 25/10/2023.
 *
 * ExpenseTrigger: linking expenses to the accounting period by Date_of_Payment__c, and roll-up totals on the period.
 * Periods start on salary day, not on the 1st. All records use the running user's default currency,
 * so the totals don't depend on exchange rates.
 */
@IsTest
private class ExpenseTriggerHandlerTest {
	private static final Date NOVEMBER_START = Date.newInstance(2026, 10, 29);
	private static final Date DECEMBER_START = Date.newInstance(2026, 11, 27);
	private static final Date JANUARY_START = Date.newInstance(2026, 12, 30);

	@TestSetup
	static void setup() {
		insert new List<Accounting_for_Expenses_and_Income__c>{
			newPeriod('November 2026', NOVEMBER_START),
			newPeriod('December 2026', DECEMBER_START),
			newPeriod('January 2027', JANUARY_START)
		};
	}

	@IsTest
	static void insertLinksToLatestStartOnOrBeforeDate() {
		Id novemberId = getPeriodId(NOVEMBER_START);
		Id decemberId = getPeriodId(DECEMBER_START);
		Id januaryId = getPeriodId(JANUARY_START);

		Expense__c onStart = newExpense(Date.newInstance(2026, 10, 29), 1);
		Expense__c dayBeforeNextStart = newExpense(Date.newInstance(2026, 11, 26), 1);
		Expense__c onNextStart = newExpense(Date.newInstance(2026, 11, 27), 1);
		Expense__c midPeriod = newExpense(Date.newInstance(2026, 12, 9), 1);
		Expense__c afterLastStart = newExpense(Date.newInstance(2027, 2, 15), 1);

		Test.startTest();
		insert new List<Expense__c>{ onStart, dayBeforeNextStart, onNextStart, midPeriod, afterLastStart };
		Test.stopTest();

		Assert.areEqual(novemberId, getParentId(onStart.Id), 'Date == start belongs to that period');
		Assert.areEqual(novemberId, getParentId(dayBeforeNextStart.Id), 'Day before the next start belongs to the previous period');
		Assert.areEqual(decemberId, getParentId(onNextStart.Id), 'Date == next start belongs to the next period');
		Assert.areEqual(decemberId, getParentId(midPeriod.Id), 'A date inside a period belongs to it');
		Assert.areEqual(januaryId, getParentId(afterLastStart.Id), 'A date after the last start belongs to the last period');
		Assert.areEqual(3, countPeriods(), 'No period should be created');
	}

	@IsTest
	static void insertWithExplicitPeriodKeepsIt() {
		Id novemberId = getPeriodId(NOVEMBER_START);

		Test.startTest();
		Expense__c expense = newExpense(Date.newInstance(2026, 12, 9), 10);
		expense.Accounting_for_Expenses__c = novemberId;
		insert expense;
		Test.stopTest();

		Assert.areEqual(novemberId, getParentId(expense.Id), 'An explicitly chosen period is kept on insert');
	}

	@IsTest
	static void insertBeforeFirstPeriodFails() {
		Expense__c tooEarly = newExpense(Date.newInstance(2023, 1, 5), 10);
		Expense__c fine = newExpense(Date.newInstance(2026, 11, 1), 10);

		Test.startTest();
		List<Database.SaveResult> results = Database.insert(new List<Expense__c>{ tooEarly, fine }, false);
		Test.stopTest();

		Assert.areEqual(false, results[0].isSuccess(), 'Insert before every period start should fail');
		Assert.areEqual(
			'No accounting period starts on or before 2023-01-05. Create the period first.',
			results[0].getErrors()[0].getMessage(),
			'Error message'
		);
		Assert.areEqual(true, results[1].isSuccess(), 'The other record in the batch should be saved');
		Assert.areEqual(getPeriodId(NOVEMBER_START), getParentId(results[1].getId()), 'The other record should be linked');
		Assert.areEqual(3, countPeriods(), 'No period should be created');
	}

	@IsTest
	static void bulkInsertSpanningSeveralPeriods() {
		List<Expense__c> expenses = new List<Expense__c>();
		for (Integer i = 0; i < 200; i++) {
			// 2026-10-29 .. 2027-01-26: all three periods.
			expenses.add(newExpense(NOVEMBER_START.addDays(Math.mod(i, 90)), 1));
		}

		Test.startTest();
		Integer queriesBefore = Limits.getQueries();
		insert expenses;
		Integer queriesUsed = Limits.getQueries() - queriesBefore;
		Test.stopTest();

		Assert.isTrue(queriesUsed <= 2, 'Bulk insert should use at most 2 queries, used ' + queriesUsed);
		Assert.areEqual(3, countPeriods(), 'No period should be created');
		Integer checked = 0;
		for (Expense__c expense : [
			SELECT Date_of_Payment__c, Accounting_for_Expenses__r.Date_Period__c
			FROM Expense__c
		]) {
			Date expectedStart = expense.Date_of_Payment__c >= JANUARY_START
				? JANUARY_START
				: (expense.Date_of_Payment__c >= DECEMBER_START ? DECEMBER_START : NOVEMBER_START);
			Assert.areEqual(expectedStart, expense.Accounting_for_Expenses__r.Date_Period__c, 'Wrong period for ' + expense.Date_of_Payment__c);
			checked++;
		}
		Assert.areEqual(200, checked, 'All expenses should be saved');
	}

	@IsTest
	static void updateMovingDateRelinks() {
		Expense__c expense = newExpense(Date.newInstance(2026, 11, 20), 10);
		insert expense;
		Assert.areEqual(getPeriodId(NOVEMBER_START), getParentId(expense.Id), 'Precondition: November period');

		Test.startTest();
		expense.Date_of_Payment__c = Date.newInstance(2026, 11, 27);
		update expense;
		Test.stopTest();

		Assert.areEqual(getPeriodId(DECEMBER_START), getParentId(expense.Id), 'Expense should move to the December period');
	}

	@IsTest
	static void updateChangingPeriodExplicitlyKeepsIt() {
		Id januaryId = getPeriodId(JANUARY_START);
		Expense__c expense = newExpense(Date.newInstance(2026, 11, 20), 10);
		insert expense;

		Test.startTest();
		expense.Date_of_Payment__c = Date.newInstance(2026, 12, 1);
		expense.Accounting_for_Expenses__c = januaryId;
		update expense;
		Test.stopTest();

		Assert.areEqual(januaryId, getParentId(expense.Id), 'An explicitly chosen period is kept');
	}

	@IsTest
	static void updateWithinSamePeriodKeepsParent() {
		Id novemberId = getPeriodId(NOVEMBER_START);
		Expense__c expense = newExpense(Date.newInstance(2026, 10, 30), 10);
		insert expense;

		Test.startTest();
		expense.Date_of_Payment__c = Date.newInstance(2026, 11, 26);
		update expense;
		Test.stopTest();

		Assert.areEqual(novemberId, getParentId(expense.Id), 'A date change within the period keeps the parent');
	}

	@IsTest
	static void updateWithoutDateChangeKeepsParent() {
		// Some existing data does not follow the rule; editing other fields must not move it.
		Id januaryId = getPeriodId(JANUARY_START);
		Expense__c expense = newExpense(Date.newInstance(2026, 11, 20), 10);
		expense.Accounting_for_Expenses__c = januaryId;
		insert expense;

		Test.startTest();
		expense.Amount__c = 20;
		update expense;
		Test.stopTest();

		Assert.areEqual(januaryId, getParentId(expense.Id), 'Without a date change the parent is kept');
	}

	@IsTest
	static void updateToDateBeforeFirstPeriodFails() {
		Expense__c expense = newExpense(Date.newInstance(2026, 11, 20), 10);
		insert expense;

		Test.startTest();
		expense.Date_of_Payment__c = Date.newInstance(2023, 1, 5);
		Database.SaveResult result = Database.update(expense, false);
		Test.stopTest();

		Assert.areEqual(false, result.isSuccess(), 'Update to a date before every period start should fail');
		Assert.areEqual(AccountingPeriodService.noPeriodMessage(Date.newInstance(2023, 1, 5)), result.getErrors()[0].getMessage(), 'Error message');
		Assert.areEqual(getPeriodId(NOVEMBER_START), getParentId(expense.Id), 'Parent unchanged');
	}

	@IsTest
	static void tieOnStartPicksLatestCreated() {
		Date tieStart = Date.newInstance(2024, 7, 1);
		// Inserted first (lower Id) but created later: CreatedDate must decide.
		Accounting_for_Expenses_and_Income__c newer = newPeriod('July 2024 (newer)', tieStart);
		insert newer;
		Accounting_for_Expenses_and_Income__c older = newPeriod('July 2024 (older)', tieStart);
		insert older;
		Test.setCreatedDate(older.Id, Datetime.newInstance(2024, 6, 30, 10, 0, 0));
		Test.setCreatedDate(newer.Id, Datetime.newInstance(2024, 7, 2, 10, 0, 0));

		Test.startTest();
		Expense__c expense = newExpense(Date.newInstance(2024, 7, 15), 10);
		insert expense;
		Test.stopTest();

		Assert.areEqual(newer.Id, getParentId(expense.Id), 'With two periods on the same start the latest created wins');
	}

	@IsTest
	static void killSwitchOffSkipsLinking() {
		Id novemberId = getPeriodId(NOVEMBER_START);
		Expense__c expense = newExpense(Date.newInstance(2026, 11, 20), 10);
		insert expense;

		Test.startTest();
		TriggerHandler.enabledOverride = false;
		expense.Date_of_Payment__c = Date.newInstance(2026, 12, 5);
		update expense;

		// Insert with the switch off: the master-detail must be set explicitly, and it is kept as is.
		Expense__c inserted = newExpense(Date.newInstance(2026, 12, 5), 10);
		inserted.Accounting_for_Expenses__c = novemberId;
		insert inserted;
		Test.stopTest();

		Assert.areEqual(novemberId, getParentId(expense.Id), 'With triggers off the update should not relink');
		Assert.areEqual(novemberId, getParentId(inserted.Id), 'With triggers off the insert keeps the given period');
	}

	@IsTest
	static void rollUpTotalsAndBalance() {
		Accounting_for_Expenses_and_Income__c december = [
			SELECT Id, All_Income__c
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Date_Period__c = :DECEMBER_START
		];
		december.All_Income__c = 1000;
		update december;

		Test.startTest();
		insert new List<Expense__c>{
			newExpense(Date.newInstance(2026, 11, 27), 10),
			newExpense(Date.newInstance(2026, 12, 9), 20),
			newExpense(Date.newInstance(2026, 12, 29), 30),
			// Next period: must not count.
			newExpense(Date.newInstance(2026, 12, 30), 400)
		};
		Test.stopTest();

		december = [
			SELECT Id, CurrencyIsoCode, All_Income__c, Total_Expenses__c, Balance__c
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Id = :december.Id
		];
		Assert.areEqual(UserInfo.getDefaultCurrency(), december.CurrencyIsoCode, 'Period currency');
		Assert.areEqual(60, december.Total_Expenses__c.intValue(), 'Total_Expenses__c should be the sum of the period expenses');
		Assert.areEqual(940, december.Balance__c.intValue(), 'Balance__c should be All_Income__c minus Total_Expenses__c');
	}

	private static Accounting_for_Expenses_and_Income__c newPeriod(String name, Date start) {
		return new Accounting_for_Expenses_and_Income__c(
			Name = name,
			Date_Period__c = start,
			CurrencyIsoCode = UserInfo.getDefaultCurrency()
		);
	}

	private static Expense__c newExpense(Date paymentDate, Decimal amount) {
		return new Expense__c(
			Amount__c = amount,
			Date_of_Payment__c = paymentDate,
			Category__c = 'Groceries',
			CurrencyIsoCode = UserInfo.getDefaultCurrency()
		);
	}

	private static Id getPeriodId(Date start) {
		List<Accounting_for_Expenses_and_Income__c> periods = [
			SELECT Id
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Date_Period__c = :start
		];
		Assert.areEqual(1, periods.size(), 'Expected exactly one period starting ' + start);
		return periods[0].Id;
	}

	private static Id getParentId(Id expenseId) {
		return [
			SELECT Accounting_for_Expenses__c
			FROM Expense__c
			WHERE Id = :expenseId
		].Accounting_for_Expenses__c;
	}

	private static Integer countPeriods() {
		return [SELECT COUNT() FROM Accounting_for_Expenses_and_Income__c];
	}
}
