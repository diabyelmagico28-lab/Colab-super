import 'package:flutter/material.dart';
import '../../../core/models/chat_models.dart';
import '../../../core/widgets/message_body.dart';
import '../../voice/presentation/voice_read_dialog.dart';

class ChatReply extends StatelessWidget {
  const ChatReply(this.message,
      {super.key, required this.color, this.note, this.retry});
  final PreviewMessage message;
  final Color color;
  final String? note;
  final VoidCallback? retry;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: 15, height: 1.5, color: color);
    final status = message.replyStatus;
    if (message.isUser || status == ReplyStatus.preview) {
      return MessageBody(message.text, style: style);
    }
    final label = note ??
        switch (status) {
          ReplyStatus.streaming => 'جارٍ الرد…',
          ReplyStatus.failed =>
            'تعذّر إكمال الرد. راجع الخدمة أو أعد المحاولة.',
          ReplyStatus.interrupted => 'انقطع الاتصال ولم نتأكد من اكتمال الطلب.',
          ReplyStatus.stopped => 'تم إيقاف الرد',
          ReplyStatus.busy => 'النموذج مشغول. جرّب بعد قليل.',
          _ => null,
        };
    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (message.sourceNodeLabel != null)
            Text(message.sourceNodeLabel!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall),
          if (message.text.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 6),
                child: status == ReplyStatus.streaming
                    ? Text(message.text, style: style)
                    : MessageBody(message.text, style: style)),
          if (label != null)
            Padding(
                padding: const EdgeInsets.only(top: 6),
                child:
                    Text(label, style: Theme.of(context).textTheme.bodySmall)),
          if (status == ReplyStatus.done && message.text.isNotEmpty)
            TextButton.icon(
                onPressed: () => openVoiceRead(context, message.text),
                icon: const Icon(Icons.volume_up, size: 17),
                label: const Text('سماع الرد')),
          if (retry != null)
            TextButton.icon(
                onPressed: retry,
                icon: const Icon(Icons.refresh, size: 17),
                label: const Text('إعادة المحاولة')),
        ]);
  }
}
