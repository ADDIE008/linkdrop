/// The Settings page, used by both the PC and the phone.
library;

import 'package:material_ui/material_ui.dart';

import 'settings.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.settings,
    required this.name,
    required this.nameHint,
    required this.folder,
    required this.onChanged,
    this.onChangeFolder,
    this.showAutoAccept = false,
    this.pairedName,
    this.onForget,
  });

  final Settings settings;

  /// The name in use now.
  final String name;
  final String nameHint;
  final String folder;

  /// Called after a choice is saved.
  final VoidCallback onChanged;

  /// Returns the new folder, or null if the user did not pick one.
  final Future<String?> Function()? onChangeFolder;
  final bool showAutoAccept;

  /// The paired PC, shown on the phone.
  final String? pairedName;

  /// Returns whether the PC was forgotten.
  final Future<bool> Function()? onForget;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late String _name = widget.name;
  late String _folder = widget.folder;

  Settings get _settings => widget.settings;

  void _change(VoidCallback edit) {
    setState(edit);
    _settings.save();
    widget.onChanged();
  }

  Future<void> _editName() async {
    var typed = _name;
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Device name'),
        content: TextFormField(
          initialValue: typed,
          maxLength: 40,
          autofocus: true,
          onChanged: (value) => typed = value,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, typed.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    _change(() => _settings.name = _name = name);
  }

  @override
  Widget build(BuildContext context) {
    final pairedName = widget.pairedName;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          ListTile(
            title: const Text('Device name'),
            subtitle: Text('$_name\n${widget.nameHint}'),
            isThreeLine: true,
            trailing: TextButton(
              onPressed: _editName,
              child: const Text('Edit'),
            ),
          ),
          ListTile(
            title: const Text('Save files to'),
            subtitle: Text(_folder),
            trailing: widget.onChangeFolder == null
                ? null
                : TextButton(
                    onPressed: () async {
                      final folder = await widget.onChangeFolder!();
                      if (folder != null && mounted) {
                        setState(() => _folder = folder);
                      }
                    },
                    child: const Text('Change'),
                  ),
          ),
          if (widget.showAutoAccept)
            SwitchListTile(
              title: const Text('Accept files automatically'),
              subtitle: const Text('From your paired PC only'),
              value: _settings.autoAccept,
              onChanged: (value) => _change(() => _settings.autoAccept = value),
            ),
          const Divider(),
          SwitchListTile(
            title: const Text('Notifications'),
            subtitle: Text(
              widget.showAutoAccept
                  ? 'Stay connected in the background and tell me when '
                        'something arrives'
                  : 'When something arrives and LinkDrop is not in front',
            ),
            value: _settings.notifications,
            onChanged: (value) =>
                _change(() => _settings.notifications = value),
          ),
          SwitchListTile(
            title: const Text('Dark theme'),
            value: _settings.dark,
            onChanged: (value) => _change(() => _settings.dark = value),
          ),
          if (pairedName != null) ...[
            const Divider(),
            ListTile(
              title: Text(pairedName),
              subtitle: const Text('Paired device'),
              trailing: TextButton(
                onPressed: () async {
                  if (await widget.onForget!() && context.mounted) {
                    Navigator.pop(context);
                  }
                },
                child: const Text('Forget'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
