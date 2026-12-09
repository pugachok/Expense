/**
 * Keeps Period_End__c of all periods in step when a period is created, deleted, restored or its start date changes.
 * Creating the newest period (salary day) also queues the summary email of the period that just ended.
 */
public with sharing class AccountingPeriodTriggerHandler extends TriggerHandler {
	public override void afterInsert(List<SObject> newRecords, Map<Id, SObject> newRecordMap) {
		AccountingPeriodService.recalculatePeriodEnds();
		PeriodSummaryEmailJob.enqueueForNewestPeriod(newRecordMap.keySet());
	}

	public override void afterUpdate(List<SObject> oldRecords, List<SObject> newRecords, Map<Id, SObject> oldRecordMap, Map<Id, SObject> newRecordMap) {
		for (SObject newRecord : newRecords) {
			Accounting_for_Expenses_and_Income__c period = (Accounting_for_Expenses_and_Income__c) newRecord;
			Accounting_for_Expenses_and_Income__c oldPeriod = (Accounting_for_Expenses_and_Income__c) oldRecordMap.get(period.Id);
			if (period.Date_Period__c != oldPeriod.Date_Period__c) {
				AccountingPeriodService.recalculatePeriodEnds();
				return;
			}
		}
	}

	public override void afterDelete(List<SObject> oldRecords, Map<Id, SObject> oldRecordMap) {
		AccountingPeriodService.recalculatePeriodEnds();
	}

	public override void afterUndelete(List<SObject> newRecords, Map<Id, SObject> newRecordMap) {
		AccountingPeriodService.recalculatePeriodEnds();
	}
}
