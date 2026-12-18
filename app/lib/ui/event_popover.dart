import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/calendar.dart';
import '../core/calendar_time.dart';
import '../core/medication_metadata.dart';
import '../core/medication_plan.dart';
import '../l10n/app_localizations.dart';
import 'month_event_text.dart';
import 'medication_form.dart';
import 'presentation.dart';

typedef EventTap = void Function(BuildContext context, CalendarEvent event);

const medicationTakenKeys = 'Alt+V';

Future<T?> calendarPopover<T>(
  BuildContext anchor,
  Widget child, {
  double width = 380,
  Offset? location,
  double? anchorHeight,
}) {
  final box = anchor.findRenderObject()! as RenderBox;
  final point = location ?? box.localToGlobal(Offset.zero);
  final height = anchorHeight ?? (location == null ? box.size.height : 0.0);
  return showInstantDialog<T>(anchor, (context) {
    final screen = MediaQuery.sizeOf(context);
    final panelWidth = width.clamp(1.0, screen.width - 24);
    final left = point.dx.clamp(12.0, screen.width - panelWidth - 12);
    final below = screen.height - point.dy - height - 12;
    final above = point.dy - 12;
    final openBelow = below >= 340 || below >= above;
    final maxHeight = (openBelow ? below : above).clamp(
      70.0,
      screen.height - 24,
    );
    return Stack(
      children: [
        Positioned(
          top: openBelow ? point.dy + height + 4 : null,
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
  });
}

class EventDetails extends StatelessWidget {
  const EventDetails(
    this.event,
    this.today, {
    super.key,
    this.onEdit,
    this.onExport,
    this.onDelete,
    this.keyboard = false,
    this.medication,
    this.medicationNow,
    this.onDoseTaken,
  });

  final CalendarEvent event;
  final DateTime today;
  final ValueChanged<CalendarEvent>? onEdit;
  final ValueChanged<CalendarEvent>? onExport;
  final ValueChanged<CalendarEvent>? onDelete;
  // Opened from the keyboard, so Enter goes on to the editor.
  final bool keyboard;
  final MedicationState? medication;
  final DateTime? medicationNow;
  final ValueChanged<bool>? onDoseTaken;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final l10n = dates.l10n;
    final editable = event.editable && onEdit != null;
    final delete = onDelete;
    final plan = medication?.plan;
    final now = medicationNow;
    final canRecord =
        event.editable &&
        !event.cancelled &&
        event.source != null &&
        isMedicationDose(event.source!.master) &&
        plan != null &&
        now != null &&
        (event.doseTaken ||
            !dayOf(wallIn(event.start, plan.zone))
                .isAfter(dayOf(wallIn(now, plan.zone))));
    final record = canRecord && onDoseTaken != null
        ? () {
            Navigator.pop(context);
            onDoseTaken!(!event.doseTaken);
          }
        : null;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyV, alt: true): ?record,
        if (editable && delete != null)
          const SingleActivator(LogicalKeyboardKey.delete): () {
            Navigator.pop(context);
            delete(event);
          },
      },
      // Keeps the focus inside the popover, so its keys work after a click too.
      child: Focus(
        autofocus: !(keyboard && editable),
        skipTraversal: true,
        onKeyEvent: (node, key) {
          if (!editable ||
              !node.hasPrimaryFocus ||
              key is! KeyDownEvent ||
              (key.logicalKey != LogicalKeyboardKey.enter &&
                  key.logicalKey != LogicalKeyboardKey.numpadEnter)) {
            return KeyEventResult.ignored;
          }
          Navigator.pop(context);
          onEdit!(event);
          return KeyEventResult.handled;
        },
        child: _content(context, dates, l10n, editable, record),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    Dates dates,
    AppLocalizations l10n,
    bool editable,
    VoidCallback? record,
  ) {
    final master = event.source?.master;
    final dose = master == null ? null : MedicationDetail.read(master);
    final recordLabel = event.doseTaken
        ? l10n.medicationClearTaken
        : l10n.medicationTaken;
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
              const CloseDialogButton(visualDensity: VisualDensity.compact),
            ],
          ),
          Text(
            dates.range(event, today),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 14),
          if (event.doseTaken)
            _Detail(Icons.check, l10n.medicationTaken, _takenStatus(dates)),
          if (event.kind == EventKind.birthday)
            _Detail(
              Icons.cake_outlined,
              l10n.kindBirthday,
              switch (event.birthYear) {
                final year? => l10n.birthdayBorn('$year'),
                null => l10n.kindBirthday,
              },
            ),
          if (medication case final state? when dose != null)
            _Detail(
              Icons.medication_outlined,
              l10n.kindMedication,
              [
                if (state.plan.person.isNotEmpty)
                  l10n.medicationForPerson(state.plan.person),
                l10n.medicationDoseDetail(
                  l10n.medicationPack((dose.physicalPack ?? dose.pack) + 1),
                  medicationQuantityText(dose.units),
                  dose.unit,
                ),
                if (state.last case final end?)
                  medicationTexts(dates).supplyEnd(end),
                if (state.call case final call?)
                  l10n.medicationCallDate(medicationTexts(dates).moment(call)),
                if (state.plan.doctor.isNotEmpty || state.plan.phone.isNotEmpty)
                  [
                    state.plan.doctor,
                    state.plan.phone,
                  ].where((value) => value.isNotEmpty).join(', '),
              ].join('\n'),
            ),
          if (medication case final state? when dose == null) ...[
            _Detail(
              Icons.medication_outlined,
              l10n.kindMedication,
              [
                state.plan.name,
                if (state.plan.person.isNotEmpty)
                  l10n.medicationForPerson(state.plan.person),
                if (state.last case final end?)
                  medicationTexts(dates).supplyEnd(end),
                l10n.medicationCallDate(
                  medicationTexts(dates).moment(event.start),
                ),
                if (state.plan.doctor.isNotEmpty)
                  '${l10n.medicationDoctorLabel} • ${state.plan.doctor}',
              ].join('\n'),
            ),
            if (state.plan.phone.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: SelectableText(
                  '${l10n.medicationPhoneLabel} • ${state.plan.phone}',
                ),
              ),
          ],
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
          if (event.source != null) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (record != null)
                  calendarTooltip(
                    withKeys(recordLabel, medicationTakenKeys),
                    control: true,
                    child: OutlinedButton.icon(
                      onPressed: record,
                      icon: Icon(event.doseTaken ? Icons.undo : Icons.check),
                      label: Text(recordLabel),
                    ),
                  ),
                if (editable)
                  calendarTooltip(
                    'Enter',
                    control: true,
                    child: OutlinedButton.icon(
                      autofocus: keyboard,
                      onPressed: () {
                        Navigator.pop(context);
                        onEdit!(event);
                      },
                      icon: const Icon(Icons.edit_outlined),
                      label: Text(
                        event.kind == EventKind.medication
                            ? l10n.medicationEdit
                            : l10n.editEvent,
                      ),
                    ),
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

  String _takenStatus(Dates dates) {
    final at = event.doseTakenAt;
    final zone = medication?.plan.zone;
    if (at == null || zone == null) return dates.l10n.medicationTaken;
    final wall = wallIn(at, zone);
    final day = dayOf(wall);
    final current = dayOf(wallIn(medicationNow ?? DateTime.now(), zone));
    final label = switch (day.difference(current).inDays) {
      0 => dates.l10n.medicationTakenToday,
      -1 => dates.l10n.medicationTakenYesterday,
      _ => dates.shortDate(day),
    };
    return dates.l10n.medicationTakenAt(label, dates.time(wall));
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
    this.focusNode,
    this.autofocus = false,
  });

  final CalendarEvent event;
  final VoidCallback onPressed;
  final bool showEnd;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final start = dates.time(event.start);
    final end = dates.time(event.end);
    return TextButton(
      onPressed: onPressed,
      focusNode: focusNode,
      autofocus: autofocus,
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
              dates.twelveHour ? (showEnd ? 162 : 92) : (showEnd ? 112 : 76),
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

class EventChip extends StatelessWidget {
  const EventChip(
    this.event, {
    super.key,
    required this.onTap,
    this.bar = false,
    this.showTime = false,
    this.vertical = false,
    this.canDrag = false,
    this.lightSurface = false,
    this.monthLabel,
    this.focusNode,
  });

  final CalendarEvent event;
  final EventTap onTap;
  final bool bar;
  final bool showTime;
  final bool vertical;
  final bool canDrag;
  final bool lightSurface;
  final Widget? monthLabel;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final title = eventTitle(event, dates.l10n);
    final time = dates.time(event.start);
    final tooltip = dates.l10n.eventTooltip(
      title,
      dates.eventTime(event),
      event.calendar.name,
    );
    final button = Semantics(
      label:
          '${event.calendar.name}, ${event.allDay ? dates.l10n.allDay : time}, $title',
      tooltip: tooltip,
      excludeSemantics: true,
      button: true,
      onTap: () => onTap(context, event),
      // A chip has almost no padding, so its focus ring goes round the chip, not its text.
      child: FocusOutlineWhenFocused(
        child: TextButton(
          onPressed: () => onTap(context, event),
          focusNode: focusNode,
          style: TextButton.styleFrom(
            backgroundColor: bar
                ? (lightSurface ? Colors.white : wash)
                : Colors.transparent,
            side: bar ? const BorderSide(color: ink) : BorderSide.none,
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: EdgeInsets.symmetric(
              horizontal: vertical ? 5 : MonthChipMeasurements.padding,
              vertical: vertical ? 3 : 0,
            ),
            alignment: vertical ? Alignment.topLeft : Alignment.centerLeft,
            textStyle: controlText(context, 13, FontWeight.w600),
          ).copyWith(foregroundBuilder: withoutFocusLayer),
          child:
              monthLabel ??
              LayoutBuilder(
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
                        (constraints.maxHeight ~/ (textHeight * 1.3) - 1).clamp(
                          1,
                          3,
                        );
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
                      constraints.maxWidth <
                      scaledExtent(context, MonthChipMeasurements.compactWidth);
                  return Row(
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
                        child: Text(
                          title,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: compact
                              ? const TextStyle(fontSize: 12, height: 1.12)
                              : null,
                        ),
                      ),
                    ],
                  );
                },
              ),
        ),
      ),
    );
    final chip = calendarTooltip(tooltip, announce: false, child: button);
    if (!canDrag ||
        !event.editable ||
        event.source?.master.property(medicationDoseProperty)?.text ==
            medicationCallMarker) {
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
