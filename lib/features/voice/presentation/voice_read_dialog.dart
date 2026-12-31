import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'voice_input_dialog.dart';

abstract interface class VoiceReader {
  Future<void> speak(String text, String locale);
  Future<void> stop();
}

class SystemVoiceReader implements VoiceReader {
  final _tts = FlutterTts();
  int _generation = 0;
  @override
  Future<void> speak(String text, String locale) async {
    final generation = ++_generation;
    final available = await _tts.isLanguageAvailable(locale);
    if (available != true && available != 1) throw StateError('language');
    if (generation != _generation) return;
    await _tts.setLanguage(locale);
    await _tts.setSpeechRate(0.45);
    await _tts.awaitSpeakCompletion(true);
    if (generation != _generation) return;
    // Bound individual calls, rather than sending an unbounded chat transcript.
    for (final piece in _chunks(text)) {
      if (generation != _generation) return;
      final result = await _tts.speak(piece);
      if (result != true && result != 1) throw StateError('speech');
    }
  }

  Iterable<String> _chunks(String text) sync* {
    final runes = text.runes.toList();
    for (var i = 0; i < runes.length; i += 1000) {
      yield String.fromCharCodes(runes.skip(i).take(1000));
    }
  }

  @override
  Future<void> stop() async {
    _generation++;
    await _tts.stop();
  }
}

Future<void> openVoiceRead(BuildContext context, String text,
        {VoiceReader? reader}) =>
    showDialog<void>(
        context: context,
        builder: (_) =>
            VoiceReadDialog(text: text, reader: reader ?? SystemVoiceReader()));

class VoiceReadDialog extends StatefulWidget {
  const VoiceReadDialog({super.key, required this.text, required this.reader});
  final String text;
  final VoiceReader reader;
  @override
  State<VoiceReadDialog> createState() => _VoiceReadDialogState();
}

class _VoiceReadDialogState extends State<VoiceReadDialog>
    with WidgetsBindingObserver {
  late String _locale =
      RegExp(r'[\u0600-\u06ff]').hasMatch(widget.text) ? 'ar-EG' : 'en-US';
  bool _playing = false;
  String? _notice;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  Future<void> play() async {
    if (_playing) return;
    final generation = ++_generation;
    setState(() {
      _playing = true;
      _notice = null;
    });
    try {
      await widget.reader.speak(widget.text, _locale);
    } catch (_) {
      if (mounted && generation == _generation)
        setState(() => _notice = 'صوت هذه اللغة غير متاح أو تعذّر تشغيله.');
    } finally {
      if (mounted && generation == _generation)
        setState(() => _playing = false);
    }
  }

  Future<void> stop() async {
    _generation++;
    try {
      await widget.reader.stop();
    } catch (_) {}
    if (mounted) setState(() => _playing = false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) unawaited(stop());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _generation++;
    unawaited(widget.reader.stop().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('سماع الرد'),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButton<String>(
              isExpanded: true,
              value: _locale,
              items: [
                for (final e in speechLocales.entries)
                  DropdownMenuItem(
                      value: e.key,
                      child: Text(e.value, overflow: TextOverflow.ellipsis))
              ],
              onChanged: _playing ? null : (v) => setState(() => _locale = v!)),
          if (_notice != null) Text(_notice!),
          TextButton.icon(
              onPressed: _playing ? stop : play,
              icon: Icon(_playing ? Icons.stop : Icons.play_arrow),
              label: Text(_playing ? 'إيقاف الصوت' : 'تشغيل الصوت')),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إغلاق'))
        ],
      );
}
