/// Les licences des dictionnaires de lecture, avec celles des bibliothèques.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Both ask to be named wherever their data goes: « À propos › Licences ».
void registerReadingLicenses() => LicenseRegistry.addLicense(() async* {
  for (final name in ['ipadic', 'pypinyin']) {
    final text = await rootBundle.loadString(
      'assets/romanization/LICENCE-$name.txt',
    );
    yield LicenseEntryWithLineBreaks([name], text);
  }
});
