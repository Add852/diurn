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

/// Build an Obsidian open URI from a SAF notes tree. Standard
/// `ObsidianVaults/<vault>/...` layouts use the reliable vault+file form;
/// other shared-storage trees use Obsidian's absolute-path lookup.
Uri? obsidianEntryUri(String notesUri, String date) {
  try {
    final segments = Uri.parse(notesUri).pathSegments;
    final treeIndex = segments.indexOf('tree');
    if (treeIndex < 0 || treeIndex + 1 >= segments.length) return null;
    final tree = segments[treeIndex + 1];
    final colon = tree.indexOf(':');
    if (colon < 0) return null;
    final volume = tree.substring(0, colon);
    final path = tree.substring(colon + 1);
    final folders = path.split('/').where((part) => part.isNotEmpty).toList();
    final vaultMarker = folders.indexWhere(
      (part) => part.toLowerCase() == 'obsidianvaults',
    );
    if (vaultMarker >= 0 && vaultMarker + 1 < folders.length) {
      return _obsidianOpen({
        'vault': folders[vaultMarker + 1],
        'file': [...folders.skip(vaultMarker + 2), date].join('/'),
      });
    }
    final root = volume == 'primary' ? '/storage/emulated/0' : '/storage/$volume';
    return _obsidianOpen({'path': '$root/$path/$date.md'});
  } catch (_) {
    return null;
  }
}

Future<void> openEntryInObsidian(
  BuildContext context,
  String notesUri,
  String date,
) async {
  final uri = obsidianEntryUri(notesUri, date);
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
