import 'package:cloud_firestore/cloud_firestore.dart';

import '../utils/timetable_constants.dart';
import 'fixture_service.dart';

/// The one real implementation behind a temp profile's perpetually-open
/// cover. Deliberately standalone — no dependency on TimetableService or
/// TempProfileService — because both of THEM need to call it:
/// TempProfileService for its explicit "resync cover" actions, and
/// TimetableService.assignTeacher so a temp profile assigned straight
/// from the normal timetable editor grid opens cover automatically with
/// no separate step. Having either service import the other would be
/// circular, so the engine lives here instead and both depend on this
/// file only.
///
/// See TempProfileService's doc comments for the full lifecycle this is
/// part of. This function just does the work: re-derives every
/// `temp_cover` exception (and matching available fixture) for [tempId]'s
/// CURRENT weekly slots over a rolling [horizonDays]-day window, and
/// deletes/cancels anything stale (a slot no longer held, or a date that
/// fell out of the window) — except a date that's already progressed to
/// `fixture_assigned` or `exchange`, which is left completely alone so a
/// real, in-progress cover is never stomped back to vacant.
Future<List<Map<String, dynamic>>> syncTempProfileCoverWindow(
  String tempId, {
  int horizonDays = 14,
}) async {
  if (tempId.isEmpty) return const [];

  final firestore = FirebaseFirestore.instance;
  final users = firestore.collection('users');
  final weekly = firestore.collection('weekly_timetables');
  final exceptions = firestore.collection('timetable_exceptions');

  final tempDoc = await users.doc(tempId).get();
  if (!tempDoc.exists) return const [];
  final tempName = (tempDoc.data()?['name'] as String?) ?? 'Temporary profile';

  String dateKeyFor(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  String exceptionId(String slotId, String dateKey) => '${slotId}_$dateKey';

  final opened = <Map<String, dynamic>>[];
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final horizon = today.add(Duration(days: horizonDays));

  final weeklySnap = await weekly.where('teacherId', isEqualTo: tempId).get();
  final stillValidIds = <String>{};

  for (final slotDoc in weeklySnap.docs) {
    final slot = slotDoc.data();
    final day = slot['day'] as String? ?? '';
    if (day.isEmpty) continue;

    var cursor = today;
    while (!cursor.isAfter(horizon)) {
      if (dayNameForDate(cursor) == day) {
        final dateKey = dateKeyFor(cursor);
        final id = exceptionId(slotDoc.id, dateKey);
        stillValidIds.add(id);

        final existing = await exceptions.doc(id).get();
        final existingType = existing.data()?['type'] as String?;
        if (existingType == 'fixture_assigned' || existingType == 'exchange') {
          cursor = cursor.add(const Duration(days: 1));
          continue;
        }

        await exceptions.doc(id).set({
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

  await _cleanupStaleTempCover(tempId, keepSlotIds: stillValidIds);

  return opened;
}

Future<void> _cleanupStaleTempCover(
  String tempId, {
  required Set<String> keepSlotIds,
}) async {
  final firestore = FirebaseFirestore.instance;
  final exceptions = firestore.collection('timetable_exceptions');

  final existing = await exceptions
      .where('originalTeacherId', isEqualTo: tempId)
      .where('type', isEqualTo: 'temp_cover')
      .get();

  const batchLimit = 400;
  var batch = firestore.batch();
  var pending = 0;

  Future<void> flush() async {
    if (pending == 0) return;
    await batch.commit();
    batch = firestore.batch();
    pending = 0;
  }

  for (final doc in existing.docs) {
    if (keepSlotIds.contains(doc.id)) continue;

    final slotId = doc.data()['slotId'] as String? ?? '';
    final date = doc.data()['date'] as String? ?? '';
    if (slotId.isNotEmpty && date.isNotEmpty) {
      try {
        final fixtureRef = firestore.collection('fixtures').doc('${slotId}_$date');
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
        // harmless; must never block the exception cleanup below.
      }
    }

    batch.delete(doc.reference);
    pending++;
    if (pending >= batchLimit) await flush();
  }

  await flush();
}
