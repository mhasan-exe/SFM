import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/services/admin_config_service.dart';
import '../../../core/services/fixture_service.dart';
import '../../../core/services/user_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_background.dart';
import '../../../core/widgets/glass_card.dart';
import '../../../core/widgets/week_navigator_bar.dart';
import '../../../models/fixture_model.dart';

class AdminFixtureManagementPage extends StatefulWidget {
  const AdminFixtureManagementPage({super.key});

  @override
  State<AdminFixtureManagementPage> createState() =>
      _AdminFixtureManagementPageState();
}

class _AdminFixtureManagementPageState extends State<AdminFixtureManagementPage> {
  static const int _pageSize = 10;

  final FixtureService fixtureService = FixtureService();
  int _selectedTab = 0;
  int _page = 0;
  Timer? _escalationTimer;
  bool _resyncing = false;
  late final Stream<bool> _marketplaceEnabledStream;

  // Which week's fixtures the list below shows. Every fixture is already
  // tied to a specific class date (see FixtureModel), but before this
  // there was no way to browse by date at all — just an unfiltered,
  // paginated dump of every fixture that ever existed at a given status.
  // Defaults to the current week so nothing changes for anyone who
  // doesn't touch the navigator.
  DateTime _selectedDate = DateTime.now();

  void _selectTab(int index) {
    setState(() {
      _selectedTab = index;
      _page = 0; // reset paging whenever the admin switches tabs
    });
  }

  @override
  void initState() {
    super.initState();
    _marketplaceEnabledStream = AdminConfigService().watchAllowFixtureMarketplace();
    // Run once immediately, then keep checking every minute so unclaimed
    // fixtures get escalated to admin as soon as their claim window closes
    // — not just when someone happens to open this page.
    _runEscalationCheck();
    _escalationTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _runEscalationCheck(),
    );
  }

  @override
  void dispose() {
    _escalationTimer?.cancel();
    super.dispose();
  }

  Future<void> _resyncFixtureData() async {
    setState(() => _resyncing = true);
    try {
      final result = await fixtureService.resyncFixtureData();
      if (!mounted) return;
      final repaired = result['teachersRepaired'] as int? ?? 0;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            repaired > 0
                ? 'Resync complete: corrected $repaired teacher unit count(s).'
                : 'Resync complete: everything already matches.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Resync failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _resyncing = false);
    }
  }

  Future<void> _runEscalationCheck() async {
    try {
      await fixtureService.expireFixtures();
      await fixtureService.autoAssignNearStartFixtures();
      await fixtureService.escalateUnclaimedFixtures();
    } catch (_) {
      // Silent: this is a background housekeeping check, not a user action.
    }
  }

  int _teacherUnits(Map<String, dynamic> teacher, Map<String, int> livePermanentUnits) {
    final defaultUnits = livePermanentUnits[teacher['uid']?.toString() ?? ''] ?? 0;
    final fixtureUnits = (teacher['fixtureUnits'] as num?)?.toInt() ?? 0;
    return defaultUnits + fixtureUnits;
  }

  Future<void> _assignFixture(Map<String, dynamic> fixture) async {
    // Show a spinner immediately — gathering teachers + recommendations +
    // live unit counts is 3 network round trips, and firing the dialog only
    // once all three come back (with no feedback in between) made the
    // "Assign Teacher" button feel unresponsive/broken on a slow connection.
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    List<QueryDocumentSnapshot<Map<String, dynamic>>> teachers;
    int maxUnits;
    Set<String> recommendedIds;
    Map<String, int> livePermanentUnits;
    FixtureModel fixtureModel;

    try {
      final teachersSnapshot = await FirebaseFirestore.instance
          .collection('users')
          .where('role', isEqualTo: 'teacher')
          .get();

      maxUnits = await AdminConfigService().getMaxUnitsPerTeacher();
      fixtureModel = FixtureModel.fromMap(
        fixture['id'].toString(),
        Map<String, dynamic>.from(fixture),
      );
      final recommended = await fixtureService.getRecommendedTeachers(fixtureModel, limit: 5);
      recommendedIds = recommended.map((r) => r['teacherId'] as String).toSet();
      // One bulk query for every teacher's REAL permanent unit count — see
      // UserService.getLivePermanentUnitsForAllTeachers for why this can't
      // just be read off each teacher's `defaultUnits` field.
      livePermanentUnits = await UserService().getLivePermanentUnitsForAllTeachers();
      teachers = [...teachersSnapshot.docs];
    } catch (e) {
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop(); // close the spinner
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Couldn\'t load teachers: $e')),
      );
      return;
    }

    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop(); // close the spinner

    // Recommended teachers float to the top so the admin sees the best fit
    // first instead of an alphabetical/unsorted dump.
    teachers.sort((a, b) {
      final aRec = recommendedIds.contains(a.id);
      final bRec = recommendedIds.contains(b.id);
      if (aRec != bRec) return aRec ? -1 : 1;
      final aName = (a.data()['name']?.toString() ?? '');
      final bName = (b.data()['name']?.toString() ?? '');
      return aName.toLowerCase().compareTo(bName.toLowerCase());
    });

    final existingClaimId = fixture['claimedBy']?.toString();
    final existingClaimName = fixture['claimedByName']?.toString();

    String? selectedTeacherId = existingClaimId != null && existingClaimId.isNotEmpty
        ? existingClaimId
        : null;
    String searchText = '';
    bool submitting = false;

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: !submitting,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final visibleTeachers = searchText.isEmpty
                ? teachers
                : teachers.where((doc) {
                    final name = (doc.data()['name']?.toString() ?? '').toLowerCase();
                    final email = (doc.data()['email']?.toString() ?? '').toLowerCase();
                    return name.contains(searchText) || email.contains(searchText);
                  }).toList();

            return AlertDialog(
              title: const Text('Assign Fixture'),
              content: SizedBox(
                width: 420,
                // Constrained height + its own scroll view: an unconstrained
                // column of teacher tiles plus a search field could overflow
                // the dialog on a school with a large staff list.
                height: MediaQuery.of(context).size.height * 0.55,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (existingClaimId != null && existingClaimId.isNotEmpty) ...[
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.orange.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          'Already claimed by ${existingClaimName ?? 'a teacher'}. '
                          'Assigning someone else will override that claim.',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    TextField(
                      autofocus: false,
                      decoration: InputDecoration(
                        hintText: 'Search teachers…',
                        prefixIcon: const Icon(Icons.search, size: 20),
                        isDense: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onChanged: (v) => setDialogState(() => searchText = v.trim().toLowerCase()),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Select a teacher to assign:',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Expanded(
                      child: visibleTeachers.isEmpty
                          ? const Center(child: Text('No teachers match your search'))
                          : ListView.builder(
                              itemCount: visibleTeachers.length,
                              itemBuilder: (context, i) {
                                final doc = visibleTeachers[i];
                                final teacher = doc.data();
                                final units = _teacherUnits(teacher, livePermanentUnits);
                                final isDisabled = units >= maxUnits;
                                final isRecommended = recommendedIds.contains(doc.id);
                                final isCurrentClaimant = doc.id == existingClaimId;

                                return RadioListTile<String>(
                                  contentPadding: EdgeInsets.zero,
                                  value: doc.id,
                                  groupValue: selectedTeacherId,
                                  onChanged: isDisabled
                                      ? null
                                      : (value) => setDialogState(() => selectedTeacherId = value),
                                  title: Row(
                                    children: [
                                      Flexible(child: Text(teacher['name']?.toString() ?? 'Unknown')),
                                      if (isRecommended) ...[
                                        const SizedBox(width: 6),
                                        const Icon(Icons.auto_awesome, size: 14, color: Colors.greenAccent),
                                      ],
                                      if (isCurrentClaimant) ...[
                                        const SizedBox(width: 6),
                                        const Icon(Icons.flag, size: 14, color: Colors.orangeAccent),
                                      ],
                                    ],
                                  ),
                                  subtitle: Text(
                                    [
                                      '$units/$maxUnits units',
                                      if (isRecommended) 'Recommended',
                                      if (isCurrentClaimant) 'Claimed this',
                                      if (isDisabled) 'At quota',
                                    ].join(' · '),
                                  ),
                                  dense: true,
                                  controlAffinity: ListTileControlAffinity.leading,
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: submitting ? null : () => Navigator.of(dialogContext).pop(),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: (selectedTeacherId == null || submitting)
                      ? null
                      : () async {
                          final targetId = selectedTeacherId!;
                          final overridingClaim = existingClaimId != null &&
                              existingClaimId.isNotEmpty &&
                              targetId != existingClaimId;

                          if (overridingClaim) {
                            final confirmed = await showDialog<bool>(
                                  context: dialogContext,
                                  builder: (ctx) => AlertDialog(
                                    title: const Text('Override existing claim?'),
                                    content: Text(
                                      '${existingClaimName ?? 'A teacher'} already claimed this fixture. '
                                      'Assigning it to someone else will remove their claim.',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.of(ctx).pop(false),
                                        child: const Text('Cancel'),
                                      ),
                                      ElevatedButton(
                                        style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
                                        onPressed: () => Navigator.of(ctx).pop(true),
                                        child: const Text('Override'),
                                      ),
                                    ],
                                  ),
                                ) ??
                                false;
                            if (!confirmed) return;
                          }

                          setDialogState(() => submitting = true);
                          try {
                            final selectedTeacher = teachers.firstWhere((t) => t.id == targetId);
                            final teacherData = selectedTeacher.data();

                            await fixtureService.assignFixture(
                              fixtureId: fixture['id'].toString(),
                              teacherId: targetId,
                              teacherName: teacherData['name']?.toString() ?? 'Unknown',
                            );

                            if (!mounted) return;
                            Navigator.of(dialogContext).pop();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Fixture assigned successfully')),
                            );
                          } catch (e) {
                            setDialogState(() => submitting = false);
                            if (!mounted) return;
                            String message = 'Error: $e';
                            if (e is FirebaseException && e.code == 'permission-denied') {
                              // See fixture_service.dart's REVERSAL NOTE: an
                              // admin can do virtually everything this
                              // action needs under firestore.rules, so this
                              // almost always means the signed-in account
                              // isn't actually present in the `admins`
                              // collection server-side — even if the app is
                              // currently showing admin UI for it.
                              message = 'Assignment was rejected by Firestore '
                                  '(permission-denied) — nothing was saved. '
                                  'This usually means this account is missing '
                                  'from the "admins" collection on the server, '
                                  'even though the app shows admin features.';
                            }
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(message), duration: const Duration(seconds: 8)),
                            );
                          }
                        },
                  child: submitting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Text('Assign'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildFixtureCard(Map<String, dynamic> fixture, String status) {
    final className = fixture['className']?.toString() ?? 'Unknown Class';
    final day = fixture['day']?.toString() ?? 'Unknown';
    final unit = fixture['unit']?.toString() ?? '--';
    final startTime = fixture['startTime']?.toString() ?? '--:--';
    final endTime = fixture['endTime']?.toString() ?? '--:--';
    final claimedByName = fixture['claimedByName']?.toString();
    final assignedTeacherName = fixture['assignedTeacherName']?.toString();

    // The day name alone ("Monday") doesn't say WHICH Monday — and a
    // fixture is tied to one specific calendar date, not a recurring
    // weekly slot. Format the actual `date` field ('YYYY-MM-DD') into
    // something readable; fall back to just the day name for the rare
    // legacy pattern-only fixture that has no explicit date at all.
    final rawDate = fixture['date']?.toString() ?? '';
    String dateDisplay = day;
    if (rawDate.isNotEmpty) {
      final parsed = DateTime.tryParse(rawDate);
      dateDisplay = parsed != null ? '$day, ${DateFormat('MMM d, yyyy').format(parsed)}' : day;
    }

    return GlassCard(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    className,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Chip(
                  label: Text(
                    status,
                    style: const TextStyle(color: Colors.white),
                  ),
                  backgroundColor: _getStatusColor(status),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const Icon(Icons.calendar_today, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$dateDisplay - Unit $unit',
                    style: const TextStyle(fontSize: 14),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.access_time, size: 18),
                const SizedBox(width: 8),
                Text(
                  '$startTime - $endTime',
                  style: const TextStyle(fontSize: 14),
                ),
              ],
            ),
            if (claimedByName != null) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.person, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Claimed by: $claimedByName',
                      style: const TextStyle(fontSize: 14),
                    ),
                  ),
                ],
              ),
            ],
            if (assignedTeacherName != null) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.check_circle, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Assigned to: $assignedTeacherName',
                      style: const TextStyle(fontSize: 14),
                    ),
                  ),
                  if (fixture['autoAssigned'] == true)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.purpleAccent.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'Auto-assigned',
                        style: TextStyle(fontSize: 10.5, color: Colors.purpleAccent),
                      ),
                    ),
                ],
              ),
            ],
            if (status == 'available' || status == 'claimed') ...[
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () => _assignFixture(fixture),
                  icon: const Icon(Icons.person_add),
                  label: const Text('Assign Teacher'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Color _getStatusColor(String status) {
    switch (status) {
      case 'available':
        return Colors.blue;
      case 'claimed':
        return Colors.orange;
      case 'assigned':
        return Colors.green;
      case 'expired':
        return Colors.red;
      default:
        return Colors.grey;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const Text('Fixture Management'),
          elevation: 0,
          backgroundColor: Colors.transparent,
          actions: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Center(
                child: OutlinedButton.icon(
                  onPressed: _resyncing ? null : _resyncFixtureData,
                  icon: _resyncing
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.sync),
                  label: const Text('Resync'),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Center(
                child: ElevatedButton.icon(
                  onPressed: () async {
                    try {
                      await fixtureService
                          .expireFixtures()
                          .timeout(const Duration(seconds: 8));

                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Expired fixtures updated')),
                      );
                    } catch (e) {
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Error: $e')),
                      );
                    }
                  },
                  icon: const Icon(Icons.refresh),
                  label: const Text('Expiry'),
                ),
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            StreamBuilder<bool>(
              stream: _marketplaceEnabledStream,
              initialData: false,
              builder: (context, marketplaceSnap) {
                final marketplaceEnabled = marketplaceSnap.data ?? false;
                // The self-claim marketplace is closed by default (see
                // AdminConfigService.getAllowFixtureMarketplace), so a fresh
                // fixture can never end up "claimed" going forward — only
                // ever "available" until an admin assigns it. Hiding this
                // tab reflects that instead of showing an always-empty
                // bucket. Flipping the marketplace back on brings it right
                // back, live.
                if (!marketplaceEnabled && _selectedTab == 1) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _selectTab(0);
                  });
                }

                return LayoutBuilder(
                  builder: (context, constraints) {
                    final narrow = constraints.maxWidth < 600;
                    return Container(
                      margin: EdgeInsets.symmetric(
                        horizontal: narrow ? 12 : 16,
                        vertical: narrow ? 10 : 14,
                      ),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.withValues(alpha: 0.3)),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: narrow
                          ? Padding(
                              padding: const EdgeInsets.all(8),
                              child: Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                alignment: WrapAlignment.center,
                                children: [
                                  _buildTab('Available', 0, compact: true),
                                  if (marketplaceEnabled) _buildTab('Claimed', 1, compact: true),
                                  _buildTab('Assigned', 2, compact: true),
                                  _buildTab('Expired', 3, compact: true),
                                ],
                              ),
                            )
                          : Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                children: [
                                  _buildTab('Available', 0),
                                  if (marketplaceEnabled) _buildTab('Claimed', 1),
                                  _buildTab('Assigned', 2),
                                  _buildTab('Expired', 3),
                                ],
                              ),
                            ),
                    );
                  },
                );
              },
            ),
            Padding(
              padding: AppTheme.pagePadding(context),
              child: WeekNavigatorBar(
                selectedDate: _selectedDate,
                onDateChanged: (d) => setState(() {
                  _selectedDate = d;
                  _page = 0;
                }),
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: AppTheme.pagePadding(context),
                child: _buildTabContent(),
              ),
            ),
          ],
        ),
      ),
    );
  }



  Widget _buildTab(String label, int index, {bool compact = false}) {
    final selected = _selectedTab == index;

    final tab = GestureDetector(
      onTap: () => _selectTab(index),
      child: Container(
        padding: compact
            ? const EdgeInsets.symmetric(vertical: 10, horizontal: 12)
            : const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: selected ? Colors.blue.withValues(alpha: 0.2) : Colors.transparent,
          borderRadius: compact ? BorderRadius.circular(10) : null,
          border: compact
              ? null
              : Border(
                  bottom: BorderSide(
                    color: selected ? Colors.blue : Colors.transparent,
                    width: 3,
                  ),
                ),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: compact ? 12 : 12,
            color: selected ? Colors.blue : Colors.grey,
          ),
        ),
      ),
    );

    return compact ? tab : Expanded(child: tab);
  }


  Widget _buildTabContent() {
    final String status;
    switch (_selectedTab) {
      case 0:
        status = 'available';
        break;
      case 1:
        status = 'claimed';
        break;
      case 2:
        status = 'assigned';
        break;
      case 3:
        status = 'expired';
        break;
      default:
        status = 'available';
    }

    // FIX: this used to add .where('date', range) on top of the status
    // equality filter — that combination needs a composite Firestore
    // index that doesn't exist yet. Firestore rejects the query outright
    // when the index is missing, but the StreamBuilder below only checked
    // `!snapshot.hasData` to decide whether to show the spinner — never
    // `snapshot.hasError` — so a rejected query just never emits data and
    // the page spins forever with no error shown at all. Same status
    // query as before (no new index required), filtered down to the
    // selected week CLIENT-SIDE instead. Also added real error handling
    // below so if a query ever does fail for another reason, it shows an
    // actual message instead of spinning indefinitely.
    final weekDates = WeekNavigatorBar.datesInWeek(_selectedDate);
    String dateKey(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final startKey = dateKey(weekDates.first);
    final endKey = dateKey(weekDates.last);

    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection('fixtures')
          .where('status', isEqualTo: status)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'Could not load fixtures: ${snapshot.error}',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.redAccent),
              ),
            ),
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final fixtures = snapshot.data!.docs.where((d) {
          final date = (d.data() as Map)['date'] as String? ?? '';
          return date.isNotEmpty && date.compareTo(startKey) >= 0 && date.compareTo(endKey) <= 0;
        }).toList();

        if (fixtures.isEmpty) {
          return Center(
            child: Text('No $status fixtures this week'),
          );
        }

        final paged = _paginate(fixtures);

        return Column(
          children: [
            ...paged.items.map((doc) {
              final fixture = <String, dynamic>{
                ...doc.data() as Map<String, dynamic>,
                'id': doc.id,
              };

              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _buildFixtureCard(fixture, status),
              );
            }),
            _buildPaginationFooter(paged.page, paged.totalPages),
          ],
        );
      },
    );
  }

  /// Slices [items] down to the current page, clamping [_page] so switching
  /// to a shorter list (e.g. after a fixture gets assigned) never leaves the
  /// view stuck past the end.
  ({List<T> items, int page, int totalPages}) _paginate<T>(List<T> items) {
    final totalPages = ((items.length / _pageSize).ceil()).clamp(1, 1 << 30).toInt();
    final page = _page.clamp(0, totalPages - 1).toInt();
    final start = page * _pageSize;
    final end = (start + _pageSize).clamp(0, items.length).toInt();
    return (items: items.sublist(start, end), page: page, totalPages: totalPages);
  }

  Widget _buildPaginationFooter(int page, int totalPages) {
    if (totalPages <= 1) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            onPressed: page > 0 ? () => setState(() => _page = page - 1) : null,
            icon: const Icon(Icons.chevron_left),
          ),
          Text('Page ${page + 1} of $totalPages'),
          IconButton(
            onPressed: page < totalPages - 1 ? () => setState(() => _page = page + 1) : null,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
    );
  }
}
