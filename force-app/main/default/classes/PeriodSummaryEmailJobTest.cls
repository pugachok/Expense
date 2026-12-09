/**
 * PeriodSummaryEmailJob: the queued job builds the summary of the period that just ended and sends one email.
 * Test emails are never delivered. Which inserts enqueue a job is covered in AccountingPeriodTriggerHandlerTest.
 */
@IsTest
private class PeriodSummaryEmailJobTest {
	private static final String ISO = UserInfo.getDefaultCurrency();

	@TestSetup
	static void setup() {
		TriggerHandler.enabledOverride = true;
		PeriodSummaryEmailJob.sendingEnabled = false;
		Accounting_for_Expenses_and_Income__c october = newPeriod('October 2026', Date.newInstance(2026, 9, 29));
		Accounting_for_Expenses_and_Income__c november = newPeriod('November 2026', Date.newInstance(2026, 10, 29));
		insert new List<Accounting_for_Expenses_and_Income__c>{ october, november };
		insert new List<Expense__c>{
			new Expense__c(Accounting_for_Expenses__c = october.Id, Amount__c = 1000, Category__c = 'Groceries', Date_of_Payment__c = Date.newInstance(2026, 10, 1), CurrencyIsoCode = ISO),
			new Expense__c(Accounting_for_Expenses__c = november.Id, Amount__c = 1500, Category__c = 'Groceries', Date_of_Payment__c = Date.newInstance(2026, 11, 1), CurrencyIsoCode = ISO)
		};
	}

	private static Accounting_for_Expenses_and_Income__c newPeriod(String name, Date startDate) {
		return new Accounting_for_Expenses_and_Income__c(Name = name, Date_Period__c = startDate, CurrencyIsoCode = ISO);
	}

	private static void enableSending() {
		TriggerHandler.enabledOverride = true;
		PeriodSummaryEmailJob.sendingEnabled = true;
		PeriodSummaryEmailJob.enqueuedInTransaction = false;
		PeriodSummaryEmailJob.enqueuedForPeriodIds.clear();
	}

	@IsTest
	static void newPeriodSendsSummaryOfThePeriodThatEnded() {
		enableSending();

		Test.startTest();
		insert newPeriod('December 2026', Date.newInstance(2026, 11, 27));
		Assert.areEqual(1, Limits.getQueueableJobs(), 'One job queued');
		Test.stopTest();

		Assert.isNotNull(PeriodSummaryEmailJob.lastSummary, 'Summary built');
		Assert.areEqual('Expenses: November 2026 summary', PeriodSummaryEmailJob.lastSummary.subject, 'Summary of the period that just ended');
		Assert.areEqual(Date.newInstance(2026, 11, 26), PeriodSummaryEmailJob.lastSummary.endDate, 'Ended the day before the new period');
		Assert.areEqual(50.0, PeriodSummaryEmailJob.lastSummary.changePercent, '1 500 vs 1 000');
		Assert.areEqual(1, PeriodSummaryEmailJob.emailInvocationsInJob, 'One sendEmail call in the job');
	}

	@IsTest
	static void bulkInsertSummarisesThePeriodBeforeTheNewest() {
		enableSending();

		Test.startTest();
		insert new List<Accounting_for_Expenses_and_Income__c>{
			newPeriod('January 2027', Date.newInstance(2026, 12, 30)),
			newPeriod('December 2026', Date.newInstance(2026, 11, 27))
		};
		Test.stopTest();

		Assert.areEqual('Expenses: December 2026 summary', PeriodSummaryEmailJob.lastSummary.subject, 'Period right before the newest one');
		Assert.areEqual(1, PeriodSummaryEmailJob.emailInvocationsInJob, 'One email');
	}

	@IsTest
	static void noEmailWithoutAnEndedPeriod() {
		enableSending();
		Id octoberId = [SELECT Id FROM Accounting_for_Expenses_and_Income__c WHERE Name = 'October 2026'].Id;

		Test.startTest();
		System.enqueueJob(new PeriodSummaryEmailJob(octoberId));
		Test.stopTest();

		Assert.isNull(PeriodSummaryEmailJob.lastSummary, 'Nothing before the first period');
		Assert.isNull(PeriodSummaryEmailJob.emailInvocationsInJob, 'No email');
	}

	@IsTest
	static void sendingSwitchedOffInTheJob() {
		enableSending();
		Id novemberId = [SELECT Id FROM Accounting_for_Expenses_and_Income__c WHERE Name = 'November 2026'].Id;
		PeriodSummaryEmailJob.sendingEnabled = false;

		Test.startTest();
		System.enqueueJob(new PeriodSummaryEmailJob(novemberId));
		Test.stopTest();

		Assert.isNull(PeriodSummaryEmailJob.lastSummary, 'Switched off');
		Assert.isNull(PeriodSummaryEmailJob.emailInvocationsInJob, 'No email');
	}

	@IsTest
	static void unknownPeriodDoesNotThrow() {
		enableSending();
		Accounting_for_Expenses_and_Income__c gone = newPeriod('Gone', Date.newInstance(2027, 5, 1));
		PeriodSummaryEmailJob.sendingEnabled = false;
		insert gone;
		delete gone;
		PeriodSummaryEmailJob.sendingEnabled = true;

		Test.startTest();
		System.enqueueJob(new PeriodSummaryEmailJob(gone.Id));
		Test.stopTest();

		Assert.isNull(PeriodSummaryEmailJob.lastSummary, 'Deleted period: nothing to send');
	}
}
