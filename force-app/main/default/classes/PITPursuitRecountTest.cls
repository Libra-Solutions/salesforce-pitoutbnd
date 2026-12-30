@IsTest
private class PITPursuitRecountTest {
  // All data work runs as an active System Administrator with PIT Admin (assigned
  // here, rolled back after the test), so the tests don't depend on the field
  // access of whoever runs them (CI or a person). No new User is created: the
  // org's User trigger sends email, which sandboxes block.
  @TestSetup
  static void setup() {
    User u = runner();
    PermissionSet pitAdmin = [
      SELECT Id
      FROM PermissionSet
      WHERE Name = 'PIT_Admin'
      LIMIT 1
    ];
    if (
      [
        SELECT COUNT()
        FROM PermissionSetAssignment
        WHERE AssigneeId = :u.Id AND PermissionSetId = :pitAdmin.Id
      ] == 0
    ) {
      insert new PermissionSetAssignment(
        AssigneeId = u.Id,
        PermissionSetId = pitAdmin.Id
      );
    }
    System.runAs(u) {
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
  }

  static User runner() {
    return [
      SELECT Id
      FROM User
      WHERE
        Profile.Name = 'System Administrator'
        AND IsActive = TRUE
        AND UserType = 'Standard'
      ORDER BY CreatedDate
      LIMIT 1
    ];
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
      WHERE Account__r.Name = 'PIT Recount Test Firm'
      ORDER BY CreatedDate, Id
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
    System.runAs(runner()) {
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
  }

  @IsTest
  static void noteFallsBackToCompletionWhenNoDueDate() {
    System.runAs(runner()) {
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
  }

  @IsTest
  static void excludesTaskBeingDeletedAndPublishesEvent() {
    System.runAs(runner()) {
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
  }

  @IsTest
  static void ignoresNonPitParentsAndBadIds() {
    System.runAs(runner()) {
      Account a = [
        SELECT Id
        FROM Account
        WHERE Name = 'PIT Recount Test Firm'
        LIMIT 1
      ];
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
  }

  @IsTest
  static void caseOnlyCommentEditUpdatesNoteThroughFlow() {
    System.runAs(runner()) {
      Id pid = pursuit().Id;
      Task t = task(pid, true, Date.today(), 'abc law');
      insert t;
      System.assert('abc law'.equals(pursuit().Last_Call_Note__c));
      Test.startTest();
      t.Description = 'ABC Law';
      update t;
      Test.stopTest();
      String note = pursuit().Last_Call_Note__c;
      System.assert(
        'ABC Law'.equals(note),
        'case-only edit reaches Last Call Note, got: ' + note
      );
    }
  }

  @IsTest
  static void bulkBatchAcrossPursuitsWithHistoryStaysBounded() {
    System.runAs(runner()) {
      Id attorneyRt = [
        SELECT RecordTypeId
        FROM Account
        WHERE Name = 'PIT Recount Test Firm'
        LIMIT 1
      ]
      .RecordTypeId;
      List<Account> accounts = new List<Account>();
      for (Integer i = 0; i < 4; i++) {
        accounts.add(
          new Account(
            Name = 'PIT Recount Bulk Firm ' + i,
            RecordTypeId = attorneyRt
          )
        );
      }
      insert accounts;
      List<PIT_Pursuit__c> extra = new List<PIT_Pursuit__c>();
      for (Account a : accounts) {
        extra.add(new PIT_Pursuit__c(Account__c = a.Id, Status__c = 'Research'));
      }
      insert extra;
      List<Id> pids = new List<Id>{ pursuit().Id };
      for (PIT_Pursuit__c p : extra) {
        pids.add(p.Id);
      }
      Date today = Date.today();
      List<Task> history = new List<Task>();
      for (Id pid : pids) {
        for (Integer i = 0; i < 30; i++) {
          history.add(task(pid, true, today.addDays(-100 + i), 'old ' + i));
        }
      }
      insert history;

      List<Task> batch = new List<Task>();
      for (Integer n = 0; n < pids.size(); n++) {
        for (Integer j = 0; j < 20; j++) {
          batch.add(
            task(pids[n], true, today.addDays(-(j + 1)), 'call ' + n + '-' + j)
          );
          batch.add(task(pids[n], false, today.addDays(5 + j), null));
        }
      }
      System.assertEquals(200, batch.size());
      Test.startTest();
      insert batch;
      Test.stopTest();

      Map<Id, PIT_Pursuit__c> results = new Map<Id, PIT_Pursuit__c>(
        [
          SELECT
            Id,
            Touchpoints__c,
            Follow_Up_Date__c,
            Last_Activity_Date__c,
            Last_Call_Note__c
          FROM PIT_Pursuit__c
          WHERE Id IN :pids
        ]
      );
      for (Integer n = 0; n < pids.size(); n++) {
        PIT_Pursuit__c p = results.get(pids[n]);
        System.assertEquals(50, p.Touchpoints__c);
        System.assertEquals(today.addDays(-1), p.Last_Activity_Date__c);
        System.assertEquals(today.addDays(5), p.Follow_Up_Date__c);
        System.assertEquals('call ' + n + '-0', p.Last_Call_Note__c);
      }

      List<PITPursuitRecount.Request> reqs = new List<PITPursuitRecount.Request>();
      for (Id pid : pids) {
        reqs.add(req(pid, null, false));
      }
      Integer rowsBefore = Limits.getQueryRows();
      PITPursuitRecount.recount(reqs);
      Integer rowsUsed = Limits.getQueryRows() - rowsBefore;
      System.assert(
        rowsUsed <= 10 * pids.size(),
        'recount reads a bounded number of rows per pursuit (not all ' +
          (history.size() + batch.size()) +
          ' Tasks), read ' +
          rowsUsed
      );
    }
  }

  @IsTest
  static void manyArchivedParentsSaveProgressWithNormalReserve() {
    Integer pursuitCount = 80;
    System.runAs(runner()) {
      Id attorneyRt = [
        SELECT RecordTypeId
        FROM Account
        WHERE Name = 'PIT Recount Test Firm'
        LIMIT 1
      ]
      .RecordTypeId;
      List<Account> accounts = new List<Account>();
      for (Integer i = 0; i < pursuitCount; i++) {
        accounts.add(
          new Account(Name = 'PIT Recount Archive Firm ' + i, RecordTypeId = attorneyRt)
        );
      }
      insert accounts;
      List<PIT_Pursuit__c> ps = new List<PIT_Pursuit__c>();
      for (Account a : accounts) {
        ps.add(new PIT_Pursuit__c(Account__c = a.Id, Status__c = 'Research'));
      }
      insert ps;
      List<Id> pids = new List<Id>();
      List<Task> tasks = new List<Task>();
      for (PIT_Pursuit__c p : ps) {
        pids.add(p.Id);
        tasks.add(task(p.Id, true, Date.today(), 'archived-path call'));
      }
      insert tasks;
      for (PIT_Pursuit__c p : ps) {
        p.Touchpoints__c = 99;
      }
      update ps;

      List<PITPursuitRecount.Request> reqs = new List<PITPursuitRecount.Request>();
      for (Id pid : pids) {
        reqs.add(req(pid, null, false));
      }
      PITPursuitRecount.checkArchivedForAll = true;
      Test.startTest();
      PITPursuitRecount.recount(reqs);
      Integer savedNow = [
        SELECT COUNT()
        FROM PIT_Pursuit__c
        WHERE Id IN :pids AND Touchpoints__c = 1
      ];
      Test.stopTest();
      for (Integer pass = 0; pass < 5; pass++) {
        Test.getEventBus().deliver();
      }

      System.assert(
        savedNow > 0,
        'pursuits looked up in this transaction are saved, not all deferred'
      );
      System.assertEquals(
        pursuitCount,
        [
          SELECT COUNT()
          FROM PIT_Pursuit__c
          WHERE Id IN :pids AND Touchpoints__c = 1
        ],
        'deferred pursuits are finished by the recount event'
      );
    }
  }

  @IsTest
  static void longNotesAcrossManyPursuitsStayWithinHeap() {
    // 120 pursuits x (old + new) 32,000-character notes is ~7.7 MB, over the
    // 6 MB synchronous heap if every note is held at once.
    Integer pursuitCount = 120;
    Integer noteLength = 32000;
    System.runAs(runner()) {
      Id attorneyRt = [
        SELECT RecordTypeId
        FROM Account
        WHERE Name = 'PIT Recount Test Firm'
        LIMIT 1
      ]
      .RecordTypeId;
      List<Account> accounts = new List<Account>();
      for (Integer i = 0; i < pursuitCount; i++) {
        accounts.add(
          new Account(Name = 'PIT Recount Note Firm ' + i, RecordTypeId = attorneyRt)
        );
      }
      insert accounts;
      List<PIT_Pursuit__c> ps = new List<PIT_Pursuit__c>();
      for (Account a : accounts) {
        ps.add(new PIT_Pursuit__c(Account__c = a.Id, Status__c = 'Research'));
      }
      accounts = null;
      insert ps;
      List<Id> pids = new List<Id>();
      for (PIT_Pursuit__c p : ps) {
        pids.add(p.Id);
      }
      ps = null;
      Date today = Date.today();
      String filler = 'n'.repeat(noteLength - 5);
      String stale = 's'.repeat(noteLength);
      for (Integer start = 0; start < pursuitCount; start += 20) {
        List<Task> chunk = new List<Task>();
        List<PIT_Pursuit__c> staleNotes = new List<PIT_Pursuit__c>();
        for (Integer i = start; i < start + 20; i++) {
          chunk.add(
            task(pids[i], true, today, String.valueOf(i).leftPad(5, '0') + filler)
          );
          staleNotes.add(new PIT_Pursuit__c(Id = pids[i], Last_Call_Note__c = stale));
        }
        insert chunk;
        update staleNotes;
      }
      stale = null;
      filler = null;

      List<PITPursuitRecount.Request> reqs = new List<PITPursuitRecount.Request>();
      for (Id pid : pids) {
        reqs.add(req(pid, null, false));
      }
      Test.startTest();
      PITPursuitRecount.recount(reqs);
      Integer peak = PITPursuitRecount.peakNoteHeap;
      Test.stopTest();

      System.assert(
        peak < Limits.getLimitHeapSize() / 2,
        'note chunks keep heap well under the limit, peak ' + peak
      );
      for (Integer i : new List<Integer>{ 0, 59, pursuitCount - 1 }) {
        String note = [
          SELECT Last_Call_Note__c
          FROM PIT_Pursuit__c
          WHERE Id = :pids[i]
        ]
        .Last_Call_Note__c;
        System.assertEquals(noteLength, note.length());
        System.assert(note.startsWith(String.valueOf(i).leftPad(5, '0') + 'n'));
      }
    }
  }

  static Task fakeTask(String id, Datetime done) {
    Map<String, Object> f = new Map<String, Object>{
      'Id' => id,
      'ActivityDate' => Date.today()
    };
    if (done != null) {
      f.put('CompletedDateTime', done);
    }
    return (Task) JSON.deserialize(JSON.serialize(f), Task.class);
  }

  @IsTest
  static void tiesPickTheSameTaskRegardlessOfOrder() {
    Datetime done = Datetime.now();
    Task a = fakeTask('00T000000000001AAA', done);
    Task b = fakeTask('00T000000000002AAA', done);
    System.assert(PITPursuitRecount.isLater(b, a));
    System.assert(!PITPursuitRecount.isLater(a, b));
    Task blankDone = fakeTask('00T000000000003AAA', null);
    System.assert(PITPursuitRecount.isLater(a, blankDone));
    System.assert(!PITPursuitRecount.isLater(blankDone, a));
  }

  @IsTest
  static void textChangedIsCaseSensitiveAndNullSafe() {
    System.assert(PITPursuitRecount.textChanged('abc law', 'ABC Law'));
    System.assert(PITPursuitRecount.textChanged(null, 'a'));
    System.assert(PITPursuitRecount.textChanged('a', null));
    System.assert(!PITPursuitRecount.textChanged(null, null));
    System.assert(!PITPursuitRecount.textChanged('ABC Law', 'ABC Law'));
  }

  @IsTest
  static void archivedLookupDefersToEventWhenQueryBudgetIsLow() {
    System.runAs(runner()) {
      Id pid = pursuit().Id;
      Decimal before = pursuit().Touchpoints__c;
      PITPursuitRecount.checkArchivedForAll = true;
      PITPursuitRecount.queryReserve = Limits.getLimitQueries();
      insert new List<Task>{
        task(pid, true, Date.today().addDays(-2), 'first call'),
        task(pid, true, Date.today().addDays(-1), 'second call')
      };
      System.assertEquals(
        before,
        pursuit().Touchpoints__c,
        'no budget for the archived lookup, so the pursuit is left for the event'
      );
      PITPursuitRecount.queryReserve = 30;
      Test.getEventBus().deliver();
      PIT_Pursuit__c p = pursuit();
      System.assertEquals(2, p.Touchpoints__c);
      System.assertEquals(Date.today().addDays(-1), p.Last_Activity_Date__c);
      System.assertEquals('second call', p.Last_Call_Note__c);
    }
  }

  @IsTest
  static void deleteThroughFlowsRecounts() {
    System.runAs(runner()) {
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
}
