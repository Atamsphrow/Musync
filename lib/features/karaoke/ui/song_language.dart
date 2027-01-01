/// PC : dans quelle langue un morceau est chanté, quand Musync ne la
/// reconnaît pas.
library;

import 'package:flutter/material.dart';

/// The languages the models write well enough, by their codes: first those
/// that songs are the most often in.
const Map<String, String> _languages = {
  'fr': 'Français',
  'en': 'Anglais',
  'es': 'Espagnol',
  'pt': 'Portugais',
  'it': 'Italien',
  'de': 'Allemand',
};

const Map<String, String> _otherLanguages = {
  'af': 'Afrikaans',
  'ar': 'Arabe',
  'hy': 'Arménien',
  'bn': 'Bengali',
  'bg': 'Bulgare',
  'ca': 'Catalan',
  'zh': 'Chinois',
  'ko': 'Coréen',
  'hr': 'Croate',
  'da': 'Danois',
  'et': 'Estonien',
  'fi': 'Finnois',
  'gl': 'Galicien',
  'el': 'Grec',
  'he': 'Hébreu',
  'hi': 'Hindi',
  'hu': 'Hongrois',
  'id': 'Indonésien',
  'is': 'Islandais',
  'ja': 'Japonais',
  'lv': 'Letton',
  'lt': 'Lituanien',
  'ms': 'Malais',
  'nl': 'Néerlandais',
  'no': 'Norvégien',
  'ur': 'Ourdou',
  'fa': 'Persan',
  'pl': 'Polonais',
  'ro': 'Roumain',
  'ru': 'Russe',
  'sr': 'Serbe',
  'sk': 'Slovaque',
  'sl': 'Slovène',
  'sv': 'Suédois',
  'sw': 'Swahili',
  'tl': 'Tagalog',
  'ta': 'Tamoul',
  'cs': 'Tchèque',
  'th': 'Thaï',
  'tr': 'Turc',
  'uk': 'Ukrainien',
  'vi': 'Vietnamien',
};

/// Asks which language the song is sung in. The code is null when Musync is
/// to find out; everything is when the user changed their mind.
Future<({String? code})?> chooseSongLanguage(BuildContext context) =>
    showDialog<({String? code})>(
      context: context,
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        final textTheme = Theme.of(context).textTheme;
        void choose(String? code) => Navigator.of(context).pop((code: code));
        List<Widget> tilesOf(Map<String, String> languages) => [
          for (final MapEntry(key: code, value: name) in languages.entries)
            ListTile(
              dense: true,
              title: Text(name),
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              onTap: () => choose(code),
            ),
        ];
        return AlertDialog(
          title: const Text('Dans quelle langue est-ce chanté ?'),
          contentPadding: const EdgeInsets.symmetric(vertical: 16),
          content: SizedBox(
            width: 400,
            height: 440,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: ListView(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.hearing),
                        title: const Text('La reconnaître automatiquement'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 24,
                        ),
                        onTap: () => choose(null),
                      ),
                      const Divider(),
                      ...tilesOf(_languages),
                      const Divider(),
                      ...tilesOf(_otherLanguages),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                  child: Text(
                    'Le malgache n’y est pas : il est trop mal compris pour '
                    'être écrit à l’écoute. Avec son texte dans le fichier, '
                    'Musync le cale mot par mot.',
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Annuler'),
            ),
          ],
        );
      },
    );
