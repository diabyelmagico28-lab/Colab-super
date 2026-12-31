import 'dart:async';
import 'package:flutter/material.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

abstract interface class VoiceCapture {
  Future<bool> start(String locale, ValueChanged<String> text,
      VoidCallback finished, VoidCallback failed);
  Future<void> stop();
  Future<void> cancel();
}

/// One OS recognizer, activated only from an explicit user action.
class SystemVoiceCapture implements VoiceCapture {
  SystemVoiceCapture._();
  static final instance = SystemVoiceCapture._();
  final _speech = stt.SpeechToText();
  VoidCallback? _finished, _failed;
  int _generation = 0;
  bool _acceptStatus = false;

  @override
  Future<bool> start(String locale, ValueChanged<String> text,
      VoidCallback finished, VoidCallback failed) async {
    final generation = ++_generation;
    _acceptStatus = false;
    _finished = finished;
    _failed = failed;
    final available = await _speech.initialize(
      onStatus: (status) {
        if (_acceptStatus && (status == 'done' || status == 'notListening'))
          _finished?.call();
      },
      onError: (_) {
        if (_acceptStatus) _failed?.call();
      },
    );
    if (!available || generation != _generation) return false;
    final locales = await _speech.locales();
    final normalized = locale.replaceAll('_', '-').toLowerCase();
    final matches = locales.where(
        (l) => l.localeId.replaceAll('_', '-').toLowerCase() == normalized);
    if (matches.isEmpty || generation != _generation) return false;
    _acceptStatus = true;
    await _speech.listen(
      onResult: (result) {
        if (generation == _generation) text(result.recognizedWords);
      },
      listenOptions: stt.SpeechListenOptions(
        localeId: matches.first.localeId,
        listenFor: const Duration(seconds: 25),
        pauseFor: const Duration(seconds: 4),
        partialResults: true,
        cancelOnError: true,
        listenMode: stt.ListenMode.dictation,
      ),
    );
    return generation == _generation;
  }

  @override
  Future<void> stop() => _speech.stop();
  @override
  Future<void> cancel() async {
    _generation++;
    _acceptStatus = false;
    _finished = _failed = null;
    await _speech.cancel();
  }
}

const speechLocales = {
  'ar-EG': 'العربية (مصر)',
  'en-US': 'English',
  'de-DE': 'Deutsch',
};

Future<String?> openVoiceInput(BuildContext context, {VoiceCapture? capture}) =>
    showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          VoiceInputDialog(capture: capture ?? SystemVoiceCapture.instance),
    );

class VoiceInputDialog extends StatefulWidget {
  const VoiceInputDialog({super.key, required this.capture});
  final VoiceCapture capture;
  @override
  State<VoiceInputDialog> createState() => _VoiceInputDialogState();
}

class _VoiceInputDialogState extends State<VoiceInputDialog>
    with WidgetsBindingObserver {
  final _text = TextEditingController();
  String _locale = 'ar-EG';
  String? _notice;
  bool _busy = false, _listening = false, _ended = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _text.addListener(_edited);
  }

  void _edited() {
    if (mounted) setState(() {});
  }

  void _end(int generation, {bool failed = false}) {
    if (!mounted || generation != _generation) return;
    setState(() {
      _listening = false;
      _ended = true;
      if (failed)
        _notice = 'تعذّر التعرف على الكلام. راجع الإذن واللغة والاتصال.';
    });
  }

  Future<void> _start() async {
    if (_busy || _listening) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _ended = false;
      _notice = null;
    });
    try {
      final ok = await widget.capture.start(_locale, (value) {
        if (mounted && generation == _generation && (_busy || _listening)) {
          _text.text = value;
        }
      }, () => _end(generation), () => _end(generation, failed: true));
      if (mounted && generation == _generation) {
        setState(() {
          _listening = ok && !_ended;
          if (!ok && _notice == null)
            _notice = 'الميكروفون أو اللغة غير متاحين. راجع إعدادات الجهاز.';
        });
      }
    } catch (_) {
      _end(generation, failed: true);
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _stop() async {
    if (_busy) return;
    final generation = _generation;
    setState(() => _busy = true);
    try {
      await widget.capture.stop();
    } catch (_) {
      _end(generation, failed: true);
    } finally {
      if (mounted && generation == _generation)
        setState(() {
          _generation++;
          _busy = false;
          _listening = false;
        });
    }
  }

  void _cancelCapture() {
    _generation++;
    unawaited(widget.capture.cancel().catchError((Object _) {}));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _cancelCapture();
      if (mounted)
        setState(() {
          _busy = false;
          _listening = false;
        });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelCapture();
    _text.removeListener(_edited);
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('إملاء صوتي قصير'),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text(
              'يستخدم محرك الجهاز، وقد يحتاج الإنترنت. راجع النص قبل إرساله. لا يبدأ تسجيل تلقائي.'),
          DropdownButton<String>(
            value: _locale,
            items: [
              for (final e in speechLocales.entries)
                DropdownMenuItem(value: e.key, child: Text(e.value))
            ],
            onChanged: _busy || _listening
                ? null
                : (value) => setState(() => _locale = value!),
          ),
          TextField(
              controller: _text,
              readOnly: _busy || _listening,
              maxLines: 4,
              decoration:
                  const InputDecoration(labelText: 'النص القابل للمراجعة')),
          if (_notice != null) Text(_notice!),
          TextButton.icon(
              onPressed: _busy
                  ? null
                  : _listening
                      ? _stop
                      : _start,
              icon: Icon(_listening ? Icons.stop : Icons.mic),
              label: Text(_listening ? 'إيقاف التسجيل' : 'بدء التسجيل')),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: _busy || _listening || _text.text.trim().isEmpty
                  ? null
                  : () => Navigator.pop(context, _text.text.trim()),
              child: const Text('استخدام النص')),
        ],
      );
}
