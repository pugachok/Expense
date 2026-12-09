/**
 * Backend of the quickExpense LWC (Expenses utility bar).
 *
 * The form never asks for a period: the expense is inserted without Accounting_for_Expenses__c and
 * ExpenseTriggerHandler links it to the period by Date_of_Payment__c before the required-field check.
 *
 * The header also compares spending with the previous period at the same day, and offers a "New period" mini-form.
 * Comparison amounts are SOQL aggregate SUM(Amount__c) results, which a multi-currency org returns in the corporate
 * currency, so periods and expenses in different currencies stay comparable.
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
		@AuraEnabled public PeriodComparison comparison;
		@AuraEnabled public NewPeriodDefaults newPeriodDefaults;
	}

	public class PeriodSummary {
		@AuraEnabled public Id periodId;
		@AuraEnabled public String periodName;
		@AuraEnabled public Date startDate;
		@AuraEnabled public Decimal totalExpenses;
		@AuraEnabled public Decimal balance;
		@AuraEnabled public String currencyIsoCode;
	}

	/**
	 * Current period vs the previous one at the same day. Amounts are in currencyIsoCode, the corporate currency.
	 */
	public class PeriodComparison {
		@AuraEnabled public Integer dayOfPeriod;
		@AuraEnabled public String currencyIsoCode;
		@AuraEnabled public Decimal spentSoFar;
		@AuraEnabled public String previousPeriodName;
		@AuraEnabled public Decimal previousSameDay;
		@AuraEnabled public Decimal previousTotal;
		// Rounded (spentSoFar - previousSameDay) / previousSameDay in %, null when there is nothing to compare with.
		@AuraEnabled public Integer percentDifference;
		// 'less', 'more' or 'same'; null when there is nothing to compare with.
		@AuraEnabled public String trend;
		@AuraEnabled public String comparisonText;
	}

	public class NewPeriodDefaults {
		@AuraEnabled public Date startDate;
		@AuraEnabled public String name;
		@AuraEnabled public Decimal income;
		@AuraEnabled public String currencyIsoCode;
	}

	public class SaveResult {
		@AuraEnabled public Id expenseId;
		@AuraEnabled public String expenseName;
		@AuraEnabled public PeriodSummary period;
	}

	private static final List<String> MONTH_NAMES = new List<String>{
		'January', 'February', 'March', 'April', 'May', 'June',
		'July', 'August', 'September', 'October', 'November', 'December'
	};

	// Days added to the start date to pick the month that names a period: a period starting on salary day at the end of
	// a month is named after the next month.
	private static final Integer NAME_OFFSET_DAYS = 15;

	@TestVisible
	private static Date todayOverride;

	private static Date today() {
		return todayOverride != null ? todayOverride : Date.today();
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

		String corporateCurrency;
		for (CurrencyType currencyType : [
			SELECT IsoCode, IsCorporate
			FROM CurrencyType
			WHERE IsActive = TRUE
			ORDER BY IsoCode
		]) {
			data.currencies.add(new Option(currencyType.IsoCode, currencyType.IsoCode));
			if (currencyType.IsCorporate) {
				corporateCurrency = currencyType.IsoCode;
			}
		}
		data.defaultCurrency = UserInfo.getDefaultCurrency();

		Date today = today();
		Map<Date, Id> periodIdByDate = AccountingPeriodService.findPeriodIds(new Set<Date>{ today });
		Id currentPeriodId = periodIdByDate.get(today);
		if (currentPeriodId != null) {
			data.currentPeriod = loadPeriod(currentPeriodId);
			data.comparison = comparePeriods(data.currentPeriod, today, corporateCurrency);
		}
		data.newPeriodDefaults = newPeriodDefaults(today, data.defaultCurrency);
		return data;
	}

	/**
	 * Creates a period. Its Period_End__c and the previous period's end are set by AccountingPeriodTrigger.
	 * Existing expenses are not moved to the new period.
	 */
	@AuraEnabled
	public static PeriodSummary createPeriod(String name, Date startDate, Decimal income, String currencyIsoCode) {
		if (String.isBlank(name)) {
			throw newAuraException('Enter the period name.');
		}
		if (startDate == null) {
			throw newAuraException('Choose the start date.');
		}
		if (income != null && income < 0) {
			throw newAuraException('Income cannot be negative.');
		}

		List<Accounting_for_Expenses_and_Income__c> sameStart = [
			SELECT Name
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Date_Period__c = :startDate
			LIMIT 1
		];
		if (!sameStart.isEmpty()) {
			throw newAuraException('Period "' + sameStart[0].Name + '" already starts on ' + String.valueOf(startDate) + '. Choose another start date.');
		}

		Accounting_for_Expenses_and_Income__c period = new Accounting_for_Expenses_and_Income__c(
			Name = name.trim(),
			Date_Period__c = startDate,
			All_Income__c = income == null ? 0 : income
		);
		if (String.isNotBlank(currencyIsoCode)) {
			period.put('CurrencyIsoCode', currencyIsoCode);
		}

		try {
			insert period;
		} catch (DmlException e) {
			throw newAuraException(e.getDmlMessage(0));
		}
		return loadPeriod(period.Id);
	}

	/**
	 * English month name and year of startDate + 15 days, e.g. 2026-11-27 -> 'December 2026', 2026-12-28 -> 'January 2027'.
	 * The LWC repeats this rule when the user changes the start date.
	 */
	@TestVisible
	private static String suggestPeriodName(Date startDate) {
		if (startDate == null) {
			return null;
		}
		Date nameDate = startDate.addDays(NAME_OFFSET_DAYS);
		return MONTH_NAMES[nameDate.month() - 1] + ' ' + nameDate.year();
	}

	/**
	 * Start = today, currency and income = those of the latest period by start date (user currency and 0 if none).
	 */
	private static NewPeriodDefaults newPeriodDefaults(Date today, String userCurrency) {
		NewPeriodDefaults defaults = new NewPeriodDefaults();
		defaults.startDate = today;
		defaults.name = suggestPeriodName(today);
		defaults.currencyIsoCode = userCurrency;
		defaults.income = 0;

		List<Accounting_for_Expenses_and_Income__c> latest = [
			SELECT All_Income__c, CurrencyIsoCode
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Date_Period__c != NULL
			ORDER BY Date_Period__c DESC, CreatedDate DESC, Id DESC
			LIMIT 1
		];
		if (!latest.isEmpty()) {
			defaults.currencyIsoCode = (String) latest[0].get('CurrencyIsoCode');
			defaults.income = latest[0].All_Income__c == null ? 0 : latest[0].All_Income__c;
		}
		return defaults;
	}

	/**
	 * Day N of the current period, spent in its first N days vs spent in the first N days of the previous period
	 * (capped at the previous period's last day), and the previous period's full total.
	 * Two queries: the previous period, and one aggregate over both periods grouped by period and date.
	 */
	private static PeriodComparison comparePeriods(PeriodSummary current, Date today, String corporateCurrency) {
		PeriodComparison comparison = new PeriodComparison();
		comparison.currencyIsoCode = corporateCurrency;
		comparison.dayOfPeriod = current.startDate.daysBetween(today) + 1;
		comparison.spentSoFar = 0;

		// The previous period by the linking order (Date_Period__c, CreatedDate, Id), so a duplicate start date is skipped.
		Accounting_for_Expenses_and_Income__c previous;
		for (Accounting_for_Expenses_and_Income__c candidate : [
			SELECT Id, Name, Date_Period__c
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Date_Period__c < :current.startDate
			AND Id != :current.periodId
			ORDER BY Date_Period__c DESC, CreatedDate DESC, Id DESC
			LIMIT 1
		]) {
			previous = candidate;
		}

		Set<Id> periodIds = new Set<Id>{ current.periodId };
		Date previousWindowEnd;
		if (previous != null) {
			periodIds.add(previous.Id);
			comparison.previousPeriodName = previous.Name;
			comparison.previousSameDay = 0;
			comparison.previousTotal = 0;
			previousWindowEnd = previous.Date_Period__c.addDays(comparison.dayOfPeriod - 1);
			Date previousEnd = current.startDate.addDays(-1);
			if (previousWindowEnd > previousEnd) {
				previousWindowEnd = previousEnd;
			}
		}

		for (AggregateResult row : [
			SELECT Accounting_for_Expenses__c periodId, Date_of_Payment__c paymentDate, SUM(Amount__c) amount
			FROM Expense__c
			WHERE Accounting_for_Expenses__c IN :periodIds
			GROUP BY Accounting_for_Expenses__c, Date_of_Payment__c
		]) {
			Decimal amount = (Decimal) row.get('amount');
			if (amount == null) {
				continue;
			}
			Date paymentDate = (Date) row.get('paymentDate');
			if ((Id) row.get('periodId') == current.periodId) {
				if (paymentDate != null && paymentDate <= today) {
					comparison.spentSoFar += amount;
				}
			} else {
				comparison.previousTotal += amount;
				if (paymentDate != null && paymentDate <= previousWindowEnd) {
					comparison.previousSameDay += amount;
				}
			}
		}

		applyDifference(comparison);
		return comparison;
	}

	/**
	 * Sets percentDifference, trend and comparisonText. Nothing to compare with (no previous period or nothing spent
	 * by that day) leaves them null.
	 */
	@TestVisible
	private static void applyDifference(PeriodComparison comparison) {
		comparison.percentDifference = null;
		comparison.trend = null;
		comparison.comparisonText = null;
		if (comparison.previousSameDay == null || comparison.previousSameDay <= 0 || comparison.spentSoFar == null) {
			return;
		}

		Decimal percent = ((comparison.spentSoFar - comparison.previousSameDay) * 100 / comparison.previousSameDay)
			.setScale(0, RoundingMode.HALF_UP);
		comparison.percentDifference = percent.intValue();
		if (comparison.percentDifference < 0) {
			comparison.trend = 'less';
			comparison.comparisonText = Math.abs(comparison.percentDifference) + '% less than at this point last period';
		} else if (comparison.percentDifference > 0) {
			comparison.trend = 'more';
			comparison.comparisonText = comparison.percentDifference + '% more than at this point last period';
		} else {
			comparison.trend = 'same';
			comparison.comparisonText = 'About the same as at this point last period';
		}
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
			SELECT Id, Name, Date_Period__c, Total_Expenses__c, Balance__c, CurrencyIsoCode
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Id = :periodId
		];
		PeriodSummary summary = new PeriodSummary();
		summary.periodId = period.Id;
		summary.periodName = period.Name;
		summary.startDate = period.Date_Period__c;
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
