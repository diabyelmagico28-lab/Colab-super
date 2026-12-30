import 'dart:convert';
import 'package:colab_super/app/app.dart';
import 'package:colab_super/core/models/chat_models.dart';
import 'package:colab_super/core/state/live_chat.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:colab_super/core/storage/workspace_codec.dart';
import 'package:colab_super/core/widgets/floating_composer_bar.dart';
import 'package:colab_super/features/chat/presentation/chat_reply.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const user = PreviewMessage(id: 'u', text: 'سؤال', isUser: true);
  const done = PreviewMessage(
      id: 'a',
      text: 'جواب',
      isUser: false,
      replyStatus: ReplyStatus.done,
      modelKey: 'local');
  const partial = PreviewMessage(
      id: 'b',
      text: 'جزئي',
      isUser: false,
      replyStatus: ReplyStatus.streaming,
      modelKey: 'local');

  test(
      'history only contains whole completed same-model pairs within byte budget',
      () {
    const thread = [user, done, user, done];
    expect(chatHistory(thread, 'متابعة', 'local', 100), hasLength(5));
    expect(chatHistory(thread, 'متابعة', 'cloud', 100), hasLength(1));
    expect(chatHistory([user, partial], 'متابعة', 'local', 100), hasLength(1));
    expect(chatHistory(thread, 'متابعة', 'local', utf8.encode('متابعة').length),
        hasLength(1));
    expect(
        () => chatHistory(thread, 'متابعة', 'local', 1), throwsFormatException);
  });

  test(
      'reopen interrupted stream keeps partial answer and never silently resends',
      () {
    final data = WorkspaceData();
    data.beginTurn('سؤال').addAll([user, partial]);
    final restored = decodeWorkspace(encodeWorkspace(data));
    expect(restored.messages.last.replyStatus, ReplyStatus.interrupted);
    expect(restored.messages.last.text, 'جزئي');
    expect(restored.messages.last.modelKey, 'local');
  });

  testWidgets('Arabic model picker opens sessions from the home screen',
      (t) async {
    await t.pumpWidget(const ColabSuperApp());
    await t.tap(find.text('Colab Super'));
    await t.pumpAndSettle();
    expect(find.text('تلقائي · محلي فقط'), findsOneWidget);
    await t.tap(find.text('ربط سيرفر أو فحص خدمة'));
    await t.pumpAndSettle();
    expect(find.text('ربط سيرفر'), findsOneWidget);
  });

  testWidgets(
      'stop button blocks double submission and rejected send keeps draft',
      (t) async {
    var stopped = 0;
    var submissions = 0;
    Widget host(bool streaming) => MaterialApp(
            home: Scaffold(
                body: FloatingComposerBar(
          onSubmitted: (_) => submissions++,
          hintText: 'رسالة',
          onSubmitChecked: (_) => false,
          onStop: streaming ? () => stopped++ : null,
        )));
    await t.pumpWidget(host(true));
    await t.enterText(find.byType(TextField), 'مسودة');
    await t.testTextInput.receiveAction(TextInputAction.send);
    await t.pump();
    await t.tap(find.byTooltip('إيقاف الرد'));
    expect(stopped, 1);
    await t.pumpWidget(host(false));
    await t.tap(find.byTooltip('إرسال'));
    await t.pump();
    expect(find.text('مسودة'), findsOneWidget);
    expect(submissions, 0);
  });

  testWidgets('partial answer visible; retry control fires once on tap',
      (t) async {
    var retries = 0;
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(body: ChatReply(partial, color: Colors.black))));
    expect(find.text('جزئي'), findsOneWidget);
    expect(find.text('جارٍ الرد…'), findsOneWidget);
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body:
                ChatReply(done, color: Colors.black, retry: () => retries++))));
    await t.tap(find.text('إعادة المحاولة'));
    expect(retries, 1);
  });
}
