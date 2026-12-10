@IsTest
private class SavingTriggerHandlerTest {
	@TestSetup
	static void setup() {
		PeriodSummaryEmailJob.sendingEnabled = false;
		insert new List<Accounting_for_Expenses_and_Income__c>{
			new Accounting_for_Expenses_and_Income__c(Name = 'November 2026', Date_Period__c = Date.newInstance(2026, 10, 29), All_Income__c = 1000000, CurrencyIsoCode = UserInfo.getDefaultCurrency()),
			new Accounting_for_Expenses_and_Income__c(Name = 'December 2026', Date_Period__c = Date.newInstance(2026, 11, 27), All_Income__c = 1000000, CurrencyIsoCode = UserInfo.getDefaultCurrency())
		};
	}

	private static Id periodId(String name) {
		return [SELECT Id FROM Accounting_for_Expenses_and_Income__c WHERE Name = :name].Id;
	}

	private static Saving__c newSaving(String type, Decimal amount, Date d, Decimal foreignAmount) {
		return new Saving__c(
			Type__c = type,
			Amount__c = amount,
			Foreign_Currency__c = 'EUR',
			Foreign_Amount__c = foreignAmount,
			Date__c = d,
			CurrencyIsoCode = UserInfo.getDefaultCurrency()
		);
	}

	@IsTest
	static void insertLinksPeriodAndKeepsEnteredForeignAmount() {
		Saving__c saving = newSaving('Buy', 380000, Date.newInstance(2026, 11, 28), 1000);
		insert saving;

		saving = [SELECT Period__c, Foreign_Amount__c, Rate__c FROM Saving__c WHERE Id = :saving.Id];
		Assert.areEqual(periodId('December 2026'), saving.Period__c, 'Linked by date');
		Assert.areEqual(1000, saving.Foreign_Amount__c, 'Entered amount kept');
		Assert.isFalse([SELECT HUF_Amount_Estimated__c FROM Saving__c WHERE Id = :saving.Id].HUF_Amount_Estimated__c, 'Not estimated');
		Assert.areEqual(380, saving.Rate__c.intValue(), 'Rate = HUF / EUR');
	}

	@IsTest
	static void emptyHufAmountIsEstimated() {
		Saving__c saving = newSaving('Buy', null, Date.newInstance(2026, 11, 28), 1000);
		insert saving;

		saving = [SELECT Amount__c, HUF_Amount_Estimated__c, Period__c FROM Saving__c WHERE Id = :saving.Id];
		Assert.isNotNull(saving.Amount__c, 'HUF side estimated from rates');
		Assert.isTrue(saving.HUF_Amount_Estimated__c, 'Marked as estimated');
		Assert.isTrue(saving.Amount__c > 0, 'Positive estimate');
		Assert.areEqual(periodId('December 2026'), saving.Period__c, 'Linked by date');
	}

	@IsTest
	static void estimateFollowsCurrencyAmountUntilUserEntersHuf() {
		Saving__c saving = newSaving('Buy', null, Date.newInstance(2026, 11, 28), 500);
		insert saving;
		Decimal first = [SELECT Amount__c FROM Saving__c WHERE Id = :saving.Id].Amount__c;

		saving.Foreign_Amount__c = 1000;
		update saving;
		saving = [SELECT Amount__c, Foreign_Amount__c, HUF_Amount_Estimated__c FROM Saving__c WHERE Id = :saving.Id];
		Assert.areEqual((first * 2).setScale(0), saving.Amount__c.setScale(0), 'Re-estimated with the new currency amount');

		saving.Amount__c = 371069.30;
		update saving;
		saving = [SELECT Amount__c, Foreign_Amount__c, HUF_Amount_Estimated__c FROM Saving__c WHERE Id = :saving.Id];
		Assert.isFalse(saving.HUF_Amount_Estimated__c, 'Typed HUF is not an estimate');

		saving.Foreign_Amount__c = 1100;
		update saving;
		Assert.areEqual(371069.30, [SELECT Amount__c FROM Saving__c WHERE Id = :saving.Id].Amount__c, 'Typed HUF kept when the currency amount changes');
	}

	@IsTest
	static void netSavingsAndFreeBalanceOnPeriod() {
		insert new List<Saving__c>{
			newSaving('Buy', 400000, Date.newInstance(2026, 11, 28), 1000),
			newSaving('Sell', 100000, Date.newInstance(2026, 12, 5), 250)
		};
		insert new Expense__c(Amount__c = 50000, Category__c = 'Groceries', Date_of_Payment__c = Date.newInstance(2026, 12, 1), CurrencyIsoCode = UserInfo.getDefaultCurrency());

		Accounting_for_Expenses_and_Income__c period = [
			SELECT Net_Savings__c, Free_Balance__c, Balance__c
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Name = 'December 2026'
		];
		Assert.areEqual(300000, period.Net_Savings__c.intValue(), 'Buys minus sells');
		Assert.areEqual(650000, period.Free_Balance__c.intValue(), 'Income - expenses - net savings');
		Assert.areEqual(950000, period.Balance__c.intValue(), 'Balance ignores savings');
	}

	@IsTest
	static void dateChangeMovesSavingToAnotherPeriod() {
		Saving__c saving = newSaving('Buy', 100000, Date.newInstance(2026, 11, 28), 250);
		insert saving;

		saving.Date__c = Date.newInstance(2026, 11, 1);
		update saving;

		Assert.areEqual(periodId('November 2026'), [SELECT Period__c FROM Saving__c WHERE Id = :saving.Id].Period__c, 'Relinked');
	}

	@IsTest
	static void dateBeforeFirstPeriodIsRejected() {
		Database.SaveResult result = Database.insert(newSaving('Buy', 100000, Date.newInstance(2020, 1, 1), 250), false);
		Assert.isFalse(result.isSuccess(), 'No period starts that early');
	}
}
