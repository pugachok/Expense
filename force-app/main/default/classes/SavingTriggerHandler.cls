/**
 * Saving__c: links each saving to its period by Date__c (same rule as expenses, see AccountingPeriodService).
 *
 * The main amount is Foreign_Amount__c in Foreign_Currency__c (the money is held in that currency).
 * Amount__c is the HUF side (paid for a Buy, received for a Sell); when left empty it is estimated from the
 * current exchange rates (CurrencyType) and HUF_Amount_Estimated__c is set. An estimate follows later changes of
 * the currency amount; a value typed by the user is kept.
 */
public with sharing class SavingTriggerHandler extends TriggerHandler {
	public override void beforeInsert(List<SObject> newRecords) {
		AccountingPeriodService.assignPeriods(newRecords, Saving__c.Date__c, Saving__c.Period__c);
		List<Saving__c> toEstimate = new List<Saving__c>();
		for (SObject record : newRecords) {
			Saving__c saving = (Saving__c) record;
			if (saving.Amount__c == null) {
				toEstimate.add(saving);
			} else {
				saving.HUF_Amount_Estimated__c = false;
			}
		}
		estimateHufAmounts(toEstimate);
	}

	public override void beforeUpdate(List<SObject> oldRecords, List<SObject> newRecords, Map<Id, SObject> oldRecordMap, Map<Id, SObject> newRecordMap) {
		AccountingPeriodService.relinkOnDateChange(newRecords, oldRecordMap, Saving__c.Date__c, Saving__c.Period__c);
		List<Saving__c> toEstimate = new List<Saving__c>();
		for (SObject record : newRecords) {
			Saving__c saving = (Saving__c) record;
			Saving__c old = (Saving__c) oldRecordMap.get(saving.Id);
			Boolean hufEdited = saving.Amount__c != old.Amount__c;
			if (hufEdited && saving.Amount__c != null) {
				saving.HUF_Amount_Estimated__c = false;
				continue;
			}
			Boolean inputsChanged = saving.Foreign_Amount__c != old.Foreign_Amount__c
				|| saving.Foreign_Currency__c != old.Foreign_Currency__c
				|| saving.get('CurrencyIsoCode') != old.get('CurrencyIsoCode');
			if (saving.Amount__c == null || (saving.HUF_Amount_Estimated__c && inputsChanged)) {
				toEstimate.add(saving);
			}
		}
		estimateHufAmounts(toEstimate);
	}

	/**
	 * HUF side = currency amount converted with the org's current rates. CurrencyType rates are relative to the
	 * corporate currency: amountInCorporate = foreign / rate(foreign); in the record currency * rate(recordCurrency).
	 */
	@TestVisible
	private static void estimateHufAmounts(List<Saving__c> savings) {
		if (savings.isEmpty()) {
			return;
		}
		Map<String, Decimal> rateByIso = new Map<String, Decimal>();
		for (CurrencyType currencyType : [SELECT IsoCode, ConversionRate FROM CurrencyType WHERE IsActive = TRUE]) {
			rateByIso.put(currencyType.IsoCode, currencyType.ConversionRate);
		}
		for (Saving__c saving : savings) {
			String recordIso = (String) saving.get('CurrencyIsoCode');
			if (String.isBlank(recordIso)) {
				recordIso = UserInfo.getDefaultCurrency();
			}
			Decimal recordRate = rateByIso.get(recordIso);
			Decimal foreignRate = rateByIso.get(saving.Foreign_Currency__c);
			if (saving.Foreign_Amount__c == null || recordRate == null || foreignRate == null || foreignRate == 0) {
				continue;
			}
			saving.Amount__c = (saving.Foreign_Amount__c / foreignRate * recordRate).setScale(2, RoundingMode.HALF_UP);
			saving.HUF_Amount_Estimated__c = true;
		}
	}
}
