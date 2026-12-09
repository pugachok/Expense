@IsTest
private class AccountingPeriodTriggerHandlerTest {
	private static Accounting_for_Expenses_and_Income__c newPeriod(String name, Date startDate) {
		return new Accounting_for_Expenses_and_Income__c(
			Name = name,
			Date_Period__c = startDate,
			CurrencyIsoCode = UserInfo.getDefaultCurrency()
		);
	}

	private static Map<String, Accounting_for_Expenses_and_Income__c> periodsByName() {
		Map<String, Accounting_for_Expenses_and_Income__c> result = new Map<String, Accounting_for_Expenses_and_Income__c>();
		for (Accounting_for_Expenses_and_Income__c period : [
			SELECT Name, Date_Period__c, Period_End__c, Is_Current__c
			FROM Accounting_for_Expenses_and_Income__c
		]) {
			result.put(period.Name, period);
		}
		return result;
	}

	@IsTest
	static void insertSetsEndOfPreviousPeriod() {
		insert newPeriod('November 2026', Date.newInstance(2026, 10, 29));
		Assert.isNull(periodsByName().get('November 2026').Period_End__c, 'The latest period has no end');

		insert newPeriod('December 2026', Date.newInstance(2026, 11, 27));

		Map<String, Accounting_for_Expenses_and_Income__c> periods = periodsByName();
		Assert.areEqual(Date.newInstance(2026, 11, 26), periods.get('November 2026').Period_End__c, 'Ends the day before the next salary day');
		Assert.isNull(periods.get('December 2026').Period_End__c, 'The latest period has no end');
	}

	@IsTest
	static void bulkInsertOutOfOrder() {
		insert new List<Accounting_for_Expenses_and_Income__c>{
			newPeriod('C', Date.newInstance(2026, 3, 30)),
			newPeriod('A', Date.newInstance(2026, 1, 29)),
			newPeriod('B', Date.newInstance(2026, 2, 26))
		};

		Map<String, Accounting_for_Expenses_and_Income__c> periods = periodsByName();
		Assert.areEqual(Date.newInstance(2026, 2, 25), periods.get('A').Period_End__c, 'A ends before B');
		Assert.areEqual(Date.newInstance(2026, 3, 29), periods.get('B').Period_End__c, 'B ends before C');
		Assert.isNull(periods.get('C').Period_End__c, 'C is the latest');
	}

	@IsTest
	static void changingStartMovesPreviousEnd() {
		insert new List<Accounting_for_Expenses_and_Income__c>{
			newPeriod('A', Date.newInstance(2026, 1, 29)),
			newPeriod('B', Date.newInstance(2026, 2, 26))
		};
		Accounting_for_Expenses_and_Income__c b = periodsByName().get('B');

		b.Date_Period__c = Date.newInstance(2026, 2, 27);
		update b;

		Assert.areEqual(Date.newInstance(2026, 2, 26), periodsByName().get('A').Period_End__c, 'A follows the new start of B');
	}

	@IsTest
	static void renameDoesNotRecalculate() {
		insert newPeriod('A', Date.newInstance(2026, 1, 29));
		Accounting_for_Expenses_and_Income__c a = periodsByName().get('A');

		Integer queriesBefore = Limits.getQueries();
		a.Name = 'A renamed';
		update a;

		Assert.areEqual(queriesBefore, Limits.getQueries(), 'A rename must not query periods');
	}

	@IsTest
	static void deleteAndUndeleteReopenAndCloseThePeriod() {
		insert new List<Accounting_for_Expenses_and_Income__c>{
			newPeriod('A', Date.newInstance(2026, 1, 29)),
			newPeriod('B', Date.newInstance(2026, 2, 26))
		};
		Accounting_for_Expenses_and_Income__c b = periodsByName().get('B');

		delete b;
		Assert.isNull(periodsByName().get('A').Period_End__c, 'A is the latest again');

		undelete b;
		Assert.areEqual(Date.newInstance(2026, 2, 25), periodsByName().get('A').Period_End__c, 'A ends before B again');
	}

	@IsTest
	static void isCurrentMarksThePeriodContainingToday() {
		Date today = Date.today();
		insert new List<Accounting_for_Expenses_and_Income__c>{
			newPeriod('Past', today.addDays(-40)),
			newPeriod('Current', today.addDays(-5)),
			newPeriod('Future', today.addDays(10))
		};

		Map<String, Accounting_for_Expenses_and_Income__c> periods = periodsByName();
		Assert.isFalse(periods.get('Past').Is_Current__c, 'Past period');
		Assert.isTrue(periods.get('Current').Is_Current__c, 'Period containing today');
		Assert.isFalse(periods.get('Future').Is_Current__c, 'Future period');
	}

	private static void resetSummaryJob() {
		TriggerHandler.enabledOverride = true;
		PeriodSummaryEmailJob.sendingEnabled = true;
		PeriodSummaryEmailJob.enqueuedInTransaction = false;
		PeriodSummaryEmailJob.enqueuedForPeriodIds.clear();
	}

	private static void insertExistingPeriods() {
		PeriodSummaryEmailJob.sendingEnabled = false;
		insert new List<Accounting_for_Expenses_and_Income__c>{
			newPeriod('October 2026', Date.newInstance(2026, 9, 29)),
			newPeriod('November 2026', Date.newInstance(2026, 10, 29))
		};
		resetSummaryJob();
	}

	@IsTest
	static void newestPeriodEnqueuesOneSummaryJob() {
		insertExistingPeriods();
		Accounting_for_Expenses_and_Income__c december = newPeriod('December 2026', Date.newInstance(2026, 11, 27));

		Test.startTest();
		insert december;
		Assert.areEqual(1, Limits.getQueueableJobs(), 'One job');
		Test.stopTest();

		Assert.areEqual(new List<Id>{ december.Id }, PeriodSummaryEmailJob.enqueuedForPeriodIds, 'Job for the new period');
	}

	@IsTest
	static void sameStartAsLatestStillCountsAsNewest() {
		insertExistingPeriods();
		Accounting_for_Expenses_and_Income__c duplicate = newPeriod('November 2026 again', Date.newInstance(2026, 10, 29));

		insert duplicate;

		Assert.areEqual(new List<Id>{ duplicate.Id }, PeriodSummaryEmailJob.enqueuedForPeriodIds, 'Created later, so it is the newest');
	}

	@IsTest
	static void onlyOneJobPerTransaction() {
		insertExistingPeriods();
		Accounting_for_Expenses_and_Income__c december = newPeriod('December 2026', Date.newInstance(2026, 11, 27));

		insert december;
		insert newPeriod('January 2027', Date.newInstance(2026, 12, 30));

		Assert.areEqual(new List<Id>{ december.Id }, PeriodSummaryEmailJob.enqueuedForPeriodIds, 'Second insert in the same transaction is skipped');
		Assert.areEqual(1, Limits.getQueueableJobs(), 'One job');
	}

	@IsTest
	static void bulkInsertEnqueuesForTheNewestOnly() {
		insertExistingPeriods();
		Accounting_for_Expenses_and_Income__c january = newPeriod('January 2027', Date.newInstance(2026, 12, 30));

		insert new List<Accounting_for_Expenses_and_Income__c>{ january, newPeriod('December 2026', Date.newInstance(2026, 11, 27)) };

		Assert.areEqual(new List<Id>{ january.Id }, PeriodSummaryEmailJob.enqueuedForPeriodIds, 'Newest of the batch');
	}

	@IsTest
	static void backfilledOlderPeriodEnqueuesNothing() {
		insertExistingPeriods();

		insert newPeriod('September 2026', Date.newInstance(2026, 8, 28));

		Assert.isTrue(PeriodSummaryEmailJob.enqueuedForPeriodIds.isEmpty(), 'Older period: no email');
		Assert.areEqual(0, Limits.getQueueableJobs(), 'No job');
	}

	@IsTest
	static void largeBulkInsertEnqueuesNothing() {
		insertExistingPeriods();
		List<Accounting_for_Expenses_and_Income__c> periods = new List<Accounting_for_Expenses_and_Income__c>();
		for (Integer i = 1; i <= PeriodSummaryEmailJob.MAX_INSERTED_PERIODS + 1; i++) {
			periods.add(newPeriod('Future ' + i, Date.newInstance(2027, i, 1)));
		}

		insert periods;

		Assert.isTrue(PeriodSummaryEmailJob.enqueuedForPeriodIds.isEmpty(), 'Data load: no email');
	}

	@IsTest
	static void switchedOffEnqueuesNothing() {
		insertExistingPeriods();
		PeriodSummaryEmailJob.sendingEnabled = false;

		insert newPeriod('December 2026', Date.newInstance(2026, 11, 27));

		Assert.isTrue(PeriodSummaryEmailJob.enqueuedForPeriodIds.isEmpty(), 'Sending switched off');
	}

	@IsTest
	static void killSwitchEnqueuesNothing() {
		insertExistingPeriods();
		TriggerHandler.enabledOverride = false;

		insert newPeriod('December 2026', Date.newInstance(2026, 11, 27));

		Assert.isTrue(PeriodSummaryEmailJob.enqueuedForPeriodIds.isEmpty(), 'Triggers off');
	}
}
