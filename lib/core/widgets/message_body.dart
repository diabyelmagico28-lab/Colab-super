import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;

/// Renders local Markdown only. Remote links and images never load automatically.
class MessageBody extends StatelessWidget {
  const MessageBody(this.source, {super.key, required this.style});

  final String source;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    if (!RegExp(r'[*_~#>\[\x60\n]|^\s*(?:[-+]|\d+\.) ').hasMatch(source)) {
      return SelectionArea(child: Text(source, style: style));
    }
    final nodes = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    ).parseLines(source.split(RegExp(r'\r?\n')));
    if (nodes.isEmpty) return Text(source, style: style);
    return SelectionArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [for (final node in nodes) _block(context, node)],
      ),
    );
  }

  Widget _block(BuildContext context, md.Node node) {
    if (node is! md.Element) return Text(node.textContent, style: style);
    final children = node.children ?? const <md.Node>[];
    final color = Theme.of(context).colorScheme.primary;
    switch (node.tag) {
      case 'pre':
        final code = children.isEmpty ? node : children.first;
        final language = code is md.Element
            ? code.attributes['class']?.replaceFirst('language-', '')
            : null;
        return _CodeBlock(
            code.textContent.replaceFirst(RegExp(r'\n$'), ''), language);
      case 'hr':
        return const Divider();
      case 'li':
        return _listItem(context, children);
      case 'ul':
      case 'ol':
        final start = int.tryParse(node.attributes['start'] ?? '') ?? 1;
        return Column(children: [
          for (var i = 0; i < children.length; i++)
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(node.tag == 'ol' ? '${start + i}. ' : '•  ', style: style),
              Expanded(child: _block(context, children[i])),
            ]),
        ]);
      case 'blockquote':
        return Container(
          padding: const EdgeInsetsDirectional.only(start: 10),
          decoration: BoxDecoration(
            border:
                BorderDirectional(start: BorderSide(color: color, width: 2)),
          ),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [for (final n in children) _block(context, n)]),
        );
      case 'table':
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Table(
            defaultColumnWidth: const IntrinsicColumnWidth(),
            border: TableBorder.all(color: Theme.of(context).dividerColor),
            children: [
              for (final group in children.whereType<md.Element>())
                for (final row in (group.children ?? const <md.Node>[])
                    .whereType<md.Element>())
                  TableRow(children: [
                    for (final cell in row.children ?? const <md.Node>[])
                      Padding(
                          padding: const EdgeInsets.all(6),
                          child: _block(context, cell)),
                  ]),
            ],
          ),
        );
    }
    final heading = RegExp(r'^h[1-6]$').hasMatch(node.tag);
    final base = heading || node.tag == 'th'
        ? style.copyWith(
            fontWeight: FontWeight.bold,
            fontSize: heading ? 24.0 - int.parse(node.tag[1]) : 15.0)
        : style;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Text.rich(TextSpan(style: base, children: [
        for (final n in children) _inline(n),
      ])),
    );
  }

  // Tight lists mix inline spans and nested blocks without paragraph wrappers.
  Widget _listItem(BuildContext context, List<md.Node> nodes) {
    const blocks = {
      'pre',
      'p',
      'blockquote',
      'ul',
      'ol',
      'table',
      'hr',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6'
    };
    final widgets = <Widget>[];
    final spans = <InlineSpan>[];
    void flush() {
      if (spans.isEmpty) return;
      widgets.add(Text.rich(TextSpan(style: style, children: List.of(spans))));
      spans.clear();
    }

    for (final node in nodes) {
      if (node is md.Element && blocks.contains(node.tag)) {
        flush();
        widgets.add(_block(context, node));
      } else {
        spans.add(_inline(node));
      }
    }
    flush();
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: widgets);
  }

  InlineSpan _inline(md.Node n) {
    if (n is! md.Element) return TextSpan(text: n.textContent);
    if (n.tag == 'br') return const TextSpan(text: '\n');
    if (n.tag == 'img') return TextSpan(text: n.attributes['alt'] ?? 'صورة');
    if (n.tag == 'code') {
      return TextSpan(
          text: '\u2066${n.textContent}\u2069',
          style: const TextStyle(
              fontFamily: 'monospace', backgroundColor: Color(0x20808080)));
    }
    return TextSpan(
      style: switch (n.tag) {
        'strong' => const TextStyle(fontWeight: FontWeight.bold),
        'em' => const TextStyle(fontStyle: FontStyle.italic),
        'del' => const TextStyle(decoration: TextDecoration.lineThrough),
        'a' => const TextStyle(decoration: TextDecoration.underline),
        _ => null,
      },
      children: n.children?.map(_inline).toList(),
    );
  }
}

class _CodeBlock extends StatelessWidget {
  const _CodeBlock(this.code, this.language);
  final String code;
  final String? language;

  Future<void> _copy(BuildContext context) async {
    var message = 'تم نسخ الكود';
    try {
      await Clipboard.setData(ClipboardData(text: code));
    } on PlatformException {
      message = 'تعذّر النسخ';
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        decoration: BoxDecoration(
          color: const Color(0xFF18212C),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                  child: Text(language ?? 'كود',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70))),
              IconButton(
                  tooltip: 'نسخ الكود',
                  iconSize: 18,
                  onPressed: () => _copy(context),
                  icon: const Icon(Icons.copy_rounded, color: Colors.white)),
            ]),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Text(code,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(
                      color: Colors.white,
                      fontFamily: 'monospace',
                      height: 1.5)),
            ),
          ]),
        ),
      );
}
