@IsTest
private class PITPursuitRecountTest {
  @TestSetup
  static void setup() {
    Account a = new Account(Name = 'PIT Recount Test Firm');
    List<RecordType> rts = [
      SELECT Id
      FROM RecordType
      WHERE SobjectType = 'Account' AND DeveloperName = 'Attorney'
      LIMIT 1
    ];
    if (!rts.isEmpty()) {
      a.RecordTypeId = rts[0].Id;
    }
    insert a;
    insert new PIT_Pursuit__c(Account__c = a.Id, Status__c = 'Research');
  }

  static PIT_Pursuit__c pursuit() {
    return [
      SELECT
        Id,
        Touchpoints__c,
        Follow_Up_Date__c,
        Last_Activity_Date__c,
        Last_Call_Note__c
      FROM PIT_Pursuit__c
      LIMIT 1
    ];
  }

  static String closedStatus {
    get {
      if (closedStatus == null) {
        closedStatus = [
          SELECT ApiName
          FROM TaskStatus
          WHERE IsClosed = TRUE
          ORDER BY SortOrder
          LIMIT 1
        ]
        .ApiName;
      }
      return closedStatus;
    }
    set;
  }
  static String openStatus {
    get {
      if (openStatus == null) {
        openStatus = [
          SELECT ApiName
          FROM TaskStatus
          WHERE IsClosed = FALSE
          ORDER BY SortOrder
          LIMIT 1
        ]
        .ApiName;
      }
      return openStatus;
    }
    set;
  }

  static Task task(Id whatId, Boolean closed, Date due, String comments) {
    return new Task(
      WhatId = whatId,
      Subject = 'PIT test',
      Status = closed ? closedStatus : openStatus,
      Priority = 'Normal',
      ActivityDate = due,
      Description = comments,
      OwnerId = UserInfo.getUserId()
    );
  }

  static PITPursuitRecount.Request req(
    Id pursuitId,
    Id excludeId,
    Boolean publish
  ) {
    PITPursuitRecount.Request r = new PITPursuitRecount.Request();
    r.pursuitId = pursuitId;
    r.excludeTaskId = excludeId;
    r.publishEvent = publish;
    return r;
  }

  @IsTest
  static void countsCompletedAndPicksLatestAndNextOpen() {
    Id pid = pursuit().Id;
    Date today = Date.today();
    insert new List<Task>{
      task(pid, true, today.addDays(-5), 'older call'),
      task(pid, true, today.addDays(-1), 'latest call'),
      task(pid, false, today.addDays(3), null),
      task(pid, false, today.addDays(10), null)
    };
    Test.startTest();
    PITPursuitRecount.recount(
      new List<PITPursuitRecount.Request>{ req(pid, null, false) }
    );
    Test.stopTest();
    PIT_Pursuit__c p = pursuit();
    System.assertEquals(2, p.Touchpoints__c);
    System.assertEquals(today.addDays(-1), p.Last_Activity_Date__c);
    System.assertEquals('latest call', p.Last_Call_Note__c);
    System.assertEquals(today.addDays(3), p.Follow_Up_Date__c);
  }

  @IsTest
  static void noteFallsBackToCompletionWhenNoDueDate() {
    Id pid = pursuit().Id;
    insert task(pid, true, null, 'undated call');
    PITPursuitRecount.recount(
      new List<PITPursuitRecount.Request>{ req(pid, null, false) }
    );
    PIT_Pursuit__c p = pursuit();
    System.assertEquals(1, p.Touchpoints__c);
    System.assertEquals(null, p.Last_Activity_Date__c);
    System.assertEquals('undated call', p.Last_Call_Note__c);
  }

  @IsTest
  static void excludesTaskBeingDeletedAndPublishesEvent() {
    Id pid = pursuit().Id;
    Task t = task(pid, true, Date.today(), 'only call');
    insert t;
    PITPursuitRecount.recount(
      new List<PITPursuitRecount.Request>{ req(pid, t.Id, true) }
    );
    PIT_Pursuit__c p = pursuit();
    System.assertEquals(0, p.Touchpoints__c, 'the excluded Task is left out');
    System.assertEquals(null, p.Last_Call_Note__c);
    System.assertEquals(null, p.Last_Activity_Date__c);
    // The Task wasn't really deleted, so the after-commit event recount counts it again.
    Test.getEventBus().deliver();
    System.assertEquals(
      1,
      pursuit().Touchpoints__c,
      'event recount ran for the PIT Pursuit'
    );
  }

  @IsTest
  static void ignoresNonPitParentsAndBadIds() {
    Account a = [SELECT Id FROM Account LIMIT 1];
    System.assertEquals(null, PITPursuitRecount.toPursuitId(a.Id));
    System.assertEquals(null, PITPursuitRecount.toPursuitId('not-an-id'));
    System.assertEquals(null, PITPursuitRecount.toPursuitId(null));
    PIT_Pursuit__c before = pursuit();
    PITPursuitRecount.recount(
      new List<PITPursuitRecount.Request>{ req(a.Id, null, true) }
    );
    Test.getEventBus().deliver();
    PIT_Pursuit__c after = pursuit();
    System.assertEquals(
      before.Touchpoints__c,
      after.Touchpoints__c,
      'non-PIT parent is ignored'
    );
    System.assertEquals(before.Last_Call_Note__c, after.Last_Call_Note__c);
  }

  @IsTest
  static void deleteThroughFlowsRecounts() {
    Id pid = pursuit().Id;
    List<Task> ts = new List<Task>{
      task(pid, true, Date.today().addDays(-2), 'a'),
      task(pid, true, Date.today().addDays(-1), 'b')
    };
    insert ts;
    Test.startTest();
    delete ts;
    Test.stopTest();
    PIT_Pursuit__c p = pursuit();
    System.assertEquals(0, p.Touchpoints__c);
    System.assertEquals(null, p.Last_Call_Note__c);
  }
}
