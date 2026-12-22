/// The conversation and message box shared by the PC and phone screens.
library;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'chat_log.dart';
import 'files.dart';
import 'link.dart';

String _clock(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:'
    '${time.minute.toString().padLeft(2, '0')}';

typedef MessageAction = void Function(ChatMessage message);

class MessageList extends StatelessWidget {
  const MessageList({
    super.key,
    required this.messages,
    this.progress = const {},
    this.onRetry,
    this.onCancel,
    this.onOpen,
    this.onDownload,
    this.openLabel = 'Open',
  });

  final List<ChatMessage> messages;

  /// How far each running transfer has got, by message id.
  final Map<String, double> progress;
  final MessageAction? onRetry;
  final MessageAction? onCancel;
  final MessageAction? onOpen;

  /// Fetches an offered file, when files are not accepted automatically.
  final MessageAction? onDownload;
  final String openLabel;

  @override
  Widget build(BuildContext context) {
    if (messages.isEmpty) {
      return const Center(child: Text('No messages yet'));
    }
    return ListView.builder(
      // Newest at the bottom, where the list starts.
      reverse: true,
      padding: const EdgeInsets.all(16),
      itemCount: messages.length,
      itemBuilder: (context, index) =>
          _bubble(context, messages[messages.length - 1 - index]),
    );
  }

  Widget _bubble(BuildContext context, ChatMessage message) {
    final colors = Theme.of(context).colorScheme;
    final mine = message.mine;
    final file = message.isFile;
    final status = switch (message.status) {
      MessageStatus.sending =>
        file && progress[message.id] == null ? 'Preparing…' : 'Sending…',
      MessageStatus.sent => mine ? 'Waiting for phone' : 'Not downloaded',
      MessageStatus.delivered => 'Delivered',
      MessageStatus.failed => mine ? 'Not sent' : 'Not received',
      MessageStatus.receiving => 'Receiving…',
      MessageStatus.received => null,
    };
    final busy =
        message.status == MessageStatus.sending ||
        message.status == MessageStatus.receiving ||
        (file && mine && message.status == MessageStatus.sent);
    final offered = !mine && message.status == MessageStatus.sent;
    final textColor = mine && !file ? colors.onPrimary : colors.onSurface;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          crossAxisAlignment: mine
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            Container(
              margin: EdgeInsets.only(
                left: mine ? 48 : 0,
                right: mine ? 0 : 48,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: mine && !file
                    ? colors.primary
                    : colors.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(16),
              ),
              child: file
                  ? _file(context, message)
                  : SelectableText(
                      message.text,
                      style: TextStyle(color: textColor),
                    ),
            ),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  [?status, _clock(message.time)].join(' · '),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (!file)
                  IconButton(
                    tooltip: 'Copy',
                    iconSize: 16,
                    icon: const Icon(Icons.copy),
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: message.text)),
                  ),
                if (mine &&
                    message.status == MessageStatus.failed &&
                    onRetry != null)
                  _action('Retry', () => onRetry!(message)),
                if (file && offered && onDownload != null)
                  _action('Download', () => onDownload!(message)),
                if (file && busy && onCancel != null)
                  _action('Cancel', () => onCancel!(message)),
                if (file &&
                    message.path != null &&
                    onOpen != null &&
                    (message.status == MessageStatus.delivered ||
                        message.status == MessageStatus.received))
                  _action(openLabel, () => onOpen!(message)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _action(String label, VoidCallback onPressed) =>
      TextButton(onPressed: onPressed, child: Text(label));

  Widget _file(BuildContext context, ChatMessage message) {
    final text = Theme.of(context).colorScheme.onSurface;
    final done = progress[message.id];
    return SizedBox(
      width: 260,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.insert_drive_file_outlined),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      message.text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: text),
                    ),
                    Text(
                      done == null
                          ? readableSize(message.size!)
                          : '${readableSize(message.size!)} · '
                                '${(done * 100).floor()}%',
                      style: TextStyle(
                        color: text.withValues(alpha: 0.6),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (done != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(value: done),
            ),
        ],
      ),
    );
  }
}

class Composer extends StatefulWidget {
  const Composer({super.key, required this.onSend, this.onAttach});

  final void Function(String text) onSend;
  final VoidCallback? onAttach;

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  final _text = TextEditingController();

  void _send() {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    _text.clear();
    widget.onSend(text);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: Row(
        children: [
          if (widget.onAttach != null) ...[
            IconButton.outlined(
              tooltip: 'Send files',
              icon: const Icon(Icons.add),
              onPressed: widget.onAttach,
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            // Enter sends from a keyboard; Shift+Enter adds a line.
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.enter): _send,
              },
              child: TextField(
                controller: _text,
                maxLength: maxMessageLength,
                minLines: 1,
                maxLines: 5,
                decoration: const InputDecoration(
                  hintText: 'Type a message',
                  counterText: '',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            tooltip: 'Send',
            icon: const Icon(Icons.send),
            onPressed: _send,
          ),
        ],
      ),
    );
  }
}

/// Asks before something that cannot be undone.
Future<bool> confirmForget(BuildContext context, String name) async {
  final answer = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Forget $name?'),
      content: const Text(
        'This deletes the chat history here, and you will need to pair again. '
        'Files already saved are kept.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Forget'),
        ),
      ],
    ),
  );
  return answer ?? false;
}
