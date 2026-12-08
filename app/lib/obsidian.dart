import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

Uri _obsidianOpen(Map<String, String> parameters) {
  final query = parameters.entries
      .map((entry) =>
          '${Uri.encodeComponent(entry.key)}=${Uri.encodeComponent(entry.value)}')
      .join('&');
  // Uri(queryParameters:) uses form encoding (spaces become '+'). Obsidian
  // Android treats '+' literally in file paths, so encode each component.
  return Uri.parse('obsidian://open?$query');
}

({String volume, List<String> folders})? _storageTree(String uri) {
  try {
    final segments = Uri.parse(uri).pathSegments;
    final treeIndex = segments.indexOf('tree');
    if (treeIndex < 0 || treeIndex + 1 >= segments.length) return null;
    final tree = segments[treeIndex + 1];
    final colon = tree.indexOf(':');
    if (colon < 0) return null;
    return (
      volume: tree.substring(0, colon),
      folders: tree
          .substring(colon + 1)
          .split('/')
          .where((part) => part.isNotEmpty)
          .toList(),
    );
  } catch (_) {
    return null;
  }
}

int _vaultMarker(List<String> folders) => folders.indexWhere(
      (part) => part.toLowerCase() == 'obsidianvaults',
    );

String _absoluteRoot(String volume) =>
    volume == 'primary' ? '/storage/emulated/0' : '/storage/$volume';

/// Build an Obsidian open URI from a SAF notes tree. Standard
/// `ObsidianVaults/<vault>/...` layouts use the reliable vault+file form;
/// other shared-storage trees use Obsidian's absolute-path lookup.
Uri? obsidianEntryUri(String notesUri, String date) {
  final tree = _storageTree(notesUri);
  if (tree == null) return null;
  final folders = tree.folders;
  final marker = _vaultMarker(folders);
  if (marker >= 0 && marker + 1 < folders.length) {
    return _obsidianOpen({
      'vault': folders[marker + 1],
      'file': [...folders.skip(marker + 2), date].join('/'),
    });
  }
  final path = folders.join('/');
  return _obsidianOpen({
    'path': '${_absoluteRoot(tree.volume)}/$path/$date.md',
  });
}

/// Open a wikilink by note name. Obsidian resolves vault-relative names;
/// the nonstandard-folder fallback looks beside the current daily notes.
Uri? obsidianNoteUri(String notesUri, String noteTitle) {
  final tree = _storageTree(notesUri);
  if (tree == null || noteTitle.trim().isEmpty) return null;
  final folders = tree.folders;
  final marker = _vaultMarker(folders);
  if (marker >= 0 && marker + 1 < folders.length) {
    return _obsidianOpen({
      'vault': folders[marker + 1],
      'file': noteTitle.trim(),
    });
  }
  return _obsidianOpen({
    'path':
        '${_absoluteRoot(tree.volume)}/${folders.join('/')}/${noteTitle.trim()}.md',
  });
}

final _wikilink = RegExp(r'\[\[([^\[\]|]+)(?:\|([^\[\]]+))?\]\]');

/// Turn Obsidian `[[note]]` and `[[note|alias]]` syntax into tappable
/// Markdown links while leaving the source note unchanged.
String obsidianMarkdownLinks(String markdown, String notesUri) {
  return markdown.replaceAllMapped(_wikilink, (match) {
    final title = match.group(1)!.trim();
    final label = match.group(2)?.trim().isNotEmpty == true
        ? match.group(2)!.trim()
        : title;
    final uri = obsidianNoteUri(notesUri, title);
    if (uri == null) return match.group(0)!;
    return '[$label]($uri)';
  });
}

Future<void> openObsidianUri(BuildContext context, Uri? uri) async {
  var opened = false;
  if (uri != null) {
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
  }
  if (!context.mounted || opened) return;
  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
    content: Text(
      'Could not open Obsidian. Check that it is installed and this notes '
      'folder belongs to an Obsidian vault.',
    ),
  ));
}

Future<void> openEntryInObsidian(
  BuildContext context,
  String notesUri,
  String date,
) =>
    openObsidianUri(context, obsidianEntryUri(notesUri, date));
