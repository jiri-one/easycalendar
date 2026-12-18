import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/event_index.dart' show folded;

class ShortcutList extends StatefulWidget {
  const ShortcutList({
    super.key,
    required this.header,
    required this.entries,
    required this.filterLabel,
    required this.emptyLabel,
  });

  final Widget header;
  final List<(String, String)> entries;
  final String filterLabel;
  final String emptyLabel;

  @override
  State<ShortcutList> createState() => _ShortcutListState();
}

class _ShortcutListState extends State<ShortcutList> {
  final _scroll = ScrollController();
  String _query = '';

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  List<(String, String)> _matches() {
    final query = folded(_query.trim());
    if (query.isEmpty) return widget.entries;
    final words = query.split(RegExp(r'\s+'));
    final rows = <(String, String)>[];
    var section = '';
    var pendingTitle = false;
    for (final (label, keys) in widget.entries) {
      if (keys.isEmpty) {
        section = label;
        pendingTitle = true;
        continue;
      }
      final text = folded('$section $label $keys');
      if (!words.every(text.contains)) continue;
      if (pendingTitle) {
        rows.add((section, ''));
        pendingTitle = false;
      }
      rows.add((label, keys));
    }
    return rows;
  }

  void _scrollBy({double pixels = 0, double pages = 0}) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final page = position.viewportDimension * .85;
    position.moveTo(position.pixels + pixels.clamp(-page, page) + pages * page);
  }

  @override
  Widget build(BuildContext context) {
    final rows = _matches();
    final line = MediaQuery.textScalerOf(context).scale(30);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _scrollBy(pixels: line),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _scrollBy(pixels: -line),
        const SingleActivator(LogicalKeyboardKey.pageDown): () =>
            _scrollBy(pages: 1),
        const SingleActivator(LogicalKeyboardKey.pageUp): () =>
            _scrollBy(pages: -1),
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          widget.header,
          TextField(
            autofocus: true,
            decoration: InputDecoration(labelText: widget.filterLabel),
            // Enter and clicks elsewhere in the panel keep the typing here.
            onTapOutside: (_) {},
            onEditingComplete: () {},
            onChanged: (value) {
              if (_scroll.hasClients) _scroll.jumpTo(0);
              setState(() => _query = value);
            },
          ),
          // Stays mounted with no match, so the scrollbar doesn't fade in again.
          Flexible(
            child: SingleChildScrollView(
              controller: _scroll,
              child: rows.isEmpty ? Text(widget.emptyLabel) : _table(rows),
            ),
          ),
        ],
      ),
    );
  }

  Widget _table(List<(String, String)> rows) => Table(
    key: const Key('shortcuts-table'),
    columnWidths: const {0: FlexColumnWidth(1.25), 1: FlexColumnWidth()},
    defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
    textBaseline: TextBaseline.alphabetic,
    children: [
      for (final (label, keys) in rows)
        TableRow(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(0, keys.isEmpty ? 17 : 5, 16, 5),
              child: Text(
                label,
                style: keys.isEmpty
                    ? const TextStyle(fontWeight: FontWeight.w700)
                    : null,
              ),
            ),
            Text(keys, style: const TextStyle(fontWeight: FontWeight.w700)),
          ],
        ),
    ],
  );
}
