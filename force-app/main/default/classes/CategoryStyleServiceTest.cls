@IsTest
private class CategoryStyleServiceTest {
	@IsTest
	static void everyActiveCategoryHasAStyle() {
		List<CategoryStyleService.CategoryStyle> styles = CategoryStyleService.getStyles();

		Integer activeValues = 0;
		for (Schema.PicklistEntry entry : Expense__c.Category__c.getDescribe().getPicklistValues()) {
			if (entry.isActive()) {
				activeValues++;
			}
		}
		Assert.areEqual(activeValues, styles.size(), 'One style per active category');

		for (CategoryStyleService.CategoryStyle style : styles) {
			Assert.isTrue(style.color.startsWith('#'), 'Colour is hex: ' + style.color);
			Assert.isTrue(String.isNotBlank(style.icon), 'Icon is set for ' + style.value);
			Assert.isTrue(String.isNotBlank(style.label), 'Label is set for ' + style.value);
		}
	}

	@IsTest
	static void stylesAreSortedByOrder() {
		List<CategoryStyleService.CategoryStyle> styles = CategoryStyleService.getStyles();
		for (Integer i = 1; i < styles.size(); i++) {
			Assert.isTrue(styles[i - 1].sortOrder <= styles[i].sortOrder, 'Sorted at ' + i);
		}
	}

	@IsTest
	static void styleMapIsKeyedByValue() {
		Map<String, CategoryStyleService.CategoryStyle> styleMap = CategoryStyleService.getStyleMap();
		for (String value : styleMap.keySet()) {
			Assert.areEqual(value, styleMap.get(value).value, 'Keyed by API value');
		}
	}

	@IsTest
	static void labelsComeWithoutTheIcon() {
		Assert.areEqual('Groceries', CategoryStyleService.stripIcon('🛒 Groceries', '🛒'), 'Leading icon removed');
		Assert.areEqual('Groceries', CategoryStyleService.stripIcon('Groceries', '🛒'), 'Label without icon unchanged');
		for (CategoryStyleService.CategoryStyle style : CategoryStyleService.getStyles()) {
			Assert.isFalse(style.label.startsWith(style.icon), 'Icon not duplicated in label: ' + style.label);
		}
	}
}
