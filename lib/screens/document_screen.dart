// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../theme/tokens.dart';

/// Opens one of the app's own documents, read from the copy inside the app.
Future<void> openDocument(BuildContext context, String title, String asset) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DocumentScreen(title: title, asset: asset),
      ),
    );

/// A document as plain reading text: headings, paragraphs and list points.
class DocumentScreen extends StatelessWidget {
  const DocumentScreen({super.key, required this.title, required this.asset});

  final String title;
  final String asset;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Tokens.bg,
      appBar: AppBar(
        backgroundColor: Tokens.bg,
        foregroundColor: Tokens.text,
        title: Text(title),
      ),
      body: SafeArea(
        child: FutureBuilder<String>(
          future: rootBundle.loadString(asset),
          builder: (context, text) => ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
            children: [
              for (final (kind, words) in documentBlocks(text.data ?? ''))
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: _block(kind, words),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _block(DocumentBlock kind, String words) {
    final heading = kind == DocumentBlock.heading;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.only(
        top: heading ? 22 : 0,
        bottom: 10,
        left: kind == DocumentBlock.point ? 14 : 0,
      ),
      child: Text(
        kind == DocumentBlock.point ? '•  $words' : words,
        style: heading
            ? Tokens.display(
                size: 20,
                weight: FontWeight.w600,
                ls: 0,
                color: Tokens.text,
                height: 1.2,
              )
            : Tokens.body(size: 15, color: Tokens.muted, height: 1.5),
      ),
    );
  }
}

enum DocumentBlock { heading, paragraph, point }

/// The blocks of a Markdown [text] without its marks. The first title is left
/// out: the page shows it already.
List<(DocumentBlock, String)> documentBlocks(String text) {
  final blocks = <(DocumentBlock, String)>[];
  var open = false;
  for (final raw in text.split('\n').skipWhile((l) => l.startsWith('# '))) {
    final line = raw.trim();
    if (line.isEmpty) {
      open = false;
    } else if (line.startsWith('#')) {
      blocks.add((
        DocumentBlock.heading,
        line.replaceFirst(RegExp('^#+ '), ''),
      ));
      open = false;
    } else if (line.startsWith('- ')) {
      blocks.add((DocumentBlock.point, line.substring(2)));
      open = true;
    } else if (open) {
      final (kind, words) = blocks.removeLast();
      blocks.add((kind, '$words $line'));
    } else {
      blocks.add((DocumentBlock.paragraph, line));
      open = true;
    }
  }
  return [
    for (final (kind, words) in blocks)
      (
        kind,
        words
            .replaceAllMapped(RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!)
            .replaceAll(RegExp(r'\*\*|`|<(?=http)|(?<=\S)>'), ''),
      ),
  ];
}
