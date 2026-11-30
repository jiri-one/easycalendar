import 'package:material_ui/material_ui.dart';

import '../core/calendar.dart';
import 'presentation.dart';

typedef EventTap = void Function(BuildContext context, CalendarEvent event);

Future<T?> calendarPopover<T>(
  BuildContext anchor,
  Widget child, {
  double width = 380,
}) {
  final box = anchor.findRenderObject()! as RenderBox;
  final point = box.localToGlobal(Offset.zero);
  final anchorHeight = box.size.height;
  return showGeneralDialog<T>(
    context: anchor,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(anchor).modalBarrierDismissLabel,
    barrierColor: Colors.transparent,
    transitionDuration: Duration.zero,
    pageBuilder: (context, _, _) {
      final screen = MediaQuery.sizeOf(context);
      final panelWidth = width.clamp(1.0, screen.width - 24);
      final left = point.dx.clamp(12.0, screen.width - panelWidth - 12);
      final below = screen.height - point.dy - anchorHeight - 12;
      final above = point.dy - 12;
      final openBelow = below >= 340 || below >= above;
      final maxHeight = (openBelow ? below : above).clamp(
        70.0,
        screen.height - 24,
      );
      return Stack(
        children: [
          Positioned(
            top: openBelow ? point.dy + anchorHeight + 4 : null,
            bottom: openBelow ? null : screen.height - point.dy + 4,
            left: left,
            width: panelWidth,
            child: OutlinedPanel(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: child,
              ),
            ),
          ),
        ],
      );
    },
  );
}

class EventDetails extends StatelessWidget {
  const EventDetails(this.event, this.today, {super.key});

  final CalendarEvent event;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final l10n = dates.l10n;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(22, 16, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    eventTitle(event, l10n),
                    style: Theme.of(context).textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              IconButton(
                tooltip: l10n.close,
                onPressed: () => Navigator.pop(context),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          Text(
            dates.range(event, today),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 14),
          if (event.location.isNotEmpty)
            _Detail(Icons.place_outlined, l10n.location, event.location),
          if (event.notes.isNotEmpty)
            _Detail(Icons.notes_outlined, l10n.notes, event.notes),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                CalendarMarker(event.calendar, size: 10),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    event.calendar.name,
                    semanticsLabel: '${l10n.calendar}: ${event.calendar.name}',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Detail extends StatelessWidget {
  const _Detail(this.icon, this.label, this.value);

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 19, semanticLabel: label),
        const SizedBox(width: 10),
        Expanded(child: SelectableText(value)),
      ],
    ),
  );
}

class EventRow extends StatelessWidget {
  const EventRow(
    this.event, {
    super.key,
    required this.onPressed,
    this.showEnd = false,
  });

  final CalendarEvent event;
  final VoidCallback onPressed;
  final bool showEnd;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final start = dates.time(event.start);
    final end = dates.time(event.end);
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        shape: const RoundedRectangleBorder(),
      ),
      child: Row(
        children: [
          CalendarMarker(event.calendar),
          const SizedBox(width: 12),
          SizedBox(
            width: showEnd ? 112 : 76,
            child: Text(
              event.allDay
                  ? dates.l10n.allDay
                  : showEnd && start != end
                  ? '$start–$end'
                  : start,
              style: const TextStyle(
                fontWeight: FontWeight.w500,
                color: secondaryInk,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              eventTitle(event, dates.l10n),
              style: const TextStyle(fontWeight: FontWeight.w700),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class EventChip extends StatelessWidget {
  const EventChip(
    this.event, {
    super.key,
    required this.onTap,
    this.bar = false,
    this.showTime = false,
    this.vertical = false,
  });

  final CalendarEvent event;
  final EventTap onTap;
  final bool bar;
  final bool showTime;
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final title = eventTitle(event, dates.l10n);
    final time = dates.time(event.start);
    return Semantics(
      label: event.allDay ? '${dates.l10n.allDay}, $title' : '$time, $title',
      excludeSemantics: true,
      button: true,
      onTap: () => onTap(context, event),
      child: TextButton(
        onPressed: () => onTap(context, event),
        style: TextButton.styleFrom(
          backgroundColor: bar ? wash : Colors.white,
          side: bar ? const BorderSide(color: ink) : BorderSide.none,
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: EdgeInsets.symmetric(
            horizontal: 5,
            vertical: vertical ? 3 : 0,
          ),
          alignment: vertical ? Alignment.topLeft : Alignment.centerLeft,
          textStyle: controlText(context, 13, FontWeight.w600),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final marker = constraints.maxWidth >= 22;
            if (vertical) {
              final twoLines =
                  constraints.maxHeight >=
                  MediaQuery.textScalerOf(context).scale(13) * 3.1;
              final firstLine = Row(
                children: [
                  if (marker) ...[
                    CalendarMarker(event.calendar, size: 7),
                    const SizedBox(width: 4),
                  ],
                  Expanded(
                    child: Text(
                      twoLines ? time : title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              );
              return twoLines
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        firstLine,
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    )
                  : firstLine;
            }
            return Row(
              children: [
                if (marker) ...[
                  CalendarMarker(event.calendar, size: 7),
                  const SizedBox(width: 5),
                ],
                if (showTime && constraints.maxWidth > 75)
                  Padding(
                    padding: const EdgeInsets.only(right: 5),
                    child: Text(
                      time,
                      style: const TextStyle(
                        fontWeight: FontWeight.w500,
                        color: secondaryInk,
                      ),
                    ),
                  ),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
