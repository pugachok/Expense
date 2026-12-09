/**
 * Created by Michael on 18.02.2023.
 *
 * Links expenses to the accounting period by Date_of_Payment__c (see AccountingPeriodService).
 * Totals are roll-up summary fields on the period.
 */
public with sharing class ExpenseTriggerHandler extends TriggerHandler {
	public override void beforeInsert(List<SObject> newRecords) {
		AccountingPeriodService.assignPeriods(newRecords, Expense__c.Date_of_Payment__c, Expense__c.Accounting_for_Expenses__c);
	}

	public override void beforeUpdate(List<SObject> oldRecords, List<SObject> newRecords, Map<Id, SObject> oldRecordMap, Map<Id, SObject> newRecordMap) {
		AccountingPeriodService.relinkOnDateChange(newRecords, oldRecordMap, Expense__c.Date_of_Payment__c, Expense__c.Accounting_for_Expenses__c);
	}
}
