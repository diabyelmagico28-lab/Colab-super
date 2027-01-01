import 'package:flutter/material.dart';
import '../../../core/runtime/notebook_pairing.dart';
import '../../../core/runtime/runtime_sessions.dart';

/// An incoming URL is untrusted. Do not redeem, persist or contact the origin
/// before explicit review. The grant itself is never displayed or logged.
class NotebookPairDialog extends StatefulWidget {
  const NotebookPairDialog(
    this.sessions,
    this.grant, {
    super.key,
    this.exchange,
    this.confirmProfile = false,
    this.canRedeem,
  });
  final RuntimeSessions sessions;
  final NotebookGrant grant;
  final Future<String> Function(NotebookGrant)? exchange;
  final bool confirmProfile;
  final bool Function()? canRedeem;
  @override
  State<NotebookPairDialog> createState() => _NotebookPairDialogState();
}

class _NotebookPairDialogState extends State<NotebookPairDialog> {
  bool busy = false, remember = false;
  String? error;
  Future<void> accept() async {
    if (busy) return;
    if (widget.canRedeem?.call() == false) {
      setState(
        () => error = 'انتهت صلاحية الربط أو تغيّر المستخدم. جدّد الرمز.',
      );
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final watch = Stopwatch()..start();
    try {
      final token =
          await (widget.exchange?.call(widget.grant) ?? widget.grant.redeem());
      if (!mounted) return;
      if (widget.canRedeem?.call() == false) {
        setState(() {
          busy = false;
          error = 'انتهت صلاحية الربط أو تغيّر المستخدم. جدّد الرمز.';
        });
        return;
      }
      await widget.sessions.connectPaired(
        widget.grant.address,
        token,
        host: widget.grant.host,
        epoch: widget.grant.epoch,
        remember: remember,
      );
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              'تم الربط والتحقق خلال ${watch.elapsedMilliseconds} مللي ثانية',
            ),
          ),
        );
        Navigator.of(context).pop(true);
      }
    } catch (_) {
      if (mounted)
        setState(() {
          busy = false;
          error =
              'تعذر الربط أو انتهت صلاحية الرمز. أعد عرض زر الربط من الدفتر.';
        });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !busy,
        child: AlertDialog(
          title: const Text('تأكيد الربط من الدفتر'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'اتصل فقط إذا كنت تثق بعنوان السيرفر وتملك البوابة المسموح بها.',
              ),
              SelectableText(
                widget.grant.address,
                textDirection: TextDirection.ltr,
              ),
              Text('المضيف: ${widget.grant.host}'),
              if (widget.confirmProfile) ...[
                Text('سيتم الربط بالمستخدم ${widget.sessions.owner.number}'),
                const Text(
                  'لو أردت مستخدمًا آخر، ألغِ الربط وبدّل الملف ثم جدّد الزر.',
                ),
              ],
              CheckboxListTile(
                title: const Text('احفظ الاتصال في التخزين الآمن'),
                value: remember,
                onChanged:
                    busy ? null : (v) => setState(() => remember = v == true),
              ),
              if (busy) const LinearProgressIndicator(),
              if (error != null) Text(error!),
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(context).pop(false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: busy ? null : accept,
              child: const Text('اتصل الآن'),
            ),
          ],
        ),
      );
}
