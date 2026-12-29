global with sharing class XVA_ScheduledBirthdateTask implements Schedulable {
    // Instance state is serialized with the scheduled job, so a test-supplied run date survives System.schedule.
    @TestVisible
    private Date runDateOverride;

    global XVA_ScheduledBirthdateTask() {
    }

    @TestVisible
    private XVA_ScheduledBirthdateTask(Date runDateOverride) {
        this.runDateOverride = runDateOverride;
    }

    global void execute(SchedulableContext sc) {
        Date runDate = runDateOverride != null ? runDateOverride : Date.today();
        // Reminders fire one month ahead, so only dates in the following month (December -> January) can match.
        Integer targetMonth = runDate.month() == 12 ? 1 : runDate.month() + 1;
        Integer minDay = runDate.day();
        Integer maxDay = maxQueryDay(runDate);

        List<Contact> contactsB = [
            SELECT Id, Birthdate, OwnerId
            FROM Contact
            WHERE Birthdate != null
            AND CALENDAR_MONTH(Birthdate) = :targetMonth
            AND DAY_IN_MONTH(Birthdate) >= :minDay
            AND DAY_IN_MONTH(Birthdate) <= :maxDay
        ];
        List<Contact> contactsA = [
            SELECT Id, AnniversaryofaFirm__c, OwnerId
            FROM Contact
            WHERE AnniversaryofaFirm__c != null
            AND CALENDAR_MONTH(AnniversaryofaFirm__c) = :targetMonth
            AND DAY_IN_MONTH(AnniversaryofaFirm__c) >= :minDay
            AND DAY_IN_MONTH(AnniversaryofaFirm__c) <= :maxDay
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
     * Highest day of the following month that can produce a reminder on runDate.
     * Normally only the same day matches. When runDate is the clamp point (the last day that exists in both
     * this month and next month), later days clamp onto it too: Mar 29-31 -> Feb 28, May 31 -> Apr 30,
     * and Feb 29 -> Jan 28 in non-leap years.
     */
    @TestVisible
    private static Integer maxQueryDay(Date runDate) {
        Integer targetYear = runDate.month() == 12 ? runDate.year() + 1 : runDate.year();
        Integer targetMonth = runDate.month() == 12 ? 1 : runDate.month() + 1;
        Integer clampDay = Math.min(
            Date.daysInMonth(runDate.year(), runDate.month()),
            Date.daysInMonth(targetYear, targetMonth)
        );
        return runDate.day() == clampDay ? 31 : runDate.day();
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