import 'package:material_ui/material_ui.dart';

import '../core/calendar.dart';
import 'presentation.dart';

typedef EventTap = void Function(BuildContext context, CalendarEvent event);

Future<T?> calendarPopover<T>(
  BuildContext anchor,
  Widget child, {
  double width = 380,
  Offset? location,
}) {
  final box = anchor.findRenderObject()! as RenderBox;
  final point = location ?? box.localToGlobal(Offset.zero);
  final anchorHeight = location == null ? box.size.height : 0.0;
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
  const EventDetails(
    this.event,
    this.today, {
    super.key,
    this.onEdit,
    this.onExport,
  });

  final CalendarEvent event;
  final DateTime today;
  final ValueChanged<CalendarEvent>? onEdit;
  final ValueChanged<CalendarEvent>? onExport;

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
          if (event.calendar.readOnly) ...[
            const SizedBox(height: 12),
            _Detail(Icons.lock_outline, l10n.calendar, l10n.readOnlyEvent),
          ],
          if (event.source case final source?) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!event.calendar.readOnly &&
                    source.uid != null &&
                    onEdit != null)
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      onEdit!(event);
                    },
                    icon: const Icon(Icons.edit_outlined),
                    label: Text(l10n.editEvent),
                  ),
                if (onExport != null)
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      onExport!(event);
                    },
                    icon: const Icon(Icons.save_alt),
                    label: Text(l10n.exportEventFile),
                  ),
              ],
            ),
          ],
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
            width: scaledExtent(
              context,
              dates.clockFormat.pattern!.contains('a')
                  ? (showEnd ? 162 : 92)
                  : (showEnd ? 112 : 76),
            ),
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

const compactChipWidth = 72.0;

class EventChip extends StatelessWidget {
  const EventChip(
    this.event, {
    super.key,
    required this.onTap,
    this.bar = false,
    this.showTime = false,
    this.vertical = false,
    this.canDrag = false,
  });

  final CalendarEvent event;
  final EventTap onTap;
  final bool bar;
  final bool showTime;
  final bool vertical;
  final bool canDrag;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final title = eventTitle(event, dates.l10n);
    final time = dates.time(event.start);
    final tooltip = dates.l10n.calendarTooltip(title, event.calendar.name);
    final button = Semantics(
      label:
          '${event.calendar.name}, ${event.allDay ? dates.l10n.allDay : time}, $title',
      tooltip: tooltip,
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
            horizontal: vertical ? 5 : 3,
            vertical: vertical ? 3 : 0,
          ),
          alignment: vertical ? Alignment.topLeft : Alignment.centerLeft,
          textStyle: controlText(context, 13, FontWeight.w600),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final marker =
                constraints.maxWidth >=
                scaledExtent(
                  context,
                  22.0 + 8 * event.calendar.markerText.runes.length,
                );
            final textHeight = MediaQuery.textScalerOf(context).scale(13);
            if (vertical) {
              final twoLines = constraints.maxHeight >= textHeight * 3.1;
              final titleLines =
                  (constraints.maxHeight ~/ (textHeight * 1.3) - 1).clamp(1, 3);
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
                          maxLines: titleLines,
                          style: const TextStyle(height: 1.22),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    )
                  : firstLine;
            }
            final compact =
                constraints.maxWidth < scaledExtent(context, compactChipWidth);
            return Row(
              crossAxisAlignment: compact
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                if (marker) ...[
                  CalendarMarker(event.calendar, size: 7),
                  SizedBox(width: compact ? 3 : 5),
                ],
                if (showTime &&
                    constraints.maxWidth > scaledExtent(context, 120))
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
                  child: compact
                      ? _CompactTitle(title, maxHeight: constraints.maxHeight)
                      : Text(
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
    final chip = calendarTooltip(tooltip, announce: false, child: button);
    if (!canDrag || event.calendar.readOnly || event.source?.uid == null) {
      return chip;
    }
    return Draggable<CalendarEvent>(
      data: event,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      maxSimultaneousDrags: 1,
      feedback: Transform.translate(
        offset: const Offset(8, 8),
        child: Material(
          color: Colors.transparent,
          child: OutlinedPanel(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 240),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Text(title, overflow: TextOverflow.ellipsis),
              ),
            ),
          ),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.4, child: chip),
      child: chip,
    );
  }
}

class _CompactTitle extends StatelessWidget {
  const _CompactTitle(this.title, {required this.maxHeight});

  final String title;
  final double maxHeight;
  static const _style = TextStyle(fontSize: 12, height: 1.12);
  static final _spaces = RegExp(
    r'[\t\n\r\f \u2000-\u2006\u2008-\u200a\u3000]+',
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) {
      final painter = TextPainter(
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
        maxLines: 1,
      );
      final style = DefaultTextStyle.of(context).style.merge(_style);
      bool fits(String text) {
        painter.text = TextSpan(text: text, style: style);
        painter.layout();
        return !painter.didExceedMaxLines && painter.width <= size.maxWidth;
      }

      var text = title;
      var lines = 1;
      if (!fits(title)) {
        final twoLines = maxHeight >= 2 * painter.preferredLineHeight;
        final words = title
            .split(_spaces)
            .where((word) => word.isNotEmpty)
            .toList();
        String line(int start, int end) => words.getRange(start, end).join(' ');

        int lineEnd(int start) {
          var end = start;
          while (end < words.length && fits(line(start, end + 1))) {
            end++;
          }
          return end;
        }

        String lastLine(int start, int end) {
          if (end < words.length) {
            for (var tail = end; tail > start; tail--) {
              final shortened = '${line(start, tail)}…';
              if (fits(shortened)) return shortened;
            }
          }
          return line(start, end);
        }

        final split = lineEnd(0);
        if (split > 0) {
          final end = twoLines ? lineEnd(split) : split;
          if (end > split) {
            text = '${line(0, split)}\n${lastLine(split, end)}';
            lines = 2;
          } else {
            text = lastLine(0, split);
          }
        }
      }
      painter.dispose();
      return Text(
        text,
        maxLines: lines,
        softWrap: false,
        style: _style,
        overflow: TextOverflow.ellipsis,
      );
    },
  );
}
