import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:get_it/get_it.dart';

import '../../l10n/app_localizations.dart';
import '../../menus/sleep_timer_menu.dart';
import '../../models/finamp_models.dart';
import '../../services/music_player_background_task.dart';

Future<void> showSleepTimerBottomSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) => const _SleepTimerBottomSheet(),
  );
}

class SleepTimerButton extends StatelessWidget {
  const SleepTimerButton({super.key, this.iconSize = 22.0, this.iconColor});

  final double iconSize;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final audioHandler = GetIt.instance<MusicPlayerBackgroundTask>();
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);

    return ValueListenableBuilder<SleepTimer?>(
      valueListenable: audioHandler.timer,
      builder: (context, timerValue, _) {
        if (timerValue == null) {
          return IconButton(
            tooltip: l10n.sleepTimerTooltip,
            icon: Icon(TablerIcons.bell_z, size: iconSize, color: iconColor),
            onPressed: () => showSleepTimerBottomSheet(context),
          );
        }

        return ValueListenableBuilder<int>(
          valueListenable: timerValue.remainingNotifier,
          builder: (context, _, _) {
            if (!timerValue.isActive) {
              return IconButton(
                tooltip: l10n.sleepTimerTooltip,
                icon: Icon(TablerIcons.bell_z, size: iconSize, color: iconColor),
                onPressed: () => showSleepTimerBottomSheet(context),
              );
            }

            final countdownLabel = timerValue.isTrackPhase
                ? "${timerValue.remainingTracks}"
                : timerValue.countdownString();

            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0),
              child: Tooltip(
                message: l10n.sleepTimerTooltip,
                child: Material(
                  color: theme.colorScheme.primary.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(16.0),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16.0),
                    onTap: () => showSleepTimerBottomSheet(context),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 5.0),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(TablerIcons.bell_z_filled, size: 16.0, color: theme.colorScheme.primary),
                          const SizedBox(width: 4.0),
                          Text(
                            countdownLabel,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _SleepTimerBottomSheet extends StatefulWidget {
  const _SleepTimerBottomSheet();

  @override
  State<_SleepTimerBottomSheet> createState() => _SleepTimerBottomSheetState();
}

class _SleepTimerBottomSheetState extends State<_SleepTimerBottomSheet> {
  bool _showEditor = false;
  double _menuHeight = SleepTimerMenu.durationTypeMenuHeight;

  @override
  Widget build(BuildContext context) {
    final audioHandler = GetIt.instance<MusicPlayerBackgroundTask>();
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(16.0, 0.0, 16.0, 16.0 + bottomInset),
      child: ValueListenableBuilder<SleepTimer?>(
        valueListenable: audioHandler.timer,
        builder: (context, timerValue, _) {
          if (_showEditor || timerValue == null) {
            return _buildEditor(context, theme);
          }

          return ValueListenableBuilder<int>(
            valueListenable: timerValue.remainingNotifier,
            builder: (context, _, _) {
              if (!timerValue.isActive) {
                return _buildEditor(context, theme);
              }

              final countdownText = timerValue.isTrackPhase
                  ? l10n.sleepTimerTrackCountdown(timerValue.remainingTracks)
                  : timerValue.countdownString();

              return SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(TablerIcons.bell_z_filled, color: theme.colorScheme.primary, size: 22.0),
                        const SizedBox(width: 8.0),
                        Text(
                          l10n.sleepTimerTooltip,
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16.0),
                    Text(
                      countdownText,
                      textAlign: TextAlign.center,
                      style: (timerValue.isTrackPhase ? theme.textTheme.headlineSmall : theme.textTheme.displaySmall)
                          ?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.primary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                    ),
                    if (!timerValue.isTrackPhase) ...[
                      const SizedBox(height: 6.0),
                      Text(
                        l10n.sleepTimerActiveCountdown(timerValue.countdownString()),
                        style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: 18.0),
                      Wrap(
                        spacing: 8.0,
                        runSpacing: 8.0,
                        alignment: WrapAlignment.center,
                        children: [5, 10, 15]
                            .map(
                              (minutes) => FilledButton.tonal(
                                onPressed: () => audioHandler.extendSleepTimer(Duration(minutes: minutes)),
                                child: Text(l10n.sleepTimerAddMinutes(minutes)),
                              ),
                            )
                            .toList(),
                      ),
                    ],
                    const SizedBox(height: 20.0),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () {
                              setState(() {
                                _showEditor = true;
                              });
                            },
                            icon: const Icon(TablerIcons.edit, size: 18.0),
                            label: Text(l10n.sleepTimerEdit),
                          ),
                        ),
                        const SizedBox(width: 12.0),
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: theme.colorScheme.errorContainer,
                              foregroundColor: theme.colorScheme.onErrorContainer,
                            ),
                            onPressed: () {
                              audioHandler.clearSleepTimer();
                              Navigator.of(context).maybePop();
                            },
                            icon: const Icon(TablerIcons.bell_off, size: 18.0),
                            label: Text(l10n.sleepTimerCancel),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildEditor(BuildContext context, ThemeData theme) {
    return SingleChildScrollView(
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        height: _menuHeight + 16.0,
        child: SleepTimerMenu(
          iconColor: theme.colorScheme.primary,
          onStartTimer: () {
            Navigator.of(context).maybePop();
          },
          onSizeChange: (double height) {
            if (mounted && (height - _menuHeight).abs() > 1.0) {
              setState(() {
                _menuHeight = height;
              });
            }
          },
        ),
      ),
    );
  }
}
