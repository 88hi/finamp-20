import 'dart:io';

import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('finamp_sleep_timer_test_');
    Hive.init(tempDir.path);
    Hive.registerAdapters();
    Hive.registerAdapter(ThemeModeAdapter());
    Hive.registerAdapter(LocaleAdapter());
    final box = await Hive.openBox<FinampSettings>('FinampSettings');
    await box.put(
      'FinampSettings',
      FinampSettings(
        downloadLocations: [],
        downloadLocationsMap: {},
        tabSortBy: {},
        tabSortOrder: {},
        homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
        featureChipsConfiguration: const FinampFeatureChipsConfiguration(enabled: false, features: [], migrated: true),
        previousTracksPersistenceMode: PreviousTracksPersistenceMode.persistent,
        gridImageSize: 160,
        homeScreenImageSize: 160,
        deviceId: 'sleep-timer-test',
        isOffline: false,
      ),
    );
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('SleepTimer', () {
    test('formats MM:SS and HH:MM:SS countdown strings and stays non-negative', () async {
      final shortTimer = SleepTimer(90, 0);
      addTearDown(shortTimer.cancel);
      await shortTimer.start(() {});

      expect(shortTimer.isActive, isTrue);
      expect(shortTimer.isTrackPhase, isFalse);
      expect(shortTimer.remainingDuration, greaterThanOrEqualTo(Duration.zero));
      expect(shortTimer.countdownString(), matches(RegExp(r'^01:(29|30)$')));

      final longTimer = SleepTimer(3661, 0);
      addTearDown(longTimer.cancel);
      await longTimer.start(() {});
      expect(longTimer.countdownString(), matches(RegExp(r'^1:01:0[01]$')));
    });

    test('extendSeconds increases remaining time and updates remainingNotifier', () async {
      final timer = SleepTimer(120, 0);
      addTearDown(timer.cancel);
      await timer.start(() {});

      final before = timer.remainingNotifier.value;
      timer.extendSeconds(300);

      expect(timer.secondsLength, equals(420));
      expect(timer.remainingNotifier.value, greaterThan(before));
      expect(timer.remainingDuration.inSeconds, greaterThanOrEqualTo(418));
    });

    test('track-based sleep timer reports track phase and deactivates on cancel', () async {
      final timer = SleepTimer(0, 2);
      await timer.start(() {});

      expect(timer.isTrackPhase, isTrue);
      expect(timer.isActive, isTrue);
      expect(timer.remainingTracks, equals(2));

      timer.cancel();
      expect(timer.isActive, isFalse);
      expect(timer.remainingDuration, equals(Duration.zero));
    });
  });
}
