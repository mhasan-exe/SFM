import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../core/widgets/glass_card.dart';
import '../../core/theme/app_theme.dart';

import '../../core/services/admin_config_service.dart';
import '../../core/services/admin_service.dart';
import '../../core/services/user_service.dart';

import '../../models/user_model.dart';
import '../timetable/teacher_timetable_screen.dart';

class ProfilesScreen extends StatefulWidget {
  const ProfilesScreen({super.key});

  @override
  State<ProfilesScreen> createState() => _ProfilesScreenState();
}

class _ProfilesScreenState extends State<ProfilesScreen> {
  static const int _pageSize = 12;

  bool _isAdmin = false;
  bool _resyncing = false;

  StreamSubscription<List<UserModel>>? _teachersSub;

  // Cached, not rebuilt-from-scratch on every Firestore snapshot. The old
  // implementation nested a FutureBuilder (for live unit counts) inside the
  // StreamBuilder that watches teachers, so *every* snapshot event — even an
  // unrelated metadata blip — kicked off a brand-new Future and reset that
  // FutureBuilder to its loading state. That's what made the grid "flash"
  // to nothing every time the underlying data refreshed. Fetching live
  // units ourselves and only calling setState once the result is in means
  // the previously-rendered cards keep showing until the fresh numbers are
  // ready — no more disappearing/flicker.
  List<UserModel> _teachers = [];
  Map<String, int> _liveUnits = {};
  int _maxUnits = 24;
  bool _initialLoading = true;
  Object? _loadError;

  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  int _page = 0;

  @override
  void initState() {
    super.initState();
    AdminService().isAdmin().then((value) {
      if (mounted) setState(() => _isAdmin = value);
    });
    AdminConfigService().getMaxUnitsPerTeacher().then((value) {
      if (mounted) setState(() => _maxUnits = value);
    });
    _searchController.addListener(() {
      setState(() {
        _query = _searchController.text.trim().toLowerCase();
        _page = 0; // reset to first page whenever the search changes
      });
    });
    _subscribeToTeachers();
  }

  void _subscribeToTeachers() {
    _teachersSub = UserService().watchTeachers().listen(
      (teachers) {
        if (!mounted) return;
        setState(() {
          _teachers = teachers;
          _initialLoading = false;
          _loadError = null;
        });
        _refreshLiveUnits();
      },
      onError: (e) {
        if (!mounted) return;
        setState(() {
          _loadError = e;
          _initialLoading = false;
        });
      },
    );
  }

  Future<void> _refreshLiveUnits() async {
    try {
      final units = await UserService().getLivePermanentUnitsForAllTeachers();
      if (!mounted) return;
      setState(() => _liveUnits = units);
    } catch (_) {
      // Keep showing whatever units we already had rather than clearing
      // the grid over a transient failure fetching the live counts.
    }
  }

  @override
  void dispose() {
    _teachersSub?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _resyncTeachers() async {
    setState(() => _resyncing = true);
    try {
      final result = await AdminService().resyncTeachersFromAuth();
      final created = result['created'] ?? 0;
      final total = result['totalAuthUsers'] ?? 0;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            created > 0
                ? 'Re-sync complete: created $created missing profile(s) out of $total Auth account(s).'
                : 'Re-sync complete: every Auth account ($total) already has a profile.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Re-sync failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _resyncing = false);
    }
  }

  List<UserModel> get _filteredTeachers {
    if (_query.isEmpty) return _teachers;
    return _teachers.where((t) {
      return t.name.toLowerCase().contains(_query) ||
          t.email.toLowerCase().contains(_query);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    if (_loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 40, color: Colors.redAccent),
              const SizedBox(height: 12),
              const Text(
                'Couldn\'t load teacher profiles',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
              ),
              const SizedBox(height: 6),
              Text(
                '$_loadError',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 12),
              ),
              // If this shows "permission-denied", the signed-in account's
              // email isn't covered by the @akesp.net allow-list in
              // Firestore rules' isAllowedDomain() — that's the rules
              // doing their job, not a bug in this screen.
              if (_isAdmin) ...[
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: _resyncing ? null : _resyncTeachers,
                  icon: _resyncing
                      ? const SizedBox(
                          width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.sync),
                  label: const Text('Re-sync teachers from Auth'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (_initialLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_teachers.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('No Teachers Found'),
            if (_isAdmin) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _resyncing ? null : _resyncTeachers,
                icon: _resyncing
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.sync),
                label: const Text('Re-sync teachers from Auth'),
              ),
            ],
          ],
        ),
      );
    }

    final filtered = _filteredTeachers;
    final totalPages = ((filtered.length / _pageSize).ceil()).clamp(1, 1 << 30).toInt();
    final page = _page.clamp(0, totalPages - 1).toInt();
    final start = page * _pageSize;
    final end = (start + _pageSize).clamp(0, filtered.length).toInt();
    final pageItems = filtered.isEmpty ? <UserModel>[] : filtered.sublist(start, end);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth > 900;
        final crossAxisCount = isWide ? 3 : 1;

        return Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                  AppTheme.pagePadding(context).horizontal / 2, 12, AppTheme.pagePadding(context).horizontal / 2, 0),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      decoration: InputDecoration(
                        hintText: 'Search teachers by name or email',
                        prefixIcon: const Icon(Icons.search, size: 20),
                        isDense: true,
                        suffixIcon: _query.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.clear, size: 18),
                                onPressed: () => _searchController.clear(),
                              ),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ),
                  if (_isAdmin) ...[
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: _resyncing ? null : _resyncTeachers,
                      icon: _resyncing
                          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.sync, size: 18),
                      label: const Text('Re-sync'),
                    ),
                  ],
                ],
              ),
            ),
            if (filtered.isEmpty)
              const Expanded(
                child: Center(child: Text('No teachers match your search')),
              )
            else ...[
              Expanded(
                child: GridView.builder(
                  padding: AppTheme.pagePadding(context),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: crossAxisCount,
                    crossAxisSpacing: 16,
                    mainAxisSpacing: 16,
                    // A fixed, generous height instead of an aspect ratio: the
                    // card's content (avatar row + two stat chips + a progress
                    // bar + two action buttons) doesn't scale with width, so a
                    // ratio-based height was overflowing on narrower phones.
                    mainAxisExtent: 268,
                  ),
                  itemCount: pageItems.length,
                  itemBuilder: (context, index) {
                    final teacher = pageItems[index];
                    return _TeacherCard(
                      key: ValueKey(teacher.uid),
                      teacher: teacher,
                      maxUnits: _maxUnits,
                      livePermanentUnits: _liveUnits[teacher.uid] ?? 0,
                      isAdmin: _isAdmin,
                    )
                        .animate()
                        .fadeIn(duration: 300.ms)
                        .slideY(begin: 0.1);
                  },
                ),
              ),
              if (totalPages > 1)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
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
                ),
            ],
          ],
        );
      },
    );
  }
}

class _TeacherCard extends StatelessWidget {
  final UserModel teacher;
  final int maxUnits;
  final int livePermanentUnits;
  final bool isAdmin;

  const _TeacherCard({
    super.key,
    required this.teacher,
    required this.maxUnits,
    required this.livePermanentUnits,
    this.isAdmin = false,
  });

  Future<void> _deleteTeacher(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete teacher?'),
        content: Text(
          'This removes ${teacher.name}\'s profile, takes them off every class\'s '
          'unit config, and clears any timetable slots assigned to them. '
          'This does NOT delete their sign-in account — if they sign in again, '
          'a fresh blank profile will be created automatically.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await AdminService().deleteTeacher(teacher.uid);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${teacher.name} deleted.')),
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to delete: $e')),
      );
    }
  }

  void _openTimetable(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(teacher.name)),
          body: TeacherTimetableScreen(
            teacherId: teacher.uid,
            teacherName: teacher.name,
          ),
        ),
      ),
    );
  }

  void _showProfileSheet(BuildContext context) {
    final total = livePermanentUnits + teacher.fixtureUnits;
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Theme.of(ctx).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _SafeAvatar(photoUrl: teacher.photoUrl, radius: 28),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(teacher.name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                      Text(teacher.email, style: TextStyle(color: Colors.grey.shade400)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            _detailRow('Role', teacher.role),
            _detailRow('Permanent units / week', '$livePermanentUnits'),
            _detailRow('Fixture (cover) units / week', '${teacher.fixtureUnits}'),
            _detailRow('Total weekly load', '$total / $maxUnits'),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  _openTimetable(context);
                },
                icon: const Icon(Icons.calendar_month),
                label: const Text('View Full Timetable'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(color: Colors.grey.shade400)),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = livePermanentUnits + teacher.fixtureUnits;

    return GlassCard(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                _SafeAvatar(photoUrl: teacher.photoUrl, radius: 24),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        teacher.name,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        teacher.email,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Colors.grey.shade400, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  onSelected: (value) {
                    if (value == 'timetable') _openTimetable(context);
                    if (value == 'profile') _showProfileSheet(context);
                    if (value == 'delete') _deleteTeacher(context);
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'timetable', child: Text('Open Timetable')),
                    const PopupMenuItem(value: 'profile', child: Text('View Profile')),
                    if (isAdmin)
                      const PopupMenuItem(
                        value: 'delete',
                        child: Text('Delete Teacher', style: TextStyle(color: Colors.redAccent)),
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _StatChip(title: 'Permanent', value: '$livePermanentUnits', color: Colors.amber),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _StatChip(title: 'Fixtures', value: '${teacher.fixtureUnits}', color: Colors.redAccent),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                const Text('Weekly Load', style: TextStyle(fontSize: 12)),
                const Spacer(),
                Text('$total / $maxUnits', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: LinearProgressIndicator(
                value: (total / maxUnits).clamp(0, 1),
                minHeight: 10,
                backgroundColor: Colors.white.withValues(alpha: 0.08),
                valueColor: AlwaysStoppedAnimation(total >= maxUnits ? Colors.red : Colors.blue),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () => _openTimetable(context),
                    icon: const Icon(Icons.calendar_month, size: 18),
                    label: const Text('Timetable'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _showProfileSheet(context),
                    icon: const Icon(Icons.badge_outlined, size: 18),
                    label: const Text('Profile'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// CircleAvatar with a remote image crashes the whole render tree if the
/// image fails to load — `backgroundImage` has no built-in fallback. This
/// widget catches that and falls back to a plain person icon instead.
///
/// Root cause of the "missing CORS header" console errors: `photoUrl` is
/// always Google's raw Sign-In photo URL (`user.photoURL` — see
/// UserService._createUserIfNotExistsWithRetry), i.e. a bare
/// `lh3.googleusercontent.com/a/...` link with no size suffix. Flutter
/// Web's CanvasKit renderer loads images via a real cross-origin `fetch()`
/// (not an `<img>` tag), and Google's CDN does NOT reliably attach
/// `Access-Control-Allow-Origin` to that bare, unsized URL — only to the
/// sized/cropped variant (`=sNN-c`). That's a property of Google's CDN,
/// not something any Dart/Flutter code can add a missing header to; the
/// browser is correctly refusing a response Google itself didn't mark as
/// shareable. [_corsSafeUrl] below rewrites the URL to the sized form,
/// which is the documented fix for this exact class of failure. On top of
/// that, an occasional 429 (Google rate-limiting hotlinked photos) is
/// transient, so one automatic retry after a short delay is attempted
/// before giving up and showing the fallback icon for good.
class _SafeAvatar extends StatefulWidget {
  final String? photoUrl;
  final double radius;

  const _SafeAvatar({required this.photoUrl, required this.radius});

  @override
  State<_SafeAvatar> createState() => _SafeAvatarState();
}

class _SafeAvatarState extends State<_SafeAvatar> {
  bool _failed = false;
  int _attempt = 0;

  static const _maxAttempts = 2;

  String? _corsSafeUrl(String? url) {
    if (url == null || url.isEmpty) return url;
    final isGooglePhoto = url.contains('googleusercontent.com');
    if (!isGooglePhoto) return url;
    // Already has a size directive (e.g. "=s96-c" or "=s96")? Leave it alone.
    if (RegExp(r'=s\d').hasMatch(url)) return url;
    final sizePx = (widget.radius * 2).clamp(64, 512).round();
    return '$url=s$sizePx-c';
  }

  @override
  void didUpdateWidget(_SafeAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.photoUrl != widget.photoUrl) {
      setState(() {
        _failed = false;
        _attempt = 0;
      });
    }
  }

  void _handleError() {
    if (!mounted) return;
    if (_attempt < _maxAttempts) {
      // Brief backoff before the one retry — long enough to ride out a
      // transient rate-limit response without making the avatar visibly
      // flicker in and out.
      Future.delayed(Duration(milliseconds: 600 * (_attempt + 1)), () {
        if (mounted) setState(() => _attempt++);
      });
    } else {
      setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final safeUrl = _corsSafeUrl(widget.photoUrl);
    final showImage = !_failed && safeUrl != null && safeUrl.isNotEmpty;
    return CircleAvatar(
      radius: widget.radius,
      // Keying on the attempt count forces Flutter to construct a brand new
      // NetworkImage (and therefore issue a fresh network request) on
      // retry, instead of reusing the same failed image in its cache.
      backgroundImage: showImage ? NetworkImage('$safeUrl#retry-$_attempt') : null,
      onBackgroundImageError: showImage ? (_, __) => _handleError() : null,
      child: showImage ? null : const Icon(Icons.person),
    );
  }
}

class _StatChip extends StatelessWidget {
  final String title;
  final String value;
  final Color color;

  const _StatChip({required this.title, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: TextStyle(color: Colors.grey.shade400, fontSize: 11)),
          const SizedBox(height: 4),
          Text(value, style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: color)),
        ],
      ),
    );
  }
}
