import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import 'app.dart';
import 'design/glass.dart';
import 'dev/demo.dart';
import 'services/external_files.dart';
import 'state/app_controller.dart';

void _registerAppLicenses() {
  LicenseRegistry.addLicense(() async* {
    yield const LicenseEntryWithLineBreaks(
      ['Lumina PDF'],
      'Copyright (C) 2026 Gurara\n\n'
      'This program is free software: you can redistribute it and/or modify '
      'it under the terms of the GNU General Public License as published by '
      'the Free Software Foundation, either version 3 of the License, or '
      '(at your option) any later version.\n\n'
      'This program is distributed in the hope that it will be useful, '
      'but WITHOUT ANY WARRANTY; without even the implied warranty of '
      'MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the '
      'GNU General Public License for more details.\n\n'
      'Source code & full license: https://github.com/Gurara-nya/Lumina-PDF',
    );
    yield const LicenseEntryWithLineBreaks(
      ['PDFium (bblanchon/pdfium-binaries)'],
      'Copyright 2014 The PDFium Authors. All rights reserved.\n\n'
      'Redistribution and use in source and binary forms, with or without '
      'modification, are permitted provided that the following conditions are met:\n'
      '- Redistributions of source code must retain the above copyright notice, '
      'this list of conditions and the following disclaimer.\n'
      '- Redistributions in binary form must reproduce the above copyright notice, '
      'this list of conditions and the following disclaimer in the documentation '
      'and/or other materials provided with the distribution.\n'
      '- Neither the name of Google Inc. nor the names of its contributors may be '
      'used to endorse or promote products derived from this software without '
      'specific prior written permission.\n\n'
      'Prebuilt binaries provided by https://github.com/bblanchon/pdfium-binaries',
    );
  });
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  _registerAppLicenses();
  await pdfrxFlutterInitialize();
  await LiquidGlassEngine.warmUp();

  if (Platform.isAndroid) {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
    );
  }

  final app = AppController();
  await app.initialize();
  if (kDemo.contains('settings')) app.showPage(ShellPage.settings);
  if (kDemo.contains('notes')) app.showPage(ShellPage.annotations);
  runApp(LuminaApp(app: app));
  unawaited(ExternalFiles.attach(app, args));
}
