import 'package:interceptly/interceptly.dart';

class TruncationPreset {
  const TruncationPreset({
    required this.id,
    required this.label,
    required this.description,
    required this.maxBodyBytes,
  });

  final String id;
  final String label;

  /// What the detail view is expected to show for this configuration.
  final String description;

  final int maxBodyBytes;
  InterceptlySettings toSettings() {
    return InterceptlySettings(
      maxBodyBytes: maxBodyBytes,
      shouldCapture: (url) => !url.contains('/analytics'),
    );
  }
}

const truncationPresets = <TruncationPreset>[
  TruncationPreset(
    id: 'full',
    label: 'Full body',
    description: 'Inspect the entire 6 MiB response in JSON View.',
    maxBodyBytes: 10 * 1024 * 1024,
  ),
  TruncationPreset(
    id: 'storage_only',
    label: 'Storage only',
    description: 'Cut at maxBodyBytes before storage. Expect a yellow notice '
        'saying the rest was discarded.',
    maxBodyBytes: 2 * 1024 * 1024,
  ),
];
