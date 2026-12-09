/**
 * TriggerHandler base class: kill switch and default no-op events.
 */
@IsTest
private class TriggerHandlerTest {
	@IsTest
	static void isEnabledHonoursOverride() {
		TriggerHandler.enabledOverride = false;
		Assert.areEqual(false, TriggerHandler.isEnabled(), 'Override false switches triggers off');

		TriggerHandler.enabledOverride = true;
		Assert.areEqual(true, TriggerHandler.isEnabled(), 'Override true switches triggers on');
	}

	@IsTest
	static void isEnabledReadsCustomMetadata() {
		Org_Specific_Setting__mdt setting = Org_Specific_Setting__mdt.getInstance(TriggerHandler.KILL_SWITCH_NAME);
		Boolean expected = setting == null || setting.Value__c != false;

		Assert.areEqual(expected, TriggerHandler.isEnabled(), 'Kill switch should follow Run_All_Triggers; a missing record means on');
	}

	@IsTest
	static void runOutsideTriggerDoesNothing() {
		TriggerHandler handler = new TriggerHandler();
		handler.run();

		List<SObject> records = new List<SObject>();
		Map<Id, SObject> recordMap = new Map<Id, SObject>();
		handler.beforeInsert(records);
		handler.beforeUpdate(records, records, recordMap, recordMap);
		handler.beforeDelete(records, recordMap);
		handler.afterInsert(records, recordMap);
		handler.afterUpdate(records, records, recordMap, recordMap);
		handler.afterDelete(records, recordMap);
		handler.afterUndelete(records, recordMap);

		Assert.isFalse(Trigger.isExecuting, 'Not in a trigger context');
	}

	@IsTest
	static void dispatchCallsEveryEvent() {
		RecordingHandler handler = new RecordingHandler();
		List<SObject> records = new List<SObject>();
		Map<Id, SObject> recordMap = new Map<Id, SObject>();

		for (System.TriggerOperation operation : System.TriggerOperation.values()) {
			((TriggerHandler) handler).dispatch(operation, records, records, recordMap, recordMap);
		}

		Assert.areEqual(System.TriggerOperation.values().size(), handler.calls.size(), 'Every operation should reach its event method: ' + handler.calls);
	}

	private class RecordingHandler extends TriggerHandler {
		public List<String> calls = new List<String>();

		public override void beforeInsert(List<SObject> newRecords) {
			calls.add('beforeInsert');
		}
		public override void beforeUpdate(List<SObject> oldRecords, List<SObject> newRecords, Map<Id, SObject> oldRecordMap, Map<Id, SObject> newRecordMap) {
			calls.add('beforeUpdate');
		}
		public override void beforeDelete(List<SObject> oldRecords, Map<Id, SObject> oldRecordMap) {
			calls.add('beforeDelete');
		}
		public override void afterInsert(List<SObject> newRecords, Map<Id, SObject> newRecordMap) {
			calls.add('afterInsert');
		}
		public override void afterUpdate(List<SObject> oldRecords, List<SObject> newRecords, Map<Id, SObject> oldRecordMap, Map<Id, SObject> newRecordMap) {
			calls.add('afterUpdate');
		}
		public override void afterDelete(List<SObject> oldRecords, Map<Id, SObject> oldRecordMap) {
			calls.add('afterDelete');
		}
		public override void afterUndelete(List<SObject> newRecords, Map<Id, SObject> newRecordMap) {
			calls.add('afterUndelete');
		}
	}
}
