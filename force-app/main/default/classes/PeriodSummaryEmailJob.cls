/**
 * Emails the running user a summary of the period that just ended when a new period (salary day) is created.
 *
 * AccountingPeriodTriggerHandler.afterInsert calls enqueueForNewestPeriod. A job is enqueued only when one of the
 * inserted periods is now the newest period (ordered like AccountingPeriodService.recalculatePeriodEnds:
 * Date_Period__c, CreatedDate, Id), so backfilling an older period sends nothing. The job then summarises the period
 * right before the new one (PeriodSummaryService) and sends it. Queries and the email run asynchronously so they
 * don't slow down the save.
 *
 * Never throws to the user: enqueue and send failures are logged with System.debug at ERROR.
 * Off when the trigger kill switch (TriggerHandler.isEnabled()) is off or sendingEnabled is false.
 */
public with sharing class PeriodSummaryEmailJob implements Queueable {
	/** Inserts of more periods than this (data loads) send nothing. */
	@TestVisible
	private static final Integer MAX_INSERTED_PERIODS = 5;

	/** Switch for sending; tests turn it off to insert fixtures without enqueueing jobs. */
	@TestVisible
	private static Boolean sendingEnabled = true;

	/** At most one job per transaction. */
	@TestVisible
	private static Boolean enqueuedInTransaction = false;

	/** New-period Ids jobs were enqueued for in this transaction (test visibility). */
	@TestVisible
	private static List<Id> enqueuedForPeriodIds = new List<Id>();

	/** Set by execute(): Limits.getEmailInvocations() right after the send, the summary sent and the last error. */
	@TestVisible
	private static Integer emailInvocationsInJob;
	@TestVisible
	private static PeriodSummaryService.Summary lastSummary;
	@TestVisible
	private static String lastError;

	private final Id newPeriodId;

	public PeriodSummaryEmailJob(Id newPeriodId) {
		this.newPeriodId = newPeriodId;
	}

	public static Boolean isSendingEnabled() {
		return sendingEnabled == true && TriggerHandler.isEnabled();
	}

	/**
	 * After insert: enqueues one job if an inserted period is now the newest one. One SOQL query at most.
	 */
	public static void enqueueForNewestPeriod(Set<Id> insertedPeriodIds) {
		if (insertedPeriodIds == null || insertedPeriodIds.isEmpty() || insertedPeriodIds.size() > MAX_INSERTED_PERIODS) {
			return;
		}
		if (enqueuedInTransaction || !isSendingEnabled() || Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
			return;
		}
		try {
			List<Accounting_for_Expenses_and_Income__c> newest = [
				SELECT Id
				FROM Accounting_for_Expenses_and_Income__c
				WHERE Date_Period__c != NULL
				ORDER BY Date_Period__c DESC, CreatedDate DESC, Id DESC
				LIMIT 1
			];
			if (newest.isEmpty() || !insertedPeriodIds.contains(newest[0].Id)) {
				return;
			}
			System.enqueueJob(new PeriodSummaryEmailJob(newest[0].Id));
			enqueuedInTransaction = true;
			enqueuedForPeriodIds.add(newest[0].Id);
		} catch (Exception e) {
			System.debug(LoggingLevel.ERROR, 'PeriodSummaryEmailJob: could not enqueue: ' + e.getMessage() + '\n' + e.getStackTraceString());
		}
	}

	public void execute(QueueableContext context) {
		try {
			if (!isSendingEnabled()) {
				return;
			}
			Id endedPeriodId = PeriodSummaryService.previousPeriodId(newPeriodId);
			if (endedPeriodId == null) {
				return;
			}
			PeriodSummaryService.Summary summary = PeriodSummaryService.build(endedPeriodId);
			if (summary == null) {
				return;
			}
			lastSummary = summary;
			send(summary);
		} catch (Exception e) {
			logError('could not build the summary for new period ' + newPeriodId + ': ' + e.getMessage() + '\n' + e.getStackTraceString());
		}
	}

	private static void send(PeriodSummaryService.Summary summary) {
		Messaging.SingleEmailMessage message = new Messaging.SingleEmailMessage();
		message.setTargetObjectId(UserInfo.getUserId());
		message.setSaveAsActivity(false);
		message.setSubject(summary.subject);
		message.setHtmlBody(summary.htmlBody);
		message.setPlainTextBody(summary.textBody);
		try {
			for (Messaging.SendEmailResult result : Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ message }, false)) {
				if (!result.isSuccess()) {
					List<String> errors = new List<String>();
					for (Messaging.SendEmailError error : result.getErrors()) {
						errors.add(String.valueOf(error.getStatusCode()) + ': ' + error.getMessage());
					}
					logError('email for ' + summary.periodName + ' not sent: ' + String.join(errors, '; '));
				}
			}
		} catch (Exception e) {
			// E.g. deliverability set to "No access" or the daily email limit reached.
			logError('email for ' + summary.periodName + ' not sent: ' + e.getMessage());
		}
		emailInvocationsInJob = Limits.getEmailInvocations();
	}

	private static void logError(String message) {
		lastError = message;
		System.debug(LoggingLevel.ERROR, 'PeriodSummaryEmailJob: ' + message);
	}
}
