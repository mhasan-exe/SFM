import 'package:cloud_firestore/cloud_firestore.dart';

import '../utils/timetable_constants.dart';
import '../../models/user_model.dart';
import 'timetable_service.dart';
import 'fixture_service.dart';
import 'notification_service.dart';

/// Temporary / placeholder teacher profiles.
///
/// A temp profile is a stand-in "teacher" an admin creates and names —
/// used either to hold a departed/long-absent real teacher's entire
/// schedule, or to build a fresh schedule from scratch for a role that
/// hasn't been filled yet. It lives in `users/{uid}` exactly like a real
/// teacher (`role: 'teacher'`, so every existing teacher-picker in the app
/// — the timetable grid's "assign teacher" dropdown chief among them —
/// already lists it) but is flagged `isTemporary: true`.
///
/// The defining behaviour: a temp profile can never actually show up to
/// teach. So EVERY weekly slot it holds is kept perpetually open as a
/// cover fixture (a rolling `temp_cover` timetable_exceptions entry plus a
/// matching fixtures doc for each upcoming date) for a real teacher to
/// claim or be assigned to — see [resyncTempProfileFixtures]. Those
/// fixtures are never auto-assigned by the unattended sweep unless an
/// admin explicitly flips
/// `AdminConfigService.setAutoAssignTempProfileFixtures(true)`.
///
/// A real teacher takes over permanently in one of two ways:
///  - [replaceSlotWithRealTeacher] — a single weekly slot, one at a time.
///  - [replaceAllSlotsWithRealTeacher] — every slot the temp profile still
///    holds, in one bulk action.
/// Both go through `TimetableService.assignTeacher`, which already
/// reconciles (cancels) any now-stale `temp_cover` fixture/exception for
/// the slot(s) being handed over — see the `temp_cover` branch added to
/// `TimetableService._reconcileStaleCoverForSlot`.
class TempProfileService {
  CollectionReference<Map<String, dynamic>> get _users =>
      FirebaseFirestore.instance.collection('users');

  CollectionReference<Map<String, dynamic>> get _weekly =>
      FirebaseFirestore.instance.collection('weekly_timetables');

  CollectionReference<Map<String, dynamic>> get _exceptions =>
      FirebaseFirestore.instance.collection('timetable_exceptions');

  final TimetableService _timetableService = TimetableService();

  // -------------------------------------------------------------------
  // CRUD
  // -------------------------------------------------------------------

  /// Creates a new temp profile and returns its uid. Optionally pass
  /// [copyScheduleFromTeacherId] to immediately hand that real teacher's
  /// entire current weekly schedule over to the new profile in the same
  /// call (equivalent to calling [assignRealTeacherScheduleToTemp]
  /// yourself right after) — the "admin points it at an existing
  /// teacher's whole schedule" path. Leave it null to start the temp
  /// profile with an empty schedule that the admin builds up slot-by-slot
  /// like any normal teacher, using the existing timetable editor.
  Future<String> createTempProfile({
    required String name,
    String bio = '',
    String? copyScheduleFromTeacherId,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw Exception('Give the temporary profile a name.');
    }

    final docRef = _users.doc();
    final model = UserModel(
      uid: docRef.id,
      name: trimmedName,
      email: '',
      role: 'teacher',
      isAdmin: false,
      defaultUnits: 0,
      fixtureUnits: 0,
      bio: bio,
      isTemporary: true,
    );
    await docRef.set(model.toMap());

    if (copyScheduleFromTeacherId != null && copyScheduleFromTeacherId.isNotEmpty) {
      await assignRealTeacherScheduleToTemp(
        tempId: docRef.id,
        tempName: trimmedName,
        realTeacherId: copyScheduleFromTeacherId,
      );
    }

    return docRef.id;
  }

  Stream<List<UserModel>> watchTempProfiles() {
    return _users
        .where('isTemporary', isEqualTo: true)
        .snapshots()
        .map((snap) => snap.docs.map((d) => UserModel.fromMap(d.data())).toList());
  }

  Future<List<UserModel>> getAllTempProfiles() async {
    final snap = await _users.where('isTemporary', isEqualTo: true).get();
    return snap.docs.map((d) => UserModel.fromMap(d.data())).toList();
  }

  /// How many weekly slots a temp profile currently holds — used by the
  /// admin UI to show "12 units" on each card and to decide whether
  /// deleting requires `force`.
  Future<int> countHeldSlots(String tempId) async {
    final snap = await _weekly.where('teacherId', isEqualTo: tempId).get();
    return snap.docs.length;
  }

  /// Renames a temp profile and cascades the new name into every
  /// denormalized place its name is snapshotted — weekly_timetables slots
  /// it currently holds and its own `temp_cover` exceptions — mirroring
  /// the same cascade pattern used for class renames
  /// (`TimetableService._cascadeClassNameRename`), so a rename never
  /// leaves a stale name showing on the grid.
  Future<void> renameTempProfile(String tempId, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) throw Exception('Name cannot be empty.');

    await _users.doc(tempId).update({'name': trimmed});

    const batchLimit = 400;
    Future<void> renameDocs(
        QuerySnapshot<Map<String, dynamic>> snap, String field) async {
      final docs = snap.docs;
      for (var i = 0; i < docs.length; i += batchLimit) {
        final batch = FirebaseFirestore.instance.batch();
        for (final d in docs.skip(i).take(batchLimit)) {
          batch.update(d.reference, {field: trimmed});
        }
        await batch.commit();
      }
    }

    final slots = await _weekly.where('teacherId', isEqualTo: tempId).get();
    await renameDocs(slots, 'teacherName');

    final ownedExceptions =
        await _exceptions.where('originalTeacherId', isEqualTo: tempId).get();
    await renameDocs(ownedExceptions, 'originalTeacherName');
  }

  /// Deletes a temp profile. If it still holds weekly slots, refuses
  /// unless [force] is true — in which case those slots are cleared back
  /// to vacant (same as `UserService.deleteTeacher` for a real teacher)
  /// and every still-open `temp_cover` exception/fixture it generated is
  /// cancelled first. Prefer [replaceAllSlotsWithRealTeacher] instead of
  /// `force` whenever there's an actual person taking over — that keeps
  /// the schedule continuous instead of dropping it back to vacant.
  Future<void> deleteTempProfile(String tempId, {bool force = false}) async {
    final heldSlots = await _weekly.where('teacherId', isEqualTo: tempId).get();

    if (heldSlots.docs.isNotEmpty && !force) {
      throw Exception(
          'This profile still holds ${heldSlots.docs.length} weekly slot(s). '
          'Use "Replace all" to hand them to a real teacher, or delete with force to clear them to vacant.');
    }

    if (heldSlots.docs.isNotEmpty) {
      for (final slot in heldSlots.docs) {
        try {
          await _timetableService.clearSlot(slot.id);
        } catch (_) {
          // Best-effort per slot; one failure must not block the rest of
          // the cleanup or leave the profile stuck undeletable.
        }
      }
    }

    await _cleanupTempCoverExceptions(tempId, keepSlotIds: const {});
    await _users.doc(tempId).delete();
  }

  // -------------------------------------------------------------------
  // Schedule handover
  // -------------------------------------------------------------------

  /// "Real teacher's slots switch to temp profile": reassigns every
  /// weekly slot currently held by [realTeacherId] over to the temp
  /// profile [tempId] (e.g. the real teacher left/is on long-term leave
  /// and a placeholder needs to hold their timetable in the meantime),
  /// then immediately opens all of those slots up as rolling cover
  /// fixtures via [resyncTempProfileFixtures]. The real teacher keeps
  /// their own user profile — only their weekly_timetables ownership
  /// moves; nothing here deletes or leave-marks them, since that's a
  /// separate decision for the admin to make explicitly (e.g.
  /// `LeaveService.adminMarkOnLeave`, or `UserService.deleteTeacher`).
  Future<int> assignRealTeacherScheduleToTemp({
    required String tempId,
    required String tempName,
    required String realTeacherId,
  }) async {
    final tempDoc = await _users.doc(tempId).get();
    if (!tempDoc.exists || tempDoc.data()?['isTemporary'] != true) {
      throw Exception('Target profile is not a temporary profile.');
    }

    final slots = await _weekly.where('teacherId', isEqualTo: realTeacherId).get();
    for (final slot in slots.docs) {
      await _timetableService.assignTeacher(
        slotId: slot.id,
        teacherId: tempId,
        teacherName: tempName,
      );
    }

    if (slots.docs.isNotEmpty) {
      try {
        await NotificationService().notifyTeacher(
          teacherId: realTeacherId,
          title: 'Timetable updated',
          body:
              'Your weekly schedule (${slots.docs.length} unit(s)) has been handed over to a temporary profile ($tempName).',
          type: NotificationType.timetableChangePermanent,
          data: {'tempProfileId': tempId},
        );
      } catch (_) {}
    }

    await resyncTempProfileFixtures(tempId);
    return slots.docs.length;
  }

  /// Bulk "temp profile go to real teacher": every weekly slot [tempId]
  /// currently holds is permanently reassigned to [realTeacherId] in one
  /// pass. Each individual reassignment goes through
  /// `TimetableService.assignTeacher`, so any `temp_cover` fixture/
  /// exception still open for that slot+date is automatically cancelled
  /// as part of the same stale-cover reconciliation a manual admin
  /// reassignment already triggers — no separate cleanup step needed
  /// here.
  Future<int> replaceAllSlotsWithRealTeacher({
    required String tempId,
    required String realTeacherId,
    required String realTeacherName,
  }) async {
    final realDoc = await _users.doc(realTeacherId).get();
    if (!realDoc.exists || realDoc.data()?['isTemporary'] == true) {
      throw Exception('Pick a real (non-temporary) teacher to replace with.');
    }

    final slots = await _weekly.where('teacherId', isEqualTo: tempId).get();
    for (final slot in slots.docs) {
      await _timetableService.assignTeacher(
        slotId: slot.id,
        teacherId: realTeacherId,
        teacherName: realTeacherName,
      );
    }

    if (slots.docs.isNotEmpty) {
      try {
        await NotificationService().notifyTeacher(
          teacherId: realTeacherId,
          title: 'Timetable updated',
          body:
              'You have permanently taken over ${slots.docs.length} unit(s) from a temporary profile.',
          type: NotificationType.timetableChangePermanent,
          data: {'tempProfileId': tempId},
        );
      } catch (_) {}
    }

    return slots.docs.length;
  }

  /// Per-slot "temp profile go to real teacher": hands exactly ONE weekly
  /// slot the temp profile holds over to a real teacher, leaving every
  /// other slot it holds untouched (still perpetually open as cover).
  /// This is the same `TimetableService.assignTeacher` call the existing
  /// timetable editor's grid already makes when an admin picks a teacher
  /// for a slot — this wrapper just verifies the slot really was a temp
  /// profile's before handing it over, so it can't be used by accident on
  /// an unrelated slot. Admins can equally just use the normal timetable
  /// editor grid directly on a temp-held slot — this exists mainly for
  /// the Temp Profiles admin page's own "replace this unit" action.
  Future<void> replaceSlotWithRealTeacher({
    required String slotId,
    required String realTeacherId,
    required String realTeacherName,
  }) async {
    final slotDoc = await _weekly.doc(slotId).get();
    if (!slotDoc.exists) throw Exception('Slot not found.');
    final currentTeacherId = slotDoc.data()?['teacherId'] as String? ?? '';
    final currentTeacherDoc = await _users.doc(currentTeacherId).get();
    if (!currentTeacherDoc.exists || currentTeacherDoc.data()?['isTemporary'] != true) {
      throw Exception('This slot is not currently held by a temporary profile.');
    }

    final realDoc = await _users.doc(realTeacherId).get();
    if (!realDoc.exists || realDoc.data()?['isTemporary'] == true) {
      throw Exception('Pick a real (non-temporary) teacher to replace with.');
    }

    await _timetableService.assignTeacher(
      slotId: slotId,
      teacherId: realTeacherId,
      teacherName: realTeacherName,
    );
  }

  // -------------------------------------------------------------------
  // Perpetual cover generation
  // -------------------------------------------------------------------

  /// Re-derives every `temp_cover` exception (and matching available
  /// fixture) for [tempId]'s CURRENT weekly slots over a rolling
  /// [horizonDays]-day window. Mirrors
  /// `TimetableService.resyncTeacherLeaveExceptions`, with two
  /// differences: there's no leave end date (a temp profile is "on leave"
  /// forever, until a real teacher formally replaces its slots), and any
  /// date+slot that has already progressed to `fixture_assigned` (someone
  /// claimed or was assigned that specific date) or `exchange` is left
  /// completely alone — this must never stomp a real, in-progress cover
  /// back to vacant. Safe to call repeatedly: call it after creating a
  /// temp profile, after (re)assigning its schedule, and periodically
  /// (e.g. an admin "Resync" button) to keep the rolling window populated
  /// as time passes.
  Future<List<Map<String, dynamic>>> resyncTempProfileFixtures(
    String tempId, {
    int horizonDays = 14,
  }) async {
    if (tempId.isEmpty) return const [];

    final tempDoc = await _users.doc(tempId).get();
    if (!tempDoc.exists) return const [];
    final tempName = (tempDoc.data()?['name'] as String?) ?? 'Temporary profile';

    final opened = <Map<String, dynamic>>[];
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final horizon = today.add(Duration(days: horizonDays));

    final weeklySnap = await _weekly.where('teacherId', isEqualTo: tempId).get();

    final stillValidIds = <String>{};

    for (final slotDoc in weeklySnap.docs) {
      final slot = slotDoc.data();
      final day = slot['day'] as String? ?? '';
      if (day.isEmpty) continue;

      var cursor = today;
      while (!cursor.isAfter(horizon)) {
        if (dayNameForDate(cursor) == day) {
          final dateKey = _timetableService.dateKeyFor(cursor);
          final id = _timetableService.exceptionId(slotDoc.id, dateKey);
          stillValidIds.add(id);

          final existing = await _exceptions.doc(id).get();
          final existingType = existing.data()?['type'] as String?;
          // Never stomp a date that's already progressed past a bare
          // vacancy — someone has claimed it, been assigned it, or
          // exchanged into it.
          if (existingType == 'fixture_assigned' || existingType == 'exchange') {
            cursor = cursor.add(const Duration(days: 1));
            continue;
          }

          await _exceptions.doc(id).set({
            'slotId': slotDoc.id,
            'classId': slot['classId'],
            'className': slot['className'],
            'day': day,
            'unit': slot['unit'],
            'startTime': slot['startTime'],
            'endTime': slot['endTime'],
            'date': dateKey,
            'type': 'temp_cover',
            'teacherId': '',
            'teacherName': '',
            'originalTeacherId': tempId,
            'originalTeacherName': tempName,
            'sourceId': '',
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));

          opened.add({
            'classId': slot['classId'],
            'className': slot['className'],
            'day': day,
            'unit': slot['unit'],
            'startTime': slot['startTime'],
            'endTime': slot['endTime'],
            'date': dateKey,
            'absentTeacherId': tempId,
            'sourceDailySlotId': slotDoc.id,
            'isTempProfileFixture': true,
          });
        }
        cursor = cursor.add(const Duration(days: 1));
      }
    }

    if (opened.isNotEmpty) {
      await FixtureService().createFixturesForSlots(uncoveredSlots: opened);
    }

    await _cleanupTempCoverExceptions(tempId, keepSlotIds: stillValidIds);

    return opened;
  }

  /// Refreshes the rolling cover window for EVERY temp profile in one
  /// pass — convenient for a single "Resync all temp profiles" admin
  /// button instead of opening each profile individually.
  Future<int> resyncAllTempProfileFixtures({int horizonDays = 14}) async {
    final profiles = await getAllTempProfiles();
    var totalOpened = 0;
    for (final profile in profiles) {
      try {
        final opened =
            await resyncTempProfileFixtures(profile.uid, horizonDays: horizonDays);
        totalOpened += opened.length;
      } catch (_) {
        // Best-effort per profile; one failure must not block the rest.
      }
    }
    return totalOpened;
  }

  /// Removes every `temp_cover` exception owned by [tempId] whose id
  /// isn't in [keepSlotIds] (stale: the slot no longer belongs to this
  /// temp profile, or its date fell outside the freshly computed
  /// horizon). Cancels the matching still-`available` fixture first
  /// (never touches one that's already claimed/assigned — those aren't
  /// `temp_cover` anymore anyway, see the guard in
  /// [resyncTempProfileFixtures]).
  Future<void> _cleanupTempCoverExceptions(
    String tempId, {
    required Set<String> keepSlotIds,
  }) async {
    final existing = await _exceptions
        .where('originalTeacherId', isEqualTo: tempId)
        .where('type', isEqualTo: 'temp_cover')
        .get();

    const batchLimit = 400;
    var batch = FirebaseFirestore.instance.batch();
    var pending = 0;

    Future<void> flush() async {
      if (pending == 0) return;
      await batch.commit();
      batch = FirebaseFirestore.instance.batch();
      pending = 0;
    }

    for (final doc in existing.docs) {
      if (keepSlotIds.contains(doc.id)) continue;

      final slotId = doc.data()['slotId'] as String? ?? '';
      final date = doc.data()['date'] as String? ?? '';
      if (slotId.isNotEmpty && date.isNotEmpty) {
        try {
          final fixtureRef =
              FirebaseFirestore.instance.collection('fixtures').doc('${slotId}_$date');
          final fixtureSnap = await fixtureRef.get();
          if (fixtureSnap.exists && fixtureSnap.data()?['status'] == 'available') {
            await fixtureRef.update({
              'status': 'cancelled',
              'cancelledReason': 'Temp profile no longer holds this slot/date',
              'cancelledAt': FieldValue.serverTimestamp(),
            });
          }
        } catch (_) {
          // Best-effort — a stray "available" fixture left behind is
          // harmless (it'll just look like an orphaned cover request);
          // must never block the exception cleanup below.
        }
      }

      batch.delete(doc.reference);
      pending++;
      if (pending >= batchLimit) await flush();
    }

    await flush();
  }
}
