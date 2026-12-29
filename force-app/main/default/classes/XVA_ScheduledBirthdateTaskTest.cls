@isTest
private class XVA_ScheduledBirthdateTaskTest {
    private static final String BIRTHDAY = 'Send Birthday Card';
    private static final String ANNIVERSARY = 'Send Anniversary Card';

    private static Contact newContact(String lastName, Date birthdate, Date anniversary) {
        return new Contact(
            FirstName = 'Test',
            LastName = lastName,
            Birthdate = birthdate,
            AnniversaryofaFirm__c = anniversary,
            OwnerId = UserInfo.getUserId()
        );
    }

    private static Map<String, Set<String>> runOn(Date runDate) {
        Test.startTest();
        new XVA_ScheduledBirthdateTask(runDate).execute(null);
        Test.stopTest();

        Map<String, Set<String>> subjectsByLastName = new Map<String, Set<String>>();
        for (Task t : [
            SELECT Subject, ActivityDate, Who.LastName
            FROM Task
            WHERE Subject IN (:BIRTHDAY, :ANNIVERSARY)
        ]) {
            System.assertEquals(runDate, t.ActivityDate, 'Task should be due on the run date');
            if (!subjectsByLastName.containsKey(t.Who.LastName)) {
                subjectsByLastName.put(t.Who.LastName, new Set<String>());
            }
            subjectsByLastName.get(t.Who.LastName).add(t.Subject);
        }
        return subjectsByLastName;
    }

    private static Integer taskCount() {
        return [SELECT COUNT() FROM Task WHERE Subject IN (:BIRTHDAY, :ANNIVERSARY)];
    }

    @isTest
    static void decemberRunCreatesTasksForJanuaryDates() {
        insert new List<Contact>{
            newContact('JanBirthday', Date.newInstance(1980, 1, 15), null),
            newContact('JanAnniversary', null, Date.newInstance(2015, 1, 15)),
            newContact('JanBoth', Date.newInstance(1975, 1, 15), Date.newInstance(2010, 1, 15)),
            newContact('JanOtherDay', Date.newInstance(1980, 1, 16), Date.newInstance(2015, 1, 14))
        };

        Map<String, Set<String>> result = runOn(Date.newInstance(2026, 12, 15));

        System.assertEquals(new Set<String>{ BIRTHDAY }, result.get('JanBirthday'));
        System.assertEquals(new Set<String>{ ANNIVERSARY }, result.get('JanAnniversary'));
        System.assertEquals(new Set<String>{ BIRTHDAY, ANNIVERSARY }, result.get('JanBoth'));
        System.assertEquals(false, result.containsKey('JanOtherDay'), 'Only dates exactly one month ahead should match');
        System.assertEquals(4, taskCount());
    }

    @isTest
    static void midYearRunKeepsExistingBehavior() {
        insert new List<Contact>{
            newContact('July10', Date.newInstance(1990, 7, 10), Date.newInstance(2020, 7, 10)),
            newContact('June10', Date.newInstance(1990, 6, 10), Date.newInstance(2020, 6, 10)),
            newContact('NoDates', null, null)
        };

        Map<String, Set<String>> result = runOn(Date.newInstance(2027, 6, 10));

        System.assertEquals(new Set<String>{ BIRTHDAY, ANNIVERSARY }, result.get('July10'));
        System.assertEquals(2, taskCount());
    }

    @isTest
    static void monthEndRunCatchesLongerMonthDays() {
        insert new List<Contact>{
            newContact('Mar28', Date.newInstance(1985, 3, 28), null),
            newContact('Mar31', Date.newInstance(1985, 3, 31), null),
            newContact('Mar27', Date.newInstance(1985, 3, 27), null)
        };

        Map<String, Set<String>> result = runOn(Date.newInstance(2027, 2, 28));

        System.assertEquals(new Set<String>{ BIRTHDAY }, result.get('Mar28'));
        System.assertEquals(new Set<String>{ BIRTHDAY }, result.get('Mar31'));
        System.assertEquals(2, taskCount(), 'Mar 27 belongs to Feb 27, not Feb 28');
    }

    @isTest
    static void dayThirtyOneIsNotDuplicatedOnEarlierDays() {
        insert newContact('May31', null, Date.newInstance(2000, 5, 31));

        System.assertEquals(0, runOn(Date.newInstance(2027, 4, 29)).size(), 'May 31 reminder is Apr 30 only');
    }

    @isTest
    static void leapDayBirthdayInNonLeapYearUsesFebruary28() {
        insert newContact('LeapDay', Date.newInstance(1992, 2, 29), null);

        System.assertEquals(new Set<String>{ BIRTHDAY }, runOn(Date.newInstance(2027, 1, 28)).get('LeapDay'));
    }

    @isTest
    static void leapDayBirthdayInLeapYearUsesFebruary29() {
        insert newContact('LeapDay', Date.newInstance(1992, 2, 29), null);

        System.assertEquals(new Set<String>{ BIRTHDAY }, runOn(Date.newInstance(2028, 1, 29)).get('LeapDay'));
    }

    @isTest
    static void reminderDateRollsJanuaryIntoNextYear() {
        Date runDate = Date.newInstance(2026, 12, 31);
        System.assertEquals(runDate, XVA_ScheduledBirthdateTask.reminderDate(Date.newInstance(1980, 1, 31), runDate));
        System.assertEquals(Date.newInstance(2026, 12, 1), XVA_ScheduledBirthdateTask.reminderDate(Date.newInstance(1980, 1, 1), runDate));
    }

    @isTest
    static void decemberFirstMatchesOnlyJanuaryFirst() {
        insert new List<Contact>{
            newContact('Jan1', Date.newInstance(1980, 1, 1), Date.newInstance(2015, 1, 1)),
            newContact('Jan2', Date.newInstance(1980, 1, 2), Date.newInstance(2015, 1, 2)),
            newContact('Jan31', Date.newInstance(1980, 1, 31), Date.newInstance(2015, 1, 31))
        };

        Map<String, Set<String>> result = runOn(Date.newInstance(2026, 12, 1));

        System.assertEquals(new Set<String>{ BIRTHDAY, ANNIVERSARY }, result.get('Jan1'));
        System.assertEquals(2, taskCount());
    }

    @isTest
    static void queryDayBoundWidensOnlyAtClampPoints() {
        // Ordinary days select a single day.
        System.assertEquals(1, XVA_ScheduledBirthdateTask.maxQueryDay(Date.newInstance(2026, 12, 1)));
        System.assertEquals(15, XVA_ScheduledBirthdateTask.maxQueryDay(Date.newInstance(2027, 6, 15)));
        System.assertEquals(30, XVA_ScheduledBirthdateTask.maxQueryDay(Date.newInstance(2026, 12, 30)));
        System.assertEquals(28, XVA_ScheduledBirthdateTask.maxQueryDay(Date.newInstance(2028, 1, 28)));
        // Month-end clamping: Mar 29-31 -> Feb 28 (non-leap) / Feb 29 (leap); May 31 -> Apr 30.
        System.assertEquals(31, XVA_ScheduledBirthdateTask.maxQueryDay(Date.newInstance(2027, 2, 28)));
        System.assertEquals(31, XVA_ScheduledBirthdateTask.maxQueryDay(Date.newInstance(2028, 2, 29)));
        System.assertEquals(31, XVA_ScheduledBirthdateTask.maxQueryDay(Date.newInstance(2027, 4, 30)));
        // Feb 29 fallback in a non-leap year (Jan 28) and the leap-year equivalent (Jan 29).
        System.assertEquals(31, XVA_ScheduledBirthdateTask.maxQueryDay(Date.newInstance(2027, 1, 28)));
        System.assertEquals(31, XVA_ScheduledBirthdateTask.maxQueryDay(Date.newInstance(2028, 1, 29)));
        System.assertEquals(31, XVA_ScheduledBirthdateTask.maxQueryDay(Date.newInstance(2026, 12, 31)));
    }

    @isTest
    static void schedulesAndRunsAsScheduledJob() {
        insert newContact('Scheduled', Date.newInstance(1980, 1, 15), Date.newInstance(2015, 1, 15));

        Test.startTest();
        String jobId = System.schedule(
            'XVA birthday task test',
            '0 0 10 * * ?',
            new XVA_ScheduledBirthdateTask(Date.newInstance(2026, 12, 15))
        );
        Test.stopTest();

        System.assertEquals(1, [SELECT COUNT() FROM CronTrigger WHERE Id = :jobId]);
        System.assertEquals(2, taskCount(), 'Scheduled run should create one birthday and one anniversary task');
    }
}