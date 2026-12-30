import 'package:flutter/material.dart';

import '../../../core/state/live_chat.dart';
import '../../../core/models/runtime_connection.dart';

class ChatModelSheet extends StatelessWidget {
  const ChatModelSheet(this.chat, this.openSessions, this.listenable,
      {super.key});
  final LiveChat chat;
  final VoidCallback openSessions;
  final Listenable listenable;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: listenable,
      builder: (context, _) {
        void select(RuntimeConnection? model) {
          chat.choose(model);
          Navigator.pop(context);
        }

        return SafeArea(
            child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 18),
                children: [
              Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Text('نموذج المحادثة',
                      style: Theme.of(context).textTheme.titleLarge)),
              ListTile(
                  leading: const Icon(Icons.auto_awesome_outlined),
                  title: const Text('تلقائي · محلي فقط'),
                  subtitle: const Text(
                      'يختار نموذجًا محليًا جاهزًا ويفضّل سعة السياق الأكبر.'),
                  trailing:
                      chat.selection == null ? const Icon(Icons.check) : null,
                  onTap: chat.running ? null : () => select(null)),
              for (final n in chat.models) _option(n, select),
              const Divider(),
              ListTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: const Text('ربط سيرفر أو فحص خدمة'),
                  onTap: () {
                    Navigator.pop(context);
                    openSessions();
                  }),
              const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                      'اختيار خدمة سحابية يرسل رسائلك وسياق هذه المحادثة معها إلى المزوّد عند الإرسال، وقد يستهلك رصيدًا. لا يتم التحويل للسحابة تلقائيًا.',
                      style: TextStyle(fontSize: 12, height: 1.5))),
            ]));
      });

  Widget _option(
      RuntimeConnection n, void Function(RuntimeConnection?) select) {
    final issue = chat.unavailable(n);
    final profile = n.activeModel!;
    return ListTile(
      leading:
          Icon(n.isCloudApi ? Icons.cloud_outlined : Icons.computer_outlined),
      title: Text(n.label),
      subtitle: Text([
        n.hostGroupId,
        n.isCloudApi ? 'سحابي' : 'محلي',
        if (profile.streaming) 'بث نصي',
        if (profile.contextTokens > 0) 'سياق ${profile.contextTokens} رمز',
        if (issue != null) issue,
      ].join(' · ')),
      trailing: chat.selection == chat.key(n) ? const Icon(Icons.check) : null,
      enabled: issue == null && !chat.running,
      onTap: () => select(n),
    );
  }
}
