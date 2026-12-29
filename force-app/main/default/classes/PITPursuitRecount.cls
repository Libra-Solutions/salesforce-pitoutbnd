/**
 * PIT roll-ups (DE-4784): recounts Touchpoints, Follow-Up Date, Last Activity Date
 * and Last Call Note on PIT Pursuits from their Tasks.
 *
 * Called from the PIT Task Flows (after save, before delete) and the
 * PIT_Pursuit_Recount__e event Flow. Runs without sharing so every Task counts.
 * - Includes archived Tasks (ALL ROWS) and ignores deleted ones.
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
    recountPursuits(pursuitIds, excludeIds);
    if (!publishIds.isEmpty()) {
      List<PIT_Pursuit_Recount__e> events = new List<PIT_Pursuit_Recount__e>();
      for (Id pid : publishIds) {
        events.add(new PIT_Pursuit_Recount__e(Pursuit_Id__c = pid));
      }
      EventBus.publish(events);
    }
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

  private static void recountPursuits(Set<Id> pursuitIds, Set<Id> excludeIds) {
    Map<Id, PIT_Pursuit__c> pursuits = new Map<Id, PIT_Pursuit__c>(
      [
        SELECT
          Id,
          Touchpoints__c,
          Follow_Up_Date__c,
          Last_Activity_Date__c,
          Last_Call_Note__c
        FROM PIT_Pursuit__c
        WHERE Id IN :pursuitIds
        FOR UPDATE
      ]
    );
    if (pursuits.isEmpty()) {
      return;
    }
    Map<Id, Stats> stats = new Map<Id, Stats>();
    for (Id pid : pursuits.keySet()) {
      stats.put(pid, new Stats());
    }
    for (Task t : [
      SELECT
        Id,
        WhatId,
        IsClosed,
        ActivityDate,
        CompletedDateTime,
        LastModifiedDate,
        Description
      FROM Task
      WHERE
        WhatId IN :pursuits.keySet()
        AND IsDeleted = FALSE
        AND Id NOT IN :excludeIds
      ALL ROWS
    ]) {
      stats.get(t.WhatId).add(t);
    }
    List<PIT_Pursuit__c> updates = new List<PIT_Pursuit__c>();
    for (PIT_Pursuit__c p : pursuits.values()) {
      Stats s = stats.get(p.Id);
      Decimal touch = s.completed;
      Date lastActivity = s.latestDated == null
        ? null
        : s.latestDated.ActivityDate;
      Task noteTask = s.latestDated != null ? s.latestDated : s.latestUndated;
      String note = noteTask == null ? null : noteTask.Description;
      if (
        p.Touchpoints__c != touch ||
        p.Follow_Up_Date__c != s.nextOpen ||
        p.Last_Activity_Date__c != lastActivity ||
        p.Last_Call_Note__c != note
      ) {
        updates.add(
          new PIT_Pursuit__c(
            Id = p.Id,
            Touchpoints__c = touch,
            Follow_Up_Date__c = s.nextOpen,
            Last_Activity_Date__c = lastActivity,
            Last_Call_Note__c = note
          )
        );
      }
    }
    if (!updates.isEmpty()) {
      update updates;
    }
  }

  /** Running totals for one pursuit. */
  private class Stats {
    Integer completed = 0;
    Date nextOpen;
    Task latestDated; // completed, latest Due Date, then latest completion
    Task latestUndated; // completed, no Due Date, latest completion

    void add(Task t) {
      if (!t.IsClosed) {
        if (
          t.ActivityDate != null &&
          (nextOpen == null ||
          t.ActivityDate < nextOpen)
        ) {
          nextOpen = t.ActivityDate;
        }
        return;
      }
      completed++;
      if (t.ActivityDate != null) {
        if (
          latestDated == null ||
          t.ActivityDate > latestDated.ActivityDate ||
          (t.ActivityDate == latestDated.ActivityDate &&
          completedAt(t) > completedAt(latestDated))
        ) {
          latestDated = t;
        }
      } else if (
        latestUndated == null ||
        completedAt(t) > completedAt(latestUndated)
      ) {
        latestUndated = t;
      }
    }

    Datetime completedAt(Task t) {
      return t.CompletedDateTime != null
        ? t.CompletedDateTime
        : t.LastModifiedDate;
    }
  }
}
