import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'chat_log.dart';
import 'chat_view.dart';
import 'desktop_dialogs.dart';
import 'identity.dart';
import 'link.dart';
import 'qr_view.dart';
import 'settings.dart';
import 'settings_screen.dart';

class PcScreen extends StatefulWidget {
  const PcScreen({super.key});

  @override
  State<PcScreen> createState() => _PcScreenState();
}

class _PcScreenState extends State<PcScreen> {
  LinkServer? _server;
  Timer? _clock;
  StreamSubscription<void>? _changes;
  List<(String, String)> _addresses = [];
  String? _address;
  String? _code;

  /// The phone whose chat is open.
  String? _device;
  String _status = 'Starting…';
  final Map<String, double> _progress = {};
  late final Settings _settings;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final data = Directory('${Platform.environment['APPDATA']}\\LinkDrop');
      data.createSync(recursive: true);
      _settings = Settings(File('${data.path}\\settings.json'));
      // The folder used to be kept in a file of its own.
      final old = File('${data.path}\\folder.txt');
      if (_settings.folder == null && old.existsSync()) {
        _settings.folder = old.readAsStringSync().trim();
      }
      appDark.value = _settings.dark;
      final server = LinkServer(
        saveDirectory: Directory(
          _settings.folder ??
              '${Platform.environment['USERPROFILE']}\\Downloads\\LinkDrop',
        ),
        onProgress: _showProgress,
        identity: await PcIdentity.load(data),
        devices: TrustedDevices(File('${data.path}\\devices.json')),
        chats: ChatLogs(Directory('${data.path}\\chats')),
        onPaired: _paired,
        onReceived: _received,
        onRenamed: () {
          if (mounted) setState(() {});
        },
        pcName: _settings.name ?? Platform.localHostname,
      );
      await server.start();
      await _refresh();
      if (!mounted) return unawaited(server.stop());
      _server = server;
      onFilesDropped(_drop);
      final devices = server.devices.all;
      // Offer a code straight away only when no phone is paired yet.
      if (devices.isEmpty) {
        _code = server.newCode();
      } else {
        _show(devices.last.key);
      }
      // Updates the countdown and the connected labels.
      _clock = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
      setState(() => _status = 'Ready');
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not start: $error');
    }
  }

  void _showProgress(String id, double? fraction) {
    if (!mounted) return;
    setState(() {
      if (fraction == null) {
        _progress.remove(id);
      } else {
        _progress[id] = fraction;
      }
    });
  }

  void _received(String key, ChatMessage message) {
    if (!_settings.notifications) return;
    final from = _server?.devices.all
        .where((device) => device.key == key)
        .map((device) => device.value)
        .firstOrNull;
    unawaited(
      notifyDesktop(
        from ?? 'LinkDrop',
        message.isFile ? 'Sent ${message.text}' : message.text,
      ),
    );
  }

  /// Files dragged onto the window go to the open chat.
  void _drop(List<String> paths) {
    final device = _device;
    if (device == null || _code != null) {
      setState(() => _status = 'Open a chat first, then drop the files.');
      return;
    }
    final files = [
      for (final path in paths)
        if (FileSystemEntity.isFileSync(path)) path,
    ];
    setState(
      () => _status = files.length < paths.length
          ? 'Folders cannot be sent, only files.'
          : 'Ready',
    );
    unawaited(_sendFiles(device, files));
  }

  Future<void> _attach(String key) async => _sendFiles(key, await pickFiles());

  Future<void> _sendFiles(String key, List<String> paths) async {
    for (final path in paths) {
      try {
        await _server!.sendFile(key, path);
      } on FileSystemException {
        if (mounted) setState(() => _status = 'Could not read that file.');
      }
    }
  }

  Future<String?> _chooseFolder() async {
    final folder = await pickFolder();
    if (folder == null || !mounted) return null;
    _settings
      ..folder = folder
      ..save();
    setState(() => _server!.files.saveDirectory = Directory(folder));
    return folder;
  }

  void _openSettings() {
    final server = _server!;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(
          settings: _settings,
          name: server.pcName,
          nameHint: 'Phones see it when they next pair',
          folder: server.files.saveDirectory.path,
          onChangeFolder: _chooseFolder,
          onChanged: () => server.pcName = _settings.name ?? server.pcName,
        ),
      ),
    );
  }

  Future<void> _refresh() async {
    final addresses = await localAddresses();
    if (!mounted) return;
    setState(() {
      _addresses = addresses;
      if (!addresses.any((entry) => entry.$2 == _address)) {
        _address = addresses.isEmpty ? null : addresses.first.$2;
      }
    });
  }

  void _show(String key) {
    _changes?.cancel();
    _changes = _server!.chats.of(key).changes.listen((_) {
      if (mounted) setState(() {});
    });
    setState(() {
      _device = key;
      _code = null;
    });
  }

  void _paired(String name, String key) {
    if (mounted) {
      _show(key);
      setState(() => _status = 'Paired with $name');
    }
  }

  Future<void> _newCode() async {
    await _refresh();
    if (mounted) setState(() => _code = _server?.newCode());
  }

  Future<void> _forget(String key, String name) async {
    if (!await confirmForget(context, name) || !mounted) return;
    final server = _server!;
    await _changes?.cancel();
    for (final message in server.chats.of(key).messages) {
      if (_progress.containsKey(message.id)) {
        server.files.cancel(key, message);
      }
    }
    setState(() {
      server.devices.forget(key);
      server.chats.delete(key);
      if (_device == key) _device = null;
    });
  }

  @override
  void dispose() {
    onFilesDropped(null);
    _clock?.cancel();
    _changes?.cancel();
    _server?.stop();
    super.dispose();
  }

  Widget _sidebar(LinkServer server) => Container(
    width: 260,
    color: Theme.of(context).colorScheme.surfaceContainer,
    child: ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Text('LinkDrop', style: Theme.of(context).textTheme.headlineSmall),
        Text(_status),
        const SizedBox(height: 12),
        for (final device in server.devices.all)
          ListTile(
            selected: device.key == _device && _code == null,
            leading: const Icon(Icons.smartphone),
            title: Text(device.value),
            subtitle: Text(
              server.isOnline(device.key) ? 'Connected' : 'Not connected',
            ),
            onTap: () => _show(device.key),
            trailing: IconButton(
              tooltip: 'Forget',
              icon: const Icon(Icons.close),
              onPressed: () => _forget(device.key, device.value),
            ),
          ),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: _newCode, child: const Text('Pair a device')),
        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: _openSettings,
          icon: const Icon(Icons.settings_outlined),
          label: const Text('Settings'),
        ),
      ],
    ),
  );

  Widget _chat(LinkServer server, String key) => Column(
    children: [
      Expanded(
        child: MessageList(
          messages: server.chats.of(key).messages,
          progress: _progress,
          onRetry: (message) => server.retry(key, message),
          onCancel: (message) => server.files.cancel(key, message),
          onOpen: (message) => showInFolder(message.path!),
          openLabel: 'Show in folder',
        ),
      ),
      Composer(
        key: ValueKey(key),
        onSend: (text) => server.send(key, text),
        onAttach: () => _attach(key),
      ),
    ],
  );

  void _showHelp() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Phone can\'t connect?'),
        content: const SingleChildScrollView(
          child: Text(
            '1. Turn on the hotspot on your phone. On iPhone, keep the '
            'Personal Hotspot screen open while you connect.\n\n'
            '2. Connect this PC to that hotspot. In the Windows Wi-Fi menu, '
            'the connected name must be your phone\'s hotspot.\n\n'
            '3. Here, choose the address marked Wi-Fi, then press New code.\n\n'
            '4. If Windows asks whether LinkDrop may use the network, allow '
            'it. The installer sets this up for you.\n\n'
            '5. iPhone: Safari warns about the connection the first time. '
            'Choose Show Details, then visit this website.\n\n'
            '6. A VPN on either device can block the connection. Turn it off.',
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _pairingPanel(LinkServer server) {
    final left = server.codeTimeLeft;
    final address = _address;
    final List<Widget> children;
    if (_code == null || left == Duration.zero) {
      children = [
        const Text('Pair a phone to start chatting.'),
        const SizedBox(height: 12),
        FilledButton(onPressed: _newCode, child: const Text('Show a code')),
      ];
    } else if (address == null) {
      children = [
        const Text('No network found. Connect to your phone\'s hotspot.'),
        TextButton(onPressed: _newCode, child: const Text('Try again')),
      ];
    } else {
      final link = PairingLink(
        host: address,
        port: linkPort,
        code: _code!,
        fingerprint: server.identity.fingerprint,
      ).toString();
      final seconds = left.inSeconds;
      children = [
        const Text('Scan with LinkDrop, or with your iPhone\'s camera.'),
        const SizedBox(height: 12),
        QrView(data: link),
        const SizedBox(height: 8),
        Text(
          'Code expires in ${seconds ~/ 60}:'
          '${(seconds % 60).toString().padLeft(2, '0')}',
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final (name, ip) in _addresses)
              ChoiceChip(
                label: Text('$ip ($name)'),
                selected: ip == address,
                onSelected: (_) => setState(() => _address = ip),
              ),
          ],
        ),
        Wrap(
          spacing: 8,
          children: [
            TextButton(onPressed: _newCode, child: const Text('New code')),
            TextButton(
              onPressed: () => Clipboard.setData(ClipboardData(text: link)),
              child: const Text('Copy pairing link'),
            ),
          ],
        ),
      ];
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            ...children,
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: _showHelp,
              icon: const Icon(Icons.help_outline),
              label: const Text('Phone can\'t connect?'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final server = _server;
    if (server == null) {
      return Scaffold(body: Center(child: Text(_status)));
    }
    final device = _device;
    return Scaffold(
      body: Row(
        children: [
          _sidebar(server),
          Expanded(
            child: device == null || _code != null
                ? _pairingPanel(server)
                : _chat(server, device),
          ),
        ],
      ),
    );
  }
}
