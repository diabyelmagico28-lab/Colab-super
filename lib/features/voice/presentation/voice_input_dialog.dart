import 'dart:async';
import 'package:flutter/material.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

abstract interface class VoiceCapture {
  Future<bool> start(String locale, ValueChanged<String> text,
      VoidCallback finished, VoidCallback failed);
  Future<void> stop();
  Future<void> cancel();
}

/// A single recognition attempt. Keep accepting words until the recognizer
/// reports done, not merely that the microphone stopped.
class _CaptureRun {
  _CaptureRun(this.text, this.finished, this.failed);
  final ValueChanged<String> text;
  final VoidCallback finished, failed;
  final started = Completer<bool>();
  final settled = Completer<void>();
  bool acceptsEvents = false, hasFinalResult = false;
  Timer? finalTimer, safetyTimer;

  void release() {
    finalTimer?.cancel();
    safetyTimer?.cancel();
    if (!started.isCompleted) started.complete(false);
    if (!settled.isCompleted) settled.complete();
  }
}

/// One OS recognizer, activated only from an explicit user action.
class SystemVoiceCapture implements VoiceCapture {
  SystemVoiceCapture._() : _speech = stt.SpeechToText();
  @visibleForTesting
  SystemVoiceCapture.testing(this._speech);
  static final instance = SystemVoiceCapture._();
  final stt.SpeechToText _speech;
  _CaptureRun? _run;
  Future<void>? _cancelPending, _nativePending;
  bool _starting = false, _cancelUnconfirmed = false;
  bool get awaitingNativeCleanup =>
      _nativePending != null || _cancelPending != null || _cancelUnconfirmed;
  static const _finalWait = Duration(seconds: 3);
  static const _startWait = Duration(seconds: 3);

  bool _active(_CaptureRun run) => identical(_run, run);

  void _settle(_CaptureRun run, {bool failed = false}) {
    if (!_active(run)) return;
    _run = null;
    run.release();
    if (failed) {
      run.failed();
    } else {
      run.finished();
    }
  }

  // Keep a reference to the ORIGINAL native future. Future.timeout limits UI
  // waiting, but does not cancel the native call. No new microphone attempt
  // may begin until all old native commands and their cleanup have settled.
  Future<T> _trackNative<T>(Future<T> operation,
      {Future<void> Function()? after}) {
    final result = after == null ? operation : operation.whenComplete(after);
    late final Future<void> barrier;
    barrier = result
        .then<void>((_) {}, onError: (Object _, StackTrace __) {})
        .whenComplete(() {
      if (identical(_nativePending, barrier)) _nativePending = null;
    });
    _nativePending = barrier;
    return result;
  }

  // Serialize cancellation; unlike the UI deadline, this barrier cannot be
  // released on timeout. A late start requires a NEW cancel after the first.
  Future<void> _cancelNative() {
    final previous = _cancelPending;
    late final Future<void> pending;
    pending = (() async {
      if (previous != null) await previous;
      try {
        await _speech.cancel();
        _cancelUnconfirmed = false;
      } catch (_) {
        _cancelUnconfirmed = true;
      }
    })()
        .whenComplete(() {
      if (identical(_cancelPending, pending)) _cancelPending = null;
    });
    _cancelPending = pending;
    return pending;
  }

  void _abort(_CaptureRun run, {bool failed = true}) {
    if (!_active(run)) return;
    // Detach and establish the cancellation barrier before informing UI;
    // synchronous native status callbacks and immediate retries are safe.
    _run = null;
    run.release();
    _cancelUnconfirmed = true;
    final pending = _cancelNative();
    if (failed) {
      run.failed();
    } else {
      run.finished();
    }
    // Even a usable final draft must not hide unconfirmed cancellation.
    // Only UI waiting is bounded; the native cleanup barrier stays active.
    unawaited(pending.timeout(_finalWait, onTimeout: () {}).then((_) {
      if (!failed && (_cancelPending != null || _cancelUnconfirmed)) {
        run.failed();
      }
    }));
  }

  void _finalizing(_CaptureRun run) {
    if (!_active(run)) return;
    run.finalTimer ??= Timer(_finalWait, () {
      if (!_active(run)) return;
      // The OS omitted its final callback. Preserve the last partial draft,
      // make the failure visible, and release the microphone.
      _abort(run, failed: !run.hasFinalResult);
    });
  }

  void _status(String status) {
    final run = _run;
    if (run == null || !run.acceptsEvents) return;
    if (status == stt.SpeechToText.listeningStatus) {
      if (!run.started.isCompleted) run.started.complete(true);
    } else if (status == stt.SpeechToText.notListeningStatus) {
      // A final recognition result may still arrive after this event.
      _finalizing(run);
    } else if (status == stt.SpeechToText.doneStatus) {
      _settle(run);
    }
  }

  @override
  Future<bool> start(String locale, ValueChanged<String> text,
      VoidCallback finished, VoidCallback failed) async {
    if (_run != null ||
        _starting ||
        _nativePending != null ||
        _cancelPending != null) return false;
    final run = _run = _CaptureRun(text, finished, failed);
    _starting = true;
    try {
      if (_cancelUnconfirmed) {
        await _cancelNative().timeout(_finalWait);
        if (_cancelUnconfirmed || _cancelPending != null) return false;
      }
      if (!_active(run)) return false;
      final available = await _trackNative(_speech.initialize(
        onStatus: _status,
        onError: (_) {
          final active = _run;
          if (active != null && active.acceptsEvents) {
            _abort(active);
          }
        },
      )).timeout(const Duration(seconds: 15));
      if (!available || !_active(run)) return false;
      final locales = await _trackNative(_speech.locales())
          .timeout(const Duration(seconds: 5));
      final normalized = locale.replaceAll('_', '-').toLowerCase();
      final matches = locales.where(
          (l) => l.localeId.replaceAll('_', '-').toLowerCase() == normalized);
      if (matches.isEmpty || !_active(run)) return false;
      run.acceptsEvents = true;
      await _trackNative(
          _speech.listen(
            onResult: (result) {
              if (_active(run)) {
                if (!run.started.isCompleted) run.started.complete(true);
                run.hasFinalResult = run.hasFinalResult || result.finalResult;
                run.text(result.recognizedWords);
              }
            },
            listenOptions: stt.SpeechListenOptions(
              localeId: matches.first.localeId,
              listenFor: const Duration(seconds: 25),
              pauseFor: const Duration(seconds: 4),
              partialResults: true,
              cancelOnError: false, // the adapter owns cancellation
              listenMode: stt.ListenMode.dictation,
            ),
          ), after: () async {
        // This also runs when the *original* listen future resolves long
        // after the UI timeout. The barrier remains held until re-cancel.
        if (!_active(run)) await _cancelNative();
      }).timeout(const Duration(seconds: 5));
      if (!_active(run)) return run.started.future;
      // The library's listen() returns void even if the native method
      // returned false. Wait for actual listening or recognition evidence.
      final started =
          await run.started.future.timeout(_startWait, onTimeout: () => false);
      if (!started && _active(run)) {
        _abort(run);
      }
      if (started && _active(run)) {
        run.safetyTimer = Timer(const Duration(seconds: 30), () {
          if (!_active(run)) return;
          _abort(run);
        });
      }
      return started;
    } catch (_) {
      if (_active(run)) {
        _abort(run);
      }
      return false;
    } finally {
      _starting = false;
      if (_active(run) && !run.acceptsEvents) {
        _run = null;
        run.release();
      }
    }
  }

  @override
  Future<void> stop() async {
    final run = _run;
    if (run == null) return;
    _finalizing(run);
    try {
      await _trackNative(_speech.stop()).timeout(_finalWait);
    } catch (_) {
      if (_active(run)) {
        _abort(run);
      }
    }
    // Native stop only finishes listening, not result delivery.
    await run.settled.future;
  }

  @override
  Future<void> cancel() async {
    final run = _run;
    _run = null;
    run?.release();
    await _cancelNative().timeout(_finalWait, onTimeout: () {});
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

  bool get _cleanupPending =>
      widget.capture is SystemVoiceCapture &&
      (widget.capture as SystemVoiceCapture).awaitingNativeCleanup;

  void _end(int generation, {bool failed = false}) {
    if (!mounted || generation != _generation) return;
    setState(() {
      _listening = false;
      _ended = true;
      if (failed)
        _notice = _cleanupPending
            ? 'تعذّر التعرف على الكلام. المحرك لم يؤكد الإيقاف بعد؛ أوقف إذن الميكروفون إذا استمر مؤشر التسجيل.'
            : 'تعذّر التعرف على الكلام. راجع الإذن واللغة والاتصال.';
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
        if (mounted &&
            generation == _generation &&
            !_ended &&
            (_busy || _listening)) {
          _text.text = value;
        }
      }, () => _end(generation), () => _end(generation, failed: true));
      if (mounted && generation == _generation) {
        setState(() {
          _listening = ok && !_ended;
          if (!ok && _notice == null)
            _notice = _cleanupPending
                ? 'المحرك لم يؤكد الإيقاف بعد. انتظر أو أوقف إذن الميكروفون إذا استمر مؤشر التسجيل.'
                : 'الميكروفون أو اللغة غير متاحين. راجع إعدادات الجهاز.';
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
            isExpanded: true,
            value: _locale,
            items: [
              for (final e in speechLocales.entries)
                DropdownMenuItem(
                    value: e.key,
                    child: Text(e.value, overflow: TextOverflow.ellipsis))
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
