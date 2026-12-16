import 'package:flutter/material.dart';
import 'package:timezone/timezone.dart' as tz;

const kTimezones = [
  'UTC', 'Europe/Helsinki', 'Europe/Stockholm', 'Europe/Berlin',
  'Europe/Paris', 'Europe/London', 'Europe/Madrid', 'Europe/Rome',
  'Europe/Warsaw', 'Europe/Athens', 'Europe/Istanbul', 'Europe/Moscow',
  'America/New_York', 'America/Chicago', 'America/Denver',
  'America/Los_Angeles', 'America/Phoenix', 'America/Toronto',
  'America/Vancouver', 'America/Mexico_City', 'America/Sao_Paulo',
  'America/Argentina/Buenos_Aires', 'Asia/Tokyo', 'Asia/Seoul',
  'Asia/Shanghai', 'Asia/Hong_Kong', 'Asia/Singapore', 'Asia/Bangkok',
  'Asia/Kolkata', 'Asia/Dubai', 'Asia/Jerusalem', 'Australia/Sydney',
  'Australia/Melbourne', 'Australia/Perth', 'Pacific/Auckland',
  'Africa/Cairo', 'Africa/Johannesburg', 'Africa/Lagos',
];

String formatUtcOffset(Duration offset) {
  final minutes = offset.inMinutes;
  final absolute = minutes.abs();
  final sign = minutes < 0 ? '-' : '+';
  final hours = (absolute ~/ 60).toString().padLeft(2, '0');
  final remainder = (absolute % 60).toString().padLeft(2, '0');
  return 'UTC$sign$hours:$remainder';
}

String timezoneOptionLabel(String zone) {
  try {
    final now = tz.TZDateTime.now(
      tz.getLocation(zone == 'UTC' ? 'Etc/UTC' : zone),
    );
    return '${formatUtcOffset(now.timeZoneOffset)} · $zone';
  } catch (_) {
    return zone;
  }
}

/// IANA timezone dropdown with the current numeric UTC offset for each zone.
class TimezoneField extends StatefulWidget {
  final TextEditingController controller;
  final String label;
  const TimezoneField({
    super.key,
    required this.controller,
    this.label = 'Timezone',
  });

  @override
  State<TimezoneField> createState() => _TimezoneFieldState();
}

class _TimezoneFieldState extends State<TimezoneField> {
  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(TimezoneField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.controller.text.isEmpty
        ? 'UTC'
        : widget.controller.text;
    final zones = [
      ...kTimezones,
      if (!kTimezones.contains(current)) current,
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<String>(
        key: ValueKey(current),
        initialValue: current,
        isExpanded: true,
        decoration: InputDecoration(
          border: const OutlineInputBorder(),
          labelText: widget.label,
          isDense: true,
        ),
        items: [
          for (final zone in zones)
            DropdownMenuItem(
              value: zone,
              child: Text(
                timezoneOptionLabel(zone),
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: (zone) {
          if (zone != null) widget.controller.text = zone;
        },
      ),
    );
  }
}
