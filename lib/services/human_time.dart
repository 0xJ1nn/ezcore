// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/// Small display helpers shared by the library dock, tiles, and cards.
///
/// These are presentation only — no logic depends on the strings, and no
/// value is invented: every formatter takes a value the app already
/// tracks and renders it honestly, or says it isn't known yet.
library;

/// "Never" / "Just now" / "2 days ago" / "12 Mar 2026" for a stored
/// epoch-millis stamp. A zero stamp means "never played", not "epoch".
String lastPlayedLabel(int epochMs) {
  if (epochMs <= 0) return 'Never played';
  final then = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final diff = DateTime.now().difference(then);
  if (diff.isNegative || diff.inMinutes < 1) return 'Just now';
  if (diff.inHours < 1) return '${diff.inMinutes} min ago';
  if (diff.inHours < 24) return '${diff.inHours} hr ago';
  if (diff.inDays == 1) return 'Yesterday';
  if (diff.inDays < 7) return '${diff.inDays} days ago';
  if (diff.inDays < 365) {
    return '${(diff.inDays / 7).floor()} wk ago';
  }
  // A year-old date reads short: it is a fact line in a dock or a row.
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${then.day} ${months[then.month - 1]} ${then.year}';
}

/// Byte count as a short, honest label.
String fileSizeLabel(int bytes) {
  if (bytes <= 0) return 'Unknown';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Count label that pluralises honestly: 1 state / 0 states / 12 states.
String countLabel(int n, String singular, [String? plural]) =>
    n == 1 ? '1 $singular' : '$n ${plural ?? '${singular}s'}';

/// "14h 22m" / "22m" for a recorded play time, or null when [ms] is zero or
/// less: an unknown value is left out rather than shown as a dash.
String? formatPlaytime(int ms) {
  if (ms <= 0) return null;
  final hours = ms ~/ 3600000;
  final minutes = (ms ~/ 60000) % 60;
  if (hours == 0) return '${minutes}m';
  return '${hours}h ${minutes.toString().padLeft(2, '0')}m';
}
