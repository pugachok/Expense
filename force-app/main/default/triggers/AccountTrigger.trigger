trigger AccountTrigger on Account (after update) {
    public static Boolean flag = false;
    if (Trigger.isAfter) {
        if (Trigger.isUpdate) {

            Map<Id, Account> oldAccountMap = Trigger.oldMap;
            Map<Id, Account> newAccountMap = Trigger.newMap;
            List<Order> orders = new List<Order>();
            Map<Id, Account> accountMap = new Map<Id, Account>([
                SELECT Id, (
                    SELECT Id
                    FROM Opportunities
                    LIMIT 1
                )
                FROM Account
                WHERE Id IN :newAccountMap.keySet()
            ]);
            for (Id accountId : newAccountMap.keySet()) {
                Account newAccount = newAccountMap.get(accountId);
                Account oldAccount = oldAccountMap.get(accountId);

                if (oldAccount.Phone != newAccount.Phone && String.isNotBlank(newAccount.Phone)) {
                    //TODO

                    orders.add(new Order(
                        OpportunityId = newAccount.Opportunities[0].Id,
                        oldPhone = oldAccount.Phone,
                        newPhone = newAccount.Phone
                    ));
                }
            }

            //insert orders;
            List<Database. SaveResult> saveResults = Database.insert(orders, false);
            for (Database.SaveResult saveResult : saveResults) {
                if (saveResult.isSuccess()) {
                    //...
                }
            }
        }
    }
}