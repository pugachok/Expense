/**
 * Colour, icon and order of every active Expense__c.Category__c value, from Expense_Category_Style__mdt.
 * A category without a style record gets a neutral grey and a generic icon, so new picklist values never break the UI.
 */
public with sharing class CategoryStyleService {
	@TestVisible
	private static final String FALLBACK_COLOR = '#94A3B8';
	@TestVisible
	private static final String FALLBACK_ICON = '💸';

	public class CategoryStyle {
		@AuraEnabled public String value;
		@AuraEnabled public String label;
		@AuraEnabled public String color;
		@AuraEnabled public String icon;
		@AuraEnabled public Integer sortOrder;
	}

	/**
	 * Active categories, ordered by Sort_Order__c, then by picklist order for categories without a style.
	 */
	@AuraEnabled(cacheable=true)
	public static List<CategoryStyle> getStyles() {
		Map<String, Expense_Category_Style__mdt> styleByCategory = new Map<String, Expense_Category_Style__mdt>();
		for (Expense_Category_Style__mdt style : Expense_Category_Style__mdt.getAll().values()) {
			if (String.isNotBlank(style.Category__c)) {
				styleByCategory.put(style.Category__c, style);
			}
		}

		List<CategoryStyle> styles = new List<CategoryStyle>();
		Integer picklistIndex = 0;
		for (Schema.PicklistEntry entry : Expense__c.Category__c.getDescribe().getPicklistValues()) {
			picklistIndex++;
			if (!entry.isActive()) {
				continue;
			}
			Expense_Category_Style__mdt record = styleByCategory.get(entry.getValue());
			CategoryStyle style = new CategoryStyle();
			style.value = entry.getValue();
			style.color = record != null && String.isNotBlank(record.Color__c) ? record.Color__c : FALLBACK_COLOR;
			style.icon = record != null && String.isNotBlank(record.Icon__c) ? record.Icon__c : FALLBACK_ICON;
			style.label = stripIcon(entry.getLabel(), style.icon);
			style.sortOrder = record != null && record.Sort_Order__c != null ? record.Sort_Order__c.intValue() : 1000 + picklistIndex;
			styles.add(style);
		}

		sortByOrder(styles);
		return styles;
	}

	/**
	 * Style by category API value, for server-side use (e.g. emails).
	 */
	public static Map<String, CategoryStyle> getStyleMap() {
		Map<String, CategoryStyle> result = new Map<String, CategoryStyle>();
		for (CategoryStyle style : getStyles()) {
			result.put(style.value, style);
		}
		return result;
	}

	/**
	 * Picklist labels carry the emoji too (e.g. '🛒 Groceries') so the standard UI shows it;
	 * components render the icon separately, so it is removed from the label here.
	 */
	@TestVisible
	private static String stripIcon(String label, String icon) {
		if (label != null && String.isNotBlank(icon) && label.startsWith(icon)) {
			return label.substring(icon.length()).trim();
		}
		return label;
	}

	private static void sortByOrder(List<CategoryStyle> styles) {
		// Insertion sort: at most a few dozen categories.
		for (Integer i = 1; i < styles.size(); i++) {
			CategoryStyle current = styles[i];
			Integer j = i - 1;
			while (j >= 0 && styles[j].sortOrder > current.sortOrder) {
				styles[j + 1] = styles[j];
				j--;
			}
			styles[j + 1] = current;
		}
	}
}
