# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

Salesforce DX project for a personal expense/income tracker on a Developer Edition org.
- `sfdx-project.json`: name `exp`, namespace `exp_test`, API 63.0, single package dir `force-app`.
- The default target org alias is `exp` (`.sf/config.json`). The org holds real personal finance data, so confirm before running data-changing scripts or deploys.
- Git remote: `git@github.com:pugachok/Expense.git` (public repo, branch `master`). Its 2023 history used the old Metadata API `src/` layout.
- IDE: IntelliJ + Illuminated Cloud (`.idea/`, `.illuminatedCloud/`).

`force-app/main/default` is a near-full retrieve of the org (~4000 files: profiles, layouts, sharing rules, settings, standard value sets, etc.). Almost all of it is stock org metadata. The custom app lives in a handful of places:

- `classes/`, `triggers/`: all Apex.
- Objects:
  - `objects/Accounting_for_Expenses_and_Income__c`
  - `objects/Expense__c`
  - `objects/Income__c`
  - `objects/Org_Specific_Setting__mdt`
- `customMetadata/Org_Specific_Setting.Run_All_Triggers.md-meta.xml`: the trigger kill switch.
- UI: `tabs/`, `flexipages/Expenses_UtilityBar.flexipage-meta.xml`, and the layouts and list views of the objects above.
- `docs/expenses-plan.md`: current refactor plan and rollout order.

LWC: `lwc/quickExpense` is the "Quick Expense" item in the Expenses app utility bar (`flexipages/Expenses_UtilityBar`), backed by `QuickExpenseController`.
- It inserts an expense without a period and lets the trigger link it. This avoids the mandatory master-detail field on the standard form.
- Utility item properties (label, icon, width, ...) in the FlexiPage XML need `<type>decorator</type>`.
- No Jest tests yet (`node_modules` not installed).

## Commands

Salesforce CLI (`sf`) against the `exp` org:

```bash
sf project deploy start --source-dir force-app/main/default/classes/AccountingPeriodService.cls   # deploy specific source
sf project deploy start --dry-run --source-dir <paths> --test-level RunSpecifiedTests --tests <Class>  # validate only
sf project retrieve start --metadata ApexClass:AccountingPeriodService                             # retrieve
sf apex run test --tests ExpenseTriggerHandlerTest --result-format human --synchronous             # one test class
sf apex run test --tests ExpenseTriggerHandlerTest.<method> --synchronous                          # one test method
sf apex run test --test-level RunLocalTests --result-format human --wait 10                        # all local tests
sf apex run --file scripts/apex/<script>.apex                                                      # anonymous Apex
```

Prefer deploying only the files you changed. A deploy of the whole `force-app` pushes thousands of stock metadata files and is slow and fragile. Deleting a local file does not remove it from the org. Deletions need a destructive manifest passed with `--post-destructive-changes`, which only works together with `--manifest` (`sf project generate manifest --source-dir ...`).

Gotchas:
- `--dry-run` cannot validate a Lookup → Master-Detail conversion. Deploy that change on its own first.
- Don't deploy the local full profiles. They date from an August 2025 retrieve and would revert later org changes. For field permissions, deploy a minimal profile containing only the new `fieldPermissions` with `--metadata-dir`.
- `TriggerHandler` needs `TriggerHandlerTest.dispatchCallsEveryEvent` for 75% coverage.

npm scripts (run `npm install` first; `node_modules` is not present):

```bash
npm run lint              # eslint on aura/lwc JS
npm test                  # sfdx-lwc-jest
npm run prettier          # format (includes Apex via prettier-plugin-apex, XML via @prettier/plugin-xml)
npm run prettier:verify
```

`.mcp.json` registers the `@salesforce/mcp` server (`Salesforce-Expenses`) scoped to the `exp` org. It provides deploy, retrieve, SOQL and Apex test tools as an alternative to the CLI.

## Architecture

**Data model.**
- `Accounting_for_Expenses_and_Income__c` is an accounting period. **Periods are not calendar months.**
  - Each period starts on salary day: `Date_Period__c` is the start date.
  - A period lasts until the next period's start. For example, `December 2026` starts on 2026-11-27.
  - The user creates periods by hand.
- `Expense__c` is a master-detail child: `Accounting_for_Expenses__c`, child relationship `Expenses__r`, reparentable.
  - Sharing is `ControlledByParent`.
  - **Deleting a period cascades to its expenses.**
- Totals:
  - `Total_Expenses__c` is a platform roll-up SUM, converted into the period's currency.
  - Income is entered manually in `All_Income__c`.
  - `Balance__c = All_Income__c - Total_Expenses__c`.
  - No Apex computes sums.
- `Period_End__c` is the day before the next period's start (empty for the latest period). `AccountingPeriodTrigger` → `AccountingPeriodService.recalculatePeriodEnds()` recomputes it for all periods on insert, delete, undelete or start-date change. `Is_Current__c` (formula) marks the period that contains today.
- `Expense__c.Another_name__c` is labelled "Description". The API name is historical.
- `Expense__c.Category__c` is a restricted picklist. `Cat` means the pet.
- `Income__c` exists but is unused (0 records). It has a plain lookup and no trigger.
- Known bad data: `Jul 2024` and `Aug 2024` both start on 2024-07-01. Ignore it.

**Savings.** `Saving__c` records foreign currency bought or sold with salary money. It is a master-detail child of the period (`Period__c`, `Savings__r`), auto-linked by `Date__c` via `SavingTriggerHandler` → `AccountingPeriodService`.
- `Foreign_Amount__c` (required) is the main amount in `Foreign_Currency__c` (EUR or USD).
- `Amount__c` is the optional HUF side. When empty, it is estimated from `CurrencyType` rates and `HUF_Amount_Estimated__c` is set; a typed value is kept.
- `Type__c` is Buy, Sell or Opening. Opening is money saved before tracking started: it counts in the piggy bank (holdings and cost basis) but never in a period.
- `Signed_Amount__c` is +Buy, −Sell and 0 for Opening. It rolls up to the period's `Net_Savings__c`, so `Free_Balance__c = All_Income__c − Total_Expenses__c − Net_Savings__c` (money left until payday).
- The goal lives in `Savings_Goal__mdt` record `Default` (500–1000 EUR).
- `Foreign_Amount_Estimated__c` is legacy and always false.

**Trips.** `Trip__c` (Name, `Start_Date__c`, `End_Date__c`, `Note__c`, formula `Is_Active__c`) tags holiday spending through optional lookups `Expense__c.Trip__c` (`Trip_Expenses__r`) and `Saving__c.Trip__c` (`Trip_Savings__r`); deleting a trip only clears the tags.
- Trip cost = tagged expenses, each converted to HUF with `CurrencyType` rates. Currency sold for the trip is a tagged `Saving__c` Sell ("From savings"), so nothing is counted twice.
- `TripController.getTrip(tripId)` feeds `lwc/tripSummary` on `Trip_Record_Page` (the default Trip view on desktop and phone). `getActiveTrip()` returns the trip containing today (latest start wins).
- While a trip is active, Quick Expense shows a "✈ trip" chip (on by default) that sets `Trip__c` via the `tripId` parameter of `createExpense` / `createSaving`, and the cockpit shows a trip card.

**Currency.** The org has multi-currency enabled. Use only the standard `CurrencyIsoCode`. Roll-ups convert child amounts into the period's currency at the current static rates; dated exchange rates (effective dates) are off. Rates (`CurrencyType`) are updated by hand; the last update was 2026-12-10 (EUR 371.06, USD 340.14, GBP 441.11 HUF). The old custom `Currency__c` picklists were removed.

**Trigger framework.**
- `TriggerHandler` is a virtual base class with no-op event methods and a `run()` that dispatches on `Trigger.operationType`.
- Each trigger body is one line, e.g. `new ExpenseTriggerHandler().run();`. A handler overrides only the events it needs.
- Kill switch: `TriggerHandler.isEnabled()` reads `Org_Specific_Setting__mdt.Run_All_Triggers.Value__c`. A missing record means enabled. Tests force it with `TriggerHandler.enabledOverride`.
- To add a trigger for a new object: create a handler that extends `TriggerHandler` and add the events to the trigger's event list.

**Period linking.** `AccountingPeriodService` is called by `ExpenseTriggerHandler` with `Date_of_Payment__c`.
- Rule: an expense belongs to the period with the greatest `Date_Period__c <= Date_of_Payment__c`. When two periods share a start date, the latest created one wins.
- It never creates periods. A date before every period start gets `addError`.
- It is bulk-safe: at most 2 SOQL per call and no DML.
- `assignPeriods` (before insert) links only expenses without a period. An explicitly chosen period is kept.
- `relinkOnDateChange` (before update) relinks when the date changed and the period was not changed in the same update.
- Creating a new period does not move existing expenses (user decision).

Master-detail fields are mandatory on standard Lightning record forms, so auto-linking only kicks in for API, Apex or custom-UI inserts. `Expense_Record_Page` (Dynamic Forms) is the Expense record page.

**UI layer.**
- `lwc/expenseCockpit` is the "Home" tab (`Expenses_Home` app page, the first tab of the Expenses app).
  - It shows the period hero with a ring, the pace chart, categories, recent expenses and ‹ › navigation between periods.
  - Data comes from `ExpenseCockpitController.getCockpit(periodId)`, with null meaning the current period.
  - Child components: `expenseCockpitRing`, `expenseCockpitChart`, `expenseCockpitAmount` and `expenseCockpitFormat` (formatting helpers).
- `lwc/quickExpense` is the banking-app style form: amount hero, category tiles and "Frequent" chips from `QuickExpenseController.getQuickPicks()`.
- `lwc/expenseTrends` is the "Trends" tab (`Expenses_Trends` app page), backed by `ExpenseTrendsController.getTrends(periodCount)` (6/12/24 periods, 3 SOQL).
  - It shows KPIs (average per period, most expensive period, year over year), stacked bars per period (top 6 categories + Other) and a category table with trend and sparkline. Tapping a category charts it alone.
  - Averages, trends and year over year use complete periods only; the running period is shown but flagged `isCurrent`. Year over year needs 24 complete periods.
  - Periods whose end is before their start (the Jul/Aug 2024 duplicate) are skipped. Amounts in other currencies are converted with `CurrencyType` rates.
- Shared look: the CSS-only module `lwc/expenseTheme`. Import it with `@import 'c/expenseTheme';` and use its `--xp-*` tokens and `.xp-*` classes.
- Category colour and emoji: `Expense_Category_Style__mdt` → `CategoryStyleService.getStyles()`. Picklist labels stay plain, and a category without a style record gets a grey fallback.
- After saving, the form publishes on the `ExpenseEvents__c` message channel (`expenseCreated` / `periodCreated`), and the cockpit refreshes on it.
- Money is formatted with `Intl.NumberFormat` in the user's locale (pl_PL), with no decimals for HUF.
- `Expense__c.Another_name__c` is Text(20).

**Quick Expense extras.** `QuickExpenseController.getFormData` also returns:
- `comparison`: spent so far versus the previous period on the same day, using aggregate SUMs in the corporate currency;
- `newPeriodDefaults`: the suggested name is the month of start date + 15 days, and income and currency are copied from the latest period.

`createPeriod` rejects a duplicate `Date_Period__c`.

**Period summary email.** When a period is inserted and it is the newest one, `AccountingPeriodTriggerHandler.afterInsert` → `PeriodSummaryEmailJob` (Queueable) emails the running user a summary of the period before it. `PeriodSummaryService.build` produces the content:
- totals;
- top 5 categories;
- change versus the period before;
- the 3 largest expenses.

Details:
- Inserting an older (backfill) period, or more than 5 periods at once, sends nothing.
- In tests, set `PeriodSummaryEmailJob.sendingEnabled = false` to switch sending off.
- GROUP BY currency sums come back in the corporate currency (HUF). The service converts them for periods in other currencies.

**Reports and dashboards.**
- In master-detail, `Expense__c` has no standalone report type. Report on it through `CustomEntityCustomEntity$Accounting_for_Expenses_and_Income__c$Expense__c` ("Periods with Expenses").
- The user's old private reports on `CustomEntity$Expense__c` became obsolete with the master-detail switch.
- Versioned replacements live in folder `reports/Expenses`:
  - `Current_Period_Expenses`, filtered on `Is_Current__c`;
  - `Expenses_by_Period`;
  - `Period_Balance`.
- Dashboard: `dashboards/Expenses_Dashboards/Expenses_Overview`, which runs as the logged-in user.
- Report column API names come from `GET /services/data/v63.0/analytics/reportTypes/<type>`.
