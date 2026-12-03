import 'package:flutter_test/flutter_test.dart';
import 'package:popayap/ui/audio_devices.dart';

void main() {
  test('audioLevel is used when the platform reports it', () {
    expect(SoundLevel().read({'audioLevel': 0.25}), 0.25);
  });

  test('without audioLevel, the level comes from energy over time', () {
    final m = SoundLevel();
    expect(m.read({'totalAudioEnergy': 0.0, 'totalSamplesDuration': 1.0}), isNull);
    // 0.04 energy over 1 s gives an RMS level of 0.2.
    expect(m.read({'totalAudioEnergy': 0.04, 'totalSamplesDuration': 2.0}), closeTo(0.2, 1e-9));
    // Silence: no new energy.
    expect(m.read({'totalAudioEnergy': 0.04, 'totalSamplesDuration': 3.0}), 0);
  });

  test('no level fields gives null', () {
    expect(SoundLevel().read({'bytesReceived': 10}), isNull);
  });

  test('a microphone that delivers no samples is detected', () {
    final m = SoundLevel();
    m.read({'audioLevel': 0, 'totalSamplesDuration': 0});
    m.read({'audioLevel': 0, 'totalSamplesDuration': 0});
    expect(m.delivering, isFalse);
    m.read({'audioLevel': 0, 'totalSamplesDuration': 1.0});
    expect(m.delivering, isTrue);
    m.reset();
    expect(m.delivering, isNull);
  });
}
