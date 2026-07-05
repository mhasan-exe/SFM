import 'package:flutter/material.dart';

import '../../../core/services/admin_config_service.dart';
import '../../../core/services/temp_profile_service.dart';
import '../../../core/services/user_service.dart';
import '../../../models/user_model.dart';

/// Admin screen for creating, naming, and managing temporary/placeholder
/// teacher profiles — a stand-in for a not-yet-hired or not-yet-onboarded
/// teacher, or a substitute holding a departed teacher's schedule.
///
/// A temp profile's weekly slots are always kept open as cover fixtures
/// (see TempProfileService.resyncTempProfileFixtures) until a real teacher
/// formally replaces them, either one slot at a time (from the normal
/// timetable editor grid) or all at once ("Replace all" here).
class AdminTempProfilesPage extends StatefulWidget {
  const AdminTempProfilesPage({super.key});

  @override
  State<AdminTempProfilesPage> createState() => _AdminTempProfilesPageState();
}

class _AdminTempProfilesPageState extends State<AdminTempProfilesPage> {
  final _tempService = TempProfileService();
  final _userService = UserService();
  final _adminConfig = AdminConfigService();

  final Set<String> _busyIds = {};
  bool _resyncingAll = false;

  @override
  void initState() {
    super.initState();
    // Opportunistic: a temp profile's cover window is a rolling 14-day
    // slide, not a one-time computation, so it needs to keep being
    // pushed forward as time passes even if no admin ever touches this
    // page's manual buttons. Firing it silently on open means it stays
    // current as long as an admin opens this page every so often — no
    // reminder or scheduled job needed. Deliberately silent (no
    // snackbar/spinner tied to this call) since it's a background
    // top-up, not a user-initiated action.
    _tempService.resyncAllTempProfileFixtures();
  }

  Future<void> _createProfile() async {
    final nameController = TextEditingController();
    List<UserModel> realTeachers = [];
    try {
      realTeachers = (await _userService.getAllTeachers())
          .where((t) => !t.isTemporary)
          .toList()
        ..sort((a, b) => a.name.compareTo(b.name));
    } catch (_) {}

    UserModel? copyFrom;

    if (!mounted) return;
    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF161616),
          title: const Text('New temporary profile', style: TextStyle(color: Colors.white)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameController,
                  autofocus: true,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    labelText: 'Name',
                    labelStyle: TextStyle(color: Colors.white60),
                    hintText: 'e.g. "Substitute – Math" or a real name',
                    hintStyle: TextStyle(color: Colors.white38),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Optionally, take over an existing teacher\'s whole schedule right away:',
                  style: TextStyle(color: Colors.white60, fontSize: 12),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<UserModel?>(
                  initialValue: copyFrom,
                  dropdownColor: const Color(0xFF161616),
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    labelText: 'Copy schedule from (optional)',
                    labelStyle: TextStyle(color: Colors.white60),
                  ),
                  items: [
                    const DropdownMenuItem<UserModel?>(
                      value: null,
                      child: Text('Start with an empty schedule'),
                    ),
                    ...realTeachers.map(
                      (t) => DropdownMenuItem<UserModel?>(value: t, child: Text(t.name)),
                    ),
                  ],
                  onChanged: (v) => setDialogState(() => copyFrom = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF4F8CFF)),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );

    if (created != true || !mounted) return;
    final name = nameController.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Give the profile a name.')),
      );
      return;
    }

    try {
      await _tempService.createTempProfile(
        name: name,
        copyScheduleFromTeacherId: copyFrom?.uid,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Created "$name".')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not create profile: $e')),
        );
      }
    }
  }

  Future<void> _rename(UserModel profile) async {
    final controller = TextEditingController(text: profile.name);
    final newName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF161616),
        title: const Text('Rename profile', style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(enabledBorder: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (newName == null || newName.isEmpty || !mounted) return;

    setState(() => _busyIds.add(profile.uid));
    try {
      await _tempService.renameTempProfile(profile.uid, newName);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Rename failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(profile.uid));
    }
  }

  Future<void> _resyncOne(UserModel profile) async {
    setState(() => _busyIds.add(profile.uid));
    try {
      final opened = await _tempService.resyncTempProfileFixtures(profile.uid);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(opened.isEmpty
                ? '${profile.name}: cover window already up to date.'
                : '${profile.name}: ${opened.length} cover date(s) refreshed.'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Resync failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(profile.uid));
    }
  }

  Future<void> _replaceAll(UserModel profile) async {
    List<UserModel> realTeachers = [];
    try {
      realTeachers = (await _userService.getAllTeachers())
          .where((t) => !t.isTemporary)
          .toList()
        ..sort((a, b) => a.name.compareTo(b.name));
    } catch (_) {}

    if (!mounted) return;
    if (realTeachers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No real teachers available to replace with.')),
      );
      return;
    }

    UserModel? chosen = realTeachers.first;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF161616),
          title: Text('Replace "${profile.name}" with a real teacher',
              style: const TextStyle(color: Colors.white)),
          content: DropdownButtonFormField<UserModel>(
            initialValue: chosen,
            dropdownColor: const Color(0xFF161616),
            style: const TextStyle(color: Colors.white),
            items: realTeachers
                .map((t) => DropdownMenuItem(value: t, child: Text(t.name)))
                .toList(),
            onChanged: (v) => setDialogState(() => chosen = v),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF4ADE80)),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Replace all units'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || chosen == null || !mounted) return;

    setState(() => _busyIds.add(profile.uid));
    try {
      final count = await _tempService.replaceAllSlotsWithRealTeacher(
        tempId: profile.uid,
        realTeacherId: chosen!.uid,
        realTeacherName: chosen!.name,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$count unit(s) permanently handed to ${chosen!.name}.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Replace failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(profile.uid));
    }
  }

  Future<void> _delete(UserModel profile, int heldSlots) async {
    final force = heldSlots > 0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF161616),
        title: const Text('Delete profile?', style: TextStyle(color: Colors.white)),
        content: Text(
          force
              ? '"${profile.name}" still holds $heldSlots weekly unit(s). Deleting will clear those back to vacant. Consider "Replace all" instead if a real teacher is taking over.'
              : 'Delete "${profile.name}"? This cannot be undone.',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFF87171)),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busyIds.add(profile.uid));
    try {
      await _tempService.deleteTempProfile(profile.uid, force: force);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Delete failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(profile.uid));
    }
  }

  Future<void> _resyncAll() async {
    setState(() => _resyncingAll = true);
    try {
      final total = await _tempService.resyncAllTempProfileFixtures();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Refreshed $total cover date(s) across all temp profiles.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Resync failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _resyncingAll = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0B0B0B),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0B0B0B),
        title: const Text('Temporary Profiles'),
        actions: [
          IconButton(
            tooltip: 'Resync all cover windows',
            icon: _resyncingAll
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync),
            onPressed: _resyncingAll ? null : _resyncAll,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _createProfile,
        icon: const Icon(Icons.add),
        label: const Text('New profile'),
      ),
      body: Column(
        children: [
          _buildAutoAssignToggle(),
          const Divider(color: Colors.white12, height: 1),
          Expanded(
            child: StreamBuilder<List<UserModel>>(
              stream: _tempService.watchTempProfiles(),
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator(color: Colors.white));
                }
                final profiles = snapshot.data!;
                if (profiles.isEmpty) {
                  return const Center(
                    child: Text(
                      'No temporary profiles yet. Tap "New profile" to create one.',
                      style: TextStyle(color: Colors.white60, fontSize: 15),
                    ),
                  );
                }
                return ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: profiles.length,
                  itemBuilder: (context, index) => _buildProfileCard(profiles[index]),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAutoAssignToggle() {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: FutureBuilder<bool>(
        future: _adminConfig.getAutoAssignTempProfileFixtures(),
        builder: (context, snapshot) {
          final enabled = snapshot.data ?? false;
          return Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF161616),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Auto-assign temp profile cover',
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Off by default: a temp profile\'s units are always open for claim/manual assignment, but never picked automatically until this is on.',
                        style: TextStyle(color: Colors.white60, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: enabled,
                  onChanged: (v) async {
                    await _adminConfig.setAutoAssignTempProfileFixtures(v);
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildProfileCard(UserModel profile) {
    final isBusy = _busyIds.contains(profile.uid);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF161616),
        borderRadius: BorderRadius.circular(14),
        border: const Border(left: BorderSide(color: Color(0xFF4F8CFF), width: 4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  profile.name,
                  style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF4F8CFF).withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Text(
                  'TEMP',
                  style: TextStyle(color: Color(0xFF4F8CFF), fontSize: 11, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          FutureBuilder<int>(
            future: _tempService.countHeldSlots(profile.uid),
            builder: (context, snap) {
              final count = snap.data ?? 0;
              return Text(
                '$count weekly unit(s) held — perpetually open for cover until replaced.',
                style: const TextStyle(color: Colors.white60, fontSize: 13),
              );
            },
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: isBusy ? null : () => _rename(profile),
                icon: const Icon(Icons.edit, size: 16),
                label: const Text('Rename'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white70,
                  side: const BorderSide(color: Colors.white24),
                ),
              ),
              OutlinedButton.icon(
                onPressed: isBusy ? null : () => _resyncOne(profile),
                icon: const Icon(Icons.sync, size: 16),
                label: const Text('Resync cover'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white70,
                  side: const BorderSide(color: Colors.white24),
                ),
              ),
              ElevatedButton.icon(
                onPressed: isBusy ? null : () => _replaceAll(profile),
                icon: const Icon(Icons.swap_horiz, size: 16),
                label: const Text('Replace all'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF4ADE80),
                  foregroundColor: Colors.black,
                ),
              ),
              FutureBuilder<int>(
                future: _tempService.countHeldSlots(profile.uid),
                builder: (context, snap) {
                  final count = snap.data ?? 0;
                  return OutlinedButton.icon(
                    onPressed: isBusy ? null : () => _delete(profile, count),
                    icon: const Icon(Icons.delete_outline, size: 16, color: Color(0xFFF87171)),
                    label: const Text('Delete', style: TextStyle(color: Color(0xFFF87171))),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Color(0xFFF87171)),
                    ),
                  );
                },
              ),
              if (isBusy)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
