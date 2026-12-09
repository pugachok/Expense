/**
 * Links records (today only Expense__c) to an accounting period, Accounting_for_Expenses_and_Income__c.
 *
 * Periods are not calendar months. Each one starts on salary day: Date_Period__c is the period start, and a period
 * lasts until the next period's start. The period for a date is the one with the greatest Date_Period__c <= date.
 * If several periods share that start, the latest created one wins
 * (ORDER BY Date_Period__c DESC, CreatedDate DESC, Id DESC).
 *
 * Periods are created by hand. This service never creates one: a record whose date is before every period start
 * gets an addError instead.
 *
 * Bulk-safe: at most 2 SOQL queries per call and no DML, no matter how many records or periods are involved.
 * Records with a null date are skipped.
 */
public with sharing class AccountingPeriodService {
	/**
	 * Before insert: links every record that has no period yet. A period chosen explicitly is kept as is.
	 */
	public static void assignPeriods(List<SObject> records, Schema.SObjectField dateField, Schema.SObjectField periodField) {
		if (records == null || records.isEmpty()) {
			return;
		}

		List<SObject> recordsToLink = new List<SObject>();
		for (SObject record : records) {
			if (record.get(dateField) != null && record.get(periodField) == null) {
				recordsToLink.add(record);
			}
		}
		linkToPeriods(recordsToLink, dateField, periodField);
	}

	/**
	 * Before update: relinks a record when its date changed and its period was not changed in the same update.
	 * Any date change counts; the record only moves when the rule gives a different period.
	 * A period changed explicitly by the user is kept. A record left without a period is linked as on insert.
	 */
	public static void relinkOnDateChange(List<SObject> newRecords, Map<Id, SObject> oldRecordMap, Schema.SObjectField dateField, Schema.SObjectField periodField) {
		if (newRecords == null || newRecords.isEmpty()) {
			return;
		}

		List<SObject> recordsToLink = new List<SObject>();
		for (SObject newRecord : newRecords) {
			Date newDate = (Date) newRecord.get(dateField);
			if (newDate == null) {
				continue;
			}

			Id newPeriodId = (Id) newRecord.get(periodField);
			if (newPeriodId == null) {
				recordsToLink.add(newRecord);
				continue;
			}

			SObject oldRecord = oldRecordMap == null ? null : oldRecordMap.get(newRecord.Id);
			if (oldRecord == null) {
				continue;
			}

			Boolean dateChanged = newDate != (Date) oldRecord.get(dateField);
			Boolean periodChanged = newPeriodId != (Id) oldRecord.get(periodField);
			if (dateChanged && !periodChanged) {
				recordsToLink.add(newRecord);
			}
		}
		linkToPeriods(recordsToLink, dateField, periodField);
	}

	/**
	 * @param dates dates to resolve; nulls are ignored
	 * @return period Id by date. A date with no period starting on or before it is not in the map.
	 */
	public static Map<Date, Id> findPeriodIds(Set<Date> dates) {
		Map<Date, Id> periodIdByDate = new Map<Date, Id>();
		if (dates == null || dates.isEmpty()) {
			return periodIdByDate;
		}

		Date minDate;
		Date maxDate;
		for (Date d : dates) {
			if (d == null) {
				continue;
			}
			if (minDate == null || d < minDate) {
				minDate = d;
			}
			if (maxDate == null || d > maxDate) {
				maxDate = d;
			}
		}
		if (minDate == null) {
			return periodIdByDate;
		}

		// Period starts in ascending order, one entry per start date, and the chosen period Id for each.
		List<Date> starts = new List<Date>();
		List<Id> periodIds = new List<Id>();

		// Query 1: the period that covers minDate.
		Date lowerBound = minDate;
		List<Accounting_for_Expenses_and_Income__c> floorPeriods = [
			SELECT Id, Date_Period__c
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Date_Period__c <= :minDate
			ORDER BY Date_Period__c DESC, CreatedDate DESC, Id DESC
			LIMIT 1
		];
		if (!floorPeriods.isEmpty()) {
			starts.add(floorPeriods[0].Date_Period__c);
			periodIds.add(floorPeriods[0].Id);
			lowerBound = floorPeriods[0].Date_Period__c;
		}

		// Query 2: every period that starts after it (or after minDate if none covers it), up to maxDate.
		// Nothing can start in (lowerBound, minDate], so the query is skipped when all dates are the same.
		if (minDate < maxDate) {
			for (Accounting_for_Expenses_and_Income__c period : [
				SELECT Id, Date_Period__c
				FROM Accounting_for_Expenses_and_Income__c
				WHERE Date_Period__c > :lowerBound
				AND Date_Period__c <= :maxDate
				ORDER BY Date_Period__c ASC, CreatedDate ASC, Id ASC
			]) {
				Integer lastIndex = starts.size() - 1;
				if (lastIndex >= 0 && starts[lastIndex] == period.Date_Period__c) {
					// Same start: ascending order means this one was created later, so it wins.
					periodIds[lastIndex] = period.Id;
				} else {
					starts.add(period.Date_Period__c);
					periodIds.add(period.Id);
				}
			}
		}

		for (Date d : dates) {
			if (d == null) {
				continue;
			}
			Integer index = floorIndex(starts, d);
			if (index >= 0) {
				periodIdByDate.put(d, periodIds[index]);
			}
		}
		return periodIdByDate;
	}

	/**
	 * Sets Period_End__c on every period: the day before the next period starts, empty for the latest one.
	 * Periods are ordered like the linking rule (Date_Period__c, CreatedDate, Id), so of two periods that share a start
	 * the earlier-created one ends the day before that start. Periods without Date_Period__c get no end.
	 * Only periods whose end actually changes are updated.
	 */
	public static void recalculatePeriodEnds() {
		List<Accounting_for_Expenses_and_Income__c> periods = [
			SELECT Id, Date_Period__c, Period_End__c
			FROM Accounting_for_Expenses_and_Income__c
			ORDER BY Date_Period__c ASC NULLS LAST, CreatedDate ASC, Id ASC
		];

		List<Accounting_for_Expenses_and_Income__c> periodsToUpdate = new List<Accounting_for_Expenses_and_Income__c>();
		for (Integer i = 0; i < periods.size(); i++) {
			Accounting_for_Expenses_and_Income__c period = periods[i];
			Date periodEnd = null;
			if (period.Date_Period__c != null && i + 1 < periods.size() && periods[i + 1].Date_Period__c != null) {
				periodEnd = periods[i + 1].Date_Period__c.addDays(-1);
			}
			if (period.Period_End__c != periodEnd) {
				periodsToUpdate.add(new Accounting_for_Expenses_and_Income__c(Id = period.Id, Period_End__c = periodEnd));
			}
		}
		update periodsToUpdate;
	}

	/**
	 * Error added to a record whose date is before every period start, e.g.
	 * 'No accounting period starts on or before 2023-01-05. Create the period first.'
	 */
	public static String noPeriodMessage(Date recordDate) {
		return 'No accounting period starts on or before ' + String.valueOf(recordDate) + '. Create the period first.';
	}

	private static void linkToPeriods(List<SObject> records, Schema.SObjectField dateField, Schema.SObjectField periodField) {
		if (records.isEmpty()) {
			return;
		}

		Set<Date> dates = new Set<Date>();
		for (SObject record : records) {
			dates.add((Date) record.get(dateField));
		}

		Map<Date, Id> periodIdByDate = findPeriodIds(dates);
		for (SObject record : records) {
			Date recordDate = (Date) record.get(dateField);
			Id periodId = periodIdByDate.get(recordDate);
			if (periodId == null) {
				record.addError(noPeriodMessage(recordDate));
			} else if (periodId != (Id) record.get(periodField)) {
				record.put(periodField, periodId);
			}
		}
	}

	/**
	 * @param sortedStarts ascending, no duplicates
	 * @return index of the greatest start <= d, or -1 if every start is after d
	 */
	@TestVisible
	private static Integer floorIndex(List<Date> sortedStarts, Date d) {
		Integer low = 0;
		Integer high = sortedStarts.size() - 1;
		Integer found = -1;
		while (low <= high) {
			Integer mid = (low + high) / 2;
			if (sortedStarts[mid] <= d) {
				found = mid;
				low = mid + 1;
			} else {
				high = mid - 1;
			}
		}
		return found;
	}
}
