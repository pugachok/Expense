/**
 * Backend of the quickExpense LWC (Expenses utility bar).
 *
 * The form never asks for a period: the expense is inserted without Accounting_for_Expenses__c and
 * ExpenseTriggerHandler links it to the period by Date_of_Payment__c before the required-field check.
 *
 * The header also compares spending with the previous period at the same day, and offers a "New period" mini-form.
 * Comparison amounts are SOQL aggregate SUM(Amount__c) results, which a multi-currency org returns in the corporate
 * currency, so periods and expenses in different currencies stay comparable.
 *
 * getQuickPicks offers the user's most frequent (category, description) pairs of the last 90 days as one-tap chips.
 *
 * Saving mode: createSaving records a currency purchase (Buy) or sale (Sell) as a Saving__c without Period__c. The main
 * amount is in the foreign currency (EUR/USD); the HUF side is optional. SavingTriggerHandler links the period by Date__c
 * and estimates a missing HUF side from the current rates. getFormData.savings carries the current rates, the savings
 * goal (Savings_Goal__mdt 'Default') and what the current period has saved so far.
 *
 * Trips: getFormData.activeTrip is the trip on today (TripController.findActiveTrip). The form offers it as a chip that is
 * on by default; createExpense / createSaving then tag the record with Trip__c (tripId, optional).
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
		@AuraEnabled public SavingsInfo savings;
		/** The trip on today (id, name, dates), or null. */
		@AuraEnabled public TripController.ActiveTrip activeTrip;
	}

	public class PeriodSummary {
		@AuraEnabled public Id periodId;
		@AuraEnabled public String periodName;
		@AuraEnabled public Date startDate;
		@AuraEnabled public Decimal totalExpenses;
		@AuraEnabled public Decimal balance;
		@AuraEnabled public String currencyIsoCode;
		@AuraEnabled public Decimal income;
		// Buys minus sells of the period (Net_Savings__c roll-up), in currencyIsoCode.
		@AuraEnabled public Decimal netSavings;
		// Money left until payday after savings: income - expenses - net savings (Free_Balance__c).
		@AuraEnabled public Decimal freeBalance;
	}

	/**
	 * A foreign currency offered for savings, with the org's current rate relative to the user currency.
	 */
	public class SavingCurrency {
		@AuraEnabled public String isoCode;
		// Units of isoCode per 1 unit of the user currency, e.g. 0.0028 EUR per HUF. Null when the currency is inactive.
		@AuraEnabled public Decimal rate;
		// User currency per 1 unit of isoCode, e.g. 357.1429 HUF per EUR.
		@AuraEnabled public Decimal unitPrice;
		// Goal currency per 1 unit of isoCode (1 for the goal currency itself). Null without a goal or a rate.
		@AuraEnabled public Decimal goalUnitRate;
	}

	/**
	 * Saving mode data. The user enters the main amount in one of currencies and, optionally, the HUF side in
	 * userCurrency; netSaved is in netSavedCurrency (the current period's currency, HUF side of the savings); goal amounts
	 * and netSavedInGoalCurrency are in goalCurrency.
	 */
	public class SavingsInfo {
		@AuraEnabled public String userCurrency;
		@AuraEnabled public List<SavingCurrency> currencies = new List<SavingCurrency>();
		@AuraEnabled public String defaultCurrency;
		@AuraEnabled public Decimal goalMin;
		@AuraEnabled public Decimal goalMax;
		@AuraEnabled public String goalCurrency;
		// Units of goalCurrency per 1 unit of the user currency.
		@AuraEnabled public Decimal goalRate;
		// Current period only; null without a current period.
		@AuraEnabled public Decimal netSaved;
		@AuraEnabled public String netSavedCurrency;
		@AuraEnabled public Decimal netSavedInGoalCurrency;
		// True when netSavedInGoalCurrency includes amounts converted at the current rates (another currency).
		@AuraEnabled public Boolean netSavedInGoalEstimated = false;
		// netSavedInGoalCurrency as % of goalMax, 0..100; null without a goal or a current period.
		@AuraEnabled public Integer goalPercent;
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

	/**
	 * A frequent (category, description) pair from the user's recent expenses, offered as a one-tap chip.
	 * lastAmount, lastCurrencyIsoCode and lastDate come from the most recent expense of the pair; description is spelled
	 * as in that expense.
	 */
	public class QuickPick {
		@AuraEnabled public String category;
		@AuraEnabled public String categoryLabel;
		@AuraEnabled public String description;
		@AuraEnabled public Integer count;
		@AuraEnabled public Decimal lastAmount;
		@AuraEnabled public String lastCurrencyIsoCode;
		@AuraEnabled public Date lastDate;
		@AuraEnabled public String icon;
		@AuraEnabled public String color;
	}

	public class SaveResult {
		@AuraEnabled public Id expenseId;
		@AuraEnabled public String expenseName;
		@AuraEnabled public PeriodSummary period;
	}

	public class SavingResult {
		@AuraEnabled public Id savingId;
		@AuraEnabled public String savingName;
		@AuraEnabled public String foreignCurrency;
		// The main amount, in foreignCurrency, as entered.
		@AuraEnabled public Decimal foreignAmount;
		// Legacy: the foreign amount is required now, so never estimated.
		@AuraEnabled public Boolean foreignAmountEstimated;
		// HUF side (Amount__c) in hufCurrency: as entered, or estimated by SavingTriggerHandler (hufAmountEstimated).
		@AuraEnabled public Decimal hufAmount;
		@AuraEnabled public String hufCurrency;
		@AuraEnabled public Boolean hufAmountEstimated;
		@AuraEnabled public PeriodSummary period;
	}

	private static final String SAVING_BUY = 'Buy';
	private static final String SAVING_SELL = 'Sell';
	private static final Integer NOTE_MAX = 80;
	private static final String GOAL_RECORD = 'Default';

	private static final List<String> MONTH_NAMES = new List<String>{
		'January', 'February', 'March', 'April', 'May', 'June',
		'July', 'August', 'September', 'October', 'November', 'December'
	};

	// Days added to the start date to pick the month that names a period: a period starting on salary day at the end of
	// a month is named after the next month.
	private static final Integer NAME_OFFSET_DAYS = 15;

	@TestVisible
	private static final Integer QUICK_PICK_LIMIT = 8;
	@TestVisible
	private static final Integer QUICK_PICK_DAYS = 90;
	// Upper bound on the expenses scanned for quick picks (a personal tracker has far fewer in 90 days).
	private static final Integer QUICK_PICK_SCAN_LIMIT = 5000;

	@TestVisible
	private static Date todayOverride;

	// Replaces Savings_Goal__mdt 'Default' in tests.
	@TestVisible
	private static Savings_Goal__mdt goalOverride;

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
		Map<String, Decimal> rateByIso = new Map<String, Decimal>();
		for (CurrencyType currencyType : [
			SELECT IsoCode, IsCorporate, ConversionRate
			FROM CurrencyType
			WHERE IsActive = TRUE
			ORDER BY IsoCode
		]) {
			data.currencies.add(new Option(currencyType.IsoCode, currencyType.IsoCode));
			rateByIso.put(currencyType.IsoCode, currencyType.ConversionRate);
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
		data.savings = savingsInfo(data.currentPeriod, data.defaultCurrency, rateByIso);
		data.activeTrip = TripController.findActiveTrip(today, false);
		return data;
	}

	/**
	 * Rates of the saving currencies (Saving__c.Foreign_Currency__c picklist) relative to the user currency, the goal,
	 * and the current period's net savings. One query: the current period's savings.
	 * In goal currency a saving counts with its Foreign_Amount__c: as is in the goal currency, otherwise converted from
	 * Foreign_Currency__c at the current rates (the HUF side only when the currency amount is missing). Sells count
	 * negative; 'Opening' (balance saved before tracking) is skipped, as in Net_Savings__c.
	 */
	private static SavingsInfo savingsInfo(PeriodSummary currentPeriod, String userCurrency, Map<String, Decimal> rateByIso) {
		SavingsInfo info = new SavingsInfo();
		info.userCurrency = userCurrency;
		for (String isoCode : savingCurrencies()) {
			SavingCurrency option = new SavingCurrency();
			option.isoCode = isoCode;
			option.rate = convert(1, userCurrency, isoCode, rateByIso);
			option.unitPrice = convert(1, isoCode, userCurrency, rateByIso);
			option.rate = option.rate == null ? null : option.rate.setScale(8, RoundingMode.HALF_UP);
			option.unitPrice = option.unitPrice == null ? null : option.unitPrice.setScale(4, RoundingMode.HALF_UP);
			info.currencies.add(option);
		}

		Savings_Goal__mdt goal = goalOverride != null ? goalOverride : Savings_Goal__mdt.getInstance(GOAL_RECORD);
		if (goal != null && String.isNotBlank(goal.Currency__c)) {
			info.goalMin = goal.Min_Amount__c;
			info.goalMax = goal.Max_Amount__c;
			info.goalCurrency = goal.Currency__c;
			Decimal goalRate = convert(1, userCurrency, goal.Currency__c, rateByIso);
			info.goalRate = goalRate == null ? null : goalRate.setScale(8, RoundingMode.HALF_UP);
		}
		for (SavingCurrency option : info.currencies) {
			if (option.isoCode == info.goalCurrency) {
				info.defaultCurrency = option.isoCode;
			}
			if (info.goalCurrency != null) {
				Decimal goalUnitRate = convert(1, option.isoCode, info.goalCurrency, rateByIso);
				option.goalUnitRate = goalUnitRate == null ? null : goalUnitRate.setScale(8, RoundingMode.HALF_UP);
			}
		}
		if (info.defaultCurrency == null && !info.currencies.isEmpty()) {
			info.defaultCurrency = info.currencies[0].isoCode;
		}

		if (currentPeriod == null) {
			return info;
		}
		info.netSaved = currentPeriod.netSavings == null ? 0 : currentPeriod.netSavings;
		info.netSavedCurrency = currentPeriod.currencyIsoCode;
		if (info.goalCurrency == null) {
			return info;
		}

		Decimal inGoal = 0;
		for (Saving__c saving : [
			SELECT Type__c, Amount__c, CurrencyIsoCode, Foreign_Currency__c, Foreign_Amount__c
			FROM Saving__c
			WHERE Period__c = :currentPeriod.periodId
			AND Type__c IN (:SAVING_BUY, :SAVING_SELL)
			LIMIT 2000
		]) {
			Decimal amount = convert(saving.Foreign_Amount__c, saving.Foreign_Currency__c, info.goalCurrency, rateByIso);
			if (amount == null) {
				amount = convert(saving.Amount__c, (String) saving.get('CurrencyIsoCode'), info.goalCurrency, rateByIso);
			}
			if (amount != null) {
				if (saving.Foreign_Currency__c != info.goalCurrency || saving.Foreign_Amount__c == null) {
					info.netSavedInGoalEstimated = true;
				}
				inGoal += saving.Type__c == SAVING_SELL ? -amount : amount;
			}
		}
		info.netSavedInGoalCurrency = inGoal.setScale(2, RoundingMode.HALF_UP);
		if (info.goalMax != null && info.goalMax > 0) {
			Decimal percent = (inGoal * 100 / info.goalMax).setScale(0, RoundingMode.HALF_UP);
			info.goalPercent = Math.max(0, Math.min(100, percent.intValue()));
		}
		return info;
	}

	/**
	 * amount in fromIso -> toIso at the org's current rates (relative to the corporate currency); null when a rate is
	 * missing.
	 */
	private static Decimal convert(Decimal amount, String fromIso, String toIso, Map<String, Decimal> rateByIso) {
		if (amount == null) {
			return null;
		}
		if (fromIso == toIso) {
			return amount;
		}
		Decimal fromRate = rateByIso.get(fromIso);
		Decimal toRate = rateByIso.get(toIso);
		if (fromRate == null || fromRate == 0 || toRate == null) {
			return null;
		}
		return amount.divide(fromRate, 10) * toRate;
	}

	// Active values of Saving__c.Foreign_Currency__c, in picklist order (EUR, USD).
	private static List<String> savingCurrencies() {
		List<String> values = new List<String>();
		for (Schema.PicklistEntry entry : Saving__c.Foreign_Currency__c.getDescribe().getPicklistValues()) {
			if (entry.isActive()) {
				values.add(entry.getValue());
			}
		}
		return values;
	}

	/**
	 * Records a currency purchase (Buy) or sale (Sell). foreignAmount (required) is the main amount, in foreignCurrency;
	 * amount (optional) is the user currency side: paid for a Buy, received for a Sell. The saving is inserted without
	 * Period__c: SavingTriggerHandler links it by savingDate and, without an amount, estimates the user currency side
	 * from the current rates (HUF_Amount_Estimated__c). tripId (optional) tags the saving with a trip: a Sell for a holiday.
	 */
	@AuraEnabled
	public static SavingResult createSaving(String type, Decimal amount, String foreignCurrency, Decimal foreignAmount, Date savingDate, String note, Id tripId) {
		if (type != SAVING_BUY && type != SAVING_SELL) {
			throw newAuraException('Choose Buy or Sell.');
		}
		List<String> currencies = savingCurrencies();
		if (String.isBlank(foreignCurrency) || !currencies.contains(foreignCurrency)) {
			throw newAuraException('Choose the currency: ' + String.join(currencies, ' or ') + '.');
		}
		if (foreignAmount == null || foreignAmount <= 0) {
			throw newAuraException('Enter an amount in ' + foreignCurrency + ' greater than zero.');
		}
		String userCurrency = UserInfo.getDefaultCurrency();
		if (amount != null && amount <= 0) {
			throw newAuraException('The ' + userCurrency + ' amount must be greater than zero, or leave it empty.');
		}
		if (savingDate == null) {
			throw newAuraException('Choose the date.');
		}
		String trimmedNote = String.isBlank(note) ? null : note.trim();
		if (trimmedNote != null && trimmedNote.length() > NOTE_MAX) {
			throw newAuraException('The note can be at most ' + NOTE_MAX + ' characters.');
		}

		Saving__c saving = new Saving__c(
			Type__c = type,
			Amount__c = amount,
			Foreign_Currency__c = foreignCurrency,
			Foreign_Amount__c = foreignAmount,
			Date__c = savingDate,
			Note__c = trimmedNote,
			Trip__c = tripId
		);
		saving.put('CurrencyIsoCode', userCurrency);

		try {
			insert saving;
		} catch (DmlException e) {
			throw newAuraException(e.getDmlMessage(0));
		}

		Saving__c saved = [
			SELECT Id, Name, Period__c, Foreign_Currency__c, Foreign_Amount__c, Foreign_Amount_Estimated__c, Amount__c, HUF_Amount_Estimated__c, CurrencyIsoCode
			FROM Saving__c
			WHERE Id = :saving.Id
		];

		SavingResult result = new SavingResult();
		result.savingId = saved.Id;
		result.savingName = saved.Name;
		result.foreignCurrency = saved.Foreign_Currency__c;
		result.foreignAmount = saved.Foreign_Amount__c;
		result.foreignAmountEstimated = saved.Foreign_Amount_Estimated__c;
		result.hufAmount = saved.Amount__c;
		result.hufCurrency = (String) saved.get('CurrencyIsoCode');
		result.hufAmountEstimated = saved.HUF_Amount_Estimated__c;
		result.period = loadPeriod(saved.Period__c);
		return result;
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

	/**
	 * tripId (optional) tags the expense with a trip (holiday spending).
	 */
	@AuraEnabled
	public static SaveResult createExpense(Decimal amount, String category, Date paymentDate, String currencyIsoCode, String description, Id tripId) {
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
			Another_name__c = String.isBlank(description) ? null : description.trim(),
			Trip__c = tripId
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

	/**
	 * The most frequent (category, description) pairs of the last 90 days (today included, future dates excluded),
	 * most frequent first, ties broken by the most recent use. Descriptions are matched case- and space-insensitively,
	 * blank descriptions and inactive categories are skipped. At most QUICK_PICK_LIMIT picks.
	 */
	@AuraEnabled(cacheable=true)
	public static List<QuickPick> getQuickPicks() {
		Date today = today();
		Date since = today.addDays(-QUICK_PICK_DAYS);
		Map<String, CategoryStyleService.CategoryStyle> styleByCategory = CategoryStyleService.getStyleMap();

		Map<String, QuickPick> pickByKey = new Map<String, QuickPick>();
		for (Expense__c expense : [
			SELECT Category__c, Another_name__c, Amount__c, CurrencyIsoCode, Date_of_Payment__c
			FROM Expense__c
			WHERE Date_of_Payment__c >= :since
			AND Date_of_Payment__c <= :today
			AND Another_name__c != NULL
			AND Category__c != NULL
			ORDER BY Date_of_Payment__c DESC, CreatedDate DESC, Id DESC
			LIMIT :QUICK_PICK_SCAN_LIMIT
		]) {
			String description = expense.Another_name__c == null ? null : expense.Another_name__c.normalizeSpace();
			CategoryStyleService.CategoryStyle style = styleByCategory.get(expense.Category__c);
			if (String.isBlank(description) || style == null) {
				continue;
			}
			String key = expense.Category__c + '\n' + description.toLowerCase();
			QuickPick pick = pickByKey.get(key);
			if (pick == null) {
				// Rows come newest first, so the first row of a pair holds its last amount and spelling.
				pick = new QuickPick();
				pick.category = expense.Category__c;
				pick.categoryLabel = style.label;
				pick.description = description;
				pick.count = 0;
				pick.lastAmount = expense.Amount__c;
				pick.lastCurrencyIsoCode = (String) expense.get('CurrencyIsoCode');
				pick.lastDate = expense.Date_of_Payment__c;
				pick.icon = style.icon;
				pick.color = style.color;
				pickByKey.put(key, pick);
			}
			pick.count++;
		}

		List<QuickPick> picks = pickByKey.values();
		picks.sort(new QuickPickOrder());
		List<QuickPick> result = new List<QuickPick>();
		for (QuickPick pick : picks) {
			if (result.size() == QUICK_PICK_LIMIT) {
				break;
			}
			result.add(pick);
		}
		return result;
	}

	// Most frequent first, then most recently used, then alphabetical for a stable order.
	private class QuickPickOrder implements Comparator<QuickPick> {
		public Integer compare(QuickPick a, QuickPick b) {
			if (a.count != b.count) {
				return a.count > b.count ? -1 : 1;
			}
			if (a.lastDate != b.lastDate) {
				return a.lastDate > b.lastDate ? -1 : 1;
			}
			return a.description.toLowerCase().compareTo(b.description.toLowerCase());
		}
	}

	private static PeriodSummary loadPeriod(Id periodId) {
		Accounting_for_Expenses_and_Income__c period = [
			SELECT Id, Name, Date_Period__c, Total_Expenses__c, Balance__c, CurrencyIsoCode, All_Income__c, Net_Savings__c, Free_Balance__c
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
		summary.income = period.All_Income__c;
		summary.netSavings = period.Net_Savings__c;
		summary.freeBalance = period.Free_Balance__c;
		return summary;
	}

	private static AuraHandledException newAuraException(String message) {
		AuraHandledException e = new AuraHandledException(message);
		e.setMessage(message);
		return e;
	}
}
