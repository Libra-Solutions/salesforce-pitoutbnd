global with sharing class XVA_ScheduledBirthdateTask implements Schedulable {
    @TestVisible
    private static Date todayOverride;

    global void execute(SchedulableContext sc) {
        Date runDate = todayOverride != null ? todayOverride : Date.today();
        // Reminders fire one month ahead, so only dates in the following month (December -> January) can match.
        Integer targetMonth = runDate.month() == 12 ? 1 : runDate.month() + 1;
        Integer minDay = runDate.day();

        List<Contact> contactsB = [
            SELECT Id, Birthdate, OwnerId
            FROM Contact
            WHERE Birthdate != null
            AND CALENDAR_MONTH(Birthdate) = :targetMonth
            AND DAY_IN_MONTH(Birthdate) >= :minDay
        ];
        List<Contact> contactsA = [
            SELECT Id, AnniversaryofaFirm__c, OwnerId
            FROM Contact
            WHERE AnniversaryofaFirm__c != null
            AND CALENDAR_MONTH(AnniversaryofaFirm__c) = :targetMonth
            AND DAY_IN_MONTH(AnniversaryofaFirm__c) >= :minDay
        ];

        List<Task> tasksToInsert = new List<Task>();

        for (Contact c : contactsB) {
            if (reminderDate(c.Birthdate, runDate) == runDate) {
                tasksToInsert.add(buildTask(c, runDate, 'Send Birthday Card', 'They have a birthday this month, send them a card.'));
            }
        }

        for (Contact c : contactsA) {
            if (reminderDate(c.AnniversaryofaFirm__c, runDate) == runDate) {
                tasksToInsert.add(buildTask(c, runDate, 'Send Anniversary Card', 'They have an anniversary this month, send them a card.'));
            }
        }

        if (!tasksToInsert.isEmpty()) {
            insert tasksToInsert;
        }
    }

    /**
     * One month before the next occurrence of eventDate on or after runDate's month.
     * The occurrence day is clamped to the month length (Feb 29 -> Feb 28 in non-leap years),
     * and addMonths clamps month-end days (Mar 31 -> Feb 28/29).
     */
    @TestVisible
    private static Date reminderDate(Date eventDate, Date runDate) {
        Integer month = eventDate.month();
        Integer year = month < runDate.month() ? runDate.year() + 1 : runDate.year();
        Integer day = Math.min(eventDate.day(), Date.daysInMonth(year, month));
        return Date.newInstance(year, month, day).addMonths(-1);
    }

    private static Task buildTask(Contact c, Date runDate, String subject, String description) {
        return new Task(
            Subject = subject,
            WhoId = c.Id,
            ActivityDate = runDate,
            Status = 'New',
            oasis_type__c = 'Task',
            oasis_sub_type__c = 'Retention Call',
            OwnerId = c.OwnerId,
            Priority = 'Normal',
            Description = description
        );
    }
}