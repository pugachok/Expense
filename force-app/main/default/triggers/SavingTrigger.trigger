trigger SavingTrigger on Saving__c (before insert, before update) {
	new SavingTriggerHandler().run();
}
