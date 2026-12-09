/**
 * Created by Michael on 18.02.2023.
 */
trigger ExpenseTrigger on Expense__c (before insert, before update) {
	new ExpenseTriggerHandler().run();
}
