/**
 * Builds the "period summary" email (subject, HTML and plain-text body) for one accounting period,
 * Accounting_for_Expenses_and_Income__c. No DML and no email: PeriodSummaryEmailJob sends what this returns.
 *
 * Amounts are shown in the period's currency, rounded to whole units with a space as thousands separator.
 *
 * Currency notes (multi-currency org, corporate currency HUF):
 * - Total spent is Total_Expenses__c, the platform roll-up: child amounts converted into the period currency at the
 *   current static rates.
 * - Category sums come from an aggregate SOQL SUM(Amount__c) GROUP BY Category__c. With GROUP BY, aggregate results on
 *   currency fields are returned in the org's corporate currency, not in each record's or the period's currency.
 *   Checked on the org: September 2026 (HUF period, 56 HUF expenses + one 47.35 EUR expense) gives
 *   SUM = 1,010,129.20, the EUR row counted as 16,910.71 HUF (47.35 / 0.0028), which matches Total_Expenses__c
 *   (1,010,129.2043). So for HUF periods the category sums match the roll-up as is. For a period in another
 *   currency they are converted here from corporate into the period currency with CurrencyType.ConversionRate,
 *   the same static rates the roll-up uses.
 * - The largest expenses are shown in their own currency but ranked by their value in the period currency.
 * - The previous period's total is converted into this period's currency before comparing.
 *
 * Savings (Saving__c): the savings section shows Net_Savings__c (buys minus sells, period roll-up), its share of the
 * income, the net foreign amounts per currency and Free_Balance__c (income - spent - net savings). 'Opening' rows
 * (money held before tracking started) are not savings of the period and are left out. No section when nothing was
 * saved.
 */
public with sharing class PeriodSummaryService {
	public static final Integer TOP_CATEGORY_COUNT = 5;
	public static final Integer LARGEST_EXPENSE_COUNT = 3;

	private static final String NO_CATEGORY = '(no category)';
	private static final List<String> MONTHS = new List<String>{ 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec' };

	public class Summary {
		public Id periodId;
		public String periodName;
		public String currencyIsoCode;
		public Date startDate;
		public Date endDate;
		public Integer expenseCount = 0;
		public Decimal totalSpent = 0;
		public Decimal income = 0;
		public Decimal balance = 0;
		/** Net_Savings__c: bought minus sold in the period, period currency. */
		public Decimal netSavings = 0;
		/** netSavings / income * 100, one decimal; null without income. */
		public Decimal savedPercent;
		/** Free_Balance__c: income - spent - net savings. */
		public Decimal freeBalance = 0;
		/** Net foreign amount per currency (buys minus sells), non-zero only, by currency code. */
		public List<ForeignLine> foreignSavings = new List<ForeignLine>();
		/** Up to TOP_CATEGORY_COUNT, largest first. */
		public List<CategoryLine> topCategories = new List<CategoryLine>();
		/** null when there is no period before this one. */
		public String previousPeriodName;
		/** Previous period's Total_Expenses__c in this period's currency. */
		public Decimal previousTotalSpent;
		/** (total - previous) / previous * 100, one decimal; null without a previous period or when it spent 0. */
		public Decimal changePercent;
		/** Up to LARGEST_EXPENSE_COUNT, largest first. */
		public List<ExpenseLine> largestExpenses = new List<ExpenseLine>();
		public String subject;
		public String htmlBody;
		public String textBody;
	}

	public class CategoryLine {
		public String category;
		/** In the period currency. */
		public Decimal amount;
		/** Share of totalSpent in %, one decimal. */
		public Decimal sharePercent;
	}

	public class ForeignLine {
		public String currencyCode;
		public Decimal amount = 0;
		/** Some of it was estimated from exchange rates, not entered. */
		public Boolean estimated = false;
	}

	public class ExpenseLine {
		public Decimal amount;
		public String currencyIsoCode;
		public Decimal amountInPeriodCurrency;
		public String category;
		public String description;
		public Date paymentDate;
	}

	/**
	 * The period right before the given one, ordered like AccountingPeriodService.recalculatePeriodEnds
	 * (Date_Period__c, CreatedDate, Id). null if there is none or the period has no start date.
	 */
	public static Id previousPeriodId(Id periodId) {
		if (periodId == null) {
			return null;
		}
		List<Accounting_for_Expenses_and_Income__c> periods = [
			SELECT Id, Date_Period__c
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Id = :periodId
		];
		return periods.isEmpty() ? null : previousPeriodOf(periods[0]);
	}

	/**
	 * @return the summary of the period, or null if it does not exist
	 */
	public static Summary build(Id periodId) {
		if (periodId == null) {
			return null;
		}
		List<Accounting_for_Expenses_and_Income__c> periods = [
			SELECT Id, Name, Date_Period__c, Period_End__c, CurrencyIsoCode, Total_Expenses__c, All_Income__c, Balance__c, Net_Savings__c, Free_Balance__c
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Id = :periodId
		];
		if (periods.isEmpty()) {
			return null;
		}
		Accounting_for_Expenses_and_Income__c period = periods[0];
		Map<String, Decimal> rates = conversionRates();

		Summary summary = new Summary();
		summary.periodId = period.Id;
		summary.periodName = period.Name;
		summary.currencyIsoCode = period.CurrencyIsoCode;
		summary.startDate = period.Date_Period__c;
		summary.endDate = period.Period_End__c;
		summary.totalSpent = nvl(period.Total_Expenses__c);
		summary.income = nvl(period.All_Income__c);
		summary.balance = nvl(period.Balance__c);
		summary.netSavings = nvl(period.Net_Savings__c);
		summary.freeBalance = period.Free_Balance__c != null ? period.Free_Balance__c : summary.income - summary.totalSpent - summary.netSavings;
		if (summary.income != 0) {
			summary.savedPercent = (summary.netSavings / summary.income * 100).setScale(1, System.RoundingMode.HALF_UP);
		}

		addCategories(summary, rates);
		addSavings(summary);
		addExpenses(summary, rates);
		addComparison(summary, period, rates);

		summary.subject = 'Expenses: ' + summary.periodName + ' summary';
		summary.textBody = textBody(summary);
		summary.htmlBody = htmlBody(summary);
		return summary;
	}

	/**
	 * Whole units, space as thousands separator, ISO code appended: 1234567.5 HUF -> '1 234 568 HUF'.
	 * Locale independent on purpose, so the email reads the same for every user locale.
	 */
	public static String formatAmount(Decimal amount, String currencyIsoCode) {
		Decimal rounded = nvl(amount).setScale(0, System.RoundingMode.HALF_UP);
		String digits = String.valueOf(rounded.abs().longValue());
		String grouped = '';
		for (Integer stop = digits.length(); stop > 0; stop -= 3) {
			String chunk = digits.substring(Math.max(0, stop - 3), stop);
			grouped = grouped.length() == 0 ? chunk : chunk + ' ' + grouped;
		}
		String result = (rounded < 0 ? '-' : '') + grouped;
		return String.isBlank(currencyIsoCode) ? result : result + ' ' + currencyIsoCode;
	}

	/** One decimal, '.0' dropped: 83.333 -> '83.3', 20 -> '20'. */
	public static String formatPercent(Decimal value) {
		String result = nvl(value).setScale(1, System.RoundingMode.HALF_UP).toPlainString();
		return result.endsWith('.0') ? result.removeEnd('.0') : result;
	}

	/** 2026-11-26 -> '26 Nov 2026'. Locale independent. */
	public static String formatDate(Date d) {
		return d == null ? 'open' : String.valueOf(d.day()) + ' ' + MONTHS[d.month() - 1] + ' ' + d.year();
	}

	private static Id previousPeriodOf(Accounting_for_Expenses_and_Income__c period) {
		if (period.Date_Period__c == null) {
			return null;
		}
		Date startDate = period.Date_Period__c;
		// Periods sharing the start that were created later come first; LIMIT leaves room for them (bad data only).
		List<Accounting_for_Expenses_and_Income__c> candidates = [
			SELECT Id
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Date_Period__c <= :startDate
			ORDER BY Date_Period__c DESC, CreatedDate DESC, Id DESC
			LIMIT 50
		];
		for (Integer i = 0; i < candidates.size(); i++) {
			if (candidates[i].Id == period.Id) {
				return i + 1 < candidates.size() ? candidates[i + 1].Id : null;
			}
		}
		return null;
	}

	private static void addCategories(Summary summary, Map<String, Decimal> rates) {
		Map<String, String> labels = new Map<String, String>();
		for (Schema.PicklistEntry entry : Expense__c.Category__c.getDescribe().getPicklistValues()) {
			labels.put(entry.getValue(), entry.getLabel());
		}
		Id periodId = summary.periodId;
		Decimal corporateToPeriod = rate(rates, summary.currencyIsoCode);
		// SUM is in the corporate currency (see class comment), hence the conversion.
		for (AggregateResult row : [
			SELECT Category__c category, SUM(Amount__c) total
			FROM Expense__c
			WHERE Accounting_for_Expenses__c = :periodId
			GROUP BY Category__c
			ORDER BY SUM(Amount__c) DESC, Category__c ASC
			LIMIT :TOP_CATEGORY_COUNT
		]) {
			String value = (String) row.get('category');
			CategoryLine line = new CategoryLine();
			line.category = value == null ? NO_CATEGORY : (labels.containsKey(value) ? labels.get(value) : value);
			line.amount = nvl((Decimal) row.get('total')) * corporateToPeriod;
			line.sharePercent = summary.totalSpent == 0 ? 0 : (line.amount / summary.totalSpent * 100).setScale(1, System.RoundingMode.HALF_UP);
			summary.topCategories.add(line);
		}
	}

	private static void addSavings(Summary summary) {
		Id periodId = summary.periodId;
		Map<String, ForeignLine> byCurrency = new Map<String, ForeignLine>();
		for (AggregateResult row : [
			SELECT Type__c savingType, Foreign_Currency__c fx, Foreign_Amount_Estimated__c estimated, SUM(Foreign_Amount__c) foreign
			FROM Saving__c
			WHERE Period__c = :periodId AND Type__c != 'Opening' AND Foreign_Currency__c != NULL
			GROUP BY Type__c, Foreign_Currency__c, Foreign_Amount_Estimated__c
			ORDER BY Foreign_Currency__c
		]) {
			String fx = (String) row.get('fx');
			ForeignLine line = byCurrency.get(fx);
			if (line == null) {
				line = new ForeignLine();
				line.currencyCode = fx;
				byCurrency.put(fx, line);
			}
			Decimal foreign = nvl((Decimal) row.get('foreign'));
			line.amount += (String) row.get('savingType') == 'Sell' ? -foreign : foreign;
			line.estimated = line.estimated || (Boolean) row.get('estimated') == true;
		}
		List<String> codes = new List<String>(byCurrency.keySet());
		codes.sort();
		for (String code : codes) {
			if (byCurrency.get(code).amount != 0) {
				summary.foreignSavings.add(byCurrency.get(code));
			}
		}
	}

	/** true when the period has savings worth a section. */
	private static Boolean hasSavings(Summary s) {
		return s.netSavings != 0 || !s.foreignSavings.isEmpty();
	}

	private static String savedLine(Summary s) {
		String label = s.netSavings < 0 ? 'Taken from savings: ' : 'Saved: ';
		String result = label + formatAmount(s.netSavings.abs(), s.currencyIsoCode);
		if (s.savedPercent != null && s.netSavings > 0) {
			result += ' (' + formatPercent(s.savedPercent) + '% of income)';
		}
		return result;
	}

	/** '1 000 EUR, ≈ 50 USD': ≈ marks amounts estimated from exchange rates. */
	private static String foreignText(Summary s) {
		List<String> parts = new List<String>();
		for (ForeignLine line : s.foreignSavings) {
			parts.add((line.estimated ? '≈ ' : '') + formatAmount(line.amount, line.currencyCode));
		}
		return String.join(parts, ', ');
	}

	private static void addExpenses(Summary summary, Map<String, Decimal> rates) {
		Id periodId = summary.periodId;
		List<ExpenseLine> lines = new List<ExpenseLine>();
		for (Expense__c expense : [
			SELECT Amount__c, CurrencyIsoCode, Category__c, Another_name__c, Date_of_Payment__c
			FROM Expense__c
			WHERE Accounting_for_Expenses__c = :periodId
		]) {
			ExpenseLine line = new ExpenseLine();
			line.amount = nvl(expense.Amount__c);
			line.currencyIsoCode = expense.CurrencyIsoCode;
			line.amountInPeriodCurrency = convert(line.amount, expense.CurrencyIsoCode, summary.currencyIsoCode, rates);
			line.category = expense.Category__c == null ? NO_CATEGORY : expense.Category__c;
			line.description = expense.Another_name__c;
			line.paymentDate = expense.Date_of_Payment__c;
			lines.add(line);
		}
		summary.expenseCount = lines.size();

		// Selection of the largest few: no need to sort everything.
		for (Integer n = 0; n < LARGEST_EXPENSE_COUNT && !lines.isEmpty(); n++) {
			Integer best = 0;
			for (Integer i = 1; i < lines.size(); i++) {
				if (lines[i].amountInPeriodCurrency > lines[best].amountInPeriodCurrency) {
					best = i;
				}
			}
			summary.largestExpenses.add(lines.remove(best));
		}
	}

	private static void addComparison(Summary summary, Accounting_for_Expenses_and_Income__c period, Map<String, Decimal> rates) {
		Id previousId = previousPeriodOf(period);
		if (previousId == null) {
			return;
		}
		Accounting_for_Expenses_and_Income__c previous = [
			SELECT Name, CurrencyIsoCode, Total_Expenses__c
			FROM Accounting_for_Expenses_and_Income__c
			WHERE Id = :previousId
		];
		summary.previousPeriodName = previous.Name;
		summary.previousTotalSpent = convert(nvl(previous.Total_Expenses__c), previous.CurrencyIsoCode, summary.currencyIsoCode, rates);
		if (summary.previousTotalSpent != 0) {
			summary.changePercent = ((summary.totalSpent - summary.previousTotalSpent) / summary.previousTotalSpent * 100).setScale(1, System.RoundingMode.HALF_UP);
		}
	}

	private static String comparisonSentence(Summary s) {
		if (s.previousPeriodName == null) {
			return 'No previous period to compare with.';
		}
		String previous = s.previousPeriodName + ' (' + formatAmount(s.previousTotalSpent, s.currencyIsoCode) + ')';
		if (s.changePercent == null) {
			return 'Nothing was spent in ' + previous + '.';
		}
		if (s.changePercent == 0) {
			return 'Spent the same as in ' + previous + '.';
		}
		return 'Spent ' + formatPercent(s.changePercent.abs()) + '% ' + (s.changePercent > 0 ? 'more' : 'less') + ' than in ' + previous + '.';
	}

	private static String periodLine(Summary s) {
		return formatDate(s.startDate) + ' - ' + formatDate(s.endDate) + ', ' + s.expenseCount + (s.expenseCount == 1 ? ' expense' : ' expenses');
	}

	private static String expenseText(ExpenseLine e) {
		String result = formatAmount(e.amount, e.currencyIsoCode) + ', ' + e.category;
		if (String.isNotBlank(e.description)) {
			result += ', ' + e.description;
		}
		return result + ', ' + formatDate(e.paymentDate);
	}

	private static String textBody(Summary s) {
		String iso = s.currencyIsoCode;
		List<String> lines = new List<String>{
			s.periodName + ' summary',
			periodLine(s),
			'',
			'Spent: ' + formatAmount(s.totalSpent, iso),
			'Income: ' + formatAmount(s.income, iso),
			'Balance: ' + formatAmount(s.balance, iso),
			''
		};
		if (hasSavings(s)) {
			lines.add('Savings:');
			lines.add(savedLine(s));
			if (!s.foreignSavings.isEmpty()) {
				lines.add('In currency: ' + foreignText(s));
			}
			lines.add('Free balance at the end: ' + formatAmount(s.freeBalance, iso));
			lines.add('');
		}
		lines.add(comparisonSentence(s));
		lines.add('');
		if (s.expenseCount == 0) {
			lines.add('No expenses recorded in this period.');
			return String.join(lines, '\n');
		}
		lines.add('Top categories:');
		for (Integer i = 0; i < s.topCategories.size(); i++) {
			CategoryLine c = s.topCategories[i];
			lines.add(String.valueOf(i + 1) + '. ' + c.category + ': ' + formatAmount(c.amount, iso) + ' (' + formatPercent(c.sharePercent) + '%)');
		}
		lines.add('');
		lines.add('Largest expenses:');
		for (Integer i = 0; i < s.largestExpenses.size(); i++) {
			lines.add(String.valueOf(i + 1) + '. ' + expenseText(s.largestExpenses[i]));
		}
		return String.join(lines, '\n');
	}

	private static String htmlBody(Summary s) {
		String iso = s.currencyIsoCode;
		String cell = 'style="padding:4px 12px 4px 0;"';
		String num = 'style="padding:4px 12px 4px 0;text-align:right;white-space:nowrap;"';
		List<String> html = new List<String>{
			'<div style="font-family:Arial,Helvetica,sans-serif;font-size:14px;color:#222;">',
			'<h2 style="margin:0 0 4px 0;">' + esc(s.periodName) + ' summary</h2>',
			'<p style="margin:0 0 12px 0;color:#666;">' + esc(periodLine(s)) + '</p>',
			'<table style="border-collapse:collapse;margin-bottom:12px;">',
			'<tr><td ' + cell + '>Spent</td><td ' + num + '><b>' + esc(formatAmount(s.totalSpent, iso)) + '</b></td></tr>',
			'<tr><td ' + cell + '>Income</td><td ' + num + '>' + esc(formatAmount(s.income, iso)) + '</td></tr>',
			'<tr><td ' + cell + '>Balance</td><td ' + num + '><b style="color:' + (s.balance < 0 ? '#c23934' : '#2e844a') + ';">' + esc(formatAmount(s.balance, iso)) + '</b></td></tr>',
			'</table>'
		};
		if (hasSavings(s)) {
			html.add('<h3 style="margin:16px 0 4px 0;">Savings</h3>');
			html.add('<table style="border-collapse:collapse;margin-bottom:12px;">');
			String savedLabel = s.netSavings < 0 ? 'Taken from savings' : 'Saved';
			String savedShare = s.savedPercent != null && s.netSavings > 0 ? ' <span style="color:#666;">(' + esc(formatPercent(s.savedPercent)) + '% of income)</span>' : '';
			html.add('<tr><td ' + cell + '>' + savedLabel + '</td><td ' + num + '><b style="color:#0284c7;">' + esc(formatAmount(s.netSavings.abs(), iso)) + '</b>' + savedShare + '</td></tr>');
			if (!s.foreignSavings.isEmpty()) {
				html.add('<tr><td ' + cell + '>In currency</td><td ' + num + '>' + esc(foreignText(s)) + '</td></tr>');
			}
			html.add('<tr><td ' + cell + '>Free balance at the end</td><td ' + num + '><b style="color:' + (s.freeBalance < 0 ? '#c23934' : '#2e844a') + ';">' + esc(formatAmount(s.freeBalance, iso)) + '</b></td></tr>');
			html.add('</table>');
		}
		html.add('<p>' + esc(comparisonSentence(s)) + '</p>');
		if (s.expenseCount == 0) {
			html.add('<p>No expenses recorded in this period.</p>');
		} else {
			html.add('<h3 style="margin:16px 0 4px 0;">Top categories</h3>');
			html.add('<table style="border-collapse:collapse;">');
			for (CategoryLine c : s.topCategories) {
				html.add('<tr><td ' + cell + '>' + esc(c.category) + '</td><td ' + num + '>' + esc(formatAmount(c.amount, iso)) + '</td><td ' + num + '>' + esc(formatPercent(c.sharePercent)) + '%</td></tr>');
			}
			html.add('</table>');
			html.add('<h3 style="margin:16px 0 4px 0;">Largest expenses</h3>');
			html.add('<table style="border-collapse:collapse;">');
			for (ExpenseLine e : s.largestExpenses) {
				html.add('<tr><td ' + num + '>' + esc(formatAmount(e.amount, e.currencyIsoCode)) + '</td><td ' + cell + '>' + esc(e.category) + '</td><td ' + cell + '>' + esc(e.description) + '</td><td ' + cell + '>' + esc(formatDate(e.paymentDate)) + '</td></tr>');
			}
			html.add('</table>');
		}
		html.add('</div>');
		return String.join(html, '\n');
	}

	/** Static rates by ISO code, relative to the corporate currency (corporate = 1). */
	private static Map<String, Decimal> conversionRates() {
		Map<String, Decimal> rates = new Map<String, Decimal>();
		for (CurrencyType ct : [SELECT IsoCode, ConversionRate FROM CurrencyType]) {
			rates.put(ct.IsoCode, ct.ConversionRate);
		}
		return rates;
	}

	private static Decimal rate(Map<String, Decimal> rates, String isoCode) {
		Decimal value = isoCode == null ? null : rates.get(isoCode);
		return value == null || value == 0 ? 1 : value;
	}

	private static Decimal convert(Decimal amount, String fromIso, String toIso, Map<String, Decimal> rates) {
		if (fromIso == toIso) {
			return amount;
		}
		return amount / rate(rates, fromIso) * rate(rates, toIso);
	}

	private static Decimal nvl(Decimal value) {
		return value == null ? 0 : value;
	}

	private static String esc(String value) {
		return value == null ? '' : value.escapeHtml4();
	}
}
