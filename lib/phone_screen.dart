import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'chat_log.dart';
import 'chat_view.dart';
import 'files.dart';
import 'link.dart';
import 'pairing_store.dart';
import 'phone_files.dart';
import 'scan_screen.dart';
import 'settings.dart';
import 'settings_screen.dart';
import 'transfer.dart';

class PhoneScreen extends StatefulWidget {
  const PhoneScreen({super.key, this.store});

  final PairingStore? store;

  @override
  State<PhoneScreen> createState() => _PhoneScreenState();
}

class _PhoneScreenState extends State<PhoneScreen> {
  late final PairingStore _store = widget.store ?? FilePairingStore();
  final _link = TextEditingController();
  final _files = PhoneFiles();

  /// Transfers running now, by message id, and how far each has got.
  final Map<String, Cancel> _running = {};
  final Map<String, double> _progress = {};
  ChatLog _log = ChatLog();
  StreamSubscription<void>? _changes;
  Pairing? _pairing;
  String _status = '';
  bool _busy = false;
  bool _connected = false;

  /// Bumped to retire a receive loop that belongs to an earlier pairing.
  int _session = 0;

  Settings _settings = Settings();
  bool _sharing = false;

  /// Set once the saved pairing has been read.
  bool _ready = false;

  String get _name => _settings.name ?? 'Android phone';

  @override
  void initState() {
    super.initState();
    _files.onShared(_takeShared);
    _restore();
  }

  Future<void> _restore() async {
    _settings = Settings(await _store.settingsFile());
    appDark.value = _settings.dark;
    final pairing = await _store.load();
    if (pairing != null) await _open(pairing);
    _ready = true;
    await _takeShared();
  }

  /// Android keeps the app awake only while there is something to wait for.
  Future<void> _setBackground() async {
    final pairing = _pairing;
    try {
      await _files.setBackground(
        pairing != null && _settings.notifications,
        pairing?.pcName ?? '',
      );
    } on MissingPluginException {
      // Not running on Android.
    }
  }

  void _notify(String text) {
    if (_settings.notifications) {
      unawaited(_files.notify(_pairing?.pcName ?? 'LinkDrop', text));
    }
  }

  /// Offers to send what another app shared with LinkDrop.
  Future<void> _takeShared() async {
    if (_sharing || !_ready) return;
    _sharing = true;
    try {
      final shared = await _files.takeShared();
      if (shared == null || !mounted) return;
      var text = shared.text?.trim() ?? '';
      if (text.length > maxMessageLength) {
        text = text.substring(0, maxMessageLength);
      }
      if (text.isEmpty && shared.files.isEmpty) return;
      final pairing = _pairing;
      if (pairing == null) {
        setState(() => _status = 'Pair with your PC first, then share again.');
        return await _discard(shared.files);
      }
      Navigator.of(context).popUntil((route) => route.isFirst);
      final send = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Send to ${pairing.pcName}?'),
          content: Text(
            shared.files.isEmpty ? text : shared.files.map(baseName).join('\n'),
            maxLines: 8,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Send'),
            ),
          ],
        ),
      );
      if (send != true || !mounted || _pairing == null) {
        return await _discard(shared.files);
      }
      if (shared.files.isEmpty) {
        unawaited(_deliver(ChatMessage.outgoing(text, MessageStatus.sending)));
      } else {
        await _send(shared.files);
      }
    } on MissingPluginException {
      // Not running on Android, as in tests.
    } on PlatformException catch (error) {
      if (mounted) setState(() => _status = 'Could not read it: $error');
    } finally {
      _sharing = false;
    }
  }

  /// Removes copies of files that will not be sent.
  Future<void> _discard(List<String> paths) async {
    for (final path in paths) {
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> _openSettings() async {
    final oldName = _name;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(
          settings: _settings,
          name: oldName,
          nameHint: 'Shown on your PC',
          folder: 'Downloads/LinkDrop',
          showAutoAccept: true,
          pairedName: _pairing?.pcName,
          onForget: _forget,
          onChanged: () => unawaited(_setBackground()),
        ),
      ),
    );
    final pairing = _pairing;
    if (pairing == null || _name == oldName) return;
    try {
      await renameDevice(pairing, _name);
    } on LinkException catch (error) {
      if (mounted) setState(() => _status = error.message);
    }
  }

  Future<void> _open(Pairing pairing) async {
    final file = await _store.historyFile();
    if (!mounted) return;
    await _changes?.cancel();
    _stopTransfers();
    // Anything unfinished was cut off when the app closed.
    _log = ChatLog(file)..failInterrupted();
    _changes = _log.changes.listen((_) {
      if (mounted) setState(() {});
    });
    setState(() {
      _pairing = pairing;
      _status = '';
    });
    unawaited(_receive(++_session));
    await _setBackground();
  }

  /// Keeps asking the PC for messages while this pairing is open.
  Future<void> _receive(int session) async {
    bool current() => mounted && session == _session;
    var first = true;
    while (current()) {
      final pairing = _pairing!;
      try {
        // The first request returns at once, to show the connection quickly.
        final messages = await fetchInbox(
          pairing,
          wait: !first,
          skip: [
            ..._running.keys,
            // Offers still waiting for the user to tap Download.
            for (final m in _log.messages)
              if (!m.mine && m.status == MessageStatus.sent) m.id,
          ],
        );
        if (!current()) return;
        first = false;
        _setConnected(true);
        final arrived = <ChatMessage>[];
        for (final message in messages) {
          if (!message.isFile) {
            if (_log.add(message)) _notify(message.text);
            arrived.add(message);
          } else if (_log.find(message.id, mine: false)?.status ==
              MessageStatus.received) {
            arrived.add(message);
          } else if (_running.containsKey(message.id)) {
            continue;
          } else if (_settings.autoAccept) {
            unawaited(_download(pairing, message));
          } else {
            _offer(message);
          }
        }
        if (arrived.isNotEmpty) await acknowledge(pairing, arrived);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      } catch (error) {
        if (!current()) return;
        first = true;
        _setConnected(false);
        if (error is LinkException && error.unpaired) {
          setState(() => _status = error.message);
          return;
        }
        await Future<void>.delayed(const Duration(seconds: 3));
      }
    }
  }

  void _setConnected(bool connected) {
    if (mounted && connected != _connected) {
      setState(() => _connected = connected);
    }
  }

  void _showProgress(String id, double fraction) {
    // Redraw once per hundredth, not once per packet.
    final step = (fraction * 100).floor() / 100;
    if (mounted && _progress[id] != step) {
      setState(() => _progress[id] = step);
    }
  }

  void _finished(String id, Cancel cancel) {
    if (_running[id] != cancel) return;
    _running.remove(id);
    _progress.remove(id);
    if (mounted) setState(() {});
  }

  void _stopTransfers() {
    for (final transfer in _running.values) {
      transfer.cancel();
    }
    _running.clear();
    _progress.clear();
  }

  /// Lists a file without fetching it.
  void _offer(ChatMessage offer) {
    if (_log.add(offer)) _notify('Wants to send ${offer.text}');
    _log.change(_log.find(offer.id, mine: false)!, (m) {
      m.status = MessageStatus.sent;
      m.sha256 = offer.sha256;
    });
  }

  /// Fetches a file the PC offered, then saves it to Downloads.
  Future<void> _download(Pairing pairing, ChatMessage offer) async {
    final log = _log;
    final cancel = _running[offer.id] = Cancel();
    log.add(offer);
    final message = log.find(offer.id, mine: false)!;
    log.change(message, (m) {
      m.status = MessageStatus.receiving;
      m.sha256 = offer.sha256;
    });
    try {
      final partial = await _files.partial(message.id);
      await downloadFile(
        pairing,
        message,
        partial,
        cancel: cancel,
        onProgress: (value) => _showProgress(message.id, value),
      );
      final saved = await _files.save(partial, safeFileName(message.text));
      log.change(message, (m) {
        m.status = MessageStatus.received;
        m.path = saved;
      });
      _notify('Received ${message.text}');
      try {
        await acknowledge(pairing, [message]);
      } on LinkException {
        // The PC lists it again, and it is confirmed then.
      }
    } catch (error) {
      if (log != _log) return;
      log.change(message, (m) => m.status = MessageStatus.failed);
      final lost = error is LinkException && error.connectionLost;
      if (mounted) setState(() => _status = '$error');
      if (!lost) {
        // Tell the PC, so it can offer the file again.
        try {
          await acknowledge(pairing, [], failed: [message]);
        } on LinkException {
          // It will offer the file again by itself.
        }
      } else {
        // Wait before the next poll picks it up again.
        await Future<void>.delayed(const Duration(seconds: 3));
      }
    } finally {
      _finished(message.id, cancel);
    }
  }

  Future<void> _upload(ChatMessage message) async {
    if (_running.containsKey(message.id)) return;
    final log = _log;
    final cancel = _running[message.id] = Cancel();
    log.add(message);
    log.mark([message.id], MessageStatus.sending);
    try {
      await uploadFile(
        _pairing!,
        message,
        cancel: cancel,
        onProgress: (value) => _showProgress(message.id, value),
      );
      if (log != _log) return;
      // The PC has it, so the copy kept for retrying can go.
      final copy = File(message.path!);
      log.change(message, (m) {
        m.status = MessageStatus.delivered;
        m.path = null;
      });
      if (await copy.exists()) await copy.delete();
      if (mounted) setState(() => _status = '');
    } on LinkException catch (error) {
      if (log != _log) return;
      log.mark([message.id], MessageStatus.failed);
      if (mounted) setState(() => _status = error.message);
    } finally {
      _finished(message.id, cancel);
    }
  }

  Future<void> _attach() async {
    try {
      await _send(await _files.pick());
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not add the file: $error');
    }
  }

  Future<void> _send(List<String> paths) async {
    for (final path in paths) {
      final message = ChatMessage.outgoing(
        baseName(path),
        MessageStatus.sending,
        size: await File(path).length(),
        path: path,
      );
      unawaited(_upload(message));
    }
  }

  void _cancel(ChatMessage message) {
    _running[message.id]?.cancel();
    _log.change(message, (m) => m.status = MessageStatus.failed);
  }

  Future<void> _openFile(ChatMessage message) async {
    final opened = await _files.open(message.path!);
    if (!opened && mounted) {
      setState(() => _status = 'No app can open it. It is in Downloads.');
    }
  }

  Future<void> _pair(PairingLink link) async {
    setState(() {
      _busy = true;
      _status = 'Pairing…';
    });
    try {
      final pairing = await pairWith(link, _name);
      // History belongs to one pairing, so start it afresh.
      ChatLog(await _store.historyFile()).delete();
      await _store.save(pairing);
      _link.clear();
      await _open(pairing);
    } on LinkException catch (error) {
      if (mounted) setState(() => _status = error.message);
    } catch (error) {
      if (mounted) setState(() => _status = 'Something went wrong: $error');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _scan() async {
    final link = await Navigator.of(
      context,
    ).push<PairingLink>(MaterialPageRoute(builder: (_) => const ScanScreen()));
    if (link != null && mounted) await _pair(link);
  }

  Future<void> _pairFromText() async {
    final link = PairingLink.tryParse(_link.text);
    if (link == null) {
      setState(() => _status = 'That is not a LinkDrop pairing link.');
      return;
    }
    await _pair(link);
  }

  Future<void> _deliver(ChatMessage message) async {
    final log = _log;
    log.add(message);
    log.mark([message.id], MessageStatus.sending);
    try {
      await sendMessage(_pairing!, message);
      if (log != _log) return;
      log.mark([message.id], MessageStatus.delivered);
      if (mounted) setState(() => _status = '');
    } on LinkException catch (error) {
      if (log != _log) return;
      log.mark([message.id], MessageStatus.failed);
      if (mounted) setState(() => _status = error.message);
    }
  }

  /// The PC's address can change; its certificate stays the same.
  Future<void> _changeAddress() async {
    var typed = _pairing!.host;
    final host = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('PC address'),
        content: TextFormField(
          initialValue: typed,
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
    if (host == null || !mounted) return;
    if (InternetAddress.tryParse(host) == null) {
      setState(() => _status = 'That is not an IP address.');
      return;
    }
    final pairing = _pairing!.withHost(host);
    await _store.save(pairing);
    await _open(pairing);
  }

  Future<bool> _forget() async {
    if (!await confirmForget(context, _pairing!.pcName)) return false;
    _session++;
    _stopTransfers();
    _log.delete();
    await _store.clear();
    if (!mounted) return true;
    setState(() {
      _pairing = null;
      _connected = false;
      _status = '';
    });
    await _setBackground();
    return true;
  }

  @override
  void dispose() {
    _session++;
    _stopTransfers();
    _files.onShared(null);
    _changes?.cancel();
    _link.dispose();
    super.dispose();
  }

  Widget _unpaired() => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      const Text(
        '1. Turn on your hotspot.\n'
        '2. Connect your PC to it.\n'
        '3. Open LinkDrop on the PC and scan its code.',
      ),
      const SizedBox(height: 20),
      FilledButton(
        onPressed: _busy ? null : _scan,
        style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
        child: const Text('Scan QR code'),
      ),
      const SizedBox(height: 28),
      const Text('No camera? Paste the pairing link from your PC.'),
      const SizedBox(height: 12),
      TextField(
        controller: _link,
        decoration: const InputDecoration(
          labelText: 'Pairing link',
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 8),
      OutlinedButton(
        onPressed: _busy ? null : _pairFromText,
        child: const Text('Pair with link'),
      ),
      const SizedBox(height: 16),
      Text(_status),
    ],
  );

  Widget _chat() => Column(
    children: [
      if (_status.isNotEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(_status),
        ),
      Expanded(
        child: MessageList(
          messages: _log.messages,
          progress: _progress,
          onRetry: (message) =>
              message.isFile ? _upload(message) : _deliver(message),
          onCancel: _cancel,
          onOpen: _openFile,
          onDownload: (message) => _download(_pairing!, message),
        ),
      ),
      Composer(
        onAttach: _attach,
        onSend: (text) =>
            _deliver(ChatMessage.outgoing(text, MessageStatus.sending)),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final pairing = _pairing;
    return Scaffold(
      appBar: AppBar(
        title: pairing == null
            ? const Text('LinkDrop')
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(pairing.pcName),
                  Text(
                    _connected ? 'Connected' : 'Not connected',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
        actions: [
          if (pairing != null)
            IconButton(
              tooltip: 'Change PC address',
              icon: const Icon(Icons.edit_location_alt_outlined),
              onPressed: _changeAddress,
            ),
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: _openSettings,
          ),
        ],
      ),
      body: SafeArea(child: pairing == null ? _unpaired() : _chat()),
    );
  }
}
