/// Pure display helpers for API values. No locale package: the API already
/// sends campus-local times as `HH:mm` strings and dates as `YYYY-MM-DD`.
library;

import 'package:flutter/material.dart';

import '../widgets/status_indicator.dart';

const List<String> _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];
const List<String> _weekdays = [
  'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun',
];

/// `2026-10-11` → `Sat, 11 Oct`. Returns the raw string when unparseable.
String formatServiceDate(String iso) {
  final date = DateTime.tryParse(iso);
  if (date == null) return iso;
  return '${_weekdays[date.weekday - 1]}, ${date.day} ${_months[date.month - 1]}';
}

/// Short relative label for notification timestamps.
String formatRelative(String isoTimestamp, {DateTime? now}) {
  final ts = DateTime.tryParse(isoTimestamp);
  if (ts == null) return '';
  final local = ts.toLocal();
  final reference = now ?? DateTime.now();
  final days = DateTime(reference.year, reference.month, reference.day)
      .difference(DateTime(local.year, local.month, local.day))
      .inDays;
  if (days <= 0) return 'Today';
  if (days == 1) return 'Yesterday';
  if (days < 7) return '$days days ago';
  return '${local.day} ${_months[local.month - 1]}';
}

/// `HH:mm` 24h → `7:15 AM`. Returns the raw string when unparseable.
String formatClock(String hhmm) {
  final parts = hhmm.split(':');
  if (parts.length != 2) return hhmm;
  final hour = int.tryParse(parts[0]);
  final minute = int.tryParse(parts[1]);
  if (hour == null || minute == null) return hhmm;
  final suffix = hour >= 12 ? 'PM' : 'AM';
  final h12 = hour % 12 == 0 ? 12 : hour % 12;
  return '$h12:${minute.toString().padLeft(2, '0')} $suffix';
}

/// Parses `#rrggbb` route branding colors; null when absent/invalid so the UI
/// falls back to the theme primary instead of guessing.
Color? parseHexColor(String? hex) {
  if (hex == null) return null;
  final raw = hex.startsWith('#') ? hex.substring(1) : hex;
  if (raw.length != 6) return null;
  final value = int.tryParse(raw, radix: 16);
  if (value == null) return null;
  return Color(0xFF000000 | value);
}

/// Journey status (latest BoardingEvent) → accessible pill.
({String label, IconData icon, StatusTone tone}) journeyStatusStyle(
    String? status) {
  switch (status) {
    case 'BOARDED':
      return (label: 'On board', icon: Icons.directions_bus, tone: StatusTone.ok);
    case 'ALIGHTED':
      return (label: 'Trip completed', icon: Icons.flag_outlined, tone: StatusTone.info);
    case 'WAITING':
      return (label: 'Waiting for pickup', icon: Icons.schedule, tone: StatusTone.warn);
    case 'ABSENT':
      return (label: 'Marked absent', icon: Icons.person_off_outlined, tone: StatusTone.danger);
    case 'NO_SHOW':
      return (label: 'No show', icon: Icons.error_outline, tone: StatusTone.danger);
    default:
      return (label: 'No trip today', icon: Icons.event_busy_outlined, tone: StatusTone.neutral);
  }
}

/// History outcome → accessible pill.
({String label, IconData icon, StatusTone tone}) outcomeStyle(String outcome) {
  switch (outcome) {
    case 'COMPLETED':
      return (label: 'Completed', icon: Icons.check_circle_outline, tone: StatusTone.ok);
    case 'IN_PROGRESS':
      return (label: 'In progress', icon: Icons.directions_bus, tone: StatusTone.info);
    case 'WAITING':
      return (label: 'Waiting', icon: Icons.schedule, tone: StatusTone.warn);
    case 'ABSENT':
      return (label: 'Absent', icon: Icons.person_off_outlined, tone: StatusTone.danger);
    case 'NO_SHOW':
      return (label: 'No show', icon: Icons.error_outline, tone: StatusTone.danger);
    default:
      return (label: outcome, icon: Icons.help_outline, tone: StatusTone.neutral);
  }
}

/// Trip status (SCHEDULED/BOARDING/IN_PROGRESS/COMPLETED/CANCELLED) → pill.
({String label, IconData icon, StatusTone tone}) tripStatusStyle(String status) {
  switch (status) {
    case 'SCHEDULED':
      return (label: 'Scheduled', icon: Icons.schedule, tone: StatusTone.neutral);
    case 'BOARDING':
      return (label: 'Boarding', icon: Icons.login, tone: StatusTone.warn);
    case 'IN_PROGRESS':
      return (label: 'On the way', icon: Icons.directions_bus, tone: StatusTone.info);
    case 'COMPLETED':
      return (label: 'Completed', icon: Icons.check_circle_outline, tone: StatusTone.ok);
    case 'CANCELLED':
      return (label: 'Cancelled', icon: Icons.cancel_outlined, tone: StatusTone.danger);
    default:
      return (label: status, icon: Icons.help_outline, tone: StatusTone.neutral);
  }
}

/// Notification severity (LOW/MEDIUM/HIGH/CRITICAL) → pill tone.
({IconData icon, StatusTone tone}) severityStyle(String severity) {
  switch (severity) {
    case 'CRITICAL':
      return (icon: Icons.warning_amber_rounded, tone: StatusTone.danger);
    case 'HIGH':
      return (icon: Icons.priority_high, tone: StatusTone.danger);
    case 'MEDIUM':
      return (icon: Icons.info_outline, tone: StatusTone.warn);
    default:
      return (icon: Icons.notifications_none, tone: StatusTone.info);
  }
}

/// Enrollment status → pill. Only ACTIVE grants transport access (server-side).
({String label, IconData icon, StatusTone tone}) enrollmentStyle(String status) {
  switch (status) {
    case 'ACTIVE':
      return (label: 'Active', icon: Icons.verified_outlined, tone: StatusTone.ok);
    case 'APPROVED':
      return (label: 'Approved', icon: Icons.thumb_up_outlined, tone: StatusTone.info);
    case 'PENDING':
      return (label: 'Pending', icon: Icons.hourglass_empty, tone: StatusTone.warn);
    case 'SUSPENDED':
      return (label: 'Suspended', icon: Icons.pause_circle_outline, tone: StatusTone.danger);
    case 'WITHDRAWN':
      return (label: 'Withdrawn', icon: Icons.logout, tone: StatusTone.danger);
    default:
      return (label: status, icon: Icons.help_outline, tone: StatusTone.neutral);
  }
}