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
}
