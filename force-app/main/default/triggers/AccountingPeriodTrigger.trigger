trigger AccountingPeriodTrigger on Accounting_for_Expenses_and_Income__c (after insert, after update, after delete, after undelete) {
	new AccountingPeriodTriggerHandler().run();
}
