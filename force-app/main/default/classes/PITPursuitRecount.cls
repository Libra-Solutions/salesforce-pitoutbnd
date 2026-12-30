/**
 * PIT roll-ups (DE-4784): recounts Touchpoints, Follow-Up Date, Last Activity Date
 * and Last Call Note on PIT Pursuits from their Tasks.
 *
 * Called from the PIT Task Flows (after save, before delete) and the
 * PIT_Pursuit_Recount__e event Flow. Runs without sharing so every Task counts.
 * - Includes archived Tasks (ALL ROWS) and ignores deleted ones.
 * - Reads a bounded number of Task rows per pursuit (see recountPursuits), so
 *   bulk saves on pursuits with long Task histories stay within Apex limits.
 * - Locks each PIT Pursuit (FOR UPDATE) while recounting, so concurrent recounts
 *   on the same pursuit run one after another.
 * - Ignores parents that aren't PIT Pursuits; publishes the after-commit recount
 *   event only for PIT Pursuits.
 */
public without sharing class PITPursuitRecount {
  public class Request {
    @InvocableVariable(label='PIT Pursuit Id (Related To)' required=true)
    public String pursuitId;
    @InvocableVariable(label='Task Id to leave out (being deleted)')
    public String excludeTaskId;
    @InvocableVariable(label='Publish after-commit recount event')
    public Boolean publishEvent;
  }

  @InvocableMethod(label='PIT: Recount PIT Pursuit roll-ups' category='PIT')
  public static void recount(List<Request> requests) {
    Set<Id> pursuitIds = new Set<Id>();
    Set<Id> excludeIds = new Set<Id>();
    Set<Id> publishIds = new Set<Id>();
    for (Request r : requests) {
      Id pid = toPursuitId(r.pursuitId);
      if (pid == null) {
        continue;
      }
      pursuitIds.add(pid);
      if (String.isNotBlank(r.excludeTaskId)) {
        excludeIds.add(Id.valueOf(r.excludeTaskId));
      }
      if (r.publishEvent == true) {
        publishIds.add(pid);
      }
    }
    if (pursuitIds.isEmpty()) {
      return;
    }
    publishIds.addAll(recountPursuits(pursuitIds, excludeIds));
    if (!publishIds.isEmpty()) {
      List<PIT_Pursuit_Recount__e> events = new List<PIT_Pursuit_Recount__e>();
      for (Id pid : publishIds) {
        events.add(new PIT_Pursuit_Recount__e(Pursuit_Id__c = pid));
      }
      List<Database.SaveResult> results = EventBus.publish(events);
      for (Database.SaveResult sr : results) {
        if (!sr.isSuccess()) {
          throw new RecountException(
            'Could not queue the PIT Pursuit recount event: ' +
            sr.getErrors()[0].getMessage()
          );
        }
      }
    }
  }

  public class RecountException extends Exception {
  }

  /** SOQL queries kept free for automation on the pursuit updates. */
  @TestVisible
  private static Integer queryReserve = 30;

  /** Tests can't create archived Tasks; this runs the archived lookup anyway. */
  @TestVisible
  private static Boolean checkArchivedForAll = false;

  /** Null-safe, case-sensitive (Apex == on Strings ignores case). */
  @TestVisible
  private static Boolean textChanged(String oldValue, String newValue) {
    return oldValue == null ? newValue != null : !oldValue.equals(newValue);
  }

  @TestVisible
  private static Id toPursuitId(String value) {
    if (String.isBlank(value)) {
      return null;
    }
    Id candidate;
    try {
      candidate = Id.valueOf(value);
    } catch (Exception e) {
      return null;
    }
    return candidate.getSObjectType() == PIT_Pursuit__c.SObjectType
      ? candidate
      : null;
  }

  /**
   * Reads a bounded number of Task rows per pursuit (never every Task):
   * - Touchpoints: COUNT(Id) grouped by pursuit, one query row per pursuit.
   * - Follow-Up Date and latest completed Task: child subqueries with LIMIT 1.
   *   Child subqueries skip archived Tasks, which is fine for open Tasks (only
   *   closed Tasks are archived).
   * - Pursuits with archived completed Tasks: one LIMIT 1 ALL ROWS query each
   *   for the latest archived Task, compared with the unarchived winner. When
   *   the SOQL budget runs low, the remaining pursuits are left unchanged and
   *   returned, so the caller recounts them in an after-commit event.
   * - Last Call Note: Description fetched only for each pursuit's winning Task.
   *
   * Returns the ids of pursuits deferred to the recount event.
   */
  private static Set<Id> recountPursuits(
    Set<Id> pursuitIds,
    Set<Id> excludeIds
  ) {
    Map<Id, PIT_Pursuit__c> pursuits = new Map<Id, PIT_Pursuit__c>(
      [
        SELECT
          Id,
          Touchpoints__c,
          Follow_Up_Date__c,
          Last_Activity_Date__c
        FROM PIT_Pursuit__c
        WHERE Id IN :pursuitIds
        FOR UPDATE
      ]
    );
    if (pursuits.isEmpty()) {
      return new Set<Id>();
    }
    Set<Id> ids = pursuits.keySet();
    Map<Id, Stats> stats = new Map<Id, Stats>();
    for (Id pid : ids) {
      stats.put(pid, new Stats());
    }
    for (AggregateResult ar : [
      SELECT WhatId pid, COUNT(Id) n
      FROM Task
      WHERE
        WhatId IN :ids
        AND IsClosed = TRUE
        AND IsDeleted = FALSE
        AND Id NOT IN :excludeIds
      GROUP BY WhatId
      ALL ROWS
    ]) {
      stats.get((Id) ar.get('pid')).completed = (Integer) ar.get('n');
    }
    Set<Id> withArchived = new Set<Id>();
    for (AggregateResult ar : [
      SELECT WhatId pid, COUNT(Id) n
      FROM Task
      WHERE
        WhatId IN :ids
        AND IsClosed = TRUE
        AND IsArchived = TRUE
        AND IsDeleted = FALSE
        AND Id NOT IN :excludeIds
      GROUP BY WhatId
      ALL ROWS
    ]) {
      withArchived.add((Id) ar.get('pid'));
    }
    for (PIT_Pursuit__c p : [
      SELECT
        Id,
        (
          SELECT ActivityDate
          FROM Tasks
          WHERE
            IsClosed = FALSE
            AND ActivityDate != NULL
            AND Id NOT IN :excludeIds
          ORDER BY ActivityDate ASC
          LIMIT 1
        )
      FROM PIT_Pursuit__c
      WHERE Id IN :ids
    ]) {
      if (!p.Tasks.isEmpty()) {
        stats.get(p.Id).nextOpen = p.Tasks[0].ActivityDate;
      }
    }
    for (PIT_Pursuit__c p : [
      SELECT
        Id,
        (
          SELECT Id, ActivityDate, CompletedDateTime, LastModifiedDate
          FROM Tasks
          WHERE IsClosed = TRUE AND Id NOT IN :excludeIds
          ORDER BY
            ActivityDate DESC NULLS LAST,
            CompletedDateTime DESC NULLS LAST,
            LastModifiedDate DESC,
            Id DESC
          LIMIT 1
        )
      FROM PIT_Pursuit__c
      WHERE Id IN :ids
    ]) {
      if (!p.Tasks.isEmpty()) {
        stats.get(p.Id).add(p.Tasks[0]);
      }
    }
    if (checkArchivedForAll) {
      withArchived.addAll(ids);
    }
    // Each chunk does its archived lookups (one bounded query per pursuit: a
    // single ALL ROWS query can't limit rows per pursuit, and child subqueries
    // skip archived Tasks) and is saved before the next starts. A chunk runs
    // only if its lookups and save fit the budget, so every looked-up pursuit
    // is saved and a fresh transaction always saves at least one chunk.
    List<Id> all = new List<Id>(ids);
    Set<Id> deferred = new Set<Id>();
    for (Integer start = 0; start < all.size(); start += NOTE_CHUNK) {
      List<Id> chunk = new List<Id>();
      Integer needed = 2;
      for (
        Integer i = start;
        i < Math.min(start + NOTE_CHUNK, all.size());
        i++
      ) {
        chunk.add(all[i]);
        if (withArchived.contains(all[i])) {
          needed++;
        }
      }
      if (
        Limits.getQueries() + needed > Limits.getLimitQueries() - queryReserve
      ) {
        for (Integer i = start; i < all.size(); i++) {
          deferred.add(all[i]);
        }
        break;
      }
      for (Id pid : chunk) {
        if (withArchived.contains(pid)) {
          addLatestArchived(pid, excludeIds, stats.get(pid));
        }
      }
      saveChunk(chunk, pursuits, stats);
    }
    return deferred;
  }

  private static void addLatestArchived(Id pid, Set<Id> excludeIds, Stats s) {
    List<Task> latestArchived = [
      SELECT Id, WhatId, ActivityDate, CompletedDateTime, LastModifiedDate
      FROM Task
      WHERE
        WhatId = :pid
        AND IsClosed = TRUE
        AND IsArchived = TRUE
        AND IsDeleted = FALSE
        AND Id NOT IN :excludeIds
      ORDER BY
        ActivityDate DESC NULLS LAST,
        CompletedDateTime DESC NULLS LAST,
        LastModifiedDate DESC,
        Id DESC
      LIMIT 1
      ALL ROWS
    ];
    if (!latestArchived.isEmpty()) {
      s.add(latestArchived[0]);
    }
  }

  /** Pursuits whose notes are held in memory at once (old + new note each). */
  private static final Integer NOTE_CHUNK = 20;

  /** Highest heap size seen while a chunk's notes were held (for tests). */
  @TestVisible
  private static Integer peakNoteHeap = 0;

  /**
   * Reads the old Last Call Notes and winning Task Comments for one chunk of
   * pursuits and saves the chunk, so at most NOTE_CHUNK pairs of long notes
   * are in memory at a time.
   */
  private static void saveChunk(
    List<Id> chunk,
    Map<Id, PIT_Pursuit__c> pursuits,
    Map<Id, Stats> stats
  ) {
    Map<Id, Id> noteTaskByPursuit = new Map<Id, Id>();
    for (Id pid : chunk) {
      Task noteTask = stats.get(pid).noteTask();
      if (noteTask != null) {
        noteTaskByPursuit.put(pid, noteTask.Id);
      }
    }
    Map<Id, Task> notes = new Map<Id, Task>();
    if (!noteTaskByPursuit.isEmpty()) {
      List<Id> noteTaskIds = noteTaskByPursuit.values();
      notes = new Map<Id, Task>(
        [SELECT Id, Description FROM Task WHERE Id IN :noteTaskIds ALL ROWS]
      );
    }
    Map<Id, PIT_Pursuit__c> oldNotes = new Map<Id, PIT_Pursuit__c>(
      [SELECT Id, Last_Call_Note__c FROM PIT_Pursuit__c WHERE Id IN :chunk]
    );
    List<PIT_Pursuit__c> updates = new List<PIT_Pursuit__c>();
    for (Id pid : chunk) {
      PIT_Pursuit__c p = pursuits.get(pid);
      Stats s = stats.get(pid);
      Decimal touch = s.completed;
      Date lastActivity = s.latestDated == null
        ? null
        : s.latestDated.ActivityDate;
      Task noteTask = notes.get(noteTaskByPursuit.get(pid));
      String note = noteTask == null ? null : noteTask.Description;
      if (
        p.Touchpoints__c != touch ||
        p.Follow_Up_Date__c != s.nextOpen ||
        p.Last_Activity_Date__c != lastActivity ||
        textChanged(oldNotes.get(pid).Last_Call_Note__c, note)
      ) {
        updates.add(
          new PIT_Pursuit__c(
            Id = pid,
            Touchpoints__c = touch,
            Follow_Up_Date__c = s.nextOpen,
            Last_Activity_Date__c = lastActivity,
            Last_Call_Note__c = note
          )
        );
      }
    }
    peakNoteHeap = Math.max(peakNoteHeap, Limits.getHeapSize());
    if (!updates.isEmpty()) {
      update updates;
    }
  }

  /** Totals and winning Tasks for one pursuit. */
  private class Stats {
    Integer completed = 0;
    Date nextOpen;
    Task latestDated; // completed, latest Due Date, then latest completion
    Task latestUndated; // completed, no Due Date, latest completion

    Task noteTask() {
      return latestDated != null ? latestDated : latestUndated;
    }

    /** Offers a completed Task as the latest dated or undated winner. */
    void add(Task t) {
      if (t.ActivityDate != null) {
        if (latestDated == null || isLater(t, latestDated)) {
          latestDated = t;
        }
      } else if (latestUndated == null || isLater(t, latestUndated)) {
        latestUndated = t;
      }
    }
  }

  /**
   * Same order as the Task queries: latest Due Date, then latest
   * CompletedDateTime (blank last), then LastModifiedDate, then Id, so ties
   * always pick the same Task.
   */
  @TestVisible
  private static Boolean isLater(Task a, Task b) {
    if (a.ActivityDate != b.ActivityDate) {
      return b.ActivityDate == null ||
        (a.ActivityDate != null && a.ActivityDate > b.ActivityDate);
    }
    if (a.CompletedDateTime != b.CompletedDateTime) {
      return b.CompletedDateTime == null ||
        (a.CompletedDateTime != null &&
        a.CompletedDateTime > b.CompletedDateTime);
    }
    if (a.LastModifiedDate != b.LastModifiedDate) {
      return a.LastModifiedDate > b.LastModifiedDate;
    }
    return String.valueOf(a.Id) > String.valueOf(b.Id);
  }
}
