/**
 * AccountingPeriodService called directly, mostly on in-memory Expense__c records (no DML on them).
 */
@IsTest
private class AccountingPeriodServiceTest {
	private static final Schema.SObjectField DATE_FIELD = Expense__c.Date_of_Payment__c;
	private static final Schema.SObjectField PERIOD_FIELD = Expense__c.Accounting_for_Expenses__c;

	@IsTest
	static void emptyInputDoesNothing() {
		Test.startTest();
		Integer queriesBefore = Limits.getQueries();
		AccountingPeriodService.assignPeriods(null, DATE_FIELD, PERIOD_FIELD);
		AccountingPeriodService.assignPeriods(new List<SObject>(), DATE_FIELD, PERIOD_FIELD);
		AccountingPeriodService.relinkOnDateChange(null, null, DATE_FIELD, PERIOD_FIELD);
		AccountingPeriodService.relinkOnDateChange(new List<SObject>(), new Map<Id, SObject>(), DATE_FIELD, PERIOD_FIELD);
		Map<Date, Id> fromNull = AccountingPeriodService.findPeriodIds(null);
		Map<Date, Id> fromNullDate = AccountingPeriodService.findPeriodIds(new Set<Date>{ null });
		Integer queriesUsed = Limits.getQueries() - queriesBefore;
		Test.stopTest();

		Assert.areEqual(0, queriesUsed, 'Empty input should not query');
		Assert.areEqual(0, fromNull.size(), 'null set gives an empty map');
		Assert.areEqual(0, fromNullDate.size(), 'A null date is ignored');
	}

	@IsTest
	static void nullDateIsSkipped() {
		insert newPeriod('November 2026', Date.newInstance(2026, 10, 29));
		Expense__c expense = new Expense__c(Amount__c = 1);

		Test.startTest();
		AccountingPeriodService.assignPeriods(new List<SObject>{ expense }, DATE_FIELD, PERIOD_FIELD);
		Test.stopTest();

		Assert.areEqual(null, expense.Accounting_for_Expenses__c, 'A record without a date should not be linked');
		Assert.areEqual(false, expense.hasErrors(), 'A record without a date should not get an error');
	}

	@IsTest
	static void picksLatestStartOnOrBeforeDate() {
		Accounting_for_Expenses_and_Income__c november = newPeriod('November 2026', Date.newInstance(2026, 10, 29));
		Accounting_for_Expenses_and_Income__c december = newPeriod('December 2026', Date.newInstance(2026, 11, 27));
		Accounting_for_Expenses_and_Income__c january = newPeriod('January 2027', Date.newInstance(2026, 12, 30));
		insert new List<Accounting_for_Expenses_and_Income__c>{ november, december, january };

		Expense__c onFirstStart = newExpense(Date.newInstance(2026, 10, 29));
		Expense__c dayBeforeSecondStart = newExpense(Date.newInstance(2026, 11, 26));
		Expense__c onSecondStart = newExpense(Date.newInstance(2026, 11, 27));
		Expense__c dayBeforeThirdStart = newExpense(Date.newInstance(2026, 12, 29));
		Expense__c onThirdStart = newExpense(Date.newInstance(2026, 12, 30));
		Expense__c afterLastStart = newExpense(Date.newInstance(2027, 6, 1));

		Test.startTest();
		AccountingPeriodService.assignPeriods(
			new List<SObject>{ onFirstStart, dayBeforeSecondStart, onSecondStart, dayBeforeThirdStart, onThirdStart, afterLastStart },
			DATE_FIELD,
			PERIOD_FIELD
		);
		Test.stopTest();

		Assert.areEqual(november.Id, onFirstStart.Accounting_for_Expenses__c, 'Date == start belongs to that period');
		Assert.areEqual(november.Id, dayBeforeSecondStart.Accounting_for_Expenses__c, 'Day before the next start belongs to the previous period');
		Assert.areEqual(december.Id, onSecondStart.Accounting_for_Expenses__c, 'Date == next start belongs to the next period');
		Assert.areEqual(december.Id, dayBeforeThirdStart.Accounting_for_Expenses__c, 'Day before the third start belongs to the second period');
		Assert.areEqual(january.Id, onThirdStart.Accounting_for_Expenses__c, 'Date == third start belongs to the third period');
		Assert.areEqual(january.Id, afterLastStart.Accounting_for_Expenses__c, 'A date after the last start belongs to the last period');
		Assert.areEqual(3, countPeriods(), 'No period should be created');
	}

	@IsTest
	static void existingPeriodIsKept() {
		Accounting_for_Expenses_and_Income__c november = newPeriod('November 2026', Date.newInstance(2026, 10, 29));
		Accounting_for_Expenses_and_Income__c december = newPeriod('December 2026', Date.newInstance(2026, 11, 27));
		insert new List<Accounting_for_Expenses_and_Income__c>{ november, december };
		Expense__c expense = newExpense(Date.newInstance(2026, 12, 5));
		expense.Accounting_for_Expenses__c = november.Id;

		Test.startTest();
		Integer queriesBefore = Limits.getQueries();
		AccountingPeriodService.assignPeriods(new List<SObject>{ expense }, DATE_FIELD, PERIOD_FIELD);
		Integer queriesUsed = Limits.getQueries() - queriesBefore;
		Test.stopTest();

		Assert.areEqual(november.Id, expense.Accounting_for_Expenses__c, 'An explicitly chosen period is kept');
		Assert.areEqual(false, expense.hasErrors(), 'No validation of an explicit period');
		Assert.areEqual(0, queriesUsed, 'Nothing to link, so nothing to query');
	}

	@IsTest
	static void dateBeforeFirstPeriodAddsError() {
		Accounting_for_Expenses_and_Income__c november = newPeriod('November 2026', Date.newInstance(2026, 10, 29));
		insert november;
		Expense__c tooEarly = newExpense(Date.newInstance(2023, 1, 5));
		Expense__c fine = newExpense(Date.newInstance(2026, 11, 1));

		Test.startTest();
		AccountingPeriodService.assignPeriods(new List<SObject>{ tooEarly, fine }, DATE_FIELD, PERIOD_FIELD);
		Test.stopTest();

		Assert.areEqual(true, tooEarly.hasErrors(), 'A date before every period start should get an error');
		Assert.areEqual(
			'No accounting period starts on or before 2023-01-05. Create the period first.',
			tooEarly.getErrors()[0].getMessage(),
			'Error message'
		);
		Assert.areEqual(null, tooEarly.Accounting_for_Expenses__c, 'The record should not be linked');
		Assert.areEqual(false, fine.hasErrors(), 'Other records in the batch are not affected');
		Assert.areEqual(november.Id, fine.Accounting_for_Expenses__c, 'Other records in the batch are linked');
		Assert.areEqual(1, countPeriods(), 'No period should be created');
	}

	@IsTest
	static void noPeriodsAtAllAddsError() {
		Expense__c expense = newExpense(Date.newInstance(2026, 12, 9));

		Test.startTest();
		AccountingPeriodService.assignPeriods(new List<SObject>{ expense }, DATE_FIELD, PERIOD_FIELD);
		Test.stopTest();

		Assert.areEqual(AccountingPeriodService.noPeriodMessage(Date.newInstance(2026, 12, 9)), expense.getErrors()[0].getMessage(), 'Error message');
		Assert.areEqual(0, countPeriods(), 'No period should be created');
	}

	@IsTest
	static void bulkUsesAtMostTwoQueries() {
		List<Accounting_for_Expenses_and_Income__c> periods = new List<Accounting_for_Expenses_and_Income__c>();
		Date firstStart = Date.newInstance(2024, 1, 27);
		for (Integer i = 0; i < 12; i++) {
			// Irregular lengths: 29..31 days.
			Date start = firstStart.addDays(i * 30 + Math.mod(i, 3));
			periods.add(newPeriod('Period ' + i, start));
		}
		insert periods;

		List<SObject> expenses = new List<SObject>();
		for (Integer i = 0; i < 200; i++) {
			expenses.add(newExpense(firstStart.addDays(i * 2)));
		}

		Test.startTest();
		Integer queriesBefore = Limits.getQueries();
		Integer dmlBefore = Limits.getDmlStatements();
		AccountingPeriodService.assignPeriods(expenses, DATE_FIELD, PERIOD_FIELD);
		Integer queriesUsed = Limits.getQueries() - queriesBefore;
		Integer dmlUsed = Limits.getDmlStatements() - dmlBefore;
		Test.stopTest();

		Assert.isTrue(queriesUsed <= 2, 'At most 2 queries for 200 records, used ' + queriesUsed);
		Assert.areEqual(0, dmlUsed, 'No DML');
		for (SObject record : expenses) {
			Expense__c expense = (Expense__c) record;
			Assert.areEqual(expectedPeriodId(periods, expense.Date_of_Payment__c), expense.Accounting_for_Expenses__c, 'Wrong period for ' + expense.Date_of_Payment__c);
		}
	}

	@IsTest
	static void tieOnStartPicksLatestCreated() {
		Accounting_for_Expenses_and_Income__c june = newPeriod('June 2024', Date.newInstance(2024, 6, 1));
		insert june;
		// Inserted first (lower Id) but created later: CreatedDate must decide, not Id.
		Accounting_for_Expenses_and_Income__c julyNewer = newPeriod('July 2024 (newer)', Date.newInstance(2024, 7, 1));
		insert julyNewer;
		Accounting_for_Expenses_and_Income__c julyOlder = newPeriod('July 2024 (older)', Date.newInstance(2024, 7, 1));
		insert julyOlder;
		Test.setCreatedDate(june.Id, Datetime.newInstance(2024, 5, 30, 10, 0, 0));
		Test.setCreatedDate(julyOlder.Id, Datetime.newInstance(2024, 6, 30, 10, 0, 0));
		Test.setCreatedDate(julyNewer.Id, Datetime.newInstance(2024, 7, 2, 10, 0, 0));

		// The tie is the period covering the earliest date (first query).
		Expense__c onlyJuly = newExpense(Date.newInstance(2024, 7, 15));
		// The tie is after the earliest date (second query).
		Expense__c juneExpense = newExpense(Date.newInstance(2024, 6, 15));
		Expense__c julyExpense = newExpense(Date.newInstance(2024, 7, 1));

		Test.startTest();
		AccountingPeriodService.assignPeriods(new List<SObject>{ onlyJuly }, DATE_FIELD, PERIOD_FIELD);
		AccountingPeriodService.assignPeriods(new List<SObject>{ juneExpense, julyExpense }, DATE_FIELD, PERIOD_FIELD);
		Test.stopTest();

		Assert.areEqual(julyNewer.Id, onlyJuly.Accounting_for_Expenses__c, 'Tie in the first query: latest created wins');
		Assert.areEqual(june.Id, juneExpense.Accounting_for_Expenses__c, 'June expense');
		Assert.areEqual(julyNewer.Id, julyExpense.Accounting_for_Expenses__c, 'Tie in the second query: latest created wins');
	}

	@IsTest
	static void relinkOnDateChangeRules() {
		Accounting_for_Expenses_and_Income__c november = newPeriod('November 2026', Date.newInstance(2026, 10, 29));
		Accounting_for_Expenses_and_Income__c december = newPeriod('December 2026', Date.newInstance(2026, 11, 27));
		insert new List<Accounting_for_Expenses_and_Income__c>{ november, december };

		Date inNovember = Date.newInstance(2026, 11, 10);
		Expense__c moves = newExpense(inNovember, november.Id);
		Expense__c explicitPeriod = newExpense(inNovember, december.Id);
		Expense__c dateUnchanged = newExpense(inNovember, december.Id);
		Expense__c samePeriod = newExpense(inNovember, november.Id);
		Expense__c tooEarly = newExpense(inNovember, november.Id);
		List<Expense__c> oldRecords = new List<Expense__c>{ moves, explicitPeriod, dateUnchanged, samePeriod, tooEarly };
		insert oldRecords;

		Map<Id, SObject> oldRecordMap = new Map<Id, SObject>();
		List<Expense__c> newRecords = new List<Expense__c>();
		for (Expense__c oldRecord : oldRecords) {
			oldRecordMap.put(oldRecord.Id, oldRecord);
			newRecords.add(oldRecord.clone(true, false, false, false));
		}
		Expense__c movesNew = newRecords[0];
		Expense__c explicitPeriodNew = newRecords[1];
		Expense__c dateUnchangedNew = newRecords[2];
		Expense__c samePeriodNew = newRecords[3];
		Expense__c tooEarlyNew = newRecords[4];

		movesNew.Date_of_Payment__c = Date.newInstance(2026, 11, 28);
		explicitPeriodNew.Date_of_Payment__c = Date.newInstance(2026, 11, 28);
		explicitPeriodNew.Accounting_for_Expenses__c = november.Id;
		dateUnchangedNew.Amount__c = 99;
		samePeriodNew.Date_of_Payment__c = Date.newInstance(2026, 11, 20);
		tooEarlyNew.Date_of_Payment__c = Date.newInstance(2023, 1, 5);

		Test.startTest();
		Integer queriesBefore = Limits.getQueries();
		AccountingPeriodService.relinkOnDateChange(newRecords, oldRecordMap, DATE_FIELD, PERIOD_FIELD);
		Integer queriesUsed = Limits.getQueries() - queriesBefore;
		Test.stopTest();

		Assert.isTrue(queriesUsed <= 2, 'At most 2 queries, used ' + queriesUsed);
		Assert.areEqual(december.Id, movesNew.Accounting_for_Expenses__c, 'Date moved into the next period: relinked');
		Assert.areEqual(november.Id, explicitPeriodNew.Accounting_for_Expenses__c, 'Period changed explicitly in the same update: kept');
		Assert.areEqual(december.Id, dateUnchangedNew.Accounting_for_Expenses__c, 'Date unchanged: not relinked, even if it does not follow the rule');
		Assert.areEqual(november.Id, samePeriodNew.Accounting_for_Expenses__c, 'Date moved within the period: same parent');
		Assert.areEqual(false, samePeriodNew.hasErrors(), 'No error for a move within the period');
		Assert.areEqual(true, tooEarlyNew.hasErrors(), 'Date moved before every period start: error');
		Assert.areEqual(AccountingPeriodService.noPeriodMessage(Date.newInstance(2023, 1, 5)), tooEarlyNew.getErrors()[0].getMessage(), 'Error message');
	}

	@IsTest
	static void relinkWithoutDateChangeDoesNotQuery() {
		Accounting_for_Expenses_and_Income__c november = newPeriod('November 2026', Date.newInstance(2026, 10, 29));
		insert november;
		Expense__c oldRecord = newExpense(Date.newInstance(2026, 11, 10), november.Id);
		insert oldRecord;
		Expense__c newRecord = oldRecord.clone(true, false, false, false);
		newRecord.Amount__c = 5;

		Test.startTest();
		Integer queriesBefore = Limits.getQueries();
		AccountingPeriodService.relinkOnDateChange(
			new List<SObject>{ newRecord },
			new Map<Id, SObject>{ oldRecord.Id => oldRecord },
			DATE_FIELD,
			PERIOD_FIELD
		);
		Integer queriesUsed = Limits.getQueries() - queriesBefore;
		Test.stopTest();

		Assert.areEqual(0, queriesUsed, 'No date change, no query');
		Assert.areEqual(november.Id, newRecord.Accounting_for_Expenses__c, 'Parent unchanged');
	}

	@IsTest
	static void floorIndexFindsGreatestStartOnOrBefore() {
		List<Date> starts = new List<Date>{ Date.newInstance(2026, 1, 10), Date.newInstance(2026, 2, 10), Date.newInstance(2026, 3, 10) };

		Assert.areEqual(-1, AccountingPeriodService.floorIndex(new List<Date>(), Date.newInstance(2026, 1, 1)), 'Empty list');
		Assert.areEqual(-1, AccountingPeriodService.floorIndex(starts, Date.newInstance(2026, 1, 9)), 'Before the first start');
		Assert.areEqual(0, AccountingPeriodService.floorIndex(starts, Date.newInstance(2026, 1, 10)), 'On the first start');
		Assert.areEqual(0, AccountingPeriodService.floorIndex(starts, Date.newInstance(2026, 2, 9)), 'Day before the second start');
		Assert.areEqual(1, AccountingPeriodService.floorIndex(starts, Date.newInstance(2026, 2, 10)), 'On the second start');
		Assert.areEqual(2, AccountingPeriodService.floorIndex(starts, Date.newInstance(2030, 1, 1)), 'After the last start');
	}

	private static Id expectedPeriodId(List<Accounting_for_Expenses_and_Income__c> periods, Date d) {
		Accounting_for_Expenses_and_Income__c best;
		for (Accounting_for_Expenses_and_Income__c period : periods) {
			if (period.Date_Period__c <= d && (best == null || period.Date_Period__c > best.Date_Period__c)) {
				best = period;
			}
		}
		return best == null ? null : best.Id;
	}

	private static Accounting_for_Expenses_and_Income__c newPeriod(String name, Date start) {
		return new Accounting_for_Expenses_and_Income__c(
			Name = name,
			Date_Period__c = start,
			CurrencyIsoCode = UserInfo.getDefaultCurrency()
		);
	}

	private static Expense__c newExpense(Date paymentDate) {
		return newExpense(paymentDate, null);
	}

	private static Expense__c newExpense(Date paymentDate, Id periodId) {
		return new Expense__c(
			Amount__c = 1,
			Date_of_Payment__c = paymentDate,
			Category__c = 'Groceries',
			CurrencyIsoCode = UserInfo.getDefaultCurrency(),
			Accounting_for_Expenses__c = periodId
		);
	}

	private static Integer countPeriods() {
		return [SELECT COUNT() FROM Accounting_for_Expenses_and_Income__c];
	}
}
