import 'dart:async';

import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/services/feedback_helper.dart';
import 'package:finamp/services/wake_on_lan_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:get_it/get_it.dart';

class WakeOnLanScreen extends ConsumerStatefulWidget {
  const WakeOnLanScreen({super.key});

  static const routeName = "/wake-on-lan";

  @override
  ConsumerState<WakeOnLanScreen> createState() => _WakeOnLanScreenState();
}

class _WakeOnLanScreenState extends ConsumerState<WakeOnLanScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(GetIt.instance<WakeOnLanService>().initialize());
    });
  }

  Future<void> _handleWake(WolDevice device) async {
    final service = GetIt.instance<WakeOnLanService>();
    final l10n = AppLocalizations.of(context)!;
    FeedbackHelper.feedback(FeedbackType.selection);

    final result = await service.wakeDevice(device);
    if (!mounted) return;

    if (!result.success) {
      GlobalSnackbar.message((_) => l10n.wakeComputerFailed(result.errorMessage ?? ""));
      return;
    }

    if (service.status == WolWakeStatus.waitingForOnline) {
      GlobalSnackbar.message((_) => l10n.wakeComputerWaitingOnline(device.name));
    } else {
      GlobalSnackbar.message((_) => l10n.wakeComputerSent(device.name));
    }
  }

  Future<void> _showDeviceEditor({WolDevice? existing}) async {
    final service = GetIt.instance<WakeOnLanService>();
    final l10n = AppLocalizations.of(context)!;
    final formKey = GlobalKey<FormState>();

    final nameController = TextEditingController(text: existing?.name ?? "");
    final macController = TextEditingController(text: existing?.macAddress ?? "");
    final broadcastController = TextEditingController(text: existing?.broadcastAddress ?? "");
    final portController = TextEditingController(text: (existing?.port ?? 9).toString());
    final suggestedBroadcast = service.suggestDefaultBroadcastAddress();
    bool autoReconnect = existing?.checkServerAfterWake ?? true;

    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
            return Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + bottomInset),
              child: SingleChildScrollView(
                child: Form(
                  key: formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        existing == null ? l10n.wakeComputerAdd : l10n.wakeComputerEdit,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: nameController,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: l10n.wakeComputerNameLabel,
                          hintText: l10n.wakeComputerNameHint,
                          prefixIcon: const Icon(TablerIcons.device_desktop),
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: macController,
                        textCapitalization: TextCapitalization.characters,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: l10n.wakeComputerMacLabel,
                          hintText: l10n.wakeComputerMacHint,
                          prefixIcon: const Icon(TablerIcons.network),
                          border: const OutlineInputBorder(),
                        ),
                        validator: (value) {
                          if (WakeOnLanService.parseMacBytes(value ?? "") == null) {
                            return l10n.wakeComputerMacInvalid;
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: broadcastController,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: l10n.wakeComputerBroadcastLabel,
                          hintText: suggestedBroadcast != null
                              ? "${l10n.wakeComputerBroadcastHint} ($suggestedBroadcast)"
                              : l10n.wakeComputerBroadcastHint,
                          prefixIcon: const Icon(TablerIcons.broadcast),
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: portController,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.done,
                        decoration: InputDecoration(
                          labelText: l10n.wakeComputerPortLabel,
                          hintText: "9",
                          prefixIcon: const Icon(TablerIcons.plug),
                          border: const OutlineInputBorder(),
                        ),
                        validator: (value) {
                          final port = int.tryParse((value ?? "").trim());
                          if (port == null || port < 1 || port > 65535) {
                            return l10n.wakeComputerPortInvalid;
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 8),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: Text(l10n.wakeComputerAutoReconnectLabel),
                        value: autoReconnect,
                        onChanged: (v) => setModalState(() => autoReconnect = v),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () => Navigator.of(sheetContext).pop(false),
                              child: Text(l10n.wakeComputerCancel),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: FilledButton(
                              onPressed: () async {
                                if (!(formKey.currentState?.validate() ?? false)) return;
                                final port = int.parse(portController.text.trim());
                                final normalizedMac = WakeOnLanService.normalizeMacAddress(macController.text)!;
                                final device = WolDevice(
                                  id: existing?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
                                  name: nameController.text.trim().isEmpty ? normalizedMac : nameController.text.trim(),
                                  macAddress: normalizedMac,
                                  broadcastAddress: broadcastController.text.trim(),
                                  port: port,
                                  checkServerAfterWake: autoReconnect,
                                );
                                await service.addOrUpdateDevice(device);
                                if (sheetContext.mounted) {
                                  Navigator.of(sheetContext).pop(true);
                                }
                              },
                              child: Text(l10n.wakeComputerSave),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );

    nameController.dispose();
    macController.dispose();
    broadcastController.dispose();
    portController.dispose();

    if ((saved ?? false) && mounted) {
      FeedbackHelper.feedback(FeedbackType.success);
    }
  }

  Widget _buildStatusBanner(BuildContext context, WakeOnLanService service, AppLocalizations l10n) {
    final theme = Theme.of(context);
    final name = service.activeDeviceName ?? "";
    switch (service.status) {
      case WolWakeStatus.idle:
        return const SizedBox.shrink();
      case WolWakeStatus.sending:
        return Card(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          color: theme.colorScheme.secondaryContainer,
          child: ListTile(
            leading: const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2)),
            title: Text(l10n.wakeComputerSending),
          ),
        );
      case WolWakeStatus.waitingForOnline:
        return Card(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          color: theme.colorScheme.primaryContainer,
          child: ListTile(
            leading: const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2)),
            title: Text(l10n.wakeComputerWaitingOnline(name)),
            trailing: IconButton(icon: const Icon(Icons.close, size: 18), onPressed: service.cancelWaiting),
          ),
        );
      case WolWakeStatus.online:
        return Card(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          color: theme.colorScheme.tertiaryContainer,
          child: ListTile(
            leading: Icon(TablerIcons.circle_check, color: theme.colorScheme.onTertiaryContainer),
            title: Text(
              l10n.wakeComputerOnline(name),
              style: TextStyle(color: theme.colorScheme.onTertiaryContainer, fontWeight: FontWeight.w600),
            ),
          ),
        );
      case WolWakeStatus.sent:
        return Card(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          color: theme.colorScheme.secondaryContainer,
          child: ListTile(
            leading: Icon(TablerIcons.send, color: theme.colorScheme.onSecondaryContainer),
            title: Text(l10n.wakeComputerSent(name)),
          ),
        );
      case WolWakeStatus.error:
        return Card(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          color: theme.colorScheme.errorContainer,
          child: ListTile(
            leading: Icon(TablerIcons.alert_triangle, color: theme.colorScheme.onErrorContainer),
            title: Text(
              l10n.wakeComputerFailed(service.lastError ?? ""),
              style: TextStyle(color: theme.colorScheme.onErrorContainer),
            ),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = ref.watch(wakeOnLanServiceProvider);
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final devices = service.devices;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.wakeComputerTitle),
        actions: [
          IconButton(
            tooltip: l10n.wakeComputerAdd,
            icon: const Icon(TablerIcons.plus),
            onPressed: () => _showDeviceEditor(),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showDeviceEditor(),
        icon: const Icon(TablerIcons.plus),
        label: Text(l10n.wakeComputerAdd),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 96),
        children: [
          _buildStatusBanner(context, service, l10n),
          if (devices.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
              child: Column(
                children: [
                  Icon(TablerIcons.power, size: 56, color: theme.colorScheme.primary.withValues(alpha: 0.7)),
                  const SizedBox(height: 16),
                  Text(
                    l10n.wakeComputerEmptyTitle,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.wakeComputerEmptySubtitle,
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            )
          else
            ...devices.asMap().entries.map((entry) {
              final index = entry.key;
              final device = entry.value;
              final isDefault = index == 0;
              final isThisBusy = service.isBusy && service.activeDeviceId == device.id;
              final targetSummary = device.broadcastAddress.isEmpty
                  ? "LAN Broadcast :${device.port}"
                  : "${device.broadcastAddress}:${device.port}";

              return Card(
                margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor: isDefault
                          ? theme.colorScheme.primaryContainer
                          : theme.colorScheme.surfaceContainerHighest,
                      child: Icon(
                        TablerIcons.device_desktop,
                        color: isDefault ? theme.colorScheme.onPrimaryContainer : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    title: Row(
                      children: [
                        Flexible(
                          child: Text(
                            device.name,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (isDefault) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primary.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              l10n.wakeComputerDefaultBadge,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    subtitle: Text(
                      "${device.macAddress}\n$targetSummary",
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    isThreeLine: true,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: isThisBusy ? null : () => _handleWake(device),
                          icon: isThisBusy
                              ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(TablerIcons.power, size: 16),
                          label: Text(l10n.wakeComputerQuickAction),
                        ),
                        PopupMenuButton<String>(
                          onSelected: (action) async {
                            switch (action) {
                              case 'default':
                                await service.setPrimaryDevice(device.id);
                                break;
                              case 'edit':
                                await _showDeviceEditor(existing: device);
                                break;
                              case 'delete':
                                await service.removeDevice(device.id);
                                break;
                            }
                          },
                          itemBuilder: (context) => [
                            if (!isDefault)
                              PopupMenuItem(
                                value: 'default',
                                child: ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: const Icon(TablerIcons.star),
                                  title: Text(l10n.wakeComputerSetDefault),
                                ),
                              ),
                            PopupMenuItem(
                              value: 'edit',
                              child: ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(TablerIcons.edit),
                                title: Text(l10n.wakeComputerEdit),
                              ),
                            ),
                            PopupMenuItem(
                              value: 'delete',
                              child: ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(TablerIcons.trash, color: theme.colorScheme.error),
                                title: Text(l10n.wakeComputerDelete, style: TextStyle(color: theme.colorScheme.error)),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    onTap: () => _showDeviceEditor(existing: device),
                  ),
                ),
              );
            }),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
            child: Card(
              color: theme.colorScheme.surfaceContainerLow,
              child: ExpansionTile(
                leading: const Icon(TablerIcons.info_circle),
                title: Text(
                  l10n.wakeComputerSetupTipsTitle,
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  Text(
                    l10n.wakeComputerSetupTipsBody,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.5),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
