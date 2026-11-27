import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'chat_state.dart';

const ink = Color(0xFF192B2A);
const green = Color(0xFF146759);
const paper = Color(0xFFF4F7F2);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final preferences = await SharedPreferences.getInstance();
  runApp(
    ChangeNotifierProvider(
      create: (_) => ChatState(preferences),
      child: const AssistantApp(),
    ),
  );
}

class AssistantApp extends StatelessWidget {
  const AssistantApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Мой AI-помощник',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: green),
      scaffoldBackgroundColor: paper,
      useMaterial3: true,
      appBarTheme: const AppBarTheme(
        backgroundColor: paper,
        foregroundColor: ink,
      ),
    ),
    home: const WelcomeScreen(),
  );
}

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: green,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: const Icon(
                      Icons.auto_awesome_rounded,
                      color: Colors.white,
                      size: 38,
                    ),
                  ),
                ),
                const SizedBox(height: 32),
                Text(
                  'Мой AI-помощник',
                  style: Theme.of(context).textTheme.displayMedium?.copyWith(
                    color: ink,
                    fontWeight: FontWeight.w800,
                    height: 1.05,
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Обсуждайте идеи, разбирайте фотографии и возвращайтесь к сохранённым разговорам.',
                  style: Theme.of(context).textTheme.bodyLarge
                      ?.copyWith(color: ink, height: 1.5),
                ),
                const SizedBox(height: 32),
                FilledButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const ChatScreen(chooseRole: true),
                    ),
                  ),
                  icon: const Icon(Icons.arrow_forward_rounded),
                  label: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Text('Начать общение'),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const HistoryScreen(),
                    ),
                  ),
                  child: const Text('История диалогов'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

Future<String?> selectRole(BuildContext context) =>
    showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Роль помощника',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            for (final item in roleNames.entries)
              ListTile(
                title: Text(item.value),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(context, item.key),
              ),
          ],
        ),
      ),
    );

String formatTime(BuildContext context, String value, {bool date = false}) {
  final time = DateTime.parse(value).toLocal();
  final localizations = MaterialLocalizations.of(context);
  final clock = localizations.formatTimeOfDay(
    TimeOfDay.fromDateTime(time),
    alwaysUse24HourFormat: true,
  );
  return date ? '${localizations.formatCompactDate(time)} · $clock' : clock;
}

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<ChatState>().refresh();
    });
  }

  Future<void> _open({String? id}) async {
    final state = context.read<ChatState>();
    if (id != null && !await state.open(id)) return;
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(chooseRole: id == null),
      ),
    );
    if (mounted) await state.refresh();
  }

  Future<void> _delete(Json chat) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить диалог?'),
        content: Text(chat['title'] as String),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await context.read<ChatState>().delete(chat['id'] as String);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<ChatState>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('История диалогов'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            onPressed: state.busy ? null : state.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: state.busy ? null : () => _open(),
        icon: const Icon(Icons.add),
        label: const Text('Новый чат'),
      ),
      body: Column(
        children: [
          if (state.busy) const LinearProgressIndicator(),
          if (state.error case final String error)
            ErrorPanel(message: error, onRetry: state.refresh),
          Expanded(
            child: state.history.isEmpty
                ? Center(
                    child: Text(
                      state.busy ? 'Загрузка…' : 'Здесь появятся ваши диалоги',
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 88),
                    itemCount: state.history.length,
                    itemBuilder: (context, index) {
                      final chat = state.history[index];
                      return Card(
                        child: ListTile(
                          leading: const Icon(Icons.forum_outlined),
                          title: Text(
                            chat['title'] as String,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${roleNames[chat['role']]} · ${formatTime(context, chat['created_at'] as String, date: true)}',
                          ),
                          onTap: state.busy
                              ? null
                              : () => _open(id: chat['id'] as String),
                          trailing: IconButton(
                            tooltip: 'Удалить диалог',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: state.busy ? null : () => _delete(chat),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.chooseRole});
  final bool chooseRole;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  String? _image;
  String? _imageName;
  String? _attachmentError;
  String? _selectedRole;
  late bool _ready = !widget.chooseRole;

  @override
  void initState() {
    super.initState();
    if (widget.chooseRole) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _createChat();
      });
    }
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _createChat({bool chooseAgain = false}) async {
    final state = context.read<ChatState>();
    final role = chooseAgain
        ? await selectRole(context)
        : _selectedRole ?? await selectRole(context);
    if (!mounted || role == null) return;
    _selectedRole = role;
    final created = await state.create(role);
    if (mounted && created) setState(() => _ready = true);
  }

  Future<void> _pickImage() async {
    try {
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 85,
      );
      if (file == null || !mounted) return;
      final extension = file.name.split('.').last.toLowerCase();
      final mime = switch (extension) {
        'jpg' || 'jpeg' => 'jpeg',
        'png' => 'png',
        'webp' => 'webp',
        _ => null,
      };
      if (mime == null || await file.length() > 3 * 1024 * 1024) {
        throw const ApiException(
          'Выберите JPEG, PNG или WebP размером до 3 МБ.',
        );
      }
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      setState(() {
        _image = 'data:image/$mime;base64,${base64Encode(bytes)}';
        _imageName = file.name;
        _attachmentError = null;
      });
    } catch (error) {
      if (mounted) {
        setState(
          () => _attachmentError = error is ApiException
              ? error.message
              : 'Не удалось открыть фотографию.',
        );
      }
    }
  }

  Future<void> _send({bool retry = false}) async {
    final state = context.read<ChatState>();
    final text = _input.text.trim();
    if (!retry && text.isEmpty) return;
    final success = await state.send(
      message: retry ? null : text,
      image: _image,
    );
    if (!mounted || !success) return;
    _input.clear();
    setState(() {
      _image = null;
      _imageName = null;
      _attachmentError = null;
    });
  }

  void _followLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<ChatState>();
    if (!_ready) {
      return Scaffold(
        appBar: AppBar(title: const Text('Новый чат')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (state.error case final String error)
                  ErrorPanel(message: error, onRetry: _createChat),
                if (state.busy)
                  const CircularProgressIndicator()
                else
                  FilledButton(
                    onPressed: () => _createChat(chooseAgain: true),
                    child: const Text('Выбрать роль'),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    final visible = [
      ...state.messages,
      if (state.pending case final Json pending)
        {
          'role': 'user',
          'text': pending['message'],
          'time': pending['time'],
          'image': pending['image'],
        },
      if (state.partial.isNotEmpty)
        {'role': 'assistant', 'text': state.partial},
    ];
    if (state.sending) _followLatest();
    final locked = state.sending || state.pending != null;
    return PopScope(
      canPop: !state.sending,
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Диалог'),
              Text(state.role, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: visible.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.chat_bubble_outline,
                              color: green,
                              size: 40,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'Задайте первый вопрос',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ],
                        ),
                      )
                    : ListView.builder(
                        reverse: true,
                        controller: _scroll,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        itemCount: visible.length,
                        itemBuilder: (context, index) => MessageBubble(
                          message: visible[visible.length - 1 - index],
                        ),
                      ),
              ),
              if (state.sending)
                const ListTile(
                  dense: true,
                  leading: SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  title: Text('Помощник отвечает…'),
                ),
              if (state.pending != null && !state.sending)
                ErrorPanel(
                  message: state.error ?? 'Сообщение ожидает отправки.',
                  onRetry: () => _send(retry: true),
                  onDismiss: state.discardPending,
                ),
              if (_attachmentError case final String error)
                Padding(padding: const EdgeInsets.all(8), child: Text(error)),
              if (_imageName != null && state.pending == null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: InputChip(
                    label: Text(_imageName!, overflow: TextOverflow.ellipsis),
                    avatar: const Icon(Icons.image_outlined),
                    onDeleted: locked
                        ? null
                        : () => setState(() {
                            _image = null;
                            _imageName = null;
                          }),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 12, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    IconButton(
                      tooltip: 'Прикрепить фото',
                      onPressed: locked ? null : _pickImage,
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                    ),
                    Expanded(
                      child: TextField(
                        controller: _input,
                        readOnly: locked,
                        minLines: 1,
                        maxLines: 5,
                        maxLength: 4000,
                        decoration: const InputDecoration(
                          hintText: 'Ваш вопрос',
                          filled: true,
                          fillColor: Colors.white,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.all(Radius.circular(24)),
                          ),
                          counterText: '',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ValueListenableBuilder(
                      valueListenable: _input,
                      builder: (context, value, _) => IconButton.filled(
                        tooltip: 'Отправить',
                        onPressed: locked || value.text.trim().isEmpty
                            ? null
                            : () => _send(),
                        icon: const Icon(Icons.arrow_upward_rounded),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ErrorPanel extends StatelessWidget {
  const ErrorPanel({
    super.key,
    required this.message,
    required this.onRetry,
    this.onDismiss,
  });
  final String message;
  final VoidCallback onRetry;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.all(8),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(message, style: TextStyle(color: colors.onErrorContainer)),
          Wrap(
            children: [
              TextButton(onPressed: onRetry, child: const Text('Повторить')),
              if (onDismiss != null)
                TextButton(
                  onPressed: onDismiss,
                  child: const Text('Отменить отправку'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class MessageBubble extends StatelessWidget {
  const MessageBubble({super.key, required this.message});
  final Json message;

  @override
  Widget build(BuildContext context) {
    final user = message['role'] == 'user';
    final image = message['image'] as String?;
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.82,
        ),
        child: Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: user ? const Color(0xFFD8EDE2) : Colors.white,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (image != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.memory(
                      base64Decode(image.split(',').last),
                      height: 150,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const Text('Фото недоступно'),
                    ),
                  ),
                ),
              SelectableText(
                message['text'] as String,
                style: const TextStyle(color: ink, height: 1.4),
              ),
              if (message['time'] case final String time)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(
                    formatTime(context, time),
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
