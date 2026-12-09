/**
 * Backend of the quickExpense LWC (Expenses utility bar).
 *
 * The form never asks for a period: the expense is inserted without Accounting_for_Expenses__c and
 * ExpenseTriggerHandler links it to the period by Date_of_Payment__c before the required-field check.
 */
public with sharing class QuickExpenseController {
	public class Option {
		@AuraEnabled public String label;
		@AuraEnabled public String value;

		public Option(String label, String value) {
			this.label = label;
			this.value = value;
		}
	}

	public class FormData {
		@AuraEnabled public List<Option> categories = new List<Option>();
		@AuraEnabled public String defaultCategory;
		@AuraEnabled public List<Option> currencies = new List<Option>();
		@AuraEnabled public String defaultCurrency;
		@AuraEnabled public PeriodSummary currentPeriod;
	}

	public class PeriodSummary {
		@AuraEnabled public Id periodId;
		@AuraEnabled public String periodName;
		@AuraEnabled public Decimal totalExpenses;
		@AuraEnabled public Decimal balance;
		@AuraEnabled public String currencyIsoCode;
	}

	public class SaveResult {
		@AuraEnabled public Id expenseId;
		@AuraEnabled public String expenseName;
		@AuraEnabled public PeriodSummary period;
	}

	@AuraEnabled(cacheable=true)
	public static FormData getFormData() {
		FormData data = new FormData();

		for (Schema.PicklistEntry entry : Expense__c.Category__c.getDescribe().getPicklistValues()) {
			if (!entry.isActive()) {
				continue;
			}
			data.categories.add(new Option(entry.getLabel(), entry.getValue()));
			if (entry.isDefaultValue()) {
				data.defaultCategory = entry.getValue();
			}
		}

		for (CurrencyType currencyType : [
			SELECT IsoCode
			FROM CurrencyType
			WHERE IsActive = TRUE
			ORDER BY IsoCode
		]) {
			data.currencies.add(new Option(currencyType.IsoCode, currencyType.IsoCode));
		}
		data.defaultCurrency = UserInfo.getDefaultCurrency();

		Map<Date, Id> periodIdByDate = AccountingPeriodService.findPeriodIds(new Set<Date>{ Date.today() });
		Id currentPeriodId = periodIdByDate.get(Date.today());
		if (currentPeriodId != null) {
			data.currentPeriod = loadPeriod(currentPeriodId);
		}
		return data;
	}

	@AuraEnabled
	public static SaveResult createExpense(Decimal amount, String category, Date paymentDate, String currencyIsoCode, String description) {
		if (amount == null || amount <= 0) {
			throw newAuraException('Enter an amount greater than zero.');
		}
		if (String.isBlank(category)) {
			throw newAuraException('Choose a category.');
		}
		if (paymentDate == null) {
			throw newAuraException('Choose the date of payment.');
		}

		Expense__c expense = new Expense__c(
			Amount__c = amount,
			Category__c = category,
			Date_of_Payment__c = paymentDate,
			Another_name__c = String.isBlank(description) ? null : description.trim()
		);
		if (String.isNotBlank(currencyIsoCode)) {
			expense.put('CurrencyIsoCode', currencyIsoCode);
		}

		try {
			insert expense;
		} catch (DmlException e) {
			throw newAuraException(e.getDmlMessage(0));
		}

		Expense__c saved = [
			SELECT Id, Name, Accounting_for_Expenses__c
			FROM Expense__c
			WHERE Id = :expense.Id
		];

		SaveResult result = new SaveResult();
		result.expenseId = saved.Id;
		result.expenseName = saved.Name;
		result.period = loadPeriod(saved.Accounting_for_Expenses__c);
		return result;
	}

	private static PeriodSummary loadPeriod(Id periodId) {
		Accounting_for_Expenses_and_Income__c period = [
			SELECT Id, Name, Total_Expenses__c, Balance__c, CurrencyIsoCode
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Id = :periodId
		];
		PeriodSummary summary = new PeriodSummary();
		summary.periodId = period.Id;
		summary.periodName = period.Name;
		summary.totalExpenses = period.Total_Expenses__c;
		summary.balance = period.Balance__c;
		summary.currencyIsoCode = (String) period.get('CurrencyIsoCode');
		return summary;
	}

	private static AuraHandledException newAuraException(String message) {
		AuraHandledException e = new AuraHandledException(message);
		e.setMessage(message);
		return e;
	}
}
