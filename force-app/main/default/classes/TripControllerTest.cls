/**
 * TripController: trip cost, categories, savings used and the active trip. Today is fixed at 2026-12-09.
 * Rates are overridden: 400 per EUR, 320 per USD (corporate currency = 1).
 *
 * Fixture: period December 2026 (from 2026-11-27); trip "Vienna" 2026-12-08..2026-12-10 (3 days, active today) with
 * a 100 EUR hotel (= 40 000), 12 000 + 8 000 groceries, a tagged Sell of 200 EUR (80 000) and a tagged Buy of 50 USD
 * (16 000); one untagged expense and one untagged sell that must not count.
 */
@IsTest
private class TripControllerTest {
	private static final String ISO = UserInfo.getDefaultCurrency();
	private static final Date TODAY = Date.newInstance(2026, 12, 9);

	@TestSetup
	static void setup() {
		TriggerHandler.enabledOverride = true;
		PeriodSummaryEmailJob.sendingEnabled = false;
		insert new Accounting_for_Expenses_and_Income__c(
			Name = 'December 2026',
			Date_Period__c = Date.newInstance(2026, 11, 27),
			All_Income__c = 900000,
			CurrencyIsoCode = ISO
		);
		Trip__c vienna = new Trip__c(Name = 'Vienna', Start_Date__c = Date.newInstance(2026, 12, 8), End_Date__c = Date.newInstance(2026, 12, 10), Note__c = ' Xmas market ');
		Trip__c lisbon = new Trip__c(Name = 'Lisbon', Start_Date__c = Date.newInstance(2026, 6, 1), End_Date__c = Date.newInstance(2026, 6, 7));
		insert new List<Trip__c>{ vienna, lisbon };

		Expense__c hotel = newExpense(vienna.Id, 100, 'Other', 'Hotel', Date.newInstance(2026, 12, 8));
		hotel.CurrencyIsoCode = 'EUR';
		insert new List<Expense__c>{
			hotel,
			newExpense(vienna.Id, 12000, 'Groceries', 'Billa', Date.newInstance(2026, 12, 9)),
			newExpense(vienna.Id, 8000, 'Groceries', null, Date.newInstance(2026, 12, 9)),
			newExpense(null, 5000, 'Groceries', 'At home', Date.newInstance(2026, 12, 2))
		};
		insert new List<Saving__c>{
			newSaving(vienna.Id, 'Sell', 80000, 'EUR', 200, Date.newInstance(2026, 12, 7)),
			newSaving(vienna.Id, 'Buy', 16000, 'USD', 50, Date.newInstance(2026, 12, 1)),
			newSaving(null, 'Sell', 40000, 'EUR', 100, Date.newInstance(2026, 12, 3))
		};
	}

	private static Expense__c newExpense(Id tripId, Decimal amount, String category, String description, Date paymentDate) {
		return new Expense__c(
			Trip__c = tripId,
			Amount__c = amount,
			Category__c = category,
			Another_name__c = description,
			Date_of_Payment__c = paymentDate,
			CurrencyIsoCode = ISO
		);
	}

	private static Saving__c newSaving(Id tripId, String type, Decimal amount, String fx, Decimal foreignAmount, Date savingDate) {
		return new Saving__c(
			Trip__c = tripId,
			Type__c = type,
			Amount__c = amount,
			Foreign_Currency__c = fx,
			Foreign_Amount__c = foreignAmount,
			Date__c = savingDate,
			CurrencyIsoCode = ISO
		);
	}

	private static void fixRates() {
		TripController.todayOverride = TODAY;
		TripController.ratesOverride = new Map<String, Decimal>{ ISO => 1, 'EUR' => 0.0025, 'USD' => 0.003125 };
	}

	private static Id tripId(String name) {
		return [SELECT Id FROM Trip__c WHERE Name = :name].Id;
	}

	@IsTest
	static void getTripSumsTaggedExpensesInCorporateCurrency() {
		fixRates();

		TripController.TripSummary summary = TripController.getTrip(tripId('Vienna'));

		Assert.areEqual('Vienna', summary.trip.name, 'Trip name');
		Assert.areEqual('Xmas market', summary.trip.note, 'Note trimmed');
		Assert.areEqual(3, summary.trip.days, 'Inclusive days');
		Assert.areEqual(TripController.STATE_ACTIVE, summary.trip.state, 'On today');
		Assert.isTrue(summary.trip.isActive, 'Active flag');
		Assert.areEqual(2, summary.trip.dayOfTrip, 'Day 2 of 3');
		Assert.areEqual(3, summary.expenseCount, 'Untagged expense not counted');
		Assert.areEqual(60000, summary.totalCost.intValue(), '100 EUR at 400 + 20 000');
		Assert.areEqual(2, summary.perDayDays, 'Active trip: per day over the days so far');
		Assert.areEqual(30000, summary.perDay.intValue(), 'Per day');
		Assert.isTrue(summary.anyConverted, 'One expense converted from EUR');

		Assert.areEqual(2, summary.categories.size(), 'Two categories');
		Assert.areEqual('Other', summary.categories[0].value, 'Largest first');
		Assert.areEqual(40000, summary.categories[0].amount.intValue(), 'Converted category amount');
		Assert.areEqual(20000, summary.categories[1].amount.intValue(), 'Groceries');
		Assert.areEqual(2, summary.categories[1].count, 'Two grocery expenses');
		Assert.isNotNull(summary.categories[0].color, 'Colour from the style service or fallback');
		Assert.areEqual(66.7, summary.categories[0].sharePercent, 'Share of the trip');

		Assert.areEqual(2, summary.days.size(), 'Two payment days');
		Assert.areEqual(Date.newInstance(2026, 12, 9), summary.days[0].day, 'Newest day first');
		Assert.areEqual(20000, summary.days[0].amount.intValue(), 'Day total');

		Assert.areEqual(3, summary.expenses.size(), 'Expense rows');
		TripController.ExpenseRow hotel;
		for (TripController.ExpenseRow row : summary.expenses) {
			if (row.description == 'Hotel') {
				hotel = row;
			}
			if (row.description == null) {
				Assert.areEqual(row.categoryLabel, row.title, 'Title falls back to the category');
			}
		}
		Assert.areEqual(100, hotel.amount, 'Own amount');
		Assert.areEqual('EUR', hotel.currencyIsoCode, 'Own currency');
		Assert.areEqual(40000, hotel.convertedAmount.intValue(), 'Converted amount');
		Assert.isTrue(hotel.converted, 'Converted flag');
	}

	@IsTest
	static void getTripListsSavingsUsed() {
		fixRates();

		TripController.SavingsUsed savings = TripController.getTrip(tripId('Vienna')).savings;

		Assert.isTrue(savings.hasSavings, 'Tagged savings');
		Assert.areEqual(2, savings.count, 'Untagged sell not counted');
		Assert.areEqual(1, savings.sold.size(), 'Sold per currency');
		Assert.areEqual('EUR', savings.sold[0].currencyCode, 'Sold currency');
		Assert.areEqual(200, savings.sold[0].amount, 'Sold foreign amount');
		Assert.areEqual(80000, savings.sold[0].value.intValue(), 'Sold HUF side');
		Assert.areEqual(80000, savings.soldValue.intValue(), 'Total from savings');
		Assert.areEqual(1, savings.bought.size(), 'Bought per currency');
		Assert.areEqual(50, savings.bought[0].amount, 'Bought amount');
		Assert.areEqual(16000, savings.boughtValue.intValue(), 'Bought HUF side');
		Assert.areEqual(2, savings.items.size(), 'Saving rows');
		Assert.isTrue(savings.items[0].isSell, 'Newest first: the sell on Dec 7');
	}

	@IsTest
	static void getTripWithoutExpensesAndPastState() {
		fixRates();

		TripController.TripSummary summary = TripController.getTrip(tripId('Lisbon'));

		Assert.areEqual(TripController.STATE_PAST, summary.trip.state, 'Ended');
		Assert.areEqual(7, summary.trip.dayOfTrip, 'Past trip: all days');
		Assert.areEqual(0, summary.totalCost.intValue(), 'Nothing spent');
		Assert.areEqual(0, summary.perDay.intValue(), 'No per day');
		Assert.areEqual(7, summary.perDayDays, 'Whole trip');
		Assert.isTrue(summary.categories.isEmpty(), 'No categories');
		Assert.isFalse(summary.savings.hasSavings, 'No savings');
	}

	@IsTest
	static void tripInfoUpcoming() {
		Trip__c trip = new Trip__c(Name = 'Later', Start_Date__c = TODAY.addDays(5), End_Date__c = TODAY.addDays(6));
		TripController.TripInfo info = TripController.tripInfo(trip, TODAY);
		Assert.areEqual(TripController.STATE_UPCOMING, info.state, 'Not started');
		Assert.areEqual(0, info.dayOfTrip, 'Day 0');
		Assert.areEqual(2, info.days, 'Two days');
	}

	@IsTest
	static void getTripErrors() {
		Id missing = tripId('Lisbon');
		delete new Trip__c(Id = missing);
		for (Id candidate : new List<Id>{ null, missing }) {
			try {
				TripController.getTrip(candidate);
				Assert.fail('Expected an error for ' + candidate);
			} catch (AuraHandledException e) {
				Assert.isFalse(String.isBlank(e.getMessage()), 'Readable message');
			}
		}
	}

	@IsTest
	static void getActiveTripReturnsTripOnToday() {
		fixRates();

		TripController.ActiveTrip active = TripController.getActiveTrip();

		Assert.isNotNull(active, 'Vienna is on');
		Assert.areEqual('Vienna', active.name, 'Name');
		Assert.areEqual(3, active.days, 'Days');
		Assert.areEqual(2, active.dayOfTrip, 'Day of trip');
		Assert.areEqual(60000, active.spentSoFar.intValue(), 'Spent so far, converted');
		Assert.areEqual(ISO, active.currencyIsoCode, 'Corporate currency');
	}

	@IsTest
	static void getActiveTripLatestStartWins() {
		fixRates();
		insert new Trip__c(Name = 'Weekend', Start_Date__c = TODAY, End_Date__c = TODAY.addDays(1));

		TripController.ActiveTrip active = TripController.getActiveTrip();
		Assert.areEqual('Weekend', active.name, 'Overlapping trips: the latest start wins');
		Assert.areEqual(0, active.spentSoFar.intValue(), 'Nothing tagged yet');

		TripController.ActiveTrip light = TripController.findActiveTrip(TODAY, false);
		Assert.isNull(light.spentSoFar, 'Light variant skips the sum');
	}

	@IsTest
	static void getActiveTripNoneToday() {
		TripController.todayOverride = Date.newInstance(2026, 8, 1);
		Assert.isNull(TripController.getActiveTrip(), 'No trip on that day');
		Assert.isNull(TripController.findActiveTrip(null, true), 'No date, no trip');
	}

	@IsTest
	static void validationRuleRejectsEndBeforeStart() {
		try {
			insert new Trip__c(Name = 'Backwards', Start_Date__c = TODAY, End_Date__c = TODAY.addDays(-1));
			Assert.fail('Expected a validation error');
		} catch (DmlException e) {
			Assert.isTrue(e.getMessage().contains('end date'), 'Validation message: ' + e.getMessage());
		}
	}

	@IsTest
	static void deletingTripClearsTags() {
		Id vienna = tripId('Vienna');
		delete new Trip__c(Id = vienna);
		Assert.areEqual(0, [SELECT COUNT() FROM Expense__c WHERE Trip__c != NULL], 'Expenses kept, tag cleared');
		Assert.areEqual(4, [SELECT COUNT() FROM Expense__c], 'No expense deleted');
		Assert.areEqual(3, [SELECT COUNT() FROM Saving__c], 'No saving deleted');
	}
}
