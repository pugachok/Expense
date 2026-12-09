/**
 * Base class for trigger handlers.
 *
 * A trigger only calls `new XxxTriggerHandler().run();`. Subclasses override the events they need;
 * every event is a no-op by default.
 *
 * Kill switch: Org_Specific_Setting__mdt record Run_All_Triggers (Value__c). If the record is missing,
 * triggers run.
 */
public virtual with sharing class TriggerHandler {
	@TestVisible
	private static final String KILL_SWITCH_NAME = 'Run_All_Triggers';

	/**
	 * Test-only override of the kill switch. null = read the custom metadata record.
	 */
	@TestVisible
	private static Boolean enabledOverride;

	public static Boolean isEnabled() {
		if (enabledOverride != null) {
			return enabledOverride;
		}
		Org_Specific_Setting__mdt setting = Org_Specific_Setting__mdt.getInstance(KILL_SWITCH_NAME);
		return setting == null || setting.Value__c != false;
	}

	public void run() {
		if (!Trigger.isExecuting || Trigger.operationType == null || !isEnabled()) {
			return;
		}
		dispatch(Trigger.operationType, Trigger.new, Trigger.old, Trigger.newMap, Trigger.oldMap);
	}

	/**
	 * Calls the event method for one trigger operation. Separate from run() so tests can cover every event.
	 */
	@TestVisible
	private void dispatch(System.TriggerOperation operation, List<SObject> newRecords, List<SObject> oldRecords, Map<Id, SObject> newRecordMap, Map<Id, SObject> oldRecordMap) {
		switch on operation {
			when BEFORE_INSERT {
				beforeInsert(newRecords);
			}
			when BEFORE_UPDATE {
				beforeUpdate(oldRecords, newRecords, oldRecordMap, newRecordMap);
			}
			when BEFORE_DELETE {
				beforeDelete(oldRecords, oldRecordMap);
			}
			when AFTER_INSERT {
				afterInsert(newRecords, newRecordMap);
			}
			when AFTER_UPDATE {
				afterUpdate(oldRecords, newRecords, oldRecordMap, newRecordMap);
			}
			when AFTER_DELETE {
				afterDelete(oldRecords, oldRecordMap);
			}
			when AFTER_UNDELETE {
				afterUndelete(newRecords, newRecordMap);
			}
		}
	}

	public virtual void beforeInsert(List<SObject> newRecords) {
	}

	public virtual void beforeUpdate(List<SObject> oldRecords, List<SObject> newRecords, Map<Id, SObject> oldRecordMap, Map<Id, SObject> newRecordMap) {
	}

	public virtual void beforeDelete(List<SObject> oldRecords, Map<Id, SObject> oldRecordMap) {
	}

	public virtual void afterInsert(List<SObject> newRecords, Map<Id, SObject> newRecordMap) {
	}

	public virtual void afterUpdate(List<SObject> oldRecords, List<SObject> newRecords, Map<Id, SObject> oldRecordMap, Map<Id, SObject> newRecordMap) {
	}

	public virtual void afterDelete(List<SObject> oldRecords, Map<Id, SObject> oldRecordMap) {
	}

	public virtual void afterUndelete(List<SObject> newRecords, Map<Id, SObject> newRecordMap) {
	}
}
