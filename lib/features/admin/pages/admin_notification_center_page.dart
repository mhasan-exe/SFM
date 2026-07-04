import 'package:flutter/material.dart';

import '../../../core/services/notification_service.dart';
import '../../../core/services/admin_service.dart';

/// Shared notification center for everyone. Admins see every notification
/// in the system (their own + every teacher's); regular teachers only ever
/// see their own — enforced both here (which stream we pick) and at the
/// Firestore rules layer (so it's not just a client-side restriction).
class AdminNotificationCenterPage extends StatefulWidget {
  const AdminNotificationCenterPage({super.key});

  @override
  State<AdminNotificationCenterPage> createState() =>
      _AdminNotificationCenterPageState();
}

class _AdminNotificationCenterPageState
    extends State<AdminNotificationCenterPage> {
  static const int _pageSize = 15;

  final _notificationService = NotificationService();
  late final Future<bool> _isAdminFuture;
  bool _markingAll = false;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _notificationService.initialize();
    _isAdminFuture = AdminService().isAdmin();
  }

  Future<void> _markAsRead(Map<String, dynamic> doc) async {
    final id = doc['id'] as String?;
    if (id == null || id.isEmpty) return;
    await _notificationService.markNotificationAsRead(id);
  }

  Future<void> _markAllAsRead() async {
    setState(() => _markingAll = true);
    try {
      final count = await _notificationService.markAllNotificationsAsRead();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(count > 0 ? 'Marked $count notification(s) as read.' : 'Nothing to mark — you\'re all caught up.'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Couldn\'t mark all as read: $e')),
      );
    } finally {
      if (mounted) setState(() => _markingAll = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: FutureBuilder<bool>(
        future: _isAdminFuture,
        builder: (context, adminSnap) {
          final isAdmin = adminSnap.data ?? false;

          return StreamBuilder<List<Map<String, dynamic>>>(
            stream: isAdmin
                ? _notificationService.watchAllNotifications()
                : _notificationService.watchNotifications(),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Failed to load notifications: ${snapshot.error}',
                      style: const TextStyle(color: Colors.redAccent),
                      textAlign: TextAlign.center,
                    ),
                  ),
                );
              }

              if (snapshot.connectionState != ConnectionState.active &&
                  !snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }

              final notifications = snapshot.data ?? [];
              final hasUnread = notifications.any((n) => n['read'] != true);

              final totalPages = notifications.isEmpty
                  ? 1
                  : (notifications.length / _pageSize).ceil();
              final page = _page.clamp(0, totalPages - 1).toInt();
              final start = page * _pageSize;
              final end = (start + _pageSize).clamp(0, notifications.length).toInt();
              final pageItems =
                  notifications.isEmpty ? <Map<String, dynamic>>[] : notifications.sublist(start, end);

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            isAdmin ? 'All notifications (admin view)' : 'Your notifications',
                            style: const TextStyle(color: Colors.white60, fontSize: 12),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: (!hasUnread || _markingAll) ? null : _markAllAsRead,
                          icon: _markingAll
                              ? const SizedBox(
                                  width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.done_all, size: 18),
                          label: const Text('Mark all as read'),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: notifications.isEmpty
                        ? const Center(child: Text('No notifications yet'))
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                            itemCount: pageItems.length,
                            separatorBuilder: (_, __) => const SizedBox(height: 12),
                            itemBuilder: (context, index) {
                              final n = pageItems[index];

                              final title = n['title']?.toString() ?? 'Notification';
                              final body = n['body']?.toString() ?? '';
                              final read = (n['read'] as bool?) ?? false;
                              final recipientId = n['userId']?.toString();

                              return Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(14),
                                  color: Colors.white.withValues(alpha: 0.06),
                                  border: Border.all(
                                    color: read
                                        ? Colors.white.withValues(alpha: 0.06)
                                        : Colors.blue.withValues(alpha: 0.35),
                                  ),
                                ),
                                child: ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(
                                    title,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: read ? Colors.white70 : Colors.white,
                                    ),
                                  ),
                                  subtitle: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (body.isNotEmpty) Text(body),
                                      if (isAdmin && recipientId != null && recipientId.isNotEmpty)
                                        Padding(
                                          padding: const EdgeInsets.only(top: 4),
                                          child: Text(
                                            'To: ${recipientId.length > 8 ? recipientId.substring(0, 8) : recipientId}…',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: Colors.white38,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  trailing: read
                                      ? const Icon(Icons.check_circle, color: Colors.greenAccent)
                                      : const Icon(Icons.circle, size: 10, color: Colors.blueAccent),
                                  onTap: () async {
                                    if (!read) {
                                      await _markAsRead(n);
                                    }
                                  },
                                ),
                              );
                            },
                          ),
                  ),
                  if (notifications.isNotEmpty && totalPages > 1)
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
              );
            },
          );
        },
      ),
    );
  }
}
