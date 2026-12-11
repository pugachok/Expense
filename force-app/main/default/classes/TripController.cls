/**
 * Backend of the tripSummary LWC (Trip__c record page) and the "active trip" bits of the cockpit and Quick Expense.
 *
 * Accounting: a trip's cost is the sum of the Expense__c records tagged with Trip__c (any currency). Money taken from
 * savings for the trip is the Saving__c records tagged with the trip: a Sell returns saved currency to the free
 * balance, so it is "funded from savings", never a cost. Nothing is counted twice.
 *
 * Currency: every total is in the corporate currency (HUF). Each expense is converted from its own CurrencyIsoCode with
 * the org's static CurrencyType rates (amount / rate(from) * rate(to)), the same rates the period roll-ups use.
 *
 * getTrip: four SOQL queries (trip, rates, expenses, savings). getActiveTrip: at most three (trip, rates, expenses).
 */
public with sharing class TripController {
	public static final String STATE_UPCOMING = 'upcoming';
	public static final String STATE_ACTIVE = 'active';
	public static final String STATE_PAST = 'past';

	private static final String SAVING_BUY = 'Buy';
	private static final String SAVING_SELL = 'Sell';
	private static final String NO_CATEGORY_LABEL = 'No category';
	private static final String NO_CATEGORY_KEY = '';
	// Same neutral look as CategoryStyleService uses for a category without a style record.
	private static final String FALLBACK_COLOR = '#94A3B8';
	private static final String FALLBACK_ICON = '💸';
	private static final Integer MAX_EXPENSES = 2000;
	private static final Integer MAX_SAVINGS = 500;

	@TestVisible
	private static Date todayOverride;
	/** Tests: replaces CurrencyType rates (ISO code -> units per 1 corporate unit). */
	@TestVisible
	private static Map<String, Decimal> ratesOverride;

	public class TripSummary {
		@AuraEnabled public TripInfo trip;
		/** Currency of every converted amount: the corporate currency (HUF). */
		@AuraEnabled public String currencyIsoCode;
		/** Sum of the tagged expenses, converted. */
		@AuraEnabled public Decimal totalCost = 0;
		/** totalCost / perDayDays. */
		@AuraEnabled public Decimal perDay = 0;
		/** Days the per-day average is spread over: the whole trip, or the days so far while it is on. */
		@AuraEnabled public Integer perDayDays;
		@AuraEnabled public Integer expenseCount = 0;
		/** true when any expense was converted from another currency. */
		@AuraEnabled public Boolean anyConverted = false;
		/** Largest first. */
		@AuraEnabled public List<CategoryRow> categories = new List<CategoryRow>();
		/** One row per payment day with expenses, newest first. */
		@AuraEnabled public List<DayTotal> days = new List<DayTotal>();
		/** Newest payment date first. */
		@AuraEnabled public List<ExpenseRow> expenses = new List<ExpenseRow>();
		@AuraEnabled public SavingsUsed savings;
	}

	public class TripInfo {
		@AuraEnabled public Id id;
		@AuraEnabled public String name;
		@AuraEnabled public Date startDate;
		@AuraEnabled public Date endDate;
		@AuraEnabled public String note;
		/** Inclusive: a trip from the 1st to the 3rd lasts 3 days. */
		@AuraEnabled public Integer days;
		/** 'upcoming', 'active' or 'past'. */
		@AuraEnabled public String state;
		@AuraEnabled public Boolean isActive = false;
		/** 1..days while active, days for a past trip, 0 for an upcoming one. */
		@AuraEnabled public Integer dayOfTrip;
	}

	public class CategoryRow {
		@AuraEnabled public String value;
		@AuraEnabled public String label;
		@AuraEnabled public String color;
		@AuraEnabled public String icon;
		@AuraEnabled public Decimal amount = 0;
		@AuraEnabled public Integer count = 0;
		/** Share of the trip cost in %, one decimal. */
		@AuraEnabled public Decimal sharePercent = 0;
	}

	public class DayTotal {
		@AuraEnabled public Date day;
		@AuraEnabled public Decimal amount = 0;
		@AuraEnabled public Integer count = 0;
	}

	public class ExpenseRow {
		@AuraEnabled public Id id;
		@AuraEnabled public String name;
		@AuraEnabled public Date paymentDate;
		@AuraEnabled public String category;
		@AuraEnabled public String categoryLabel;
		@AuraEnabled public String color;
		@AuraEnabled public String icon;
		/** Another_name__c ("Description"). */
		@AuraEnabled public String description;
		/** Description, or the category label when there is none. */
		@AuraEnabled public String title;
		@AuraEnabled public Decimal amount;
		@AuraEnabled public String currencyIsoCode;
		/** amount in the corporate currency. */
		@AuraEnabled public Decimal convertedAmount;
		@AuraEnabled public Boolean converted = false;
	}

	public class SavingsUsed {
		@AuraEnabled public Boolean hasSavings = false;
		@AuraEnabled public Integer count = 0;
		/** Tagged Sell records summed per foreign currency: what the trip took from savings. */
		@AuraEnabled public List<ForeignTotal> sold = new List<ForeignTotal>();
		/** Corporate-currency value of the sells (their HUF side, converted). */
		@AuraEnabled public Decimal soldValue = 0;
		/** Tagged Buy records (e.g. currency bought for the trip), per foreign currency. */
		@AuraEnabled public List<ForeignTotal> bought = new List<ForeignTotal>();
		@AuraEnabled public Decimal boughtValue = 0;
		/** Newest first. */
		@AuraEnabled public List<SavingRow> items = new List<SavingRow>();
	}

	public class ForeignTotal {
		@AuraEnabled public String currencyCode;
		@AuraEnabled public Decimal amount = 0;
		/** HUF side, in the corporate currency. */
		@AuraEnabled public Decimal value = 0;
		@AuraEnabled public Integer count = 0;
	}

	public class SavingRow {
		@AuraEnabled public Id id;
		@AuraEnabled public String name;
		@AuraEnabled public String type;
		@AuraEnabled public Boolean isSell = false;
		@AuraEnabled public Date savingDate;
		@AuraEnabled public String foreignCurrency;
		@AuraEnabled public Decimal foreignAmount;
		/** HUF side in the record currency. */
		@AuraEnabled public Decimal amount;
		@AuraEnabled public String currencyIsoCode;
		@AuraEnabled public Decimal convertedAmount;
		@AuraEnabled public String note;
	}

	/** The trip that is on today, for the cockpit card and the Quick Expense chip. */
	public class ActiveTrip {
		@AuraEnabled public Id id;
		@AuraEnabled public String name;
		@AuraEnabled public Date startDate;
		@AuraEnabled public Date endDate;
		@AuraEnabled public Integer days;
		@AuraEnabled public Integer dayOfTrip;
		/** Tagged expenses so far (all of them, whatever the date), in currencyIsoCode; null when not computed. */
		@AuraEnabled public Decimal spentSoFar;
		@AuraEnabled public String currencyIsoCode;
	}

	/**
	 * Everything the trip page shows, in one call.
	 */
	@AuraEnabled(cacheable=true)
	public static TripSummary getTrip(Id tripId) {
		if (tripId == null) {
			throw newAuraException('No trip selected.');
		}
		try {
			return build(tripId);
		} catch (AuraHandledException e) {
			throw e;
		} catch (Exception e) {
			throw newAuraException(e.getMessage());
		}
	}

	/**
	 * The trip whose dates contain today (the latest start wins), or null. Includes what was spent on it so far.
	 */
	@AuraEnabled(cacheable=true)
	public static ActiveTrip getActiveTrip() {
		try {
			return findActiveTrip(today(), true);
		} catch (Exception e) {
			throw newAuraException(e.getMessage());
		}
	}

	/**
	 * The trip on the given day (latest start, then latest created), or null.
	 * @param withSpent also sum the tagged expenses (two more queries)
	 */
	public static ActiveTrip findActiveTrip(Date day, Boolean withSpent) {
		if (day == null) {
			return null;
		}
		List<Trip__c> trips = [
			SELECT Id, Name, Start_Date__c, End_Date__c
			FROM Trip__c
			WHERE Start_Date__c <= :day AND End_Date__c >= :day
			ORDER BY Start_Date__c DESC, CreatedDate DESC, Id DESC
			LIMIT 1
		];
		if (trips.isEmpty()) {
			return null;
		}
		Trip__c trip = trips[0];
		ActiveTrip active = new ActiveTrip();
		active.id = trip.Id;
		active.name = trip.Name;
		active.startDate = trip.Start_Date__c;
		active.endDate = trip.End_Date__c;
		active.days = trip.Start_Date__c.daysBetween(trip.End_Date__c) + 1;
		active.dayOfTrip = trip.Start_Date__c.daysBetween(day) + 1;
		if (withSpent == true) {
			Rates rates = new Rates();
			active.currencyIsoCode = rates.corporate;
			Decimal spent = 0;
			Id tripId = trip.Id;
			for (Expense__c expense : [
				SELECT Amount__c, CurrencyIsoCode
				FROM Expense__c
				WHERE Trip__c = :tripId
				LIMIT :MAX_EXPENSES
			]) {
				spent += nvl(rates.toCorporate(expense.Amount__c, (String) expense.get('CurrencyIsoCode')));
			}
			active.spentSoFar = spent.setScale(2, System.RoundingMode.HALF_UP);
		}
		return active;
	}

	private static Date today() {
		return todayOverride != null ? todayOverride : Date.today();
	}

	private static TripSummary build(Id tripId) {
		List<Trip__c> trips = [
			SELECT Id, Name, Start_Date__c, End_Date__c, Note__c
			FROM Trip__c
			WHERE Id = :tripId
		];
		if (trips.isEmpty()) {
			throw newAuraException('This trip no longer exists or you cannot see it.');
		}
		TripSummary summary = new TripSummary();
		summary.trip = tripInfo(trips[0], today());
		Rates rates = new Rates();
		summary.currencyIsoCode = rates.corporate;

		addExpenses(summary, tripId, rates, CategoryStyleService.getStyleMap());
		summary.savings = savingsUsed(tripId, rates);

		summary.perDayDays = summary.trip.state == STATE_ACTIVE ? summary.trip.dayOfTrip : summary.trip.days;
		if (summary.perDayDays != null && summary.perDayDays > 0) {
			summary.perDay = (summary.totalCost / summary.perDayDays).setScale(2, System.RoundingMode.HALF_UP);
		}
		return summary;
	}

	@TestVisible
	private static TripInfo tripInfo(Trip__c trip, Date today) {
		TripInfo info = new TripInfo();
		info.id = trip.Id;
		info.name = trip.Name;
		info.startDate = trip.Start_Date__c;
		info.endDate = trip.End_Date__c;
		info.note = String.isBlank(trip.Note__c) ? null : trip.Note__c.trim();
		if (info.startDate == null) {
			info.days = 0;
			info.dayOfTrip = 0;
			info.state = STATE_UPCOMING;
			return info;
		}
		Date endDate = info.endDate == null || info.endDate < info.startDate ? info.startDate : info.endDate;
		info.days = info.startDate.daysBetween(endDate) + 1;
		if (today < info.startDate) {
			info.state = STATE_UPCOMING;
			info.dayOfTrip = 0;
		} else if (today > endDate) {
			info.state = STATE_PAST;
			info.dayOfTrip = info.days;
		} else {
			info.state = STATE_ACTIVE;
			info.isActive = true;
			info.dayOfTrip = info.startDate.daysBetween(today) + 1;
		}
		return info;
	}

	private static void addExpenses(TripSummary summary, Id tripId, Rates rates, Map<String, CategoryStyleService.CategoryStyle> styles) {
		Map<String, CategoryRow> rowByCategory = new Map<String, CategoryRow>();
		Map<Date, DayTotal> dayByDate = new Map<Date, DayTotal>();
		Decimal total = 0;

		for (Expense__c expense : [
			SELECT Id, Name, Amount__c, CurrencyIsoCode, Category__c, Another_name__c, Date_of_Payment__c
			FROM Expense__c
			WHERE Trip__c = :tripId
			ORDER BY Date_of_Payment__c DESC NULLS LAST, CreatedDate DESC, Id DESC
			LIMIT :MAX_EXPENSES
		]) {
			String iso = (String) expense.get('CurrencyIsoCode');
			Decimal amount = nvl(expense.Amount__c);
			Decimal converted = nvl(rates.toCorporate(amount, iso));
			total += converted;
			summary.expenseCount++;

			String key = expense.Category__c == null ? NO_CATEGORY_KEY : expense.Category__c;
			CategoryRow category = rowByCategory.get(key);
			if (category == null) {
				category = newCategoryRow(expense.Category__c, styles);
				rowByCategory.put(key, category);
			}
			category.amount += converted;
			category.count++;

			DayTotal day = dayByDate.get(expense.Date_of_Payment__c);
			if (day == null) {
				day = new DayTotal();
				day.day = expense.Date_of_Payment__c;
				dayByDate.put(expense.Date_of_Payment__c, day);
				summary.days.add(day);
			}
			day.amount += converted;
			day.count++;

			ExpenseRow row = new ExpenseRow();
			row.id = expense.Id;
			row.name = expense.Name;
			row.paymentDate = expense.Date_of_Payment__c;
			row.category = expense.Category__c;
			row.categoryLabel = category.label;
			row.color = category.color;
			row.icon = category.icon;
			row.description = String.isBlank(expense.Another_name__c) ? null : expense.Another_name__c.trim();
			row.title = row.description != null ? row.description : category.label;
			row.amount = amount;
			row.currencyIsoCode = iso;
			row.convertedAmount = converted.setScale(2, System.RoundingMode.HALF_UP);
			row.converted = iso != null && iso != rates.corporate;
			summary.anyConverted = summary.anyConverted || row.converted;
			summary.expenses.add(row);
		}

		summary.totalCost = total.setScale(2, System.RoundingMode.HALF_UP);
		for (DayTotal day : summary.days) {
			day.amount = day.amount.setScale(2, System.RoundingMode.HALF_UP);
		}
		List<CategoryRow> rows = new List<CategoryRow>();
		for (CategoryRow row : rowByCategory.values()) {
			row.amount = row.amount.setScale(2, System.RoundingMode.HALF_UP);
			row.sharePercent = total == 0 ? 0 : (row.amount * 100 / total).setScale(1, System.RoundingMode.HALF_UP);
			rows.add(row);
		}
		sortByAmountDesc(rows);
		summary.categories = rows;
	}

	/**
	 * Tagged savings: sells are what the trip took from the piggy bank, buys (if any) currency bought for it.
	 * Opening balances are never tagged in practice; they would be listed but not summed.
	 */
	private static SavingsUsed savingsUsed(Id tripId, Rates rates) {
		SavingsUsed used = new SavingsUsed();
		Map<String, ForeignTotal> soldByCurrency = new Map<String, ForeignTotal>();
		Map<String, ForeignTotal> boughtByCurrency = new Map<String, ForeignTotal>();
		for (Saving__c saving : [
			SELECT Id, Name, Type__c, Date__c, Foreign_Currency__c, Foreign_Amount__c, Amount__c, CurrencyIsoCode, Note__c
			FROM Saving__c
			WHERE Trip__c = :tripId
			ORDER BY Date__c DESC NULLS LAST, CreatedDate DESC, Id DESC
			LIMIT :MAX_SAVINGS
		]) {
			used.count++;
			String iso = (String) saving.get('CurrencyIsoCode');
			Decimal value = nvl(rates.toCorporate(saving.Amount__c, iso));
			Boolean isSell = saving.Type__c == SAVING_SELL;

			SavingRow row = new SavingRow();
			row.id = saving.Id;
			row.name = saving.Name;
			row.type = saving.Type__c;
			row.isSell = isSell;
			row.savingDate = saving.Date__c;
			row.foreignCurrency = saving.Foreign_Currency__c;
			row.foreignAmount = saving.Foreign_Amount__c;
			row.amount = saving.Amount__c;
			row.currencyIsoCode = iso;
			row.convertedAmount = value.setScale(2, System.RoundingMode.HALF_UP);
			row.note = String.isBlank(saving.Note__c) ? null : saving.Note__c.trim();
			used.items.add(row);

			Map<String, ForeignTotal> target = isSell ? soldByCurrency : (saving.Type__c == SAVING_BUY ? boughtByCurrency : null);
			if (target == null || saving.Foreign_Currency__c == null) {
				continue;
			}
			ForeignTotal foreign = target.get(saving.Foreign_Currency__c);
			if (foreign == null) {
				foreign = new ForeignTotal();
				foreign.currencyCode = saving.Foreign_Currency__c;
				target.put(saving.Foreign_Currency__c, foreign);
			}
			foreign.amount += nvl(saving.Foreign_Amount__c);
			foreign.value += value;
			foreign.count++;
			if (isSell) {
				used.soldValue += value;
			} else {
				used.boughtValue += value;
			}
		}
		used.hasSavings = used.count > 0;
		used.sold = sortedTotals(soldByCurrency.values());
		used.bought = sortedTotals(boughtByCurrency.values());
		used.soldValue = used.soldValue.setScale(2, System.RoundingMode.HALF_UP);
		used.boughtValue = used.boughtValue.setScale(2, System.RoundingMode.HALF_UP);
		return used;
	}

	private static List<ForeignTotal> sortedTotals(List<ForeignTotal> totals) {
		// Insertion sort by value: two currencies at most.
		List<ForeignTotal> rows = new List<ForeignTotal>(totals);
		for (Integer i = 1; i < rows.size(); i++) {
			ForeignTotal current = rows[i];
			Integer j = i - 1;
			while (j >= 0 && rows[j].value < current.value) {
				rows[j + 1] = rows[j];
				j--;
			}
			rows[j + 1] = current;
		}
		for (ForeignTotal row : rows) {
			row.value = row.value.setScale(2, System.RoundingMode.HALF_UP);
		}
		return rows;
	}

	private static CategoryRow newCategoryRow(String category, Map<String, CategoryStyleService.CategoryStyle> styles) {
		CategoryRow row = new CategoryRow();
		row.value = category;
		CategoryStyleService.CategoryStyle style = category == null ? null : styles.get(category);
		if (style != null) {
			row.label = style.label;
			row.color = style.color;
			row.icon = style.icon;
		} else {
			row.label = category == null ? NO_CATEGORY_LABEL : category;
			row.color = FALLBACK_COLOR;
			row.icon = FALLBACK_ICON;
		}
		return row;
	}

	private static void sortByAmountDesc(List<CategoryRow> rows) {
		for (Integer i = 1; i < rows.size(); i++) {
			CategoryRow current = rows[i];
			Integer j = i - 1;
			while (j >= 0 && (rows[j].amount < current.amount || (rows[j].amount == current.amount && rows[j].label > current.label))) {
				rows[j + 1] = rows[j];
				j--;
			}
			rows[j + 1] = current;
		}
	}

	/** Static CurrencyType rates relative to the corporate currency (corporate = 1). */
	@TestVisible
	private class Rates {
		public String corporate;
		private Map<String, Decimal> byIso = new Map<String, Decimal>();

		public Rates() {
			for (CurrencyType ct : [SELECT IsoCode, ConversionRate, IsCorporate FROM CurrencyType]) {
				byIso.put(ct.IsoCode, ct.ConversionRate);
				if (ct.IsCorporate) {
					corporate = ct.IsoCode;
				}
			}
			if (ratesOverride != null) {
				byIso.putAll(ratesOverride);
			}
			if (corporate == null) {
				corporate = UserInfo.getDefaultCurrency();
			}
		}

		/** amount in fromIso -> corporate currency; a missing rate counts as 1. */
		public Decimal toCorporate(Decimal amount, String fromIso) {
			if (amount == null || fromIso == null || fromIso == corporate) {
				return amount;
			}
			Decimal rate = byIso.get(fromIso);
			Decimal corporateRate = byIso.get(corporate);
			if (rate == null || rate == 0) {
				return amount;
			}
			return amount / rate * (corporateRate == null || corporateRate == 0 ? 1 : corporateRate);
		}
	}

	private static Decimal nvl(Decimal value) {
		return value == null ? 0 : value;
	}

	private static AuraHandledException newAuraException(String message) {
		AuraHandledException e = new AuraHandledException(message);
		e.setMessage(message);
		return e;
	}
}
