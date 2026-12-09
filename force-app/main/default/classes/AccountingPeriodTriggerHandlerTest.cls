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
}
