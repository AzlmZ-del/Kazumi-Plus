import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

void registerDownloadRemuxLicenses() {
  LicenseRegistry.addLicense(() async* {
    const notices = {
      'AndroidX Media3 / Guava (Apache-2.0)': 'APACHE-2.0.txt',
      'Local HLS remuxing dependencies': 'NOTICE.md',
    };
    for (final notice in notices.entries) {
      yield LicenseEntryWithLineBreaks(
        [notice.key],
        await rootBundle.loadString('licenses/media3/${notice.value}'),
      );
    }
  });
}
